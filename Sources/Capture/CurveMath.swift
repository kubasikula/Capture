import Foundation
import CoreImage

/// Smooth curve through any number of points (monotone cubic Hermite, no overshoot).
struct CurveSpline {
    private let xs: [Double]
    private let ys: [Double]
    private let ms: [Double]

    init(_ points: [CurvePoint]) {
        let pts = points.sorted { $0.x < $1.x }
        xs = pts.map(\.x)
        ys = pts.map(\.y)
        let n = pts.count
        guard n >= 2 else { ms = Array(repeating: 0, count: n); return }

        var delta = [Double](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) {
            let dx = max(1e-6, xs[i + 1] - xs[i])
            delta[i] = (ys[i + 1] - ys[i]) / dx
        }
        var m = [Double](repeating: 0, count: n)
        m[0] = delta[0]
        m[n - 1] = delta[n - 2]
        if n > 2 {
            for i in 1..<(n - 1) {
                m[i] = delta[i - 1] * delta[i] <= 0 ? 0 : (delta[i - 1] + delta[i]) / 2
            }
        }
        // Fritsch–Carlson: limit slopes so the curve does not overshoot.
        for i in 0..<(n - 1) {
            if delta[i] == 0 {
                m[i] = 0
                m[i + 1] = 0
            } else {
                let a = m[i] / delta[i]
                let b = m[i + 1] / delta[i]
                let s = a * a + b * b
                if s > 9 {
                    let t = 3 / s.squareRoot()
                    m[i] = t * a * delta[i]
                    m[i + 1] = t * b * delta[i]
                }
            }
        }
        ms = m
    }

    func value(at x: Double) -> Double {
        guard let first = xs.first, let last = xs.last else { return x }
        if xs.count == 1 { return ys[0] }
        if x <= first { return ys[0] }
        if x >= last { return ys[ys.count - 1] }
        var lo = 0
        var hi = xs.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if xs[mid] > x { hi = mid } else { lo = mid }
        }
        let h = max(1e-6, xs[hi] - xs[lo])
        let t = (x - xs[lo]) / h
        let t2 = t * t, t3 = t2 * t
        let h00 = 2 * t3 - 3 * t2 + 1
        let h10 = t3 - 2 * t2 + t
        let h01 = -2 * t3 + 3 * t2
        let h11 = t3 - t2
        return h00 * ys[lo] + h10 * h * ms[lo] + h01 * ys[hi] + h11 * h * ms[hi]
    }
}

/// Builds one color cube (3D LUT) that applies Whites/Blacks and all tone curves,
/// in gamma-encoded space. Cached, because it only changes when those settings change.
enum ToneCube {
    struct Key: Equatable {
        var curves: ToneCurves
        var baseCurve: BaseCurve
        var levels: Levels
        var whites: Double
        var blacks: Double
    }

    static let dimension = 40
    private static let lock = NSLock()
    private static var cachedKey: Key?
    private static var cachedData: Data?

    static func isNeeded(_ s: EditSettings) -> Bool {
        !s.curves.isDefault || !s.levels.isIdentity || s.whites != 0 || s.blacks != 0 || s.baseCurve != .standard
    }

    static func data(for s: EditSettings) -> Data {
        let key = Key(curves: s.curves, baseCurve: s.baseCurve, levels: s.levels, whites: s.whites, blacks: s.blacks)
        lock.lock()
        if let k = cachedKey, k == key, let d = cachedData {
            lock.unlock()
            return d
        }
        lock.unlock()
        let d = build(key)
        lock.lock()
        cachedKey = key
        cachedData = d
        lock.unlock()
        return d
    }

    private static func lut(_ points: [CurvePoint], size: Int = 1024) -> [Float]? {
        if ToneCurves.isIdentity(points) { return nil }
        let spline = CurveSpline(points)
        return (0..<size).map { Float(min(1, max(0, spline.value(at: Double($0) / Double(size - 1))))) }
    }

    private static func build(_ key: Key) -> Data {
        let n = dimension
        let size = 1024
        let rgbLUT = lut(key.curves.rgb, size: size)
        let rLUT = lut(key.curves.red, size: size)
        let gLUT = lut(key.curves.green, size: size)
        let bLUT = lut(key.curves.blue, size: size)
        let lumaLUT = lut(key.curves.luma, size: size)
        func levelsLUT(_ ch: LevelsChannel) -> [Float]? {
            if ch.isIdentity { return nil }
            return (0..<size).map { Float(min(1, max(0, ch.apply(Double($0) / Double(size - 1))))) }
        }
        let baseLUT = lut(baseCurvePoints(key.baseCurve), size: size)
        let lvRGB = levelsLUT(key.levels.rgb)
        let lvR = levelsLUT(key.levels.red)
        let lvG = levelsLUT(key.levels.green)
        let lvB = levelsLUT(key.levels.blue)
        let w = Float(key.whites / 100)
        let b = Float(key.blacks / 100)

        @inline(__always) func look(_ table: [Float]?, _ v: Float) -> Float {
            guard let t = table else { return v }
            let f = min(1, max(0, v)) * Float(size - 1)
            let i = Int(f)
            if i >= size - 1 { return t[size - 1] }
            let frac = f - Float(i)
            return t[i] + (t[i + 1] - t[i]) * frac
        }
        @inline(__always) func whitesBlacks(_ x: Float) -> Float {
            if w == 0 && b == 0 { return x }
            let inv = 1 - x
            return min(1, max(0, x + 0.12 * b * inv * inv * inv + 0.2 * w * x * x * x))
        }

        var cube = [Float](repeating: 0, count: n * n * n * 4)
        var idx = 0
        let step = 1 / Float(n - 1)
        for bi in 0..<n {
            for gi in 0..<n {
                for ri in 0..<n {
                    var r = Float(ri) * step
                    var g = Float(gi) * step
                    var bl = Float(bi) * step

                    r = look(baseLUT, r); g = look(baseLUT, g); bl = look(baseLUT, bl)
                    r = whitesBlacks(r); g = whitesBlacks(g); bl = whitesBlacks(bl)
                    r = look(lvRGB, r); g = look(lvRGB, g); bl = look(lvRGB, bl)
                    r = look(lvR, r); g = look(lvG, g); bl = look(lvB, bl)
                    r = look(rgbLUT, r); g = look(rgbLUT, g); bl = look(rgbLUT, bl)
                    r = look(rLUT, r); g = look(gLUT, g); bl = look(bLUT, bl)

                    if lumaLUT != nil {
                        let l = 0.2126 * r + 0.7152 * g + 0.0722 * bl
                        let nl = look(lumaLUT, l)
                        if l > 0.0005 {
                            let k = nl / l
                            r *= k; g *= k; bl *= k
                        } else {
                            r += nl - l; g += nl - l; bl += nl - l
                        }
                        r = min(1, max(0, r)); g = min(1, max(0, g)); bl = min(1, max(0, bl))
                    }

                    cube[idx] = r
                    cube[idx + 1] = g
                    cube[idx + 2] = bl
                    cube[idx + 3] = 1
                    idx += 4
                }
            }
        }
        return cube.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// Base tone curves, relative to the RAW engine's own rendering.
    static func baseCurvePoints(_ c: BaseCurve) -> [CurvePoint] {
        func pts(_ a: [(Double, Double)]) -> [CurvePoint] { a.map { CurvePoint(x: $0.0, y: $0.1) } }
        switch c {
        case .standard: return ToneCurves.identity
        case .linear: return pts([(0, 0), (0.25, 0.3), (0.5, 0.5), (0.75, 0.7), (1, 1)])
        case .filmStandard: return pts([(0, 0), (0.25, 0.22), (0.5, 0.5), (0.75, 0.78), (1, 1)])
        case .filmHighContrast: return pts([(0, 0), (0.25, 0.18), (0.5, 0.5), (0.75, 0.82), (1, 1)])
        case .filmExtraShadow: return pts([(0, 0), (0.15, 0.2), (0.5, 0.53), (0.75, 0.78), (1, 1)])
        }
    }

    static func apply(_ s: EditSettings, to image: CIImage) -> CIImage {
        image.applyingFilter("CIColorCube", parameters: [
            "inputCubeDimension": dimension,
            "inputCubeData": data(for: s),
        ])
    }
}
