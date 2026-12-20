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
        let e = image.extent
        let scale = min(1, 1536 / max(e.width, e.height))
        let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let rect = small.extent.integral
        guard let cg = Renderer.shared.context.createCGImage(small, from: rect, format: .RGBA8,
                                                             colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) else { return nil }
        let mask: CIImage?
        switch kind {
        case .people: mask = people(cg)
        case .subject, .background: mask = subjectML(cg, model: subjectModelName) ?? subject(cg)
        }
        guard let m = mask else { return nil }
        // To the analysis size, gray, as PNG.
        let mw = m.extent.width, mh = m.extent.height
        let fitted = m.transformed(by: CGAffineTransform(scaleX: CGFloat(cg.width) / mw, y: CGFloat(cg.height) / mh))
        guard let out = Renderer.shared.context.createCGImage(fitted, from: CGRect(x: 0, y: 0, width: cg.width, height: cg.height),
                                                              format: .L8, colorSpace: gray) else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, out, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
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
