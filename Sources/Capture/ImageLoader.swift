import Foundation
import CoreImage
import ImageIO
import AppKit

enum RawEngine: String, CaseIterable, Identifiable {
    case apple = "Apple RAW"
    case libraw = "LibRaw"
    var id: String { rawValue }
}

enum LoadError: LocalizedError {
    case unreadable(String)
    var errorDescription: String? {
        switch self {
        case .unreadable(let why): return why
        }
    }
}

/// The decoded photo: a full-resolution image description (lazy, rendered on export)
/// and a smaller cached proxy for fast live preview.
struct LoadedImage {
    let url: URL
    let full: CIImage
    let proxy: CIImage
    let engine: String
    let pixelSize: CGSize
}

enum ImageLoader {
    static let rawExtensions: Set<String> = [
        "raf", "dng", "nef", "nrw", "cr2", "cr3", "crw", "arw", "srf", "sr2",
        "orf", "rw2", "pef", "srw", "3fr", "fff", "iiq", "x3f", "erf", "mos", "mrw", "rwl",
    ]
    static let bitmapExtensions: Set<String> = ["jpg", "jpeg", "tif", "tiff", "png", "heic", "heif"]

    static func isSupported(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return rawExtensions.contains(ext) || bitmapExtensions.contains(ext)
    }

    static func isRaw(_ url: URL) -> Bool {
        rawExtensions.contains(url.pathExtension.lowercased())
    }

    /// Decodes a photo. Tries the preferred RAW engine first and falls back to the other.
    static func load(url: URL, preferred: RawEngine, proxyMaxSide: CGFloat = 2400) throws -> LoadedImage {
        var full: CIImage?
        var engineUsed = ""
        var errors: [String] = []

        if isRaw(url) {
            let order: [RawEngine] = preferred == .apple ? [.apple, .libraw] : [.libraw, .apple]
            for engine in order {
                switch engine {
                case .apple:
                    if let img = decodeWithApple(url: url) {
                        full = img
                        engineUsed = RawEngine.apple.rawValue
                    } else {
                        errors.append("Apple RAW could not decode this file.")
                    }
                case .libraw:
                    do {
                        full = try LibRawDecoder.decode(url: url)
                        engineUsed = RawEngine.libraw.rawValue
                    } catch {
                        errors.append("LibRaw: \(error.localizedDescription)")
                    }
                }
                if full != nil { break }
            }
        } else {
            full = CIImage(contentsOf: url, options: [.applyOrientationProperty: true])
            engineUsed = "Image"
            if full == nil { errors.append("The file could not be read.") }
        }

        guard var image = full else {
            throw LoadError.unreadable(errors.joined(separator: "\n"))
        }
        // Move the image so its extent starts at the origin.
        let e = image.extent
        if e.origin != .zero {
            image = image.transformed(by: CGAffineTransform(translationX: -e.origin.x, y: -e.origin.y))
        }
        let size = image.extent.size
        let proxy = Renderer.shared.makeProxy(from: image, maxSide: proxyMaxSide)
        return LoadedImage(url: url, full: image, proxy: proxy, engine: engineUsed, pixelSize: size)
    }

    private static func decodeWithApple(url: URL) -> CIImage? {
        guard let filter = CIRAWFilter(imageURL: url) else { return nil }
        guard let output = filter.outputImage else { return nil }
        let e = output.extent
        if e.isInfinite || e.isEmpty || e.width < 16 || e.height < 16 { return nil }
        return output
    }

    /// Fast thumbnail, usually from the preview JPEG embedded in the RAW file.
    static func thumbnail(for url: URL, maxPixel: Int = 320) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    /// Camera settings for the info line under the histogram.
    /// Reads EXIF through macOS first and fills gaps with LibRaw.
    static func shotInfo(for url: URL) -> ShotInfo {
        var info = ShotInfo()
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
            let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
            let exifAux = props[kCGImagePropertyExifAuxDictionary] as? [CFString: Any] ?? [:]
            info.camera = (tiff[kCGImagePropertyTIFFModel] as? String)?.trimmingCharacters(in: .whitespaces)
            info.lens = (exif[kCGImagePropertyExifLensModel] as? String) ?? (exifAux[kCGImagePropertyExifAuxLensModel] as? String)
            info.aperture = exif[kCGImagePropertyExifFNumber] as? Double
            info.shutter = exif[kCGImagePropertyExifExposureTime] as? Double
            info.iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [Double])?.first
            info.focalLength = exif[kCGImagePropertyExifFocalLength] as? Double
            info.exposureBias = exif[kCGImagePropertyExifExposureBiasValue] as? Double
            info.date = exif[kCGImagePropertyExifDateTimeOriginal] as? String
        }
        if isRaw(url) && (info.shutter == nil || info.aperture == nil || info.iso == nil || info.lens == nil) {
            LibRawDecoder.fillShotInfo(&info, url: url)
        }
        return info
    }
}

struct ShotInfo: Equatable {
    var camera: String?
    var lens: String?
    var aperture: Double?
    var shutter: Double?
    var iso: Double?
    var focalLength: Double?
    var exposureBias: Double?
    var date: String?

    var shutterText: String? {
        guard let t = shutter, t > 0 else { return nil }
        if t >= 1 { return t == t.rounded() ? "\(Int(t)) s" : String(format: "%.1f s", t) }
        return "1/\(Int((1 / t).rounded())) s"
    }
    var apertureText: String? { aperture.flatMap { $0 > 0 ? String(format: "f/%.1f", $0) : nil } }
    var isoText: String? { iso.flatMap { $0 > 0 ? "ISO \(Int($0))" : nil } }
    var focalText: String? { focalLength.flatMap { $0 > 0 ? String(format: "%.0f mm", $0) : nil } }
    var biasText: String? {
        guard let b = exposureBias, abs(b) > 0.01 else { return nil }
        return String(format: "%+.1f EV", b)
    }

    var isEmpty: Bool { shutter == nil && aperture == nil && iso == nil && focalLength == nil && camera == nil }
}
