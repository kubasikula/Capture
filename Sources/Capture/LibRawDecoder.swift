import Foundation
import CoreImage
import CoreGraphics
import Accelerate

/// RAW decoding with LibRaw (open source). Used when Apple's RAW engine
/// cannot read a file, for example compressed RAF from some Fujifilm bodies.
enum LibRawDecoder {
    enum DecodeError: LocalizedError {
        case failed(String)
        var errorDescription: String? {
            if case .failed(let s) = self { return s }
            return nil
        }
    }

    /// Asked by LibRaw during decoding; returning true stops the decode.
    final class CancelCheck {
        let shouldCancel: () -> Bool
        var progress: ((Double) -> Void)?
        init(_ f: @escaping () -> Bool) { shouldCancel = f }
    }

    // Full-resolution decodes for the Focus loupe and 100 % zoom are stopped when the user
    // moves to another photo: `fullGeneration` changes and the running decode gives up.
    private static let genLock = NSLock()
    private static var fullGeneration = 0
    static func cancelFullDecodes() { genLock.lock(); fullGeneration += 1; genLock.unlock() }
    static var currentFullGeneration: Int { genLock.lock(); defer { genLock.unlock() }; return fullGeneration }
    private static let cancellableKey = "capture.cancellableFull"
    private static let progressKey = "capture.decodeProgress"

    /// Box for a progress callback kept in the thread dictionary.
    final class ProgressSink { let report: (Double) -> Void; init(_ r: @escaping (Double) -> Void) { report = r } }

    /// Runs `body`; a LibRaw decode inside it reports how far it is (0...1).
    static func reportingProgress<T>(_ report: @escaping (Double) -> Void, _ body: () throws -> T) rethrows -> T {
        let d = Thread.current.threadDictionary
        d[progressKey] = ProgressSink(report)
        defer { d.removeObject(forKey: progressKey) }
        return try body()
    }

    /// Runs `body`; a LibRaw full decode inside it stops if the user switches photos.
    static func cancellableFull<T>(_ body: () throws -> T) rethrows -> T {
        let d = Thread.current.threadDictionary
        d[cancellableKey] = currentFullGeneration
        defer { d.removeObject(forKey: cancellableKey) }
        return try body()
    }

    // The thread-safe LibRaw build allows parallel decodes; a few at a time keeps memory in check.
    private static let slots = DispatchSemaphore(value: 3)
    /// Set by the benchmark to time each LibRaw step.
    static var trace: ((String) -> Void)?

    /// Decodes a RAW file. With `preview` it trades quality for speed:
    /// half resolution for Bayer sensors, single-pass demosaic for X-Trans.
    /// Returns the image and the full sensor size.
    /// The camera's as-shot white balance as Kelvin and tint, read from the file header only (fast).
    static func asShotWhiteBalance(url: URL) -> (kelvin: Double, tint: Double)? {
        guard let raw = libraw_init(0) else { return nil }
        defer { libraw_close(raw) }
        guard libraw_open_file(raw, url.path) == 0 else { return nil }
        return asShotWhiteBalance(raw)
    }

    /// Camera multipliers -> neutral color in camera space -> XYZ (camera matrix) -> Kelvin and tint.
    static func asShotWhiteBalance(_ raw: UnsafeMutablePointer<libraw_data_t>) -> (kelvin: Double, tint: Double)? {
        var mul = raw.pointee.color.cam_mul
        var cx = raw.pointee.color.cam_xyz
        let m: [Double] = withUnsafeBytes(of: &mul) { Array($0.bindMemory(to: Float.self)).map(Double.init) }
        let a: [Double] = withUnsafeBytes(of: &cx) { Array($0.bindMemory(to: Float.self)).map(Double.init) }
        guard m.count >= 3, a.count >= 9, m[0] > 0, m[1] > 0, m[2] > 0 else { return nil }
        let neutral = [m[1] / m[0], 1.0, m[1] / m[2]]
        // cam_xyz rows: camera R, G, B from XYZ. Invert the 3 x 3 matrix.
        let (p, q, r, s, u, v, w, x, y) = (a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7], a[8])
        let det = p * (u * y - v * x) - q * (s * y - v * w) + r * (s * x - u * w)
        guard abs(det) > 1e-9 else { return nil }
        let inv = [(u * y - v * x) / det, (r * x - q * y) / det, (q * v - r * u) / det,
                   (v * w - s * y) / det, (p * y - r * w) / det, (r * s - p * v) / det,
                   (s * x - u * w) / det, (q * w - p * x) / det, (p * u - q * s) / det]
        let X = inv[0] * neutral[0] + inv[1] * neutral[1] + inv[2] * neutral[2]
        let Y = inv[3] * neutral[0] + inv[4] * neutral[1] + inv[5] * neutral[2]
        let Z = inv[6] * neutral[0] + inv[7] * neutral[1] + inv[8] * neutral[2]
        let sum = X + Y + Z
        guard sum > 0, Y > 0 else { return nil }
        guard let wb = ColorTemperature.kelvinAndTint(x: X / sum, y: Y / sum),
              wb.kelvin >= 1800, wb.kelvin <= 50000 else { return nil }
        return wb
    }

    static func decode(url: URL, preview: Bool, proxyMaxSide: Int? = nil,
                       cancel: (() -> Bool)? = nil,
                       asShot: ((kelvin: Double, tint: Double)?) -> Void = { _ in }) throws -> (CIImage, CGSize) {
        var check = cancel
        if check == nil, let gen = Thread.current.threadDictionary[cancellableKey] as? Int {
            check = { currentFullGeneration != gen }
        }
        if check?() == true { throw DecodeError.failed("Cancelled") }
        slots.wait()
        defer { slots.signal() }
        if check?() == true { throw DecodeError.failed("Cancelled") }

        guard let raw = libraw_init(0) else { throw DecodeError.failed("LibRaw could not start.") }
        defer { libraw_close(raw) }
        let sink = Thread.current.threadDictionary[progressKey] as? ProgressSink
        var box = check.map { CancelCheck($0) }
        if box == nil, sink != nil { box = CancelCheck { false } }
        box?.progress = sink?.report
        if let box = box {
            libraw_set_progress_handler(raw, { data, stage, iteration, expected in
                guard let data = data else { return 0 }
                let b = Unmanaged<CancelCheck>.fromOpaque(data).takeUnretainedValue()
                if let p = b.progress {
                    // Stages are bit flags in the order LibRaw runs them (about 20 of them).
                    let s = Double(stage.rawValue)
                    let index = s > 0 ? log2(s) + 1 : 0
                    let within = expected > 0 ? Double(iteration) / Double(expected) : 0
                    p(min(1, (index + within) / 21))
                }
                return b.shouldCancel() ? 1 : 0
            }, Unmanaged.passUnretained(box).toOpaque())
        }
        defer { withExtendedLifetime(box) {} }

        trace?("libraw init")
        var rc = libraw_open_file(raw, url.path)
        guard rc == 0 else { throw DecodeError.failed(message(rc)) }
        trace?("libraw open_file")
        asShot(asShotWhiteBalance(raw))

        raw.pointee.params.use_camera_wb = 1
        raw.pointee.params.output_bps = 16
        raw.pointee.params.output_color = 1   // sRGB primaries
        raw.pointee.params.no_auto_bright = 0
        raw.pointee.params.highlight = 0      // clip highlights
        if !preview && Thread.current.threadDictionary[cancellableKey] != nil {
            // Full resolution for on-screen checking (Focus, 100 %): PPG demosaicing is several
            // times faster than the default AHD and looks the same at 100 %. Export keeps AHD.
            raw.pointee.params.user_qual = 2
        }
        if preview {
            // Half resolution without full demosaicing: several times faster,
            // and still larger than the on-screen preview (works for Bayer and X-Trans).
            raw.pointee.params.half_size = 1
        }
        let sizes = raw.pointee.sizes
        var native = CGSize(width: Int(sizes.width), height: Int(sizes.height))
        if sizes.flip == 5 || sizes.flip == 6 { native = CGSize(width: native.height, height: native.width) }

        rc = libraw_unpack(raw)
        guard rc == 0 else { throw DecodeError.failed(message(rc)) }
        trace?("libraw unpack")
        rc = libraw_dcraw_process(raw)
        guard rc == 0 else { throw DecodeError.failed(message(rc)) }
        trace?("libraw dcraw_process")

        var err: Int32 = 0
        guard let processed = libraw_dcraw_make_mem_image(raw, &err) else {
            throw DecodeError.failed(message(err))
        }
        defer { libraw_dcraw_clear_mem(processed) }
        // The output is a separate copy: free LibRaw's own buffers (hundreds of MB at full size) now.
        libraw_recycle(raw)
        trace?("libraw make_mem_image")

        let width = Int(processed.pointee.width)
        let height = Int(processed.pointee.height)
        let colors = Int(processed.pointee.colors)
        let bits = Int(processed.pointee.bits)
        guard colors == 3, bits == 16, width > 0, height > 0 else {
            throw DecodeError.failed("Unexpected LibRaw output (\(colors) colors, \(bits) bits).")
        }

        let offset = MemoryLayout<libraw_processed_image_t>.offset(of: \libraw_processed_image_t.data) ?? 16
        let base = UnsafeRawPointer(processed).advanced(by: offset).assumingMemoryBound(to: UInt16.self)
        // Pad RGB to RGBA: Core Image takes 4-channel 16-bit directly but converts
        // 3-channel images slowly (measured ~1.5 s for a GFX 50R preview).
        if let maxSide = proxyMaxSide {
            let proxy = makeProxy(base, width: width, height: height, maxSide: maxSide)
            trace?("libraw proxy (scale + linear half float, CPU)")
            return (proxy, native)
        }
        let pixels = width * height
        var data = Data(count: pixels * 8)
        data.withUnsafeMutableBytes { (buf: UnsafeMutableRawBufferPointer) in
            let d = buf.bindMemory(to: UInt16.self)
            var si = 0, di = 0
            for _ in 0..<pixels {
                d[di] = base[si]; d[di + 1] = base[si + 1]; d[di + 2] = base[si + 2]; d[di + 3] = 0xFFFF
                si += 3; di += 4
            }
        }
        trace?("libraw pack RGBA")

        guard let provider = CGDataProvider(data: data as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let cg = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 16,
                bitsPerPixel: 64,
                bytesPerRow: width * 8,
                space: space,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
              )
        else {
            throw DecodeError.failed("Could not build the image from LibRaw output.")
        }
        return (CIImage(cgImage: cg), native)
    }

    /// sRGB-encoded 16-bit value -> linear light, as Core Image would convert it.
    private static let linearLUT: [Float] = (0..<65536).map { i in
        let v = Float(i) / 65535
        return v <= 0.04045 ? v / 12.92 : powf((v + 0.055) / 1.055, 2.4)
    }
    private static let proxySpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!

    /// Builds the preview proxy on the CPU: scale down with vImage, convert to linear half floats.
    /// The same pixels Core Image made before (RGBAh, linear sRGB), but measured several times faster.
    private static func makeProxy(_ base: UnsafePointer<UInt16>, width: Int, height: Int, maxSide: Int) -> CIImage {
        let scale = min(1, Double(maxSide) / Double(max(width, height)))
        let w = max(1, Int((Double(width) * scale).rounded()))
        let h = max(1, Int((Double(height) * scale).rounded()))

        // RGB16 -> RGBA16 (alpha 0xFFFF), then scale.
        var rgba = [UInt16](repeating: 0xFFFF, count: width * height * 4)
        rgba.withUnsafeMutableBufferPointer { d in
            var si = 0, di = 0
            for _ in 0..<(width * height) {
                d[di] = base[si]; d[di + 1] = base[si + 1]; d[di + 2] = base[si + 2]
                si += 3; di += 4
            }
        }
        var scaled = [UInt16](repeating: 0xFFFF, count: w * h * 4)
        if w == width && h == height {
            scaled = rgba
        } else {
            rgba.withUnsafeMutableBytes { src in
                scaled.withUnsafeMutableBytes { dst in
                    var s = vImage_Buffer(data: src.baseAddress, height: vImagePixelCount(height),
                                          width: vImagePixelCount(width), rowBytes: width * 8)
                    var d = vImage_Buffer(data: dst.baseAddress, height: vImagePixelCount(h),
                                          width: vImagePixelCount(w), rowBytes: w * 8)
                    _ = vImageScale_ARGB16U(&s, &d, nil, vImage_Flags(kvImageNoFlags))
                }
            }
        }
        rgba = []

        // Linear floats through the lookup table, then to half floats.
        let count = w * h * 4
        var floats = [Float](repeating: 1, count: count)
        linearLUT.withUnsafeBufferPointer { lut in
            scaled.withUnsafeBufferPointer { s in
                floats.withUnsafeMutableBufferPointer { f in
                    for i in 0..<count where i & 3 != 3 { f[i] = lut[Int(s[i])] }
                }
            }
        }
        var half = Data(count: count * 2)
        floats.withUnsafeMutableBytes { src in
            half.withUnsafeMutableBytes { dst in
                var s = vImage_Buffer(data: src.baseAddress, height: 1, width: vImagePixelCount(count), rowBytes: count * 4)
                var d = vImage_Buffer(data: dst.baseAddress, height: 1, width: vImagePixelCount(count), rowBytes: count * 2)
                _ = vImageConvert_PlanarFtoPlanar16F(&s, &d, vImage_Flags(kvImageNoFlags))
            }
        }
        return CIImage(bitmapData: half, bytesPerRow: w * 8, size: CGSize(width: w, height: h),
                       format: .RGBAh, colorSpace: proxySpace)
    }

    /// The embedded JPEG preview, if the file has one.
    static func embeddedThumbnail(url: URL) -> Data? {
        guard let raw = libraw_init(0) else { return nil }
        defer { libraw_close(raw) }
        guard libraw_open_file(raw, url.path) == 0, libraw_unpack_thumb(raw) == 0 else { return nil }
        var err: Int32 = 0
        guard let thumb = libraw_dcraw_make_mem_thumb(raw, &err) else { return nil }
        defer { libraw_dcraw_clear_mem(thumb) }
        guard thumb.pointee.type == LIBRAW_IMAGE_JPEG else { return nil }
        let offset = MemoryLayout<libraw_processed_image_t>.offset(of: \libraw_processed_image_t.data) ?? 16
        return Data(bytes: UnsafeRawPointer(thumb).advanced(by: offset), count: Int(thumb.pointee.data_size))
    }

    /// Reads camera settings without decoding the image.
    static func fillShotInfo(_ info: inout ShotInfo, url: URL) {
        guard let raw = libraw_init(0) else { return }
        defer { libraw_close(raw) }
        guard libraw_open_file(raw, url.path) == 0 else { return }
        let other = raw.pointee.other
        if info.shutter == nil, other.shutter > 0 { info.shutter = Double(other.shutter) }
        if info.aperture == nil, other.aperture > 0 { info.aperture = Double(other.aperture) }
        if info.iso == nil, other.iso_speed > 0 { info.iso = Double(other.iso_speed) }
        if info.focalLength == nil, other.focal_len > 0 { info.focalLength = Double(other.focal_len) }
        if info.camera == nil {
            let model = string(from: raw.pointee.idata.model)
            if !model.isEmpty { info.camera = model }
        }
        if info.lens == nil {
            var lens = string(from: raw.pointee.lens.Lens)
            if lens.isEmpty { lens = string(from: raw.pointee.lens.makernotes.Lens) }
            if !lens.isEmpty { info.lens = lens }
        }
    }

    /// Converts a fixed-size C char array (imported as a tuple) to a String.
    private static func string<T>(from tuple: T) -> String {
        var copy = tuple
        return withUnsafeBytes(of: &copy) { buf in
            String(decoding: buf.prefix(while: { $0 != 0 }), as: UTF8.self)
        }.trimmingCharacters(in: .whitespaces)
    }

    private static func message(_ code: Int32) -> String {
        if let c = libraw_strerror(code) {
            return String(cString: c)
        }
        return "LibRaw error \(code)"
    }
}


/// Kelvin and tint from a chromaticity, the way DNG / Adobe software counts them
/// (Robertson's method; tint is the distance from the black-body line, + is magenta).
enum ColorTemperature {
    private static let table: [(r: Double, u: Double, v: Double, t: Double)] = [
        (0, 0.18006, 0.26352, -0.24341), (10, 0.18066, 0.26589, -0.25479), (20, 0.18133, 0.26846, -0.26876),
        (30, 0.18208, 0.27119, -0.28539), (40, 0.18293, 0.27407, -0.30470), (50, 0.18388, 0.27709, -0.32675),
        (60, 0.18494, 0.28021, -0.35156), (70, 0.18611, 0.28342, -0.37915), (80, 0.18740, 0.28668, -0.40955),
        (90, 0.18880, 0.28997, -0.44278), (100, 0.19032, 0.29326, -0.47888), (125, 0.19462, 0.30141, -0.58204),
        (150, 0.19962, 0.30921, -0.70471), (175, 0.20525, 0.31647, -0.84901), (200, 0.21142, 0.32312, -1.0182),
        (225, 0.21807, 0.32909, -1.2168), (250, 0.22511, 0.33439, -1.4512), (275, 0.23247, 0.33904, -1.7298),
        (300, 0.24010, 0.34308, -2.0637), (325, 0.24702, 0.34655, -2.4681), (350, 0.25591, 0.34951, -2.9641),
        (375, 0.26400, 0.35200, -3.5814), (400, 0.27218, 0.35407, -4.3633), (425, 0.28039, 0.35577, -5.3762),
        (450, 0.28863, 0.35714, -6.7262), (475, 0.29685, 0.35823, -8.5955), (500, 0.30505, 0.35907, -11.324),
        (525, 0.31320, 0.35968, -15.628), (550, 0.32129, 0.36011, -23.325), (575, 0.32931, 0.36038, -40.770),
        (600, 0.33724, 0.36051, -116.45),
    ]

    static func kelvinAndTint(x: Double, y: Double) -> (kelvin: Double, tint: Double)? {
        let den = 1.5 - x + 6 * y
        guard den > 0 else { return nil }
        let u = 2 * x / den, v = 3 * y / den
        var lastDt = 0.0, lastDu = 0.0, lastDv = 0.0
        for i in 1..<table.count {
            var du = 1.0, dv = table[i].t
            var len = (du * du + dv * dv).squareRoot()
            du /= len; dv /= len
            var uu = u - table[i].u, vv = v - table[i].v
            var dt = -uu * dv + vv * du
            if dt <= 0 || i == table.count - 1 {
                if dt > 0 { dt = 0 }
                dt = -dt
                let f = i == 1 ? 0 : dt / (lastDt + dt)
                let kelvin = 1e6 / (table[i - 1].r * f + table[i].r * (1 - f))
                uu = u - (table[i - 1].u * f + table[i].u * (1 - f))
                vv = v - (table[i - 1].v * f + table[i].v * (1 - f))
                du = du * (1 - f) + lastDu * f
                dv = dv * (1 - f) + lastDv * f
                len = (du * du + dv * dv).squareRoot()
                du /= len; dv /= len
                let tint = (uu * du + vv * dv) * -3000
                return (kelvin, tint)
            }
            lastDt = dt; lastDu = du; lastDv = dv
        }
        return nil
    }
}
