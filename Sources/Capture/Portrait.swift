import Foundation
import CoreImage
import CoreGraphics
import Vision

// MARK: - Model

/// One face found in the photo. Points are 0...1 in the rotated, uncropped photo,
/// origin bottom-left, stored as flat x, y pairs.
struct PortraitFace: Codable, Hashable {
    var box: [Double] = [0, 0, 0, 0]       // x, y, width, height
    var leftEye: [Double] = []
    var rightEye: [Double] = []
    var leftPupil: [Double] = []
    var rightPupil: [Double] = []
    var leftBrow: [Double] = []
    var rightBrow: [Double] = []
    var outerLips: [Double] = []
    var innerLips: [Double] = []

    static func points(_ flat: [Double]) -> [CGPoint] {
        stride(from: 0, to: flat.count - 1, by: 2).map { CGPoint(x: flat[$0], y: flat[$0 + 1]) }
    }
}

/// Skin tone retouching for one scope (face or body).
struct SkinTone: Codable, Equatable {
    var uniformity: Double = 0      // 0...100, toward the person's typical skin color
    var temperature: Double = 0     // -100...100
    var tint: Double = 0            // -100...100 (+ magenta, - green)
    var saturation: Double = 0      // -100...100
    var lightness: Double = 0       // -100...100

    init() {}
    var isNeutral: Bool { uniformity == 0 && temperature == 0 && tint == 0 && saturation == 0 && lightness == 0 }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        uniformity = (try? c.decode(Double.self, forKey: .uniformity)) ?? 0
        temperature = (try? c.decode(Double.self, forKey: .temperature)) ?? 0
        tint = (try? c.decode(Double.self, forKey: .tint)) ?? 0
        saturation = (try? c.decode(Double.self, forKey: .saturation)) ?? 0
        lightness = (try? c.decode(Double.self, forKey: .lightness)) ?? 0
    }
}

/// Portrait retouching: skin, eyes, teeth. Faces are found once (offline, Apple Vision).
struct PortraitSettings: Codable, Equatable {
    /// nil = faces not looked for yet.
    var faces: [PortraitFace]? = nil
    // Face skin
    var blemishes: Double = 0       // 0...100
    var darkCircles: Double = 0     // 0...100
    var evenSkin: Double = 0        // 0...100
    var contour: Double = 0         // 0...100
    // Hair: loose strands around the face and inside the hairline
    var hair: Double = 0            // 0...100
    // Eyes (left / right as seen in the photo) and teeth
    var irisLeft: Double = 0        // 0...100
    var irisRight: Double = 0
    var whitesLeft: Double = 0
    var whitesRight: Double = 0
    var teeth: Double = 0           // 0...100
    // Skin tone (face and body separately)
    var toneFace = SkinTone()
    var toneBody = SkinTone()
    /// Where the people are (gray PNG of the rotated, uncropped photo), found when body skin is edited.
    var personMask: Data? = nil

    init() {}

    var hasAdjustments: Bool {
        blemishes > 0 || darkCircles > 0 || evenSkin > 0 || contour > 0 || hair > 0
            || irisLeft > 0 || irisRight > 0 || whitesLeft > 0 || whitesRight > 0 || teeth > 0
            || !toneFace.isNeutral || !toneBody.isNeutral
    }
    var isActive: Bool { hasAdjustments && (faces?.isEmpty == false) }

    enum CodingKeys: String, CodingKey {
        case faces, blemishes, darkCircles, evenSkin, contour, hair, irisLeft, irisRight, whitesLeft, whitesRight, teeth
        case toneFace, toneBody, personMask
        case iris, eyeWhites  // version 0.1.43: both eyes together
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        faces = (try? c.decodeIfPresent([PortraitFace].self, forKey: .faces)) ?? nil
        blemishes = (try? c.decode(Double.self, forKey: .blemishes)) ?? 0
        darkCircles = (try? c.decode(Double.self, forKey: .darkCircles)) ?? 0
        evenSkin = (try? c.decode(Double.self, forKey: .evenSkin)) ?? 0
        contour = (try? c.decode(Double.self, forKey: .contour)) ?? 0
        hair = (try? c.decode(Double.self, forKey: .hair)) ?? 0
        let iris = (try? c.decode(Double.self, forKey: .iris)) ?? 0
        let whites = (try? c.decode(Double.self, forKey: .eyeWhites)) ?? 0
        irisLeft = (try? c.decode(Double.self, forKey: .irisLeft)) ?? iris
        irisRight = (try? c.decode(Double.self, forKey: .irisRight)) ?? iris
        whitesLeft = (try? c.decode(Double.self, forKey: .whitesLeft)) ?? whites
        whitesRight = (try? c.decode(Double.self, forKey: .whitesRight)) ?? whites
        teeth = (try? c.decode(Double.self, forKey: .teeth)) ?? 0
        toneFace = (try? c.decode(SkinTone.self, forKey: .toneFace)) ?? SkinTone()
        toneBody = (try? c.decode(SkinTone.self, forKey: .toneBody)) ?? SkinTone()
        personMask = (try? c.decodeIfPresent(Data.self, forKey: .personMask)) ?? nil
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(faces, forKey: .faces)
        try c.encode(blemishes, forKey: .blemishes); try c.encode(darkCircles, forKey: .darkCircles)
        try c.encode(evenSkin, forKey: .evenSkin); try c.encode(contour, forKey: .contour); try c.encode(hair, forKey: .hair)
        try c.encode(irisLeft, forKey: .irisLeft); try c.encode(irisRight, forKey: .irisRight)
        try c.encode(whitesLeft, forKey: .whitesLeft); try c.encode(whitesRight, forKey: .whitesRight)
        try c.encode(teeth, forKey: .teeth)
        try c.encode(toneFace, forKey: .toneFace); try c.encode(toneBody, forKey: .toneBody)
        try c.encodeIfPresent(personMask, forKey: .personMask)
    }
}

// MARK: - Finding faces

enum Portrait {
    /// Finds faces and their features in `image` (the rotated, uncropped photo).
    static func detect(_ image: CIImage) -> [PortraitFace] {
        let a = AutoMask.analysis(image)
        guard let cg = Renderer.shared.context.createCGImage(a, from: a.extent, format: .RGBA8,
                                                             colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) else { return [] }
        let req = VNDetectFaceLandmarksRequest()
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        guard (try? handler.perform([req])) != nil, let results = req.results else { return [] }
        let w = Double(cg.width), h = Double(cg.height)
        let size = CGSize(width: cg.width, height: cg.height)
        func flat(_ r: VNFaceLandmarkRegion2D?) -> [Double] {
            guard let r = r else { return [] }
            return r.pointsInImage(imageSize: size).flatMap { [Double($0.x) / w, Double($0.y) / h] }
        }
        return results.compactMap { o in
            let b = o.boundingBox
            // Very small faces (far away people) are left alone.
            guard b.width * w >= 60 else { return nil }
            var f = PortraitFace()
            f.box = [Double(b.minX), Double(b.minY), Double(b.width), Double(b.height)]
            let l = o.landmarks
            f.leftEye = flat(l?.leftEye); f.rightEye = flat(l?.rightEye)
            f.leftPupil = flat(l?.leftPupil); f.rightPupil = flat(l?.rightPupil)
            f.leftBrow = flat(l?.leftEyebrow); f.rightBrow = flat(l?.rightEyebrow)
            f.outerLips = flat(l?.outerLips); f.innerLips = flat(l?.innerLips)
            return f
        }
    }

    // MARK: - Masks

    /// Two RGB mask images, 0...1, in the uncropped frame of size `mw` × `mh`:
    /// a = (skin, under the eyes, teeth), b = (left iris, left eye white, hair area),
    /// c = (right iris, right eye white, whole face area). Left / right = as seen in the photo.
    private struct Masks { let a: CIImage; let b: CIImage; let c: CIImage }
    private static var maskCache: (key: String, masks: Masks)?
    private static let lock = NSLock()

    private static func masks(_ faces: [PortraitFace], aspect: CGFloat) -> Masks? {
        let key = "\(faces.hashValue)-\(faces.count)-\(aspect)"
        lock.lock()
        if let c = maskCache, c.key == key { lock.unlock(); return c.masks }
        lock.unlock()

        let long: CGFloat = 1024
        let mw = Int(aspect >= 1 ? long : (long * aspect).rounded())
        let mh = Int(aspect >= 1 ? (long / aspect).rounded() : long)
        guard mw > 4, mh > 4 else { return nil }
        let W = CGFloat(mw), H = CGFloat(mh)
        func pt(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * W, y: p.y * H) }
        func poly(_ flat: [Double]) -> CGPath? {
            let ps = PortraitFace.points(flat).map(pt)
            guard ps.count >= 3 else { return nil }
            let p = CGMutablePath(); p.addLines(between: ps); p.closeSubpath(); return p
        }
        func center(_ flat: [Double]) -> CGPoint? {
            let ps = PortraitFace.points(flat).map(pt)
            guard !ps.isEmpty else { return nil }
            return CGPoint(x: ps.map(\.x).reduce(0, +) / CGFloat(ps.count), y: ps.map(\.y).reduce(0, +) / CGFloat(ps.count))
        }
        func eyeWidth(_ flat: [Double]) -> CGFloat {
            let xs = PortraitFace.points(flat).map { $0.x * W }
            return (xs.max() ?? 0) - (xs.min() ?? 0)
        }
        func layer(_ draw: (CGContext) -> Void) -> [UInt8] {
            var px = [UInt8](repeating: 0, count: mw * mh)
            px.withUnsafeMutableBytes { buf in
                guard let c = CGContext(data: buf.baseAddress, width: mw, height: mh, bitsPerComponent: 8, bytesPerRow: mw,
                                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
                c.setFillColor(gray: 1, alpha: 1)
                c.setStrokeColor(gray: 1, alpha: 1)
                c.setLineJoin(.round); c.setLineCap(.round)
                draw(c)
            }
            return px
        }

        // Skin: an ellipse over the face and forehead, without eyes, brows and lips.
        let skin = layer { c in
            for f in faces {
                let bx = CGFloat(f.box[0]) * W, by = CGFloat(f.box[1]) * H
                let bw = CGFloat(f.box[2]) * W, bh = CGFloat(f.box[3]) * H
                c.setFillColor(gray: 1, alpha: 1)
                c.fillEllipse(in: CGRect(x: bx - bw * 0.06, y: by - bh * 0.04, width: bw * 1.12, height: bh * 1.3))
                c.setFillColor(gray: 0, alpha: 1); c.setStrokeColor(gray: 0, alpha: 1)
                for part in [f.leftEye, f.rightEye, f.outerLips] {
                    if let p = poly(part) {
                        c.addPath(p); c.fillPath()
                        c.setLineWidth(bw * 0.05); c.addPath(p); c.strokePath()
                    }
                }
                for brow in [f.leftBrow, f.rightBrow] {
                    let ps = PortraitFace.points(brow).map(pt)
                    if ps.count >= 2 { c.setLineWidth(bw * 0.07); c.addLines(between: ps); c.strokePath() }
                }
            }
        }
        // The whole face (for Face Skin / Body Skin in Skin Tone), lips and eyes included.
        let faceArea = layer { c in
            for f in faces {
                let bx = CGFloat(f.box[0]) * W, by = CGFloat(f.box[1]) * H
                let bw = CGFloat(f.box[2]) * W, bh = CGFloat(f.box[3]) * H
                c.fillEllipse(in: CGRect(x: bx - bw * 0.06, y: by - bh * 0.04, width: bw * 1.12, height: bh * 1.3))
            }
        }
        // Under the eyes: an ellipse below each eye.
        let under = layer { c in
            for f in faces {
                for eye in [f.leftEye, f.rightEye] {
                    guard let ce = center(eye) else { continue }
                    let ew = eyeWidth(eye)
                    c.fillEllipse(in: CGRect(x: ce.x - ew * 0.6, y: ce.y - ew * 0.75, width: ew * 1.2, height: ew * 0.55))
                }
            }
        }
        // Teeth: inside the lips.
        let teeth = layer { c in
            for f in faces { if let p = poly(f.innerLips) { c.addPath(p); c.fillPath() } }
        }
        // Eyes sorted by their place in the photo: side 0 = left, side 1 = right.
        func eyes(_ f: PortraitFace, side: Int) -> [(eye: [Double], pupil: [Double])] {
            let pairs = [(f.leftEye, f.leftPupil), (f.rightEye, f.rightPupil)]
            let sorted = pairs.sorted { (center($0.0)?.x ?? 0) < (center($1.0)?.x ?? 0) }
            return [sorted[side]].map { (eye: $0.0, pupil: $0.1) }
        }
        // Iris: a circle around the pupil, inside the eye.
        func iris(side: Int) -> [UInt8] {
            layer { c in
                for f in faces {
                    for (eye, pupil) in eyes(f, side: side) {
                        guard let e = poly(eye), let p = center(pupil.isEmpty ? eye : pupil) else { continue }
                        let r = eyeWidth(eye) * 0.23
                        c.saveGState(); c.addPath(e); c.clip()
                        c.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
                        c.restoreGState()
                    }
                }
            }
        }
        // Eye whites: the eye without the iris.
        func whites(side: Int) -> [UInt8] {
            layer { c in
                for f in faces {
                    for (eye, pupil) in eyes(f, side: side) {
                        guard let e = poly(eye), let p = center(pupil.isEmpty ? eye : pupil) else { continue }
                        c.setFillColor(gray: 1, alpha: 1); c.addPath(e); c.fillPath()
                        let r = eyeWidth(eye) * 0.25
                        c.setFillColor(gray: 0, alpha: 1)
                        c.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
                    }
                }
            }
        }
        // Hair area: the head and around it (loose strands), without eyes, brows and lips.
        let hairArea = layer { c in
            for f in faces {
                let bx = CGFloat(f.box[0]) * W, by = CGFloat(f.box[1]) * H
                let bw = CGFloat(f.box[2]) * W, bh = CGFloat(f.box[3]) * H
                c.setFillColor(gray: 1, alpha: 1)
                c.fillEllipse(in: CGRect(x: bx - bw * 0.75, y: by - bh * 0.1, width: bw * 2.5, height: bh * 2.3))
                c.setFillColor(gray: 0, alpha: 1); c.setStrokeColor(gray: 0, alpha: 1)
                for part in [f.leftEye, f.rightEye, f.outerLips] {
                    if let p = poly(part) {
                        c.addPath(p); c.fillPath()
                        c.setLineWidth(bw * 0.06); c.addPath(p); c.strokePath()
                    }
                }
                for brow in [f.leftBrow, f.rightBrow] {
                    let ps = PortraitFace.points(brow).map(pt)
                    if ps.count >= 2 { c.setLineWidth(bw * 0.09); c.addLines(between: ps); c.strokePath() }
                }
            }
        }

        // Soft edges, scaled to the face size.
        let faceW = faces.map { CGFloat($0.box[2]) * W }.max() ?? 100
        func image(_ r: [UInt8], _ g: [UInt8], _ b: [UInt8]) -> CIImage? {
            var rgba = [UInt8](repeating: 255, count: mw * mh * 4)
            for i in 0..<(mw * mh) { rgba[i * 4] = r[i]; rgba[i * 4 + 1] = g[i]; rgba[i * 4 + 2] = b[i] }
            guard let provider = CGDataProvider(data: Data(rgba) as CFData),
                  let cg = CGImage(width: mw, height: mh, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: mw * 4,
                                   space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                   provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
            else { return nil }
            return CIImage(cgImage: cg, options: [.colorSpace: NSNull()])
        }
        let zero = [UInt8](repeating: 0, count: mw * mh)
        let rect = CGRect(x: 0, y: 0, width: mw, height: mh)
        // The masks are blurred separately per channel group: skin and under-eye softly, eyes and teeth a little.
        guard let aSoft = image(skin, under, zero)?.clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: faceW * 0.035]).cropped(to: rect),
              let aTeeth = image(zero, zero, teeth)?.clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: faceW * 0.006]).cropped(to: rect),
              let b = image(iris(side: 0), whites(side: 0), zero)?.clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: faceW * 0.005]).cropped(to: rect),
              let bHair = image(zero, zero, hairArea)?.clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: faceW * 0.05]).cropped(to: rect),
              let c = image(iris(side: 1), whites(side: 1), zero)?.clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: faceW * 0.005]).cropped(to: rect),
              let cFace = image(zero, zero, faceArea)?.clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: faceW * 0.035]).cropped(to: rect)
        else { return nil }
        let a = aTeeth.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: aSoft]).cropped(to: rect)
        // Render once so the blurs are not repeated on every slider move.
        let ctx = Renderer.shared.context
        func baked(_ img: CIImage) -> CIImage {
            guard let cg = ctx.createCGImage(img, from: rect, format: .RGBA8, colorSpace: nil) else { return img }
            return CIImage(cgImage: cg, options: [.colorSpace: NSNull()])
        }
        let bAll = bHair.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: b]).cropped(to: rect)
        let cAll = cFace.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: c]).cropped(to: rect)
        let m = Masks(a: baked(a), b: baked(bAll), c: baked(cAll))
        lock.lock(); maskCache = (key, m); lock.unlock()
        return m
    }

    // MARK: - Rendering

    private static let kernel = CIColorKernel(source: """
    float capLum(vec3 c) { return dot(c, vec3(0.2126, 0.7152, 0.0722)); }
    float capSkinLike(vec3 rgb) {
        vec3 g = pow(max(rgb, vec3(0.0)), vec3(1.0 / 2.2));
        float cb = 0.5 - 0.168736 * g.r - 0.331264 * g.g + 0.5 * g.b;
        float cr = 0.5 + 0.5 * g.r - 0.418688 * g.g - 0.081312 * g.b;
        return smoothstep(0.24, 0.30, cb) * (1.0 - smoothstep(0.50, 0.56, cb))
             * smoothstep(0.49, 0.53, cr) * (1.0 - smoothstep(0.68, 0.74, cr));
    }
    kernel vec4 capPortrait(__sample s, __sample b1, __sample b2, __sample b3, __sample b4,
                            __sample bh, __sample tex, __sample ma, __sample mb, __sample mc,
                            __sample person, __sample target,
                            vec4 skinP, vec4 eyeP, vec4 eyeQ, vec4 faceTone, vec4 bodyTone, vec2 uniP) {
        vec3 c = s.rgb;

        // Hair: loose thin strands stand out from a calm surrounding (skin, background).
        // Where the fine detail is much stronger than the detail around it, it is smoothed away.
        float detail = abs(capLum(c - bh.rgb));
        float calm = max(tex.r, 1e-4);
        float strand = smoothstep(2.0, 4.0, detail / calm) * smoothstep(0.004, 0.012, detail);
        c = mix(c, bh.rgb, mb.b * eyeP.w * strand);
        // How skin-like the color is (YCbCr box on gamma values, soft edges).
        vec3 g = pow(max(b1.rgb, vec3(0.0)), vec3(1.0 / 2.2));
        float cb = 0.5 - 0.168736 * g.r - 0.331264 * g.g + 0.5 * g.b;
        float cr = 0.5 + 0.5 * g.r - 0.418688 * g.g - 0.081312 * g.b;
        float skinLike = smoothstep(0.24, 0.30, cb) * (1.0 - smoothstep(0.50, 0.56, cb))
                       * smoothstep(0.49, 0.53, cr) * (1.0 - smoothstep(0.68, 0.74, cr));
        float skin = ma.r * skinLike;

        // Blemishes: small spots darker or redder than the skin around them.
        // Spot-sized differences only (b2 is a little larger than a spot), so shading stays.
        vec3 d = b1.rgb - b2.rgb;
        float base = max(capLum(b2.rgb), 1e-4);
        float dark = smoothstep(0.05, 0.16, -capLum(d) / base);
        float red = smoothstep(0.03, 0.09, ((d.r - d.g) - max(0.0, capLum(d))) / base);
        float spot = max(dark, red) * skin * skinP.x;
        c = mix(c, b2.rgb + (c - b1.rgb), spot);

        // Even skin: smooths blotches of tone and color, keeps the fine texture.
        vec3 e = b1.rgb - b2.rgb;
        float el = capLum(e);
        c -= skin * skinP.z * ((e - vec3(el)) + 0.6 * vec3(el));

        // Dark circles under the eyes: lifted toward the skin around them.
        float lift = max(capLum(b4.rgb) - capLum(b1.rgb), 0.0) / max(capLum(b1.rgb), 1e-4);
        float uc = ma.g * skinP.y;
        c *= 1.0 + uc * min(lift, 1.0);
        // Color of the circles toward the color around them.
        float lc = max(capLum(c), 1e-4);
        vec3 tint = b4.rgb / max(capLum(b4.rgb), 1e-4) * lc;
        c = mix(c, tint, uc * 0.5);

        // Contour: deepens the large shapes of the face (cheekbones, jaw).
        float shape = (capLum(b3.rgb) - capLum(b4.rgb)) / max(capLum(b4.rgb), 1e-4);
        c *= 1.0 + ma.r * skinP.w * 0.5 * clamp(shape, -0.5, 0.5);

        // Eyes: iris brighter and a little more colorful, whites brighter and neutral.
        // eyeP.x / eyeQ.x = left / right iris, eyeP.y / eyeQ.y = left / right white.
        float irisAmt = mb.r * eyeP.x + mc.r * eyeQ.x;
        float whiteAmt = mb.g * eyeP.y + mc.g * eyeQ.y;
        float l = capLum(c);
        vec3 irisC = mix(vec3(l), c, 1.0 + 0.3 * irisAmt) * (1.0 + 0.9 * irisAmt);
        c = mix(c, irisC, min(1.0, mb.r + mc.r));
        l = capLum(c);
        vec3 whiteC = mix(c, vec3(l), 0.7 * whiteAmt) * (1.0 + 0.5 * whiteAmt);
        c = mix(c, whiteC, min(1.0, mb.g + mc.g));

        // Teeth: less yellow, a little brighter. Dark mouth inside is left alone.
        l = capLum(c);
        float bright = smoothstep(0.03, 0.12, l);
        vec3 teethC = mix(c, vec3(l), 0.75 * eyeP.z) * (1.0 + 0.25 * eyeP.z);
        c = mix(c, teethC, ma.b * bright);

        // Skin tone. Face skin = the face without eyes, brows and lips; body skin = the rest of the person.
        // Skin = generally skin-colored AND close to this person's own skin color (not warm clothes, walls).
        vec3 tgt = max(target.rgb, vec3(1e-5));
        vec3 sc = sqrt(max(s.rgb, vec3(0.0)));
        vec3 tc = sqrt(tgt);
        vec2 chS = sc.rg / max(sc.r + sc.g + sc.b, 1e-5);
        vec2 chT = tc.rg / (tc.r + tc.g + tc.b);
        float dch = length(chS - chT);
        float sl = capSkinLike(s.rgb) * exp(-dch * dch / (2.0 * 0.05 * 0.05));
        float faceW = ma.r * sl;
        float bodyW = person.r * (1.0 - mc.b) * sl;
        // Uniformity: the skin's color moves toward the person's typical skin color, brightness stays.
        vec3 toned = tgt / max(capLum(tgt), 1e-5) * capLum(c);
        float uni = clamp(faceW * uniP.x + bodyW * uniP.y, 0.0, 1.0);
        c = mix(c, toned, uni * 0.7);
        // Temperature, tint, saturation, lightness of the skin.
        vec4 tp = faceTone * faceW + bodyTone * bodyW;
        c *= vec3(1.0 + 0.12 * tp.x, 1.0 - 0.10 * tp.y, 1.0 - 0.12 * tp.x);
        float lt = capLum(c);
        c = mix(vec3(lt), c, 1.0 + tp.z);
        c *= 1.0 + 0.35 * tp.w;

        return vec4(max(c, vec3(0.0)), s.a);
    }
    """)

    /// The last skin target color (for the benchmark).
    static var debugTarget: CIImage?

    static let personMaskID = UUID(uuidString: "7E57A1D0-0000-4000-8000-00000000BEEF")!

    private static let mulKernel = CIColorKernel(source: """
    kernel vec4 capMulMask(__sample a, __sample m) {
        return vec4(max(a.rgb, vec3(0.0)) * m.r, 1.0);
    }
    """)

    private static let divideKernel = CIColorKernel(source: """
    kernel vec4 capDivide(__sample a, __sample m) {
        return vec4(a.rgb / max(m.r, 1e-4), 1.0);
    }
    """)

    private static let absKernel = CIColorKernel(source: """
    kernel vec4 capAbsDetail(__sample s, __sample b) {
        float d = abs(dot(s.rgb - b.rgb, vec3(0.2126, 0.7152, 0.0722)));
        return vec4(d, d, d, 1.0);
    }
    """)

    // MARK: - Kept result for the preview

    private static let keptLock = NSLock()

    /// The settings with everything that comes after the retouching set to defaults, so slider
    /// moves in tone, color, detail and layers keep the stored result.
    private static func cacheKey(_ s: EditSettings) -> EditSettings {
        var k = s
        let d = EditSettings()
        k.wbKelvin = nil; k.wbTint = nil
        k.exposure = d.exposure; k.contrast = d.contrast; k.brightness = d.brightness
        k.saturation = d.saturation; k.vibrance = d.vibrance
        k.highlights = d.highlights; k.shadows = d.shadows; k.whites = d.whites; k.blacks = d.blacks
        k.levels = d.levels; k.curves = d.curves
        k.clarityMethod = d.clarityMethod; k.clarity = d.clarity; k.structure = d.structure
        k.dehaze = d.dehaze; k.hazeColor = d.hazeColor
        k.vignette = d.vignette; k.vignetteMethod = d.vignetteMethod
        k.baseCurve = d.baseCurve; k.colorBasic = d.colorBasic; k.colorAdvanced = d.colorAdvanced
        k.skinTone = d.skinTone; k.colorBalance = d.colorBalance; k.blackWhite = d.blackWhite; k.normalize = d.normalize
        k.sharpening = d.sharpening; k.sharpenRadius = d.sharpenRadius; k.sharpenThreshold = d.sharpenThreshold
        k.haloSuppression = d.haloSuppression; k.noiseReduction = d.noiseReduction; k.nrDetails = d.nrDetails
        k.nrColor = d.nrColor; k.nrSinglePixel = d.nrSinglePixel
        k.grainType = d.grainType; k.grainImpact = d.grainImpact; k.grainSize = d.grainSize
        k.moireAmount = d.moireAmount; k.moirePattern = d.moirePattern
        k.layers = []
        return k
    }

    /// Like `apply`, but the result is rendered once and reused while only later settings change.
    static func applyCached(_ s: EditSettings, _ input: CIImage, source: CIImage) -> CIImage {
        guard s.portrait.isActive else { return input }
        let e = input.extent
        guard max(e.width, e.height) <= 4000 else { return apply(s, input) }
        // The blurred copies are kept (see `apply`); the last step itself is one quick pass.
        return apply(s, input, source: source)
    }

    /// Applies the retouching to `input` (the cropped photo), with faces placed via the crop.
    /// Blurred copies of the face area, kept for the preview: they depend only on the photo,
    /// not on the Portrait sliders, so moving a slider just runs the final step.
    /// A few entries: the preview and the zoomed view each keep their own.
    private static var keptBlurs: [(source: ObjectIdentifier, key: EditSettings, work: CGRect, images: [CIImage])] = []

    static func apply(_ s: EditSettings, _ input: CIImage, source: CIImage? = nil) -> CIImage {
        let p = s.portrait
        guard p.isActive, let faces = p.faces, let k = kernel else { return input }
        let e = input.extent
        let (size, offset) = Layers.frame(s, input)
        guard size.width >= 4, size.height >= 4, let m = masks(faces, aspect: size.width / size.height) else { return input }
        // Masks into the cropped photo's coordinates.
        func place(_ img: CIImage) -> CIImage {
            img.transformed(by: CGAffineTransform(scaleX: size.width / img.extent.width, y: size.height / img.extent.height))
                .transformed(by: CGAffineTransform(translationX: e.minX - offset.x, y: e.minY - offset.y))
                .clampedToExtent().cropped(to: e)
        }
        let fw = (faces.map { CGFloat($0.box[2]) }.max() ?? 0.1) * size.width
        // Work only around the faces (head and hair area plus room for the widest blur).
        var region = CGRect.null
        for f in faces {
            let bw = CGFloat(f.box[2]) * size.width, bh = CGFloat(f.box[3]) * size.height
            let r = CGRect(x: CGFloat(f.box[0]) * size.width - bw * 0.75 + e.minX - offset.x,
                           y: CGFloat(f.box[1]) * size.height - bh * 0.1 + e.minY - offset.y,
                           width: bw * 2.5, height: bh * 2.3)
            region = region.union(r)
        }
        let work = region.insetBy(dx: -fw * 0.1, dy: -fw * 0.1).integral.intersection(e)
        guard !work.isNull, work.width >= 4, work.height >= 4 else { return input }
        let pad = work.insetBy(dx: -fw * 0.4, dy: -fw * 0.4).integral.intersection(e)
        func makeBlurs() -> [CIImage] {
            let clamped = input.cropped(to: pad).clampedToExtent()
            // Wide blurs are done on a smaller copy (they are smooth anyway): much faster.
            func blur(_ r: CGFloat, of src: CIImage? = nil) -> CIImage {
                let s = src ?? clamped
                let r = max(0.5, r)
                let f = max(1, (r / 6).rounded(.down))
                if f <= 1 {
                    return s.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: r]).cropped(to: work)
                }
                return s.transformed(by: CGAffineTransform(scaleX: 1 / f, y: 1 / f))
                    .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: r / f])
                    .transformed(by: CGAffineTransform(scaleX: f, y: f))
                    .cropped(to: work)
            }
            let b1 = blur(fw * 0.004)   // fine texture kept above this size
            let b2 = blur(fw * 0.025)   // blotches
            let b3 = blur(fw * 0.06)    // skin around a spot
            let b4 = blur(fw * 0.16)    // large shapes, area around the eyes
            // Hair: fine detail (thin strands) and how much fine detail there is around it.
            let bh = blur(fw * 0.012)
            var tex = bh
            if p.hair > 0 || source != nil, let ak = absKernel,
               let d = ak.apply(extent: pad, arguments: [clamped, clamped.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: max(0.5, fw * 0.012)])]) {
                tex = blur(fw * 0.06, of: d.clampedToExtent())
            }
            // The person's typical skin color: average of the face skin area (eyes and lips left out).
            var target = CIImage(color: CIColor(red: 0.5, green: 0.35, blue: 0.28)).cropped(to: work)
            let skinGray = place(m.a).applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 1, y: 0, z: 0, w: 0),
                "inputBVector": CIVector(x: 1, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            ]).cropped(to: work)
            // (A kernel, not compositing: some photos carry no alpha.)
            let weighted = mulKernel?.apply(extent: work, arguments: [input, skinGray]) ?? skinGray
            let ext = CIVector(cgRect: work)
            let avgC = weighted.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: ext])
            let avgM = skinGray.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: ext])
            if let dk = divideKernel, let d = dk.apply(extent: avgC.extent, arguments: [avgC, avgM]) {
                target = d.clampedToExtent().cropped(to: work)
            }
            return [b1, b2, b3, b4, bh, tex, target]
        }
        var blurs: [CIImage]
        if let source = source {
            var key = cacheKey(s)
            let faces = key.portrait.faces
            key.portrait = PortraitSettings()
            key.portrait.faces = faces
            let id = ObjectIdentifier(source)
            keptLock.lock()
            let hit = keptBlurs.first { $0.source == id && $0.key == key && $0.work == work }?.images
            keptLock.unlock()
            if let hit = hit {
                blurs = hit
            } else {
                let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
                blurs = makeBlurs().map { img in
                    guard let cg = Renderer.shared.context.createCGImage(img, from: work, format: .RGBAh, colorSpace: space)
                    else { return img }
                    return CIImage(cgImage: cg, options: [.colorSpace: space])
                        .transformed(by: CGAffineTransform(translationX: work.minX, y: work.minY))
                }
                keptLock.lock()
                keptBlurs.removeAll { $0.source == id }
                keptBlurs.append((id, key, work, blurs))
                if keptBlurs.count > 3 { keptBlurs.removeFirst() }
                keptLock.unlock()
            }
        } else {
            blurs = makeBlurs()
        }
        let (b1, b2, b3, b4, bh, tex) = (blurs[0], blurs[1], blurs[2], blurs[3], blurs[4], blurs[5])
        let target = blurs[6].clampedToExtent()
        debugTarget = target
        // Body skin needs to know where the people are.
        var person = CIImage(color: .clear).cropped(to: e)
        if !p.toneBody.isNeutral, let png = p.personMask,
           let pm = AutoMask.image(png, id: Portrait.personMaskID, size: size) {
            person = place(pm)
        }
        func tone(_ t: SkinTone) -> CIVector {
            CIVector(x: t.temperature / 100, y: t.tint / 100, z: t.saturation / 100, w: t.lightness / 100)
        }
        let skinP = CIVector(x: p.blemishes / 100, y: p.darkCircles / 100, z: p.evenSkin / 100 * 0.9, w: p.contour / 100)
        let eyeP = CIVector(x: p.irisLeft / 100, y: p.whitesLeft / 100, z: p.teeth / 100, w: p.hair / 100)
        let eyeQ = CIVector(x: p.irisRight / 100, y: p.whitesRight / 100, z: 0, w: 0)
        // Over the whole photo (the masks are empty outside `work`, so pixels there stay as they are;
        // compositing instead would lose photos whose alpha channel is not set).
        return k.apply(extent: e, arguments: [input, b1, b2, b3, b4, bh, tex, place(m.a), place(m.b), place(m.c),
                                              person, target, skinP, eyeP, eyeQ, tone(p.toneFace), tone(p.toneBody),
                                              CIVector(x: p.toneFace.uniformity / 100, y: p.toneBody.uniformity / 100)]) ?? input
    }
}
