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
            scaled = image.applyingFilter("CILanczosScaleTransform", parameters: [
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

    func export(full: CIImage, settings: EditSettings, source: URL, to url: URL, options: ExportOptions) throws {
        var img = Pipeline.apply(settings, to: full)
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
