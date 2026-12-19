import Foundation
import CoreImage

/// Detail tools: single-pixel, noise and moiré reduction, sharpening, film grain and spot healing.
enum Detail {
    // MARK: - Kernels

    /// Replaces a pixel by the median of its neighbors when it stands out strongly.
    private static let singlePixelKernel = CIColorKernel(source: """
    kernel vec4 capSinglePixel(__sample o, __sample m, float th) {
        vec3 d = abs(o.rgb - m.rgb);
        float dev = max(max(d.r, d.g), d.b);
        float w = smoothstep(th, th * 1.6 + 0.0001, dev);
        return vec4(mix(o.rgb, m.rgb, w), o.a);
    }
    """)

    /// Keeps the lightness of `o` and takes the color of `b` (blurred), blended by `amount`.
    private static let chromaKernel = CIColorKernel(source: """
    kernel vec4 capChroma(__sample o, __sample b, float amount) {
        vec3 w = vec3(0.2126, 0.7152, 0.0722);
        float yo = dot(o.rgb, w);
        float yb = dot(b.rgb, w);
        vec3 c = b.rgb - vec3(yb) + vec3(yo);
        return vec4(mix(o.rgb, c, amount), o.a);
    }
    """)

    /// Sharpening detail with a threshold (ignore small differences) and halo suppression.
    private static let sharpenKernel = CIColorKernel(source: """
    kernel vec4 capSharpen(__sample o, __sample s, float th, float halo) {
        vec3 d = s.rgb - o.rgb;
        float m = max(max(abs(d.r), abs(d.g)), abs(d.b));
        d *= smoothstep(th, th * 2.0 + 0.0001, m);
        float lim = mix(1.0, 0.03, halo);
        d = clamp(d, vec3(-lim * 1.5), vec3(lim));
        return vec4(o.rgb + d, o.a);
    }
    """)

    /// Adds gray noise, strongest in the midtones (or highlights for "silver").
    private static let grainKernel = CIColorKernel(source: """
    kernel vec4 capGrain(__sample o, __sample n, float amp, float highlightBias) {
        float y = clamp(dot(o.rgb, vec3(0.2126, 0.7152, 0.0722)), 0.0, 1.0);
        float mid = 4.0 * y * (1.0 - y);
        float w = mix(mid, sqrt(y) * (1.0 - y * y) * 1.6, highlightBias);
        float g = (n.r - 0.5) * amp * (0.25 + 0.75 * w);
        return vec4(o.rgb + vec3(g), o.a);
    }
    """)

    /// Removes purple/magenta fringes along high-contrast edges.
    private static let defringeKernel = CIColorKernel(source: """
    kernel vec4 capDefringe(__sample o, __sample b, float amt) {
        vec3 w = vec3(0.2126, 0.7152, 0.0722);
        float y = dot(o.rgb, w);
        float yb = dot(b.rgb, w);
        float edge = smoothstep(0.01, 0.08, abs(y - yb) / max(0.05, yb + y));
        float mx = max(max(o.r, o.b), 0.0001);
        float purple = clamp((min(o.r * 1.2, o.b) - o.g) / mx * 3.0, 0.0, 1.0);
        float k = clamp(amt * edge * purple, 0.0, 1.0);
        return vec4(mix(o.rgb, vec3(y), k), o.a);
    }
    """)

    // MARK: - Detail stage

    static func apply(_ s: EditSettings, _ input: CIImage, pxScale: CGFloat) -> CIImage {
        let extent = input.extent
        var img = input

        if s.defringe > 0, let k = defringeKernel {
            let blurred = img.clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: max(1, 3 * pxScale)])
                .cropped(to: extent)
            img = k.apply(extent: extent, arguments: [img, blurred, s.defringe / 100 * 1.5]) ?? img
        }

        if s.nrSinglePixel > 0, let k = singlePixelKernel {
            let median = img.clampedToExtent().applyingFilter("CIMedianFilter").cropped(to: extent)
            let th = 0.30 - s.nrSinglePixel / 100 * 0.25
            img = k.apply(extent: extent, arguments: [img, median, th]) ?? img
        }

        if s.noiseReduction > 0 {
            img = img.applyingFilter("CINoiseReduction", parameters: [
                "inputNoiseLevel": 0.003 + s.noiseReduction / 100 * 0.06,
                kCIInputSharpnessKey: s.nrDetails / 100 * 1.2,
            ]).cropped(to: extent)
        }

        if s.nrColor > 0 {
            img = chromaBlur(img, radius: (1.5 + s.nrColor / 100 * 6) * pxScale, amount: min(1, s.nrColor / 60))
        }

        if s.moireAmount > 0 {
            img = chromaBlur(img, radius: max(1, CGFloat(s.moirePattern) * 1.5 * pxScale), amount: s.moireAmount / 100)
        }

        if s.sharpening > 0 {
            let radius = max(0.35, CGFloat(s.sharpenRadius) * max(pxScale, 0.4))
            let sharpened = img.clampedToExtent().applyingFilter("CIUnsharpMask", parameters: [
                kCIInputRadiusKey: radius,
                kCIInputIntensityKey: s.sharpening / 100 * 0.6,
            ]).cropped(to: extent)
            if (s.sharpenThreshold > 0 || s.haloSuppression > 0), let k = sharpenKernel {
                img = k.apply(extent: extent, arguments: [img, sharpened, s.sharpenThreshold / 255 * 2,
                                                          s.haloSuppression / 100]) ?? sharpened
            } else {
                img = sharpened
            }
        }

        if s.grainImpact > 0 {
            img = grain(img, s, pxScale: pxScale)
        }
        return img.cropped(to: extent)
    }

    private static func chromaBlur(_ img: CIImage, radius: CGFloat, amount: Double) -> CIImage {
        let extent = img.extent
        guard let k = chromaKernel else { return img }
        let blurred = img.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: max(0.5, radius)])
            .cropped(to: extent)
        return k.apply(extent: extent, arguments: [img, blurred, amount]) ?? img
    }

    private static func grain(_ img: CIImage, _ s: EditSettings, pxScale: CGFloat) -> CIImage {
        guard let k = grainKernel else { return img }
        let extent = img.extent
        // Grain size in full-resolution pixels, then in working pixels.
        var sizeFull = 0.8 + CGFloat(s.grainSize) / 100 * 3.5
        var amp = s.grainImpact / 100 * 0.22
        var bias = 0.0
        var nearest = false
        var blur: CGFloat = 0
        switch s.grainType {
        case .fine: break
        case .soft: blur = 0.6; amp *= 1.2
        case .silver: bias = 1
        case .cubic: nearest = true; sizeFull *= 1.2
        case .tabular: blur = 0.3; sizeFull *= 1.4; amp *= 0.9
        case .harsh: amp *= 1.6; nearest = true
        }
        var size = sizeFull * pxScale
        if size < 1 {
            // Grain smaller than a preview pixel averages out: show it weaker, as on the real photo.
            amp *= Double(max(0.35, size).squareRoot())
            size = 1
        }
        var noise = CIFilter(name: "CIRandomGenerator")!.outputImage!
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 1, y: 0, z: 0, w: 0),
                "inputBVector": CIVector(x: 1, y: 0, z: 0, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            ])
        if nearest { noise = noise.samplingNearest() }
        noise = noise.transformed(by: CGAffineTransform(scaleX: size, y: size))
        if blur > 0 {
            noise = noise.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: blur * size])
            amp *= 1.8 // blurring lowers the contrast of the noise
        }
        noise = noise.cropped(to: extent)
        // Grain lives in perceptual (gamma) space.
        let gamma = img.applyingFilter("CILinearToSRGBToneCurve")
        let out = k.apply(extent: extent, arguments: [gamma, noise, amp, bias]) ?? gamma
        return out.applyingFilter("CISRGBToneCurveToLinear")
    }

    // MARK: - Spot removal

    /// Copies a soft-edged disc from each spot's source position over the spot.
    static func heal(_ spots: [Spot], _ input: CIImage) -> CIImage {
        let e = input.extent
        let long = max(e.width, e.height)
        var img = input
        for spot in spots {
            let r = CGFloat(spot.radius) * long
            guard r >= 1 else { continue }
            let target = CGPoint(x: e.minX + CGFloat(spot.x) * e.width, y: e.minY + CGFloat(1 - spot.y) * e.height)
            let source = CGPoint(x: e.minX + CGFloat(spot.sourceX) * e.width, y: e.minY + CGFloat(1 - spot.sourceY) * e.height)
            let patch = img.clampedToExtent()
                .transformed(by: CGAffineTransform(translationX: target.x - source.x, y: target.y - source.y))
            let mask = CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": CIVector(x: target.x, y: target.y),
                "inputRadius0": r * 0.55,
                "inputRadius1": r,
                "inputColor0": CIColor(red: 1, green: 1, blue: 1, alpha: 1),
                "inputColor1": CIColor(red: 0, green: 0, blue: 0, alpha: 1),
            ])!.outputImage!
            let area = CGRect(x: target.x - r, y: target.y - r, width: r * 2, height: r * 2).intersection(e)
            guard !area.isEmpty else { continue }
            let healed = patch.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: img,
                kCIInputMaskImageKey: mask,
            ]).cropped(to: area)
            img = healed.composited(over: img).cropped(to: e)
        }
        return img
    }
}
