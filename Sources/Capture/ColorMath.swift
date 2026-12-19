import Foundation
import CoreImage

/// RGB <-> HSL, all components 0...1 (hue 0...360).
enum HSL {
    static func fromRGB(_ r: Double, _ g: Double, _ b: Double) -> (h: Double, s: Double, l: Double) {
        let mx = max(r, g, b), mn = min(r, g, b)
        let l = (mx + mn) / 2
        let d = mx - mn
        if d < 1e-6 { return (0, 0, l) }
        let s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn)
        var h: Double
        if mx == r { h = (g - b) / d + (g < b ? 6 : 0) }
        else if mx == g { h = (b - r) / d + 2 }
        else { h = (r - g) / d + 4 }
        return (h * 60, s, l)
    }

    static func toRGB(_ h: Double, _ s: Double, _ l: Double) -> (Double, Double, Double) {
        if s <= 0 { return (l, l, l) }
        let q = l < 0.5 ? l * (1 + s) : l + s - l * s
        let p = 2 * l - q
        func f(_ t0: Double) -> Double {
            var t = t0
            if t < 0 { t += 1 }
            if t > 1 { t -= 1 }
            if t < 1.0 / 6 { return p + (q - p) * 6 * t }
            if t < 0.5 { return q }
            if t < 2.0 / 3 { return p + (q - p) * (2.0 / 3 - t) * 6 }
            return p
        }
        let hh = (h.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 360
        return (f(hh + 1.0 / 3), f(hh), f(hh - 1.0 / 3))
    }

    /// Signed hue difference in degrees, -180...180.
    static func hueDistance(_ a: Double, _ b: Double) -> Double {
        var d = (a - b).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 }
        if d < -180 { d += 360 }
        return d
    }

    /// Smooth weight: 1 at the center, 0 at halfWidth * 1.5.
    static func window(_ hue: Double, center: Double, halfWidth: Double) -> Double {
        let d = abs(hueDistance(hue, center))
        let inner = halfWidth * 0.5, outer = halfWidth * 1.5
        if d <= inner { return 1 }
        if d >= outer { return 0 }
        let t = (d - inner) / (outer - inner)
        return 0.5 + 0.5 * cos(t * .pi)
    }

    /// RGB direction of a hue, centered on gray: the offset to add for a color push.
    static func hueVector(_ angle: Double) -> (Double, Double, Double) {
        let (r, g, b) = toRGB(angle, 1, 0.5)
        let m = (r + g + b) / 3
        return (r - m, g - m, b - m)
    }
}

/// One 3D LUT for every per-pixel color tool: Color Editor, Skin Tone,
/// Color Balance and Black & White. Applied in gamma-encoded space.
enum ColorCube {
    struct Key: Equatable {
        var basic: [HSLAdjust]
        var advanced: [CustomColorRange]
        var skin: SkinToneSettings
        var balance: ColorBalanceSettings
        var bw: BlackWhiteSettings
    }

    static let dimension = 33
    private static let lock = NSLock()
    private static var cachedKey: Key?
    private static var cachedData: Data?

    static func isNeeded(_ s: EditSettings) -> Bool {
        s.colorBasic.contains { !$0.isZero } || s.colorAdvanced.contains { $0.enabled && !$0.adjust.isZero }
            || !s.skinTone.isZero || !s.colorBalance.isZero || s.blackWhite.enabled
    }

    static func apply(_ s: EditSettings, to image: CIImage) -> CIImage {
        let key = Key(basic: s.colorBasic, advanced: s.colorAdvanced, skin: s.skinTone,
                      balance: s.colorBalance, bw: s.blackWhite)
        var data: Data
        lock.lock()
        if let k = cachedKey, k == key, let d = cachedData {
            data = d
            lock.unlock()
        } else {
            lock.unlock()
            data = build(key)
            lock.lock()
            cachedKey = key
            cachedData = data
            lock.unlock()
        }
        return image.applyingFilter("CIColorCube", parameters: [
            "inputCubeDimension": dimension,
            "inputCubeData": data,
        ])
    }

    private static var rangeKey: CustomColorRange?
    private static var rangeData: Data?

    /// Shows the colors of one range as they are and everything else in gray.
    static func rangeView(_ range: CustomColorRange, _ image: CIImage) -> CIImage {
        var r = range
        r.adjust = HSLAdjust()
        var data: Data
        lock.lock()
        if let k = rangeKey, k == r, let d = rangeData {
            data = d
            lock.unlock()
        } else {
            lock.unlock()
            let n = dimension
            var cube = [Float](repeating: 0, count: n * n * n * 4)
            var idx = 0
            let step = 1 / Double(n - 1)
            for bi in 0..<n {
                for gi in 0..<n {
                    for ri in 0..<n {
                        let red = Double(ri) * step, green = Double(gi) * step, blue = Double(bi) * step
                        let hsl = HSL.fromRGB(red, green, blue)
                        let w = r.weight(hue: hsl.h, saturation: hsl.s)
                        let y = 0.2126 * red + 0.7152 * green + 0.0722 * blue
                        cube[idx] = Float(y + (red - y) * w)
                        cube[idx + 1] = Float(y + (green - y) * w)
                        cube[idx + 2] = Float(y + (blue - y) * w)
                        cube[idx + 3] = 1
                        idx += 4
                    }
                }
            }
            data = cube.withUnsafeBufferPointer { Data(buffer: $0) }
            lock.lock()
            rangeKey = r
            rangeData = data
            lock.unlock()
        }
        let extent = image.extent
        return image
            .applyingFilter("CILinearToSRGBToneCurve")
            .applyingFilter("CIColorCube", parameters: ["inputCubeDimension": dimension, "inputCubeData": data])
            .applyingFilter("CISRGBToneCurveToLinear")
            .cropped(to: extent)
    }

    private static func build(_ k: Key) -> Data {
        let n = dimension
        var cube = [Float](repeating: 0, count: n * n * n * 4)
        var idx = 0
        let step = 1 / Double(n - 1)
        for bi in 0..<n {
            for gi in 0..<n {
                for ri in 0..<n {
                    let (r, g, b) = transform(Double(ri) * step, Double(gi) * step, Double(bi) * step, k)
                    cube[idx] = Float(min(1, max(0, r)))
                    cube[idx + 1] = Float(min(1, max(0, g)))
                    cube[idx + 2] = Float(min(1, max(0, b)))
                    cube[idx + 3] = 1
                    idx += 4
                }
            }
        }
        return cube.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    static func transform(_ r0: Double, _ g0: Double, _ b0: Double, _ k: Key) -> (Double, Double, Double) {
        var (h, s, l) = HSL.fromRGB(r0, g0, b0)
        // Grays are barely affected by color edits.
        let chroma = min(1, s * 2.5) * (1 - abs(2 * l - 1) * 0.6)

        // Color editor: basic ranges, custom ranges, skin tone.
        var hueShift = 0.0, satMul = 1.0, lightAdd = 0.0
        func addAdjust(_ a: HSLAdjust, weight w: Double) {
            guard w > 0, !a.isZero else { return }
            hueShift += w * a.hue / 100 * 30
            satMul *= 1 + w * a.saturation / 100
            lightAdd += w * a.lightness / 100 * 0.25
        }
        for range in ColorRange.allCases {
            let a = k.basic[range.rawValue]
            guard !a.isZero else { continue }
            let w = range == .all ? 1 : HSL.window(h, center: range.center, halfWidth: range.halfWidth)
            addAdjust(a, weight: w * (range == .all ? 1 : chroma))
        }
        for c in k.advanced where c.enabled && !c.adjust.isZero {
            let lumaGuard = 1 - pow(abs(2 * l - 1), 4) // leave pure black and white alone
            addAdjust(c.adjust, weight: c.weight(hue: h, saturation: s) * lumaGuard)
        }
        let skinW = HSL.window(h, center: k.skin.center, halfWidth: k.skin.halfWidth) * chroma
        if skinW > 0 && !k.skin.isZero {
            addAdjust(k.skin.adjust, weight: skinW)
            // Uniformity pulls skin colors toward the picked skin color.
            h += HSL.hueDistance(k.skin.center, h) * skinW * k.skin.uniformHue / 100
            s += (k.skin.targetSaturation - s) * skinW * k.skin.uniformSaturation / 100
            l += (k.skin.targetLightness - l) * skinW * k.skin.uniformLightness / 100
        }
        h += hueShift
        s = min(1, max(0, s * satMul))
        l = min(1, max(0, l + lightAdd * (0.3 + 0.7 * chroma)))
        var (r, g, b) = HSL.toRGB(h, s, l)

        // Color balance.
        let bal = k.balance
        if !bal.isZero {
            let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
            let wS = pow(max(0, 1 - luma), 2)
            let wH = pow(max(0, luma), 2)
            let wM = max(0, 1 - abs(2 * luma - 1))
            func push(_ wheel: ColorWheel, _ w: Double) {
                guard !wheel.isZero, w > 0 else { return }
                let v = HSL.hueVector(wheel.angle)
                let a = wheel.amount * 0.35 * w
                r += v.0 * a; g += v.1 * a; b += v.2 * a
                let lift = wheel.lightness / 100 * 0.25 * w
                r += lift; g += lift; b += lift
            }
            push(bal.master, 1)
            push(bal.shadow, wS)
            push(bal.midtone, wM)
            push(bal.highlight, wH)
        }

        // Black & white.
        if k.bw.enabled {
            let hsl = HSL.fromRGB(min(1, max(0, r)), min(1, max(0, g)), min(1, max(0, b)))
            let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
            let sens: [(Double, Double)] = [
                (0, k.bw.red), (60, k.bw.yellow), (120, k.bw.green),
                (180, k.bw.cyan), (240, k.bw.blue), (300, k.bw.magenta),
            ]
            var factor = 0.0
            for (center, amount) in sens where amount != 0 {
                factor += HSL.window(hsl.h, center: center, halfWidth: 40) * amount / 100
            }
            var gray = luma * (1 + factor * min(1, hsl.s * 1.5))
            gray = min(1, max(0, gray))
            r = gray; g = gray; b = gray
            // Split toning.
            if k.bw.highlightSaturation > 0 {
                let v = HSL.hueVector(k.bw.highlightHue)
                let a = k.bw.highlightSaturation / 100 * 0.3 * gray * gray
                r += v.0 * a; g += v.1 * a; b += v.2 * a
            }
            if k.bw.shadowSaturation > 0 {
                let v = HSL.hueVector(k.bw.shadowHue)
                let a = k.bw.shadowSaturation / 100 * 0.3 * (1 - gray) * (1 - gray)
                r += v.0 * a; g += v.1 * a; b += v.2 * a
            }
        }
        return (r, g, b)
    }
}
