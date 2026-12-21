import Foundation
import CoreImage

/// Facts about the decoded photo that some adjustments need.
struct RenderContext {
    var asShotKelvin: Double = 5500
    var asShotTint: Double = 0
    var autoHaze = RGBColor(r: 0.8, g: 0.8, b: 0.8)
    /// Long side of the photo at full resolution (0 = same as the image being processed).
    var fullLongSide: Double = 0
    /// Lens profile correction for this photo (nil = none).
    var lens: LensCorrection? = nil
}

/// Turns an image plus edit settings into the edited image.
/// Works the same for the small preview proxy and the full-resolution export.
enum Pipeline {
    static func apply(_ s: EditSettings, to input: CIImage, context ctx: RenderContext) -> CIImage {
        // Working pixels per full-resolution pixel (below 1 for the preview), so pixel-sized
        // tools like sharpening and grain look the same on the preview and the export.
        let long = Double(max(input.extent.width, input.extent.height))
        let pxScale = ctx.fullLongSide > 0 ? min(1, long / ctx.fullLongSide) : 1
        var img = geometry(s, input, lens: ctx.lens)
        // Portrait retouching is heavy (several wide blurs): on the preview its result is kept,
        // so moving any later slider does not redo it.
        img = pxScale < 1 ? Portrait.applyCached(s, img, source: input) : Portrait.apply(s, img)
        img = tone(s, img, ctx)
        img = local(s, img)
        img = Layers.apply(s, img, ctx, pxScale: CGFloat(pxScale))
        img = Detail.apply(s, img, pxScale: CGFloat(pxScale))
        return img
    }

    // MARK: - Geometry

    static func rotatedAndStraightened(_ s: EditSettings, _ input: CIImage, lens: LensCorrection? = nil) -> CIImage {
        var img = input
        switch ((s.rotationSteps % 4) + 4) % 4 {
        case 1: img = img.oriented(.right)
        case 2: img = img.oriented(.down)
        case 3: img = img.oriented(.left)
        default: break
        }
        img = toOrigin(img)
        if let lc = lens, s.lensProfile != "none" { img = Lens.applyProfile(lc, s, img) }
        if Lens.isNeeded(s) { img = Lens.apply(s, img) }

        if abs(s.straighten) > 0.01 {
            let extent = img.extent
            let angle = -s.straighten * .pi / 180
            img = img.applyingFilter("CIStraightenFilter", parameters: [kCIInputAngleKey: angle])
                .cropped(to: extent)
            img = toOrigin(img)
        }
        return img
    }

    static func geometry(_ s: EditSettings, _ input: CIImage, lens: LensCorrection? = nil) -> CIImage {
        var img = rotatedAndStraightened(s, input, lens: lens)
        if !s.spots.isEmpty { img = Detail.heal(s.spots, img) }
        if !s.crop.isFull {
            let e = img.extent
            let c = s.crop
            let rect = CGRect(
                x: e.minX + CGFloat(c.x) * e.width,
                y: e.minY + CGFloat(1 - c.y - c.height) * e.height,
                width: CGFloat(c.width) * e.width,
                height: CGFloat(c.height) * e.height
            ).integral.intersection(e)
            if rect.width >= 2, rect.height >= 2 {
                img = toOrigin(img.cropped(to: rect))
            }
        }
        return img
    }

    static func toOrigin(_ img: CIImage) -> CIImage {
        let o = img.extent.origin
        if o == .zero || img.extent.isInfinite { return img }
        return img.transformed(by: CGAffineTransform(translationX: -o.x, y: -o.y))
    }

    // MARK: - White balance

    static func whiteBalance(_ img: CIImage, kelvin: Double?, tint: Double?, _ ctx: RenderContext) -> CIImage {
        guard kelvin != nil || tint != nil else { return img }
        let k = kelvin ?? ctx.asShotKelvin
        let t = tint ?? ctx.asShotTint
        if abs(k - ctx.asShotKelvin) < 1 && abs(t - ctx.asShotTint) < 0.05 { return img }
        return img.applyingFilter("CITemperatureAndTint", parameters: [
            "inputNeutral": CIVector(x: CGFloat(k), y: CGFloat(t)),
            "inputTargetNeutral": CIVector(x: CGFloat(ctx.asShotKelvin), y: CGFloat(ctx.asShotTint)),
        ])
    }

    /// Per-channel gains that turn the picked source color into the target color.
    static func normalize(_ img: CIImage, _ n: NormalizeSettings) -> CIImage {
        guard let src = n.source, let dst = n.target else { return img }
        func gain(_ a: Double, _ b: Double) -> CGFloat { CGFloat(min(8, max(0.125, b / max(0.0005, a)))) }
        return img.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: gain(src.r, dst.r), y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: gain(src.g, dst.g), z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: gain(src.b, dst.b), w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0),
        ])
    }

    // MARK: - Tone and color

    static func tone(_ s: EditSettings, _ input: CIImage, _ ctx: RenderContext) -> CIImage {
        let extent = input.extent
        var img = input

        if s.exposure != 0 {
            img = img.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: s.exposure])
        }

        img = whiteBalance(img, kelvin: s.wbKelvin, tint: s.wbTint, ctx)
        img = normalize(img, s.normalize)

        if s.dehaze != 0 {
            img = dehaze(img, amount: s.dehaze / 100, haze: s.hazeColor ?? ctx.autoHaze)
        }

        if s.highlights < 0 || s.shadows != 0 {
            let radius = max(4, 0.01 * max(extent.width, extent.height))
            img = img.applyingFilter("CIHighlightShadowAdjust", parameters: [
                "inputHighlightAmount": 1 + min(0, s.highlights) / 100,
                "inputShadowAmount": s.shadows / 100,
                kCIInputRadiusKey: radius,
            ])
        }

        // Contrast, brightness, levels and curves feel natural in gamma-encoded space.
        let needsPerceptual = s.contrast != 0 || s.brightness != 0 || s.highlights > 0
            || ToneCube.isNeeded(s) || ColorCube.isNeeded(s)
        if needsPerceptual {
            img = img.applyingFilter("CILinearToSRGBToneCurve")

            if s.highlights > 0 {
                let h = CGFloat(s.highlights / 100)
                img = img.applyingFilter("CIToneCurve", parameters: [
                    "inputPoint0": CIVector(x: 0, y: 0),
                    "inputPoint1": CIVector(x: 0.25, y: 0.25),
                    "inputPoint2": CIVector(x: 0.5, y: 0.5 + 0.02 * h),
                    "inputPoint3": CIVector(x: 0.75, y: 0.75 + 0.08 * h),
                    "inputPoint4": CIVector(x: 1, y: 1),
                ])
            }

            if s.contrast != 0 || s.brightness != 0 {
                img = img.applyingFilter("CIColorControls", parameters: [
                    kCIInputContrastKey: 1 + s.contrast / 100 * 0.5,
                    kCIInputBrightnessKey: s.brightness / 100 * 0.25,
                    kCIInputSaturationKey: 1.0,
                ])
            }

            if ToneCube.isNeeded(s) {
                // Whites, Blacks, Levels and the RGB / Luma / R / G / B curves in one lookup.
                img = ToneCube.apply(s, to: img)
            }

            if ColorCube.isNeeded(s) {
                // Color editor, skin tone, color balance and black & white.
                img = ColorCube.apply(s, to: img)
            }

            img = img.applyingFilter("CISRGBToneCurveToLinear")
        }

        if s.vibrance != 0 {
            img = img.applyingFilter("CIVibrance", parameters: ["inputAmount": s.vibrance / 100])
        }
        if s.saturation != 0 {
            img = img.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: 1 + s.saturation / 100,
                kCIInputContrastKey: 1.0,
                kCIInputBrightnessKey: 0.0,
            ])
        }
        return img.cropped(to: extent)
    }

    /// Removes (or, with a negative amount, adds) a veil of haze of the given color.
    static func dehaze(_ img: CIImage, amount: Double, haze: RGBColor) -> CIImage {
        let k = min(0.6, abs(amount) * 0.5)
        guard k > 0.001 else { return img }
        var out: CIImage
        if amount > 0 {
            let g = CGFloat(1 / (1 - k))
            out = img.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: g, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: g, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: g, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputBiasVector": CIVector(x: CGFloat(-k * haze.r) * g, y: CGFloat(-k * haze.g) * g,
                                            z: CGFloat(-k * haze.b) * g, w: 0),
            ])
            out = out.applyingFilter("CIColorClamp", parameters: [
                "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputMaxComponents": CIVector(x: 64, y: 64, z: 64, w: 1),
            ])
            // A little saturation back, haze removal tends to look flat.
            out = out.applyingFilter("CIVibrance", parameters: ["inputAmount": k * 0.6])
        } else {
            let g = CGFloat(1 - k)
            out = img.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: g, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: g, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: g, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputBiasVector": CIVector(x: CGFloat(k * haze.r), y: CGFloat(k * haze.g), z: CGFloat(k * haze.b), w: 0),
            ])
        }
        return out.cropped(to: img.extent)
    }

    // MARK: - Clarity, structure, vignetting

    static func local(_ s: EditSettings, _ input: CIImage) -> CIImage {
        let extent = input.extent
        let longSide = max(extent.width, extent.height)
        var img = input

        if s.clarity != 0 {
            let c = s.clarity / 100
            let radius = max(3, 0.015 * longSide)
            let factor: Double
            switch s.clarityMethod {
            case .natural: factor = 0.6
            case .punch: factor = 0.9
            case .neutral: factor = 0.45
            case .classic: factor = 0.7
            }
            let enhanced = localContrast(img, amount: c * factor, radius: radius)
            switch s.clarityMethod {
            case .natural, .neutral:
                // Only the lightness changes, colors stay as they were.
                img = enhanced.applyingFilter("CILuminosityBlendMode", parameters: [
                    kCIInputBackgroundImageKey: img,
                ])
            case .punch:
                img = enhanced.applyingFilter("CIColorControls", parameters: [
                    kCIInputSaturationKey: 1 + max(0, c) * 0.15,
                    kCIInputContrastKey: 1.0,
                    kCIInputBrightnessKey: 0.0,
                ])
            case .classic:
                img = enhanced
            }
            img = img.cropped(to: extent)
        }

        if s.structure != 0 {
            let radius = max(1, 0.0025 * longSide)
            let detail = localContrast(img, amount: s.structure / 100 * 1.2, radius: radius)
            img = detail.applyingFilter("CILuminosityBlendMode", parameters: [
                kCIInputBackgroundImageKey: img,
            ]).cropped(to: extent)
        }

        if s.vignette != 0 {
            img = vignette(img, amount: s.vignette / 100, method: s.vignetteMethod)
        }
        return img
    }

    /// Positive: unsharp mask with a large radius. Negative: blends toward a blurred copy.
    static func localContrast(_ img: CIImage, amount: Double, radius: CGFloat) -> CIImage {
        let extent = img.extent
        if amount > 0 {
            return img.clampedToExtent()
                .applyingFilter("CIUnsharpMask", parameters: [
                    kCIInputRadiusKey: radius,
                    kCIInputIntensityKey: amount,
                ])
                .cropped(to: extent)
        } else {
            let blurred = img.clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius * 0.6])
                .cropped(to: extent)
            return img.applyingFilter("CIDissolveTransition", parameters: [
                kCIInputTargetImageKey: blurred,
                kCIInputTimeKey: min(1, -amount * 0.7),
            ]).cropped(to: extent)
        }
    }

    static func vignette(_ img: CIImage, amount: Double, method: VignetteMethod) -> CIImage {
        let e = img.extent
        let center = CIVector(x: e.midX, y: e.midY)
        let halfDiag = 0.5 * (e.width * e.width + e.height * e.height).squareRoot()
        var mask: CIImage
        switch method {
        case .ellipticOnCrop:
            // Circle sized to the width, squashed to the height.
            let r = 0.5 * e.width * 1.414
            mask = CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": CIVector(x: 0, y: 0),
                "inputRadius0": r * 0.45,
                "inputRadius1": r * 1.0,
                "inputColor0": CIColor.white,
                "inputColor1": CIColor.black,
            ])!.outputImage!
            mask = mask
                .transformed(by: CGAffineTransform(scaleX: 1, y: e.height / max(1, e.width)))
                .transformed(by: CGAffineTransform(translationX: e.midX, y: e.midY))
        case .circularOnCrop, .circular:
            let r = method == .circular ? halfDiag * 1.15 : halfDiag
            mask = CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": center,
                "inputRadius0": r * 0.4,
                "inputRadius1": r,
                "inputColor0": CIColor.white,
                "inputColor1": CIColor.black,
            ])!.outputImage!
        }
        mask = mask.cropped(to: e)
        let shaded = img.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: amount * 2])
        return img.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: shaded,
            kCIInputMaskImageKey: mask,
        ]).cropped(to: e)
    }

    // MARK: - Detail

    // MARK: - Exposure warning

    private static let warningCube: Data = {
        let n = 32
        var cube = [Float](repeating: 0, count: n * n * n * 4)
        var i = 0
        for b in 0..<n {
            for g in 0..<n {
                for r in 0..<n {
                    let clipped = r == n - 1 || g == n - 1 || b == n - 1
                    cube[i] = clipped ? 1 : Float(r) / Float(n - 1)
                    cube[i + 1] = clipped ? 0 : Float(g) / Float(n - 1)
                    cube[i + 2] = clipped ? 0 : Float(b) / Float(n - 1)
                    cube[i + 3] = 1
                    i += 4
                }
            }
        }
        return cube.withUnsafeBufferPointer { Data(buffer: $0) }
    }()

    /// Paints clipped highlights red.
    static func exposureWarning(_ img: CIImage) -> CIImage {
        img.applyingFilter("CIColorCube", parameters: [
            "inputCubeDimension": 32,
            "inputCubeData": warningCube,
        ])
    }
}
