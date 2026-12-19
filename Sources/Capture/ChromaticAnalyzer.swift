import Foundation
import CoreImage

/// Measures lateral chromatic aberration: how much larger or smaller the red and blue
/// images are than the green one, measured on sharp edges away from the center.
enum ChromaticAnalyzer {
    struct Result {
        var red: Double   // slider value for Lens.chromatic, -100...100
        var blue: Double
        var samples: Int
    }

    static func analyze(_ image: CIImage) -> Result? {
        // Work on at most ~3000 px; that keeps it well under a second.
        var img = image
        let e0 = img.extent
        let longSide = max(e0.width, e0.height)
        if longSide > 3000 {
            let s = 3000 / longSide
            img = img.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: s, kCIInputAspectRatioKey: 1.0])
        }
        let e = img.extent.integral
        let w = Int(e.width), h = Int(e.height)
        guard w > 64, h > 64 else { return nil }
        var px = [Float](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { buf in
            Renderer.shared.context.render(img, toBitmap: buf.baseAddress!, rowBytes: w * 16, bounds: e,
                                           format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB))
        }
        // Rows come top-down; radial geometry doesn't care.
        @inline(__always) func at(_ x: Int, _ y: Int, _ c: Int) -> Float { px[(y * w + x) * 4 + c] }

        let cx = Float(w - 1) / 2, cy = Float(h - 1) / 2
        let rMax = (cx * cx + cy * cy).squareRoot()

        // 1. Edge samples: strong green gradient pointing along the radius, outside the center.
        struct Sample { var x: Float; var y: Float; var g: Float; var weight: Float }
        var candidates: [(Sample, Float)] = []
        candidates.reserveCapacity(200_000)
        let step = 2
        var y = 2
        while y < h - 2 {
            var x = 2
            while x < w - 2 {
                let dx = Float(x) - cx, dy = Float(y) - cy
                let r = (dx * dx + dy * dy).squareRoot()
                if r > rMax * 0.3 {
                    let gx = at(x + 1, y, 1) - at(x - 1, y, 1)
                    let gy = at(x, y + 1, 1) - at(x, y - 1, 1)
                    let g = at(x, y, 1)
                    let radial = abs(gx * dx + gy * dy) / r
                    // Contrast relative to brightness, so dark and bright edges count alike.
                    let rel = radial / max(0.02, g)
                    if rel > 0.25 && g > 0.01 && g < 0.95 {
                        candidates.append((Sample(x: Float(x), y: Float(y), g: g, weight: rel * (r / rMax)), rel))
                    }
                }
                x += step
            }
            y += step
        }
        guard candidates.count > 200 else { return nil }
        candidates.sort { $0.1 > $1.1 }
        let samples = candidates.prefix(30_000).map { $0.0 }

        @inline(__always) func bilinear(_ fx: Float, _ fy: Float, _ c: Int) -> Float? {
            guard fx >= 0, fy >= 0, fx < Float(w - 1), fy < Float(h - 1) else { return nil }
            let x0 = Int(fx), y0 = Int(fy)
            let tx = fx - Float(x0), ty = fy - Float(y0)
            let a = at(x0, y0, c), b = at(x0 + 1, y0, c)
            let c0 = at(x0, y0 + 1, c), d = at(x0 + 1, y0 + 1, c)
            return (a * (1 - tx) + b * tx) * (1 - ty) + (c0 * (1 - tx) + d * tx) * ty
        }

        /// Relative scale of channel `c` against green that lines the edges up best.
        func bestScale(_ c: Int) -> Float {
            // Gain between the channel and green over the samples.
            var sumC: Float = 0, sumG: Float = 0
            for s in samples { sumC += at(Int(s.x), Int(s.y), c); sumG += s.g }
            let gain = sumC > 0 ? sumG / sumC : 1
            var best: Float = 0, bestErr = Float.greatestFiniteMagnitude
            var errs: [(Float, Float)] = []
            var k: Float = -0.004
            while k <= 0.004001 {
                var err: Float = 0, n: Float = 0
                for s in samples {
                    let fx = cx + (s.x - cx) * (1 + k), fy = cy + (s.y - cy) * (1 + k)
                    guard let v = bilinear(fx, fy, c) else { continue }
                    let d = (v * gain - s.g) / max(0.02, s.g)
                    err += d * d * s.weight
                    n += s.weight
                }
                let e = n > 0 ? err / n : .greatestFiniteMagnitude
                errs.append((k, e))
                if e < bestErr { bestErr = e; best = k }
                k += 0.0001
            }
            // Sub-step refinement with a parabola through the best point and its neighbors.
            if let i = errs.firstIndex(where: { $0.0 == best }), i > 0, i < errs.count - 1 {
                let (e1, e2, e3) = (errs[i - 1].1, errs[i].1, errs[i + 1].1)
                let denom = e1 - 2 * e2 + e3
                if denom > 0 { best += 0.0001 * 0.5 * (e1 - e3) / denom }
            }
            return best
        }

        let sr = bestScale(0)
        let sb = bestScale(2)
        // Lens.chromatic scales a channel by 1 + v/100 * 0.004; to sample at p(1+s) it needs 1/(1+s).
        func slider(_ s: Float) -> Double {
            let f = 1 / (1 + Double(s))
            return min(100, max(-100, (f - 1) / 0.004 * 100))
        }
        return Result(red: (slider(sr) * 10).rounded() / 10, blue: (slider(sb) * 10).rounded() / 10, samples: samples.count)
    }
}
