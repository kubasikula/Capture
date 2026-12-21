import Foundation
import CoreImage
import ImageIO
import AppKit
import UniformTypeIdentifiers
import Metal

struct Histogram: Equatable {
    var red: [Float] = []
    var green: [Float] = []
    var blue: [Float] = []
    var luma: [Float] = []
    var clippedShadows: Float = 0
    var clippedHighlights: Float = 0

    var isEmpty: Bool { luma.isEmpty }
}

enum ExportFormat: String, CaseIterable, Identifiable {
    case jpeg = "JPEG"
    case tiff8 = "TIFF 8-bit"
    case tiff16 = "TIFF 16-bit"
    var id: String { rawValue }
    var fileExtension: String { self == .jpeg ? "jpg" : "tif" }
}

enum ExportColorSpace: String, CaseIterable, Identifiable {
    case sRGB = "sRGB"
    case displayP3 = "Display P3"
    case adobeRGB = "Adobe RGB (1998)"
    var id: String { rawValue }
    var cgColorSpace: CGColorSpace {
        switch self {
        case .sRGB: return CGColorSpace(name: CGColorSpace.sRGB)!
        case .displayP3: return CGColorSpace(name: CGColorSpace.displayP3)!
        case .adobeRGB: return CGColorSpace(name: CGColorSpace.adobeRGB1998)!
        }
    }
}

struct ExportOptions {
    var format: ExportFormat = .jpeg
    var quality: Double = 90          // JPEG quality, 1...100
    var colorSpace: ExportColorSpace = .sRGB
    var limitSize: Bool = false
    var longSide: Int = 3000
    var keepMetadata: Bool = true
}

final class Renderer {
    static let shared = Renderer()

    let context: CIContext
    private let linearSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!

    private init() {
        let options: [CIContextOption: Any] = [
            .workingFormat: CIFormat.RGBAh,
            .cacheIntermediates: false,
        ]
        if let device = MTLCreateSystemDefaultDevice() {
            context = CIContext(mtlDevice: device, options: options)
        } else {
            context = CIContext(options: options)
        }
    }

    var displaySpace: CGColorSpace {
        NSScreen.main?.colorSpace?.cgColorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
    }

    /// Renders a downscaled copy once, keeping highlight headroom (half-float, linear),
    /// so slider changes only process the small image.
    func makeProxy(from image: CIImage, maxSide: CGFloat) -> CIImage {
        let e = image.extent
        let scale = min(1, maxSide / max(e.width, e.height))
        var scaled = image
        if scale < 1 {
            // Bicubic is several times faster than Lanczos here and looks the same at this ratio.
            scaled = image.applyingFilter("CIBicubicScaleTransform", parameters: [
                kCIInputScaleKey: scale,
                kCIInputAspectRatioKey: 1.0,
            ])
        }
        let rect = scaled.extent.integral
        guard let cg = context.createCGImage(scaled, from: rect, format: .RGBAh, colorSpace: linearSpace) else {
            return scaled
        }
        return CIImage(cgImage: cg)
    }

    /// Renders an image for on-screen display.
    func renderForDisplay(_ image: CIImage) -> CGImage? {
        let rect = image.extent.integral
        guard !rect.isEmpty, !rect.isInfinite else { return nil }
        return context.createCGImage(image, from: rect, format: .RGBA8, colorSpace: displaySpace)
    }

    /// Renders `image` (origin 0, 0) in horizontal strips. Each strip is a short piece of GPU work,
    /// so the screen and the sliders stay responsive meanwhile, and the render can stop early.
    func renderInStrips(_ image: CIImage, size: CGSize, halfFloat: Bool, colorSpace: CGColorSpace,
                        rows: Int = 192, cancelled: () -> Bool = { false }) -> CGImage? {
        let w = Int(size.width), h = Int(size.height)
        guard w > 0, h > 0 else { return nil }
        let bpp = halfFloat ? 8 : 4
        let rowBytes = w * bpp
        var data = Data(count: rowBytes * h)
        var y0 = 0
        while y0 < h {
            if cancelled() { return nil }
            let hh = min(rows, h - y0)
            data.withUnsafeMutableBytes { buf in
                guard let base = buf.baseAddress else { return }
                // Bitmap rows run top-down; Core Image's y runs bottom-up.
                context.render(image, toBitmap: base + y0 * rowBytes, rowBytes: rowBytes,
                               bounds: CGRect(x: 0, y: h - y0 - hh, width: w, height: hh),
                               format: halfFloat ? .RGBAh : .RGBA8, colorSpace: colorSpace)
            }
            y0 += hh
        }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let info: UInt32 = halfFloat
            ? CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
            : CGImageAlphaInfo.premultipliedLast.rawValue
        return CGImage(width: w, height: h, bitsPerComponent: halfFloat ? 16 : 8, bitsPerPixel: bpp * 8, bytesPerRow: rowBytes,
                       space: colorSpace, bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    // MARK: - Sampling

    /// Average color (linear RGB) of a small square around a normalized point (top-left origin).
    func sample(_ image: CIImage, at p: CGPoint, radius: CGFloat = 3, linear: Bool = true) -> RGBColor? {
        let e = image.extent
        guard !e.isEmpty, !e.isInfinite else { return nil }
        let x = e.minX + p.x * e.width
        let y = e.minY + (1 - p.y) * e.height
        let rect = CGRect(x: x - radius, y: y - radius, width: radius * 2 + 1, height: radius * 2 + 1).intersection(e)
        guard !rect.isEmpty else { return nil }
        let avg = image.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: rect)])
        return renderPixel(avg, linear: linear)
    }

    /// Renders the pixel at the origin of `image` as floats.
    func renderPixel(_ image: CIImage, linear: Bool = true) -> RGBColor? {
        var px = [Float](repeating: 0, count: 4)
        let space = linear ? linearSpace : CGColorSpace(name: CGColorSpace.sRGB)!
        let origin = image.extent.origin
        let bounds = CGRect(x: origin.x.isFinite ? origin.x : 0, y: origin.y.isFinite ? origin.y : 0, width: 1, height: 1)
        px.withUnsafeMutableBytes { buf in
            context.render(image, toBitmap: buf.baseAddress!, rowBytes: 16, bounds: bounds,
                           format: .RGBAf, colorSpace: space)
        }
        return RGBColor(r: Double(px[0]), g: Double(px[1]), b: Double(px[2]))
    }

    /// Finds the Kelvin and tint that make `color` neutral gray.
    func whiteBalance(neutralizing color: RGBColor, context ctx: RenderContext) -> (kelvin: Double, tint: Double) {
        let swatch = CIImage(color: CIColor(red: CGFloat(color.r), green: CGFloat(color.g), blue: CGFloat(color.b),
                                            colorSpace: linearSpace)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1))
        func eval(_ k: Double, _ t: Double) -> RGBColor {
            renderPixel(Pipeline.whiteBalance(swatch, kelvin: k, tint: t, ctx)) ?? color
        }
        // Bisection on each axis, a few alternating rounds.
        func solve(lo: Double, hi: Double, f: (Double) -> Double) -> Double {
            var a = lo, b = hi
            let fa = f(a), fb = f(b)
            if fa.sign == fb.sign { return abs(fa) < abs(fb) ? a : b }
            let increasing = fb > fa
            for _ in 0..<22 {
                let m = (a + b) / 2
                let v = f(m)
                if (v > 0) == increasing { b = m } else { a = m }
            }
            return (a + b) / 2
        }
        var k = ctx.asShotKelvin
        var t = ctx.asShotTint
        for _ in 0..<3 {
            k = solve(lo: 2000, hi: 25000) { kk in
                let c = eval(kk, t); return c.r - c.b
            }
            t = solve(lo: -150, hi: 150) { tt in
                let c = eval(k, tt); return c.g - (c.r + c.b) / 2
            }
        }
        return (k, t)
    }

    /// Estimates the haze color from the brightest low-contrast areas of the photo.
    func estimateHaze(_ proxy: CIImage) -> RGBColor {
        let e = proxy.extent
        let scale = min(1, 96 / max(e.width, e.height))
        let small = proxy.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1.0])
        let rect = small.extent.integral
        let w = Int(rect.width), h = Int(rect.height)
        guard w > 0, h > 0 else { return RGBColor(r: 0.8, g: 0.8, b: 0.8) }
        var px = [Float](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { buf in
            context.render(small, toBitmap: buf.baseAddress!, rowBytes: w * 16, bounds: rect,
                           format: .RGBAf, colorSpace: linearSpace)
        }
        var items: [(Float, Int)] = []
        items.reserveCapacity(w * h)
        for i in 0..<(w * h) {
            items.append((min(px[i * 4], px[i * 4 + 1], px[i * 4 + 2]), i))
        }
        items.sort { $0.0 > $1.0 }
        let n = max(1, items.count / 100)
        var r: Float = 0, g: Float = 0, b: Float = 0
        for (_, i) in items.prefix(n) {
            r += px[i * 4]; g += px[i * 4 + 1]; b += px[i * 4 + 2]
        }
        let f = 1 / Float(n)
        return RGBColor(r: Double(min(1, r * f)), g: Double(min(1, g * f)), b: Double(min(1, b * f)))
    }

    // MARK: - Histogram

    func histogram(of cg: CGImage) -> Histogram {
        let maxSide = 400.0
        let scale = min(1, maxSide / Double(max(cg.width, cg.height)))
        let w = max(1, Int(Double(cg.width) * scale))
        let h = max(1, Int(Double(cg.height) * scale))
        let bytesPerRow = w * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * h)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ok: Bool = pixels.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(
                data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8,
                bytesPerRow: bytesPerRow, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return Histogram() }

        var r = [Float](repeating: 0, count: 256)
        var g = r, b = r, l = r
        var lowClip = 0, highClip = 0
        var i = 0
        let count = w * h
        while i < count {
            let o = i * 4
            let rv = Int(pixels[o]), gv = Int(pixels[o + 1]), bv = Int(pixels[o + 2])
            r[rv] += 1; g[gv] += 1; b[bv] += 1
            let lv = min(255, (rv * 54 + gv * 183 + bv * 19) >> 8)
            l[lv] += 1
            if rv >= 254 || gv >= 254 || bv >= 254 { highClip += 1 }
            if rv <= 1 && gv <= 1 && bv <= 1 { lowClip += 1 }
            i += 1
        }
        // Normalize, ignoring the extreme bins so a clipped spike does not flatten the rest.
        let peak = max(1, [r, g, b, l].map { $0[1..<255].max() ?? 1 }.max() ?? 1)
        func norm(_ a: [Float]) -> [Float] { a.map { min(1, $0 / peak) } }
        return Histogram(
            red: norm(r), green: norm(g), blue: norm(b), luma: norm(l),
            clippedShadows: Float(lowClip) / Float(count),
            clippedHighlights: Float(highClip) / Float(count)
        )
    }

    // MARK: - Export

    func export(full: CIImage, settings: EditSettings, context ctx: RenderContext,
                source: URL, to url: URL, options: ExportOptions,
                stage: ((ExportStage) -> Void)? = nil) throws {
        stage?(.rendering)
        var img = Pipeline.apply(settings, to: full, context: ctx)
        if options.limitSize {
            let e = img.extent
            let scale = min(1, CGFloat(options.longSide) / max(e.width, e.height))
            if scale < 1 {
                img = img.applyingFilter("CILanczosScaleTransform", parameters: [
                    kCIInputScaleKey: scale,
                    kCIInputAspectRatioKey: 1.0,
                ])
                img = Pipeline.toOrigin(img)
            }
        }
        let rect = img.extent.integral
        let space = options.colorSpace.cgColorSpace
        let format: CIFormat = options.format == .tiff16 ? .RGBA16 : .RGBA8
        guard let cg = context.createCGImage(img, from: rect, format: format, colorSpace: space) else {
            throw LoadError.unreadable("Rendering the image failed.")
        }

        stage?(.writing)
        let type: UTType = options.format == .jpeg ? .jpeg : .tiff
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw LoadError.unreadable("Cannot write to \(url.lastPathComponent).")
        }

        var props: [CFString: Any] = [:]
        if options.keepMetadata,
           let src = CGImageSourceCreateWithURL(source as CFURL, nil),
           let meta = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            for key in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary,
                        kCGImagePropertyIPTCDictionary, kCGImagePropertyTIFFDictionary] {
                if var dict = meta[key] as? [CFString: Any] {
                    if key == kCGImagePropertyTIFFDictionary {
                        dict[kCGImagePropertyTIFFOrientation] = 1
                        dict[kCGImagePropertyTIFFSoftware] = "Capture"
                    }
                    props[key] = dict
                }
            }
        }
        props[kCGImagePropertyOrientation] = 1
        if options.format == .jpeg {
            props[kCGImageDestinationLossyCompressionQuality] = options.quality / 100
        } else {
            props[kCGImagePropertyTIFFDictionary] = {
                var t = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
                t[kCGImagePropertyTIFFCompression] = 5 // LZW
                return t
            }()
        }
        CGImageDestinationAddImage(dest, cg, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw LoadError.unreadable("Writing \(url.lastPathComponent) failed.")
        }
    }
}

enum ExportStage { case decoding, rendering, writing }
