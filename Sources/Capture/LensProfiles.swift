import Foundation
import CoreImage

/// Lens correction coefficients for one photo (focal length and aperture already interpolated).
/// Distortion and TCA radius: 1 = half the short side. Vignetting radius: 1 = the corner.
struct LensCorrection: Equatable {
    var name: String
    /// r_d / r_u = d + c r + b r² + a r³ + e r⁴
    var dist = (a: 0.0, b: 0.0, c: 0.0, d: 1.0, e: 0.0)
    var hasDistortion = false
    /// Channel radius factor (relative to green) = v + c r + b r²
    var tcaRed = (b: 0.0, c: 0.0, v: 1.0)
    var tcaBlue = (b: 0.0, c: 0.0, v: 1.0)
    var hasTCA = false
    /// Light falloff: 1 + k1 r² + k2 r⁴ + k3 r⁶ (the image is divided by this)
    var vign = (k1: 0.0, k2: 0.0, k3: 0.0)
    var hasVignetting = false

    static func == (l: LensCorrection, r: LensCorrection) -> Bool {
        l.name == r.name && l.dist == r.dist && l.tcaRed == r.tcaRed && l.tcaBlue == r.tcaBlue && l.vign == r.vign
            && l.hasDistortion == r.hasDistortion && l.hasTCA == r.hasTCA && l.hasVignetting == r.hasVignetting
    }
}

/// Lens profiles from the Lensfun database (CC BY-SA 3.0, lensfun.github.io),
/// limited to lenses for Fujifilm X and G mounts.
enum LensProfiles {
    struct Entry: Decodable {
        var maker: String
        var models: [String]
        var mount: String
        var crop: Double
        var distortion: [[String: Value]]
        var tca: [[String: Value]]
        var vignetting: [[String: Value]]
        var name: String { models.first ?? "" }
    }

    enum Value: Decodable {
        case number(Double), text(String)
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let d = try? c.decode(Double.self) { self = .number(d) } else { self = .text(try c.decode(String.self)) }
        }
        var number: Double { if case .number(let d) = self { return d }; return 0 }
        var text: String { if case .text(let s) = self { return s }; return "" }
    }

    static let all: [Entry] = {
        guard let url = Bundle.main.url(forResource: "LensProfiles", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }()

    static var names: [String] { all.map(\.name) }

    private static func normalized(_ s: String) -> String {
        s.lowercased()
            .replacingOccurrences(of: "fujifilm", with: "")
            .replacingOccurrences(of: "fujinon", with: "")
            .filter { $0.isLetter || $0.isNumber || $0 == "." }
    }

    /// Finds the profile for the lens name the camera wrote into the photo.
    static func match(_ exifLens: String?) -> Entry? {
        guard let lens = exifLens, !lens.isEmpty else { return nil }
        let n = normalized(lens)
        if let e = all.first(where: { $0.models.contains { normalized($0) == n } }) { return e }
        // Looser: one name contains the other (e.g. extra maker words).
        return all.first { $0.models.contains { m in let mm = normalized(m); return mm.count > 5 && (n.contains(mm) || mm.contains(n)) } }
    }

    static func entry(named name: String) -> Entry? { all.first { $0.name == name } }

    // MARK: - Interpolation

    private static func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }

    /// Picks the two entries around `x` (by key) and the blend factor between them.
    private static func around<T>(_ items: [(Double, T)], _ x: Double) -> (T, T, Double)? {
        let s = items.sorted { $0.0 < $1.0 }
        guard let first = s.first, let last = s.last else { return nil }
        if x <= first.0 { return (first.1, first.1, 0) }
        if x >= last.0 { return (last.1, last.1, 0) }
        for i in 0..<(s.count - 1) where s[i].0 <= x && x <= s[i + 1].0 {
            let span = s[i + 1].0 - s[i].0
            return (s[i].1, s[i + 1].1, span > 0 ? (x - s[i].0) / span : 0)
        }
        return (last.1, last.1, 0)
    }

    static func correction(for e: Entry, focal: Double?, aperture: Double?) -> LensCorrection {
        var out = LensCorrection(name: e.name)
        let f = focal ?? e.distortion.first?["focal"]?.number ?? 50

        // Distortion
        func distCoeffs(_ d: [String: Value]) -> (Double, Double, Double, Double, Double) {
            switch d["model"]?.text {
            case "ptlens":
                let a = d["a"]?.number ?? 0, b = d["b"]?.number ?? 0, c = d["c"]?.number ?? 0
                return (a, b, c, 1 - a - b - c, 0)
            case "poly3":
                let k1 = d["k1"]?.number ?? 0
                return (0, k1, 0, 1 - k1, 0)
            case "poly5":
                return (0, d["k1"]?.number ?? 0, 0, 1, d["k2"]?.number ?? 0)
            default:
                return (0, 0, 0, 1, 0)
            }
        }
        if case let (p, q, t)? = around(e.distortion.map { ($0["focal"]?.number ?? 0, distCoeffs($0)) }, f) {
            out.dist = (lerp(p.0, q.0, t), lerp(p.1, q.1, t), lerp(p.2, q.2, t), lerp(p.3, q.3, t), lerp(p.4, q.4, t))
            out.hasDistortion = true
        }

        // Chromatic aberration (TCA)
        func tcaCoeffs(_ d: [String: Value]) -> (Double, Double, Double, Double, Double, Double) {
            if d["model"]?.text == "linear" {
                return (0, 0, d["kr"]?.number ?? 1, 0, 0, d["kb"]?.number ?? 1)
            }
            return (d["br"]?.number ?? 0, d["cr"]?.number ?? 0, d["vr"]?.number ?? 1,
                    d["bb"]?.number ?? 0, d["cb"]?.number ?? 0, d["vb"]?.number ?? 1)
        }
        if case let (p, q, t)? = around(e.tca.map { ($0["focal"]?.number ?? 0, tcaCoeffs($0)) }, f) {
            out.tcaRed = (lerp(p.0, q.0, t), lerp(p.1, q.1, t), lerp(p.2, q.2, t))
            out.tcaBlue = (lerp(p.3, q.3, t), lerp(p.4, q.4, t), lerp(p.5, q.5, t))
            out.hasTCA = true
        }

        // Vignetting: farthest focus distance, interpolated by aperture (in stops), then by focal length.
        let ap = aperture ?? 5.6
        var byFocal: [Double: [(Double, (Double, Double, Double))]] = [:]
        var farthest: [Double: Double] = [:]
        for v in e.vignetting {
            let fo = v["focal"]?.number ?? 0, dist = v["distance"]?.number ?? 1000
            farthest[fo] = max(farthest[fo] ?? 0, dist)
        }
        for v in e.vignetting {
            let fo = v["focal"]?.number ?? 0
            guard (v["distance"]?.number ?? 1000) == farthest[fo] else { continue }
            let k = (v["k1"]?.number ?? 0, v["k2"]?.number ?? 0, v["k3"]?.number ?? 0)
            byFocal[fo, default: []].append((log2(max(0.5, v["aperture"]?.number ?? 5.6)), k))
        }
        let perFocal: [(Double, (Double, Double, Double))] = byFocal.compactMap { fo, list in
            guard case let (p, q, t)? = around(list, log2(max(0.5, ap))) else { return nil }
            return (fo, (lerp(p.0, q.0, t), lerp(p.1, q.1, t), lerp(p.2, q.2, t)))
        }
        if case let (p, q, t)? = around(perFocal, f) {
            out.vign = (lerp(p.0, q.0, t), lerp(p.1, q.1, t), lerp(p.2, q.2, t))
            out.hasVignetting = true
        }
        return out
    }
}

// MARK: - Applying a profile

extension Lens {
    private static let profileKernel = CIKernel(source: """
    kernel vec4 capLensProfile(sampler src, vec2 c, float rn, vec4 dk, float d4, vec3 tr, vec3 tb, float z) {
        vec2 d = (destCoord() - c) * z;
        float r = length(d) / rn;
        float f = dk.w + dk.z * r + dk.y * r * r + dk.x * r * r * r + d4 * r * r * r * r;
        vec2 g = d * f;
        float rg = length(g) / rn;
        float fr = tr.z + tr.y * rg + tr.x * rg * rg;
        float fb = tb.z + tb.y * rg + tb.x * rg * rg;
        vec4 G = sample(src, samplerTransform(src, c + g));
        vec4 R = sample(src, samplerTransform(src, c + g * fr));
        vec4 B = sample(src, samplerTransform(src, c + g * fb));
        return vec4(R.r, G.g, B.b, G.a);
    }
    """)

    private static let vignetteKernel = CIColorKernel(source: """
    kernel vec4 capLensVignette(__sample s, vec2 c, float rv, vec3 k, float amt) {
        vec2 d = destCoord() - c;
        float r2 = dot(d, d) / (rv * rv);
        float p = 1.0 + k.x * r2 + k.y * r2 * r2 + k.z * r2 * r2 * r2;
        float g = 1.0 / max(0.05, mix(1.0, p, amt));
        return vec4(s.rgb * g, s.a);
    }
    """)

    /// Applies a Lensfun profile: light falloff first (on the uncorrected image), then
    /// distortion and color fringes in one resampling pass.
    static func applyProfile(_ lc: LensCorrection, _ s: EditSettings, _ input: CIImage) -> CIImage {
        var img = input
        let e = input.extent
        let c = CIVector(x: e.midX, y: e.midY)
        let rv = hypot(e.width, e.height) / 2
        let rn = min(e.width, e.height) / 2

        let lightAmt = s.profileLight / 100
        if lc.hasVignetting && lightAmt > 0, let k = vignetteKernel {
            img = k.apply(extent: e, arguments: [img, c, rv, CIVector(x: lc.vign.k1, y: lc.vign.k2, z: lc.vign.k3), lightAmt]) ?? img
        }

        let t = s.profileDistortion / 100
        let useDist = lc.hasDistortion && t > 0
        let useTCA = lc.hasTCA && s.profileTCA
        guard useDist || useTCA, let k = profileKernel else { return img }
        var dk = (a: 0.0, b: 0.0, c: 0.0, d: 1.0, e: 0.0)
        if useDist {
            dk = (lc.dist.a * t, lc.dist.b * t, lc.dist.c * t, 1 + (lc.dist.d - 1) * t, lc.dist.e * t)
        }
        let tr = useTCA ? lc.tcaRed : (b: 0.0, c: 0.0, v: 1.0)
        let tb = useTCA ? lc.tcaBlue : (b: 0.0, c: 0.0, v: 1.0)
        let z = s.hideDistorted ? autoScale(dk, width: e.width, height: e.height) : 1
        let pad = max(e.width, e.height) * 0.15
        let src = img.clampedToExtent()
        let out = k.apply(extent: e, roiCallback: { _, r in r.insetBy(dx: -pad, dy: -pad) }, arguments: [
            src, c, rn, CIVector(x: dk.a, y: dk.b, z: dk.c, w: dk.d), dk.e,
            CIVector(x: tr.b, y: tr.c, z: tr.v), CIVector(x: tb.b, y: tb.c, z: tb.v), z,
        ])
        return out ?? img
    }

    /// Largest zoom-in factor (≤ 1) so the corrected image has no empty borders.
    private static func autoScale(_ dk: (a: Double, b: Double, c: Double, d: Double, e: Double),
                                  width: CGFloat, height: CGFloat) -> CGFloat {
        let hw = Double(width) / 2, hh = Double(height) / 2, rn = min(hw, hh)
        func inside(_ z: Double) -> Bool {
            for i in 0..<32 {
                // Points around the frame border.
                let t = Double(i) / 32 * 2 * .pi
                let cx = cos(t), sy = sin(t)
                let k = min(hw / max(1e-9, abs(cx)), hh / max(1e-9, abs(sy)))
                let px = cx * k * z, py = sy * k * z
                let r = (px * px + py * py).squareRoot() / rn
                let f = dk.d + dk.c * r + dk.b * r * r + dk.a * r * r * r + dk.e * r * r * r * r
                if abs(px * f) > hw + 0.5 || abs(py * f) > hh + 0.5 { return false }
            }
            return true
        }
        if inside(1) { return 1 }
        var lo = 0.6, hi = 1.0
        for _ in 0..<20 {
            let m = (lo + hi) / 2
            if inside(m) { lo = m } else { hi = m }
        }
        return CGFloat(lo)
    }
}
