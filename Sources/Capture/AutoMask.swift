import Foundation
import CoreImage
import Vision
import CoreML
import ImageIO
import UniformTypeIdentifiers

/// Automatic masks, computed on this Mac (no internet): people with Apple Vision,
/// the main subject, and the background (the subject inverted).
enum AutoMask {
    enum Kind: String { case subject, background, people }

    private static let gray = CGColorSpace(name: CGColorSpace.linearGray)!

    /// Computes the mask for `image` (the rotated, uncropped photo). Returns PNG data of a gray
    /// mask the size of the image's analysis copy (long side ≤ 1536).
    static func compute(_ kind: Kind, image: CIImage) -> Data? {
        let small = analysis(image)
        guard let cg = Renderer.shared.context.createCGImage(small, from: small.extent, format: .RGBA8,
                                                             colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) else { return nil }
        let mask: CIImage?
        switch kind {
        case .people: mask = people(cg)
        case .subject, .background: mask = subjectML(cg, model: subjectModelName) ?? subject(cg)
        }
        guard let m = mask else { return nil }
        // To the analysis size. The model sees only 320 × 320, so its edges are then fitted to the photo.
        let mw = m.extent.width, mh = m.extent.height
        let fitted = m.transformed(by: CGAffineTransform(scaleX: CGFloat(cg.width) / mw, y: CGFloat(cg.height) / mh))
        if kind != .people, autoRefineRadius > 0, let refined = refine(mask: fitted, photo: image, radius: autoRefineRadius) { return refined }
        guard let out = Renderer.shared.context.createCGImage(fitted, from: CGRect(x: 0, y: 0, width: cg.width, height: cg.height),
                                                              format: .L8, colorSpace: gray) else { return nil }
        return png(out)
    }

    /// Edge radius used on Subject / Background masks right after they are found.
    static var autoRefineRadius = 8

    /// The photo scaled for analysis (long side ≤ 1536), origin at 0, 0.
    static func analysis(_ image: CIImage) -> CIImage {
        let e = image.extent
        let scale = min(1, 1536 / max(e.width, e.height))
        let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let r = small.extent.integral
        return small.transformed(by: CGAffineTransform(translationX: -r.minX, y: -r.minY))
            .cropped(to: CGRect(origin: .zero, size: r.size))
    }

    static func analysisSize(_ image: CIImage) -> CGSize { analysis(image).extent.size }

    private static func png(_ cg: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, cg, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    // MARK: - Refine Mask (edges follow the photo)

    /// Refines `mask` (gray, origin 0, 0, any size) so that its edges follow the edges of `photo`
    /// (the rotated, uncropped photo): a color guided filter (He, Sun, Tang 2010).
    /// `radius` is in pixels of the analysis copy (long side 1536). Returns a gray PNG.
    static func refine(mask: CIImage, photo: CIImage, radius: Int, eps: Float = 0.0004) -> Data? {
        let a = analysis(photo)
        let w = Int(a.extent.width), h = Int(a.extent.height)
        guard w > 2, h > 2 else { return nil }
        let ctx = Renderer.shared.context
        let me = mask.extent
        let m = mask.transformed(by: CGAffineTransform(scaleX: CGFloat(w) / max(1, me.width), y: CGFloat(h) / max(1, me.height)))
        let bounds = CGRect(x: 0, y: 0, width: w, height: h)
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        ctx.render(a, toBitmap: &rgba, rowBytes: w * 4, bounds: bounds, format: .RGBA8,
                   colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        // (Bitmaps are rendered as RGBA: one-channel formats are not supported there.)
        var m4 = [UInt8](repeating: 0, count: w * h * 4)
        ctx.render(m, toBitmap: &m4, rowBytes: w * 4, bounds: bounds, format: .RGBA8, colorSpace: nil)
        var mb = [UInt8](repeating: 0, count: w * h)
        for i in 0..<(w * h) { mb[i] = m4[i * 4] }
        m4 = []

        let q = guidedFilter(rgba: rgba, mask: mb, w: w, h: h, r: max(1, radius), eps: eps)
        guard let provider = CGDataProvider(data: Data(q) as CFData),
              let g = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
                              space: gray, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                              provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        return png(g)
    }

    /// Color guided filter: in each window the mask is modelled as a linear function of the
    /// photo's colors, so the mask's edges snap to the photo's edges (hair, fur, leaves).
    static func guidedFilter(rgba: [UInt8], mask: [UInt8], w: Int, h: Int, r: Int, eps: Float) -> [UInt8] {
        let n = w * h
        var ir = [Float](repeating: 0, count: n), ig = ir, ib = ir, p = ir
        for i in 0..<n {
            ir[i] = Float(rgba[i * 4]) / 255
            ig[i] = Float(rgba[i * 4 + 1]) / 255
            ib[i] = Float(rgba[i * 4 + 2]) / 255
            p[i] = Float(mask[i]) / 255
        }
        func mul(_ x: [Float], _ y: [Float]) -> [Float] {
            var o = [Float](repeating: 0, count: n)
            for i in 0..<n { o[i] = x[i] * y[i] }
            return o
        }
        let mR = box(ir, w, h, r), mG = box(ig, w, h, r), mB = box(ib, w, h, r), mP = box(p, w, h, r)
        let mRP = box(mul(ir, p), w, h, r), mGP = box(mul(ig, p), w, h, r), mBP = box(mul(ib, p), w, h, r)
        let vRR = box(mul(ir, ir), w, h, r), vRG = box(mul(ir, ig), w, h, r), vRB = box(mul(ir, ib), w, h, r)
        let vGG = box(mul(ig, ig), w, h, r), vGB = box(mul(ig, ib), w, h, r), vBB = box(mul(ib, ib), w, h, r)

        var aR = [Float](repeating: 0, count: n), aG = aR, aB = aR, b = aR
        for i in 0..<n {
            let mr = mR[i], mg = mG[i], mb = mB[i], mp = mP[i]
            // Covariance of the colors in the window (+ eps), and of colors with the mask.
            let rr = vRR[i] - mr * mr + eps, rg = vRG[i] - mr * mg, rb = vRB[i] - mr * mb
            let gg = vGG[i] - mg * mg + eps, gb = vGB[i] - mg * mb, bb = vBB[i] - mb * mb + eps
            let cr = mRP[i] - mr * mp, cg = mGP[i] - mg * mp, cb = mBP[i] - mb * mp
            // Inverse of the symmetric 3 × 3 matrix.
            let i00 = gg * bb - gb * gb, i01 = gb * rb - rg * bb, i02 = rg * gb - gg * rb
            let i11 = rr * bb - rb * rb, i12 = rb * rg - rr * gb, i22 = rr * gg - rg * rg
            let det = rr * i00 + rg * i01 + rb * i02
            guard abs(det) > 1e-12 else { aR[i] = 0; aG[i] = 0; aB[i] = 0; b[i] = mp; continue }
            let x = (i00 * cr + i01 * cg + i02 * cb) / det
            let y = (i01 * cr + i11 * cg + i12 * cb) / det
            let z = (i02 * cr + i12 * cg + i22 * cb) / det
            aR[i] = x; aG[i] = y; aB[i] = z
            b[i] = mp - x * mr - y * mg - z * mb
        }
        let maR = box(aR, w, h, r), maG = box(aG, w, h, r), maB = box(aB, w, h, r), mb2 = box(b, w, h, r)
        var out = [UInt8](repeating: 0, count: n)
        for i in 0..<n {
            let q = maR[i] * ir[i] + maG[i] * ig[i] + maB[i] * ib[i] + mb2[i]
            out[i] = UInt8(max(0, min(255, (q * 255).rounded())))
        }
        return out
    }

    /// Mean over a (2r + 1)² window, the window cut at the image's edges.
    static func box(_ src: [Float], _ w: Int, _ h: Int, _ r: Int) -> [Float] {
        var tmp = [Float](repeating: 0, count: w * h)
        var out = tmp
        src.withUnsafeBufferPointer { s in
            tmp.withUnsafeMutableBufferPointer { t in
                for y in 0..<h {
                    let row = y * w
                    var sum: Double = 0
                    for x in 0...min(r, w - 1) { sum += Double(s[row + x]) }
                    for x in 0..<w {
                        let lo = max(0, x - r), hi = min(w - 1, x + r)
                        t[row + x] = Float(sum / Double(hi - lo + 1))
                        if x + r + 1 < w { sum += Double(s[row + x + r + 1]) }
                        if x - r >= 0 { sum -= Double(s[row + x - r]) }
                    }
                }
            }
        }
        tmp.withUnsafeBufferPointer { t in
            out.withUnsafeMutableBufferPointer { o in
                var col = [Double](repeating: 0, count: w)
                for y in 0...min(r, h - 1) { for x in 0..<w { col[x] += Double(t[y * w + x]) } }
                for y in 0..<h {
                    let cnt = Double(min(h - 1, y + r) - max(0, y - r) + 1)
                    let row = y * w
                    for x in 0..<w { o[row + x] = Float(col[x] / cnt) }
                    if y + r + 1 < h { let add = (y + r + 1) * w; for x in 0..<w { col[x] += Double(t[add + x]) } }
                    if y - r >= 0 { let sub = (y - r) * w; for x in 0..<w { col[x] -= Double(t[sub + x]) } }
                }
            }
        }
        return out
    }

    /// The bundled offline model used for Subject / Background.
    static var subjectModelName = "SubjectU2Net"
    private static var models: [String: MLModel] = [:]
    private static let modelLock = NSLock()

    static func model(_ name: String) -> MLModel? {
        modelLock.lock(); defer { modelLock.unlock() }
        if let m = models[name] { return m }
        guard let url = Bundle.main.url(forResource: name, withExtension: "mlmodelc") else { return nil }
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .all
        guard let m = try? MLModel(contentsOf: url, configuration: cfg) else { return nil }
        models[name] = m
        return m
    }

    /// Salient object (U²-Net): 320 × 320 input, normalized like the original training.
    static func subjectML(_ cg: CGImage, model name: String) -> CIImage? {
        guard let model = model(name) else { return nil }
        let n = 320
        var rgba = [UInt8](repeating: 0, count: n * n * 4)
        guard let ctx = CGContext(data: &rgba, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        guard let input = try? MLMultiArray(shape: [1, 3, NSNumber(value: n), NSNumber(value: n)], dataType: .float32) else { return nil }
        let mean: [Float] = [0.485, 0.456, 0.406], std: [Float] = [0.229, 0.224, 0.225]
        var maxV: Float = 1
        for i in 0..<(n * n) { for c in 0..<3 { maxV = max(maxV, Float(rgba[i * 4 + c])) } }
        let ptr = input.dataPointer.bindMemory(to: Float.self, capacity: 3 * n * n)
        for c in 0..<3 {
            for i in 0..<(n * n) {
                ptr[c * n * n + i] = (Float(rgba[i * 4 + c]) / maxV - mean[c]) / std[c]
            }
        }
        guard let fp = try? MLDictionaryFeatureProvider(dictionary: ["input": MLFeatureValue(multiArray: input)]),
              let out = try? model.prediction(from: fp),
              let m = out.featureValue(for: "mask")?.multiArrayValue else { return nil }
        // To 0...255 gray, stretched between the darkest and brightest value.
        let count = n * n
        var vals = [Float](repeating: 0, count: count)
        for i in 0..<count { vals[i] = m[i].floatValue }
        let lo = vals.min() ?? 0, hi = max((vals.max() ?? 1), lo + 1e-6)
        var bytes = [UInt8](repeating: 0, count: count)
        for i in 0..<count { bytes[i] = UInt8(max(0, min(255, (vals[i] - lo) / (hi - lo) * 255))) }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let g = CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: n,
                              space: gray, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                              provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        return CIImage(cgImage: g, options: [.colorSpace: NSNull()])
    }

    /// People, with Apple's person segmentation (macOS 12+).
    private static func people(_ cg: CGImage) -> CIImage? {
        let req = VNGeneratePersonSegmentationRequest()
        req.qualityLevel = .accurate
        req.outputPixelFormat = kCVPixelFormatType_OneComponent8
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        guard (try? handler.perform([req])) != nil, let buf = req.results?.first?.pixelBuffer else { return nil }
        return CIImage(cvPixelBuffer: buf)
    }

    /// The main subject. For now: people plus what Vision finds most eye-catching (objectness),
    /// softened and sharpened into a mask.
    private static func subject(_ cg: CGImage) -> CIImage? {
        let full = CGRect(x: 0, y: 0, width: cg.width, height: cg.height)
        let req = VNGenerateObjectnessBasedSaliencyImageRequest()
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        var result: CIImage?
        if (try? handler.perform([req])) != nil, let obs = req.results?.first as? VNSaliencyImageObservation {
            let heat = CIImage(cvPixelBuffer: obs.pixelBuffer)
            let hx = CGFloat(cg.width) / heat.extent.width, hy = CGFloat(cg.height) / heat.extent.height
            // Smooth upscaling, then a steep curve so it reads as inside / outside.
            result = heat.transformed(by: CGAffineTransform(scaleX: hx, y: hy))
                .clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: max(hx, hy) * 0.8])
                .cropped(to: full)
                .applyingFilter("CIColorPolynomial", parameters: [:])
                .applyingFilter("CIToneCurve", parameters: [
                    "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: 0.25, y: 0.05),
                    "inputPoint2": CIVector(x: 0.45, y: 0.5), "inputPoint3": CIVector(x: 0.65, y: 0.95),
                    "inputPoint4": CIVector(x: 1, y: 1),
                ])
        }
        if let p = people(cg) {
            let px = p.transformed(by: CGAffineTransform(scaleX: CGFloat(cg.width) / p.extent.width,
                                                         y: CGFloat(cg.height) / p.extent.height))
            result = result.map { px.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: $0]) } ?? px
        }
        return result
    }

    // MARK: - Using a stored mask

    private static let cache = NSCache<NSString, CIImage>()

    /// The stored mask scaled to `size` (origin bottom-left), red = green = blue = mask.
    static func image(_ png: Data, id: UUID, size: CGSize) -> CIImage? {
        let key = "\(id)-\(png.count)-\(png.hashValue)" as NSString
        var base = cache.object(forKey: key)
        if base == nil, let src = CGImageSourceCreateWithData(png as CFData, nil),
           let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) {
            base = CIImage(cgImage: cg, options: [.colorSpace: NSNull()])
            if let b = base { cache.setObject(b, forKey: key) }
        }
        guard let b = base else { return nil }
        return b.transformed(by: CGAffineTransform(scaleX: size.width / b.extent.width, y: size.height / b.extent.height))
            .clampedToExtent()
            .cropped(to: CGRect(origin: .zero, size: size))
    }
}
