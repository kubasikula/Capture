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
    case cancelled
    var errorDescription: String? {
        switch self {
        case .unreadable(let why): return why
        case .cancelled: return "Cancelled."
        }
    }
}

/// The decoded photo: a small proxy for fast live preview, and a way to decode
/// the full resolution later, when exporting.
struct LoadedImage {
    let url: URL
    let proxy: CIImage
    let engine: String
    let pixelSize: CGSize
    var context: RenderContext
    let makeFull: () throws -> CIImage
    var fromCache = false
    /// Decoded quickly at lower quality; a full-quality preview follows.
    var isDraft = false
    /// Where the time went while loading (shown in Settings).
    var timing = ""
}

enum ImageLoader {
    static let rawExtensions: Set<String> = [
        "raf", "dng", "nef", "nrw", "cr2", "cr3", "crw", "arw", "srf", "sr2",
        "orf", "rw2", "pef", "srw", "3fr", "fff", "iiq", "x3f", "erf", "mos", "mrw", "rwl",
    ]
    static let bitmapExtensions: Set<String> = ["jpg", "jpeg", "tif", "tiff", "png", "heic", "heif"]

    static let proxyMaxSide: CGFloat = 2400
    private static let cacheQueue = DispatchQueue(label: "capture.proxycache", qos: .utility)

    static func isSupported(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return rawExtensions.contains(ext) || bitmapExtensions.contains(ext)
    }

    static func isRaw(_ url: URL) -> Bool {
        rawExtensions.contains(url.pathExtension.lowercased())
    }

    /// Decodes a photo at preview size. Tries the preferred RAW engine first and falls back to the other.
    // One decode per photo at a time: a second request for the same photo waits for the first
    // and reuses its result instead of decoding again (or queuing behind other photos).
    private static let inFlightLock = NSLock()
    private static var fileLocks: [String: NSLock] = [:]
    private static var recent: [(key: String, image: LoadedImage)] = []

    private static func fileLock(_ key: String) -> NSLock {
        inFlightLock.lock(); defer { inFlightLock.unlock() }
        if let l = fileLocks[key] { return l }
        let l = NSLock()
        fileLocks[key] = l
        return l
    }

    private static func remembered(_ key: String) -> LoadedImage? {
        inFlightLock.lock(); defer { inFlightLock.unlock() }
        return recent.first { $0.key == key }?.image
    }

    private static func remember(_ key: String, _ image: LoadedImage) {
        inFlightLock.lock(); defer { inFlightLock.unlock() }
        recent.removeAll { $0.key == key }
        recent.append((key, image))
        if recent.count > 4 { recent.removeFirst() }
    }

    /// RAW decodes read 50–120 MB and use all cores, so they are rationed:
    /// the photo the user opens always goes first; background work (prefetch, preview
    /// building) runs one file at a time and only while the user is not waiting.
    final class DecodeGate {
        static let shared = DecodeGate()
        private let cond = NSCondition()
        private var running = 0, userWaiting = 0, userRunning = 0
        func enter(user: Bool) {
            cond.lock()
            if user {
                userWaiting += 1
                while running >= 2 { cond.wait() }
                userWaiting -= 1
                userRunning += 1
            } else {
                while running >= 1 || userWaiting > 0 || userRunning > 0 { cond.wait() }
            }
            running += 1
            cond.unlock()
        }
        func leave(user: Bool) {
            cond.lock()
            running -= 1
            if user { userRunning -= 1 }
            cond.broadcast()
            cond.unlock()
        }
    }

    static func load(url: URL, preferred: RawEngine, storeNow: Bool = false, draft: Bool = false,
                     user: Bool = false, cancel: (() -> Bool)? = nil) throws -> LoadedImage {
        let key = url.path + "|" + preferred.rawValue
        let t0 = Date()
        func secs(_ a: Date, _ b: Date = Date()) -> String { String(format: "%.2f s", b.timeIntervalSince(a)) }
        if var image = remembered(key) { image.timing = "in memory"; return image }
        if var cached = ProxyCache.load(url: url, preferred: preferred) {
            cached.timing = "disk preview read " + secs(t0) + " " + cached.timing
            return cached
        }
        let t1 = Date()
        var image: LoadedImage
        var waits = ""
        do {
            DecodeGate.shared.enter(user: user)
            defer { DecodeGate.shared.leave(user: user) }
            let t2 = Date()
            let lock = fileLock(key)
            lock.lock()
            defer { lock.unlock() }
            let t3 = Date()
            waits = "waited for other decodes " + secs(t1, t2) + ", for this photo " + secs(t2, t3)
            // Someone else may have finished this photo while we waited.
            if var image = remembered(key) { image.timing = waits + ", then in memory"; return image }
            if var cached = ProxyCache.load(url: url, preferred: preferred) {
                cached.timing = waits + ", then disk preview read " + secs(t3)
                return cached
            }
            if cancel?() == true { throw LoadError.cancelled }
            image = try loadUncached(url: url, preferred: preferred, storeNow: false, draft: draft, cancel: cancel)
            image.timing = waits + ", decode " + secs(t3)
            if !image.isDraft { remember(key, image) }
        }
        // Saving the preview to disk happens after the photo is handed over, so anyone
        // waiting for this photo (the user opening it) gets it without waiting for the save.
        if !image.isDraft {
            if storeNow { ProxyCache.store(image, preferred: preferred) }
            else { cacheQueue.async { ProxyCache.store(image, preferred: preferred) } }
        }
        return image
    }

    private static func loadUncached(url: URL, preferred: RawEngine, storeNow: Bool, draft: Bool,
                                     cancel: (() -> Bool)? = nil) throws -> LoadedImage {
        if draft, preferred == .apple, isRaw(url), var quick = try? decodeApple(url: url, draft: true) {
            quick.isDraft = true
            return quick
        }
        return try decode(url: url, preferred: preferred, cancel: cancel)
    }

    /// Full-resolution decoder for export and 100 % zoom, by engine name.
    static func fullDecoder(url: URL, engine: String) -> () throws -> CIImage {
        if engine == RawEngine.apple.rawValue {
            return {
                guard let full = decodeWithApple(url: url, maxSide: nil)?.image else {
                    throw LoadError.unreadable("Apple RAW could not decode this file.")
                }
                return toOrigin(full)
            }
        }
        if engine == RawEngine.libraw.rawValue {
            return { toOrigin(try LibRawDecoder.decode(url: url, preview: false).0) }
        }
        return {
            guard let image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else {
                throw LoadError.unreadable("The file could not be read.")
            }
            return toOrigin(image)
        }
    }

    private static var failedModels = Set<String>()
    private static let failLock = NSLock()
    private static var appleFailed: Set<String> { failLock.lock(); defer { failLock.unlock() }; return failedModels }

    /// Camera maker and model from the file's EXIF (cheap: reads only the header).
    static func cameraModel(_ url: URL) -> String? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any],
              let model = tiff[kCGImagePropertyTIFFModel] as? String else { return nil }
        return model
    }

    private static func decode(url: URL, preferred: RawEngine, cancel: (() -> Bool)? = nil) throws -> LoadedImage {
        let maxSide = proxyMaxSide
        var errors: [String] = []

        if isRaw(url) {
            let order: [RawEngine] = preferred == .apple ? [.apple, .libraw] : [.libraw, .apple]
            for engine in order {
                switch engine {
                case .apple:
                    // Skip Apple RAW for cameras it already failed on (e.g. GFX 50R on Monterey).
                    let model = cameraModel(url)
                    if let m = model, appleFailed.contains(m) {
                        errors.append("Apple RAW cannot decode \(m).")
                        continue
                    }
                    if let image = try? decodeApple(url: url, draft: false) { return image }
                    if let m = model { failLock.lock(); failedModels.insert(m); failLock.unlock() }
                    errors.append("Apple RAW could not decode this file.")
                case .libraw:
                    do {
                        var wb: (kelvin: Double, tint: Double)?
                        let (preview, native) = try LibRawDecoder.decode(url: url, preview: true,
                                                                         proxyMaxSide: Int(maxSide), cancel: cancel,
                                                                         asShot: { wb = $0 })
                        let proxy = toOrigin(preview)
                        let ctx = RenderContext(asShotKelvin: wb?.kelvin ?? 5500, asShotTint: wb?.tint ?? 0,
                                                autoHaze: Renderer.shared.estimateHaze(proxy),
                                                fullLongSide: Double(max(native.width, native.height)))
                        return LoadedImage(url: url, proxy: proxy, engine: RawEngine.libraw.rawValue,
                                           pixelSize: native, context: ctx) {
                            toOrigin(try LibRawDecoder.decode(url: url, preview: false).0)
                        }
                    } catch {
                        if cancel?() == true { throw LoadError.cancelled }
                        errors.append("LibRaw: \(error.localizedDescription)")
                    }
                }
            }
            throw LoadError.unreadable(errors.joined(separator: "\n"))
        }

        guard let image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else {
            throw LoadError.unreadable("The file could not be read.")
        }
        let full = toOrigin(image)
        let proxy = Renderer.shared.makeProxy(from: full, maxSide: maxSide)
        let ctx = RenderContext(autoHaze: Renderer.shared.estimateHaze(proxy),
                                fullLongSide: Double(max(full.extent.width, full.extent.height)))
        return LoadedImage(url: url, proxy: proxy, engine: "Image", pixelSize: full.extent.size, context: ctx) { full }
    }

    private static func toOrigin(_ image: CIImage) -> CIImage {
        let e = image.extent
        if e.origin == .zero || e.isInfinite { return image }
        return image.transformed(by: CGAffineTransform(translationX: -e.origin.x, y: -e.origin.y))
    }

    /// Apple's RAW engine. With `maxSide` it decodes at reduced resolution, which is much faster.
    /// Apple RAW at preview size. Draft mode is several times faster but a little softer.
    private static func decodeApple(url: URL, draft: Bool) throws -> LoadedImage {
        let maxSide = proxyMaxSide
        guard let decoded = decodeWithApple(url: url, maxSide: maxSide, draft: draft) else {
            throw LoadError.unreadable("Apple RAW could not decode this file.")
        }
        let (preview, native, kelvin, tint) = decoded
        let proxy = Renderer.shared.makeProxy(from: toOrigin(preview), maxSide: maxSide)
        let ctx = RenderContext(asShotKelvin: kelvin, asShotTint: tint,
                                autoHaze: Renderer.shared.estimateHaze(proxy),
                                fullLongSide: Double(max(native.width, native.height)))
        return LoadedImage(url: url, proxy: proxy, engine: RawEngine.apple.rawValue,
                           pixelSize: native, context: ctx,
                           makeFull: fullDecoder(url: url, engine: RawEngine.apple.rawValue))
    }

    private static func decodeWithApple(url: URL, maxSide: CGFloat?, draft: Bool = false)
        -> (image: CIImage, size: CGSize, kelvin: Double, tint: Double)? {
        guard let filter = CIRAWFilter(imageURL: url) else { return nil }
        if draft { filter.isDraftModeEnabled = true }
        let native = filter.nativeSize
        if let maxSide = maxSide, native.width > 0, native.height > 0 {
            let scale = min(1, maxSide / max(native.width, native.height))
            // A little above the target so the final downscale stays sharp.
            filter.scaleFactor = Float(min(1, scale * 1.05))
        }
        let kelvin = Double(filter.neutralTemperature)
        let tint = Double(filter.neutralTint)
        guard let output = filter.outputImage else { return nil }
        let e = output.extent
        if e.isInfinite || e.isEmpty || e.width < 16 || e.height < 16 { return nil }
        let size = native.width > 0 ? native : e.size
        return (output, size, kelvin > 1000 ? kelvin : 5500, tint)
    }

    /// The JPEG preview embedded in the file (shown instantly while the RAW decodes).
    /// Tries several ways, fastest first.
    static func embeddedPreview(for url: URL, maxPixel: Int = 2400) -> CGImage? {
        let fileOrientation = orientation(of: url)
        // 1. Fujifilm RAF: the header points straight at the embedded JPEG.
        if url.pathExtension.lowercased() == "raf", let jpeg = rafEmbeddedJPEG(url) {
            if let img = thumbnail(fromData: jpeg, maxPixel: maxPixel, fallbackOrientation: fileOrientation) {
                return img
            }
        }
        // 2. Whatever preview ImageIO finds in the file.
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            ]
            if let img = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return img
            }
        }
        // 3. LibRaw's thumbnail extractor.
        if isRaw(url), let jpeg = LibRawDecoder.embeddedThumbnail(url: url) {
            if let img = thumbnail(fromData: jpeg, maxPixel: maxPixel, fallbackOrientation: fileOrientation) {
                return img
            }
        }
        // 4. Decode the whole image (slow, last resort).
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
        return nil
    }

    private static func orientation(of url: URL) -> CGImagePropertyOrientation {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let raw = props[kCGImagePropertyOrientation] as? UInt32,
              let o = CGImagePropertyOrientation(rawValue: raw) else { return .up }
        return o
    }

    /// Reads the JPEG preview from a RAF file (offset and length are stored at bytes 84 and 88).
    private static func rafEmbeddedJPEG(_ url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let header = handle.readData(ofLength: 92)
        guard header.count == 92, header.starts(with: Array("FUJIFILMCCD-RAW".utf8)) else { return nil }
        func be32(_ at: Int) -> Int {
            header[at..<(at + 4)].reduce(0) { ($0 << 8) | Int($1) }
        }
        let offset = be32(84)
        let length = be32(88)
        guard offset > 0, length > 1000, length < 50_000_000 else { return nil }
        handle.seek(toFileOffset: UInt64(offset))
        let data = handle.readData(ofLength: length)
        guard data.count == length, data.starts(with: [0xFF, 0xD8]) else { return nil }
        return data
    }

    private static func thumbnail(fromData data: Data, maxPixel: Int,
                                  fallbackOrientation: CGImagePropertyOrientation) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let hasOwnOrientation = (props?[kCGImagePropertyOrientation] as? UInt32).map { $0 != 1 } ?? false
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let img = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        if hasOwnOrientation || fallbackOrientation == .up { return img }
        // The preview has no orientation of its own: use the RAW file's.
        let oriented = CIImage(cgImage: img).oriented(fallbackOrientation)
        let moved = oriented.transformed(by: CGAffineTransform(translationX: -oriented.extent.minX, y: -oriented.extent.minY))
        return Renderer.shared.context.createCGImage(moved, from: moved.extent,
                                                     format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) ?? img
    }

    /// Fast thumbnail from the preview JPEG embedded in the RAW file.
    static func thumbnail(for url: URL, maxPixel: Int = 420) -> NSImage? {
        guard let cg = embeddedPreview(for: url, maxPixel: maxPixel) else { return nil }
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
