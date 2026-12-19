import Foundation
import CoreImage

/// Lens corrections and perspective: flip, chromatic aberration, distortion, light and
/// sharpness falloff, keystone. All keep the image size, so crop and spot positions stay put.
enum Lens {
    private static let distortKernel = CIWarpKernel(source: """
    kernel vec2 capDistort(vec2 c, float k, float z, float rn) {
        vec2 d = destCoord() - c;
        float r2 = dot(d, d) / (rn * rn);
        return c + d * z * (1.0 + k * r2);
    }
    """)

    private static let lightKernel = CIColorKernel(source: """
    kernel vec4 capLightFalloff(__sample s, vec2 c, float rn, float a) {
        vec2 d = destCoord() - c;
        float r2 = dot(d, d) / (rn * rn);
        float g = max(0.05, 1.0 + a * (0.5 * r2 + 0.5 * r2 * r2));
        return vec4(s.rgb * g, s.a);
    }
    """)

    private static let radialMixKernel = CIColorKernel(source: """
    kernel vec4 capRadialMix(__sample a, __sample b, vec2 c, float rn, float amt) {
        vec2 d = destCoord() - c;
        float r2 = clamp(dot(d, d) / (rn * rn), 0.0, 1.0);
        return mix(a, b, clamp(amt * r2, 0.0, 1.0));
    }
    """)

    static func isNeeded(_ s: EditSettings) -> Bool {
        s.flip != .none || s.distortion != 0 || s.lightFalloff != 0 || s.sharpnessFalloff != 0
            || (s.caEnabled && (s.caRed != 0 || s.caBlue != 0)) || s.diffraction
            || (s.keystoneAmount > 0 && (s.keystoneV != 0 || s.keystoneH != 0 || s.keystoneAspect != 0))
    }

    /// `input` must sit at the origin.
    static func apply(_ s: EditSettings, _ input: CIImage) -> CIImage {
        var img = input
        let e = input.extent
        let c = CIVector(x: e.midX, y: e.midY)
        let rn = hypot(e.width, e.height) / 2

        switch s.flip {
        case .horizontal:
            img = img.transformed(by: CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: e.width, ty: 0))
        case .vertical:
            img = img.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: e.height))
        case .none: break
        }

        if s.caEnabled && (s.caRed != 0 || s.caBlue != 0) {
            img = chromatic(img, red: s.caRed, blue: s.caBlue)
        }

        if s.distortion != 0, let k = distortKernel {
            let kk = s.distortion / 100 * 0.12
            let z = (s.hideDistorted && kk > 0) ? 1 / (1 + kk) : 1
            let pad = CGFloat(abs(kk)) * rn + 4
            let src = img.clampedToExtent()
            img = k.apply(extent: e, roiCallback: { _, r in r.insetBy(dx: -pad, dy: -pad) },
                          image: src, arguments: [c, kk, z, rn]) ?? img
        }

        if s.lightFalloff != 0, let k = lightKernel {
            img = k.apply(extent: e, arguments: [img, c, rn, s.lightFalloff / 100 * 0.9]) ?? img
        }

        if s.sharpnessFalloff > 0 || s.diffraction {
            let radius = max(0.8, 0.0004 * max(e.width, e.height))
            let sharp = img.clampedToExtent().applyingFilter("CIUnsharpMask", parameters: [
                kCIInputRadiusKey: radius, kCIInputIntensityKey: 0.6,
            ]).cropped(to: e)
            if s.diffraction {
                // Diffraction softens the whole frame a little: mild overall sharpening.
                img = img.applyingFilter("CIDissolveTransition", parameters: [
                    kCIInputTargetImageKey: sharp, kCIInputTimeKey: 0.35,
                ]).cropped(to: e)
            }
            if s.sharpnessFalloff > 0, let k = radialMixKernel {
                img = k.apply(extent: e, arguments: [img, sharp, c, rn, s.sharpnessFalloff / 100 * 1.5]) ?? img
            }
        }

        if s.keystoneAmount > 0 && (s.keystoneV != 0 || s.keystoneH != 0 || s.keystoneAspect != 0) {
            img = keystone(img, s)
        }
        return img.cropped(to: e)
    }

    private static func chromatic(_ img: CIImage, red: Double, blue: Double) -> CIImage {
        let e = img.extent
        func channel(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, alpha: CGFloat) -> CIImage {
            img.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: r, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: g, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: b, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: alpha),
            ])
        }
        func scaled(_ im: CIImage, _ f: CGFloat) -> CIImage {
            guard f != 1 else { return im }
            let t = CGAffineTransform(translationX: -e.midX, y: -e.midY)
                .concatenating(CGAffineTransform(scaleX: f, y: f))
                .concatenating(CGAffineTransform(translationX: e.midX, y: e.midY))
            return im.clampedToExtent().transformed(by: t).cropped(to: e)
        }
        let r = scaled(channel(1, 0, 0, alpha: 0), 1 + CGFloat(red) / 100 * 0.004)
        let g = channel(0, 1, 0, alpha: 1)
        let b = scaled(channel(0, 0, 1, alpha: 0), 1 + CGFloat(blue) / 100 * 0.004)
        return r.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: g])
            .applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: b])
            .cropped(to: e)
    }

    private static func keystone(_ img: CIImage, _ s: EditSettings) -> CIImage {
        let e = img.extent
        let W = e.width, H = e.height
        let amt = CGFloat(s.keystoneAmount / 100)
        let v = CGFloat(s.keystoneV / 100) * 0.35 * amt
        let h = CGFloat(s.keystoneH / 100) * 0.35 * amt
        let asp = 1 + CGFloat(s.keystoneAspect / 100) * 0.3
        // Positive vertical widens the top (fixes lines leaning in), positive horizontal grows the right side.
        let tl = CGPoint(x: -v * W / 2, y: H + (-h) * H / 2)
        let tr = CGPoint(x: W + v * W / 2, y: H + h * H / 2)
        let bl = CGPoint(x: 0, y: -(-h) * H / 2)
        let br = CGPoint(x: W, y: -h * H / 2)
        func vec(_ p: CGPoint) -> CIVector { CIVector(x: p.x, y: e.midY + (p.y - e.midY) * asp) }
        var out = img.clampedToExtent().cropped(to: e).applyingFilter("CIPerspectiveTransform", parameters: [
            "inputTopLeft": vec(tl), "inputTopRight": vec(tr),
            "inputBottomLeft": vec(bl), "inputBottomRight": vec(br),
        ])
        // Zoom in just enough that the empty corners fall outside the frame.
        let gapX = max(0, -v) * W / 2 + abs(h) * 0.0 * W
        let gapY = max(abs(h) * H / 2, asp < 1 ? (1 - asp) * H / 2 : 0)
        let z = max(W / max(1, W - 2 * gapX), H / max(1, H - 2 * gapY))
        if z > 1.0001 {
            let t = CGAffineTransform(translationX: -e.midX, y: -e.midY)
                .concatenating(CGAffineTransform(scaleX: z, y: z))
                .concatenating(CGAffineTransform(translationX: e.midX, y: e.midY))
            out = out.transformed(by: t)
        }
        return out.cropped(to: e)
    }
}
