import Foundation
import CoreImage
import CryptoKit
import ImageIO
import Compression

/// Keeps the decoded preview of every photo on disk (like a catalog's previews),
/// so a photo that was opened or pre-built once opens almost instantly.
/// Stored in ~/Library/Caches/Capture/Previews, at most `limitBytes`, oldest removed first.
enum ProxyCache {
    static let limitBytes: Int64 = 3 * 1024 * 1024 * 1024
    private static let version = 1

    private struct Meta: Codable {
        var version: Int
        var engine: String
        var width: Int
        var height: Int
        var pixelWidth: Double
        var pixelHeight: Double
        var kelvin: Double
        var tint: Double
        var haze: RGBColor
    }

    static let directory: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Capture/Previews", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private static let linearSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
    private static let ioLock = NSLock()
    private static var writesSinceTrim = 0

    /// Size and date of each photo file, remembered for a minute so reading a saved preview
    /// does not have to ask the (possibly busy or external) photo disk again.
    private static var statCache: [String: (size: Int64, mtime: Double, at: Date)] = [:]
    private static let statLock = NSLock()

    private static func fileStat(_ url: URL) -> (Int64, Double)? {
        statLock.lock()
        if let s = statCache[url.path], Date().timeIntervalSince(s.at) < 60 { statLock.unlock(); return (s.size, s.mtime) }
        statLock.unlock()
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        statLock.lock(); statCache[url.path] = (size, mtime, Date()); statLock.unlock()
        return (size, mtime)
    }

    /// File identity: path, size and modification date, plus the preferred engine.
    private static func key(for url: URL, preferred: RawEngine) -> String? {
        guard let (size, mtime) = fileStat(url) else { return nil }
        let text = "\(url.path)|\(size)|\(mtime)|\(preferred.rawValue)|\(ImageLoader.proxyMaxSide)|v\(version)"
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func files(_ key: String) -> (meta: URL, pixels: URL) {
        (directory.appendingPathComponent(key + ".json"), directory.appendingPathComponent(key + ".px"))
    }

    static func contains(_ url: URL, preferred: RawEngine) -> Bool {
        if let k = key(for: url, preferred: preferred), FileManager.default.fileExists(atPath: files(k).pixels.path) {
            return true
        }
        return otherEntry(url, preferred: preferred) != nil
    }

    /// A preview saved under the other engine preference that was in fact decoded with
    /// the preferred engine (e.g. GFX files, which Apple RAW cannot read, so LibRaw made them).
    private static func otherEntry(_ url: URL, preferred: RawEngine) -> String? {
        for other in RawEngine.allCases where other != preferred {
            guard let k = key(for: url, preferred: other),
                  let data = try? Data(contentsOf: files(k).meta),
                  let meta = try? JSONDecoder().decode(Meta.self, from: data),
                  meta.version == version, meta.engine == preferred.rawValue,
                  FileManager.default.fileExists(atPath: files(k).pixels.path) else { continue }
            return k
        }
        return nil
    }

    // MARK: - Compression
    // NSData.decompressed(using:) does not know the output size and, on macOS 12, grows its
    // buffer step by step: measured 16 s for a 21 MB preview. The size is known here, so
    // decode straight into a buffer of that size (same lzfse format, old previews stay valid).

    static func lzfseDecode(_ packed: Data, size: Int) -> Data? {
        var out = Data(count: size)
        let n = out.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) -> Int in
            packed.withUnsafeBytes { (src: UnsafeRawBufferPointer) -> Int in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, size,
                                          src.bindMemory(to: UInt8.self).baseAddress!, packed.count,
                                          nil, COMPRESSION_LZFSE)
            }
        }
        return n == size ? out : nil
    }

    static func lzfseEncode(_ data: Data) -> Data? {
        let cap = data.count + 4096
        var out = Data(count: cap)
        let n = out.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) -> Int in
            data.withUnsafeBytes { (src: UnsafeRawBufferPointer) -> Int in
                compression_encode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, cap,
                                          src.bindMemory(to: UInt8.self).baseAddress!, data.count,
                                          nil, COMPRESSION_LZFSE)
            }
        }
        guard n > 0 else { return nil }
        out.count = n
        return out
    }

    // MARK: - Read

    static func load(url: URL, preferred: RawEngine) -> LoadedImage? {
        var t = Date()
        var steps: [String] = []
        func step(_ name: String) {
            let now = Date()
            steps.append(String(format: "%@ %.2f", name, now.timeIntervalSince(t)))
            t = now
        }
        guard var k = key(for: url, preferred: preferred) else { return nil }
        step("photo file info")
        if !FileManager.default.fileExists(atPath: files(k).pixels.path), let o = otherEntry(url, preferred: preferred) { k = o }
        let f = files(k)
        guard let metaData = try? Data(contentsOf: f.meta),
              var meta = try? JSONDecoder().decode(Meta.self, from: metaData), meta.version == version
        else { return nil }
        step("index")
        // Previews saved before LibRaw read the camera's white balance have the 5500 K default:
        // read it from the file header once and remember it.
        if meta.engine == RawEngine.libraw.rawValue, meta.kelvin == 5500, meta.tint == 0,
           let wb = LibRawDecoder.asShotWhiteBalance(url: url) {
            meta.kelvin = wb.kelvin
            meta.tint = wb.tint
            if let data = try? JSONEncoder().encode(meta) {
                ioLock.lock(); try? data.write(to: f.meta, options: .atomic); ioLock.unlock()
            }
            step("camera white balance")
        }
        guard let packed = try? Data(contentsOf: f.pixels) else { return nil }
        step(String(format: "read %.0f MB", Double(packed.count) / 1_048_576))
        let w = meta.width, h = meta.height
        guard w > 0, h > 0, let raw = lzfseDecode(packed, size: w * h * 6) else { return nil }
        step("unpack")

        // RGB half floats -> RGBA half floats (alpha = 1).
        var rgba = Data(count: w * h * 8)
        raw.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
            rgba.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
                let s = src.bindMemory(to: UInt16.self)
                let d = dst.bindMemory(to: UInt16.self)
                var si = 0, di = 0
                for _ in 0..<(w * h) {
                    d[di] = s[si]; d[di + 1] = s[si + 1]; d[di + 2] = s[si + 2]; d[di + 3] = 0x3C00
                    si += 3; di += 4
                }
            }
        }
        let proxy = CIImage(bitmapData: rgba, bytesPerRow: w * 8, size: CGSize(width: w, height: h),
                            format: .RGBAh, colorSpace: linearSpace)
        step("convert")
        // Mark as recently used.
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: f.pixels.path)
        step("touch")

        let ctx = RenderContext(asShotKelvin: meta.kelvin, asShotTint: meta.tint, autoHaze: meta.haze,
                                fullLongSide: max(meta.pixelWidth, meta.pixelHeight))
        return LoadedImage(url: url, proxy: proxy, engine: meta.engine,
                           pixelSize: CGSize(width: meta.pixelWidth, height: meta.pixelHeight), context: ctx,
                           makeFull: ImageLoader.fullDecoder(url: url, engine: meta.engine), fromCache: true,
                           timing: "(" + steps.joined(separator: ", ") + " s)")
    }

    // MARK: - Write

    static func store(_ image: LoadedImage, preferred: RawEngine) {
        guard let k = key(for: image.url, preferred: preferred) else { return }
        let e = image.proxy.extent.integral
        let w = Int(e.width), h = Int(e.height)
        guard w > 0, h > 0, !e.isInfinite else { return }
        var rgba = Data(count: w * h * 8)
        rgba.withUnsafeMutableBytes { (buf: UnsafeMutableRawBufferPointer) in
            Renderer.shared.context.render(image.proxy, toBitmap: buf.baseAddress!, rowBytes: w * 8,
                                           bounds: e, format: .RGBAh, colorSpace: linearSpace)
        }
        var rgb = Data(count: w * h * 6)
        rgba.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
            rgb.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
                let s = src.bindMemory(to: UInt16.self)
                let d = dst.bindMemory(to: UInt16.self)
                var si = 0, di = 0
                for _ in 0..<(w * h) {
                    d[di] = s[si]; d[di + 1] = s[si + 1]; d[di + 2] = s[si + 2]
                    si += 4; di += 3
                }
            }
        }
        guard let packed = lzfseEncode(rgb) else { return }
        let meta = Meta(version: version, engine: image.engine, width: w, height: h,
                        pixelWidth: Double(image.pixelSize.width), pixelHeight: Double(image.pixelSize.height),
                        kelvin: image.context.asShotKelvin, tint: image.context.asShotTint,
                        haze: image.context.autoHaze)
        guard let metaData = try? JSONEncoder().encode(meta) else { return }
        let f = files(k)
        ioLock.lock()
        defer { ioLock.unlock() }
        do {
            try packed.write(to: f.pixels, options: .atomic)
            try metaData.write(to: f.meta, options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: f.pixels)
            return
        }
        writesSinceTrim += 1
        if writesSinceTrim >= 15 {
            writesSinceTrim = 0
            trim()
        }
    }

    /// Removes the least recently used previews above the size limit.
    static func trim() {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return }
        var entries: [(url: URL, size: Int64, date: Date)] = items.filter { $0.pathExtension == "px" }.map {
            let v = try? $0.resourceValues(forKeys: Set(keys))
            return (url: $0, size: Int64(v?.fileSize ?? 0), date: v?.contentModificationDate ?? Date.distantPast)
        }
        var total = entries.reduce(Int64(0)) { $0 + $1.size }
        guard total > limitBytes else { return }
        entries.sort { $0.date < $1.date }
        for e in entries where total > limitBytes {
            try? FileManager.default.removeItem(at: e.url)
            try? FileManager.default.removeItem(at: e.url.deletingPathExtension().appendingPathExtension("json"))
            total -= e.size
        }
    }
}

/// The last edited view of each photo as a JPEG, shown instantly when the photo is opened again.
enum RenderedCache {
    static let directory: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Capture/Rendered", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private static func file(for url: URL) -> URL? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let digest = SHA256.hash(data: Data("\(url.path)|\(size)|\(mtime)".utf8))
        return directory.appendingPathComponent(digest.map { String(format: "%02x", $0) }.joined() + ".jpg")
    }

    static func load(_ url: URL) -> CGImage? {
        guard let f = file(for: url), let src = CGImageSourceCreateWithURL(f as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    static func save(_ image: CGImage, for url: URL) {
        guard let f = file(for: url),
              let dest = CGImageDestinationCreateWithURL(f as CFURL, "public.jpeg" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        CGImageDestinationFinalize(dest)
    }
}
