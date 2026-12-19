import Foundation
import CoreImage

/// Turns an image plus edit settings into the edited image.
/// Works the same for the small preview proxy and the full-resolution export.
enum Pipeline {
    static func apply(_ s: EditSettings, to input: CIImage) -> CIImage {
        var img = geometry(s, input)
        img = tone(s, img)
        img = detail(s, img)
        return img
    }

    // MARK: - Geometry

    static func rotatedAndStraightened(_ s: EditSettings, _ input: CIImage) -> CIImage {
        var img = input
        switch ((s.rotationSteps % 4) + 4) % 4 {
        case 1: img = img.oriented(.right)
        case 2: img = img.oriented(.down)
        case 3: img = img.oriented(.left)
        default: break
        }
        img = toOrigin(img)

        if abs(s.straighten) > 0.01 {
            let extent = img.extent
            let angle = -s.straighten * .pi / 180
            img = img.applyingFilter("CIStraightenFilter", parameters: [kCIInputAngleKey: angle])
                .cropped(to: extent)
            img = toOrigin(img)
        }
        return img
    }

    static func geometry(_ s: EditSettings, _ input: CIImage) -> CIImage {
        var img = rotatedAndStraightened(s, input)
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

    // MARK: - Tone and color

    static func tone(_ s: EditSettings, _ input: CIImage) -> CIImage {
        let extent = input.extent
        var img = input

        if s.exposure != 0 {
            img = img.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: s.exposure])
        }

        if s.temperature != 0 || s.tint != 0 {
            let neutral = CIVector(x: CGFloat(6500 + s.temperature * 30), y: CGFloat(s.tint * 1.5))
            let target = CIVector(x: 6500, y: 0)
            img = img.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": neutral,
                "inputTargetNeutral": target,
            ])
        }

        if s.highlights < 0 || s.shadows != 0 {
            let radius = max(4, 0.01 * max(extent.width, extent.height))
            img = img.applyingFilter("CIHighlightShadowAdjust", parameters: [
                "inputHighlightAmount": 1 + min(0, s.highlights) / 100,
                "inputShadowAmount": s.shadows / 100,
                kCIInputRadiusKey: radius,
            ])
        }

        // Contrast, brightness and curves feel natural in gamma-encoded space.
        let needsPerceptual = s.contrast != 0 || s.brightness != 0 || s.highlights > 0 || !s.isCurveDefault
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

            if !s.isCurveDefault, s.curve.count == 5 {
                var params: [String: Any] = [:]
                for (i, p) in s.curve.enumerated() {
                    params["inputPoint\(i)"] = CIVector(x: CGFloat(p.x), y: CGFloat(p.y))
                }
                img = img.applyingFilter("CIToneCurve", parameters: params)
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

    // MARK: - Detail

    static func detail(_ s: EditSettings, _ input: CIImage) -> CIImage {
        let extent = input.extent
        var img = input
        if s.noiseReduction > 0 {
            img = img.applyingFilter("CINoiseReduction", parameters: [
                "inputNoiseLevel": 0.005 + s.noiseReduction / 100 * 0.05,
                kCIInputSharpnessKey: 0.4,
            ])
        }
        if s.sharpening > 0 {
            img = img.applyingFilter("CISharpenLuminance", parameters: [
                kCIInputSharpnessKey: s.sharpening / 100 * 1.5,
            ])
        }
        return img.cropped(to: extent)
    }
}
