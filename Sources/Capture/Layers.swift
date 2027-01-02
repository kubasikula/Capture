import Foundation
import CoreImage
import CoreGraphics

// MARK: - Model

/// One painted stroke of a layer mask. Points are normalized to the rotated, uncropped
/// photo (0...1, top-left origin); the radius is a fraction of the photo's long side.
struct MaskStroke: Codable, Equatable, Hashable {
    var points: [Double] = []      // x0, y0, x1, y1, ...
    var radius: Double = 0.03
    var hardness: Double = 50      // 0...100
    var flow: Double = 100         // 0...100
    var erase = false
}

enum MaskGradientKind: String, Codable { case linear, radial }

/// A gradient in a layer mask. Linear: full effect at (x0, y0), none at (x1, y1).
/// Radial: center (x0, y0), edge (x1, y1); `feather` softens the edge (0...100).
struct MaskGradient: Codable, Equatable, Hashable, Identifiable {
    var id = UUID()
    var kind: MaskGradientKind = .linear
    var x0: Double, y0: Double, x1: Double, y1: Double
    var feather: Double = 50
    var invert = false
    /// Radial only: (x1, y1) is a corner of the ellipse's bounding box instead of a point on a circle.
    var ellipse = false

    init(id: UUID = UUID(), kind: MaskGradientKind, x0: Double, y0: Double, x1: Double, y1: Double,
         feather: Double = 50, invert: Bool = false, ellipse: Bool = false) {
        self.id = id; self.kind = kind; self.x0 = x0; self.y0 = y0; self.x1 = x1; self.y1 = y1
        self.feather = feather; self.invert = invert; self.ellipse = ellipse
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        kind = (try? c.decode(MaskGradientKind.self, forKey: .kind)) ?? .linear
        x0 = try c.decode(Double.self, forKey: .x0); y0 = try c.decode(Double.self, forKey: .y0)
        x1 = try c.decode(Double.self, forKey: .x1); y1 = try c.decode(Double.self, forKey: .y1)
        feather = (try? c.decode(Double.self, forKey: .feather)) ?? 50
        invert = (try? c.decode(Bool.self, forKey: .invert)) ?? false
        ellipse = (try? c.decode(Bool.self, forKey: .ellipse)) ?? false
    }
}

/// Limits the mask to a range of brightness (0...100), with soft edges.
struct LumaRange: Codable, Equatable {
    var enabled = false
    var low: Double = 0
    var high: Double = 100
    var falloff: Double = 20
    var invert = false
}

/// The adjustments a layer applies where its mask is painted.
struct LayerAdjust: Codable, Equatable {
    var exposure: Double = 0        // EV, -4...4
    var contrast: Double = 0
    var brightness: Double = 0
    var saturation: Double = 0
    var highlights: Double = 0
    var shadows: Double = 0
    var temperature: Double = 0     // -100...100, warmer to the right
    var tint: Double = 0            // -100...100
    var clarity: Double = 0
    var dehaze: Double = 0
    var sharpness: Double = 0       // 0...100

    var isEmpty: Bool { self == LayerAdjust() }

    var asSettings: EditSettings {
        var s = EditSettings()
        s.exposure = exposure; s.contrast = contrast; s.brightness = brightness; s.saturation = saturation
        s.highlights = highlights; s.shadows = shadows; s.clarity = clarity; s.dehaze = dehaze
        s.sharpening = sharpness * 3
        return s
    }

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v(_ k: CodingKeys) -> Double { (try? c.decode(Double.self, forKey: k)) ?? 0 }
        exposure = v(.exposure); contrast = v(.contrast); brightness = v(.brightness)
        saturation = v(.saturation); highlights = v(.highlights); shadows = v(.shadows)
        temperature = v(.temperature); tint = v(.tint); clarity = v(.clarity)
        dehaze = v(.dehaze); sharpness = v(.sharpness)
    }
}

/// What a layer does where its mask is painted: adjustments, healing (copies texture from a nearby
/// spot and matches its color and brightness to the surroundings) or cloning (copies exactly).
enum LayerKind: String, Codable { case adjust, heal, clone }

struct Layer: Codable, Equatable, Identifiable {
    var id = UUID()
    var name = "Layer"
    var enabled = true
    var opacity: Double = 100
    /// The layer's own adjustments (any tool), applied where the mask is painted.
    var settings = EditSettings()
    /// Start from a full mask (the whole photo) instead of an empty one.
    var filled = false
    var invert = false
    var strokes: [MaskStroke] = []
    var gradients: [MaskGradient] = []
    var luma = LumaRange()
    /// Automatic mask (subject, background, people) as a gray PNG of the rotated, uncropped photo.
    var aiMask: Data?
    var aiInvert = false
    var kind: LayerKind = .adjust
    /// Healing / cloning: where the pixels come from, as an offset from the painted spot
    /// (normalized to the rotated, uncropped photo; nil = not chosen yet).
    var sourceDX: Double?
    var sourceDY: Double?

    var isRetouch: Bool { kind != .adjust }

    var hasMask: Bool { filled || !strokes.isEmpty || !gradients.isEmpty || aiMask != nil }

    init(name: String) { self.name = name }

    enum CodingKeys: String, CodingKey {
        case id, name, enabled, opacity, settings, adjust, filled, invert, strokes, gradients, luma, aiMask, aiInvert
        case kind, sourceDX, sourceDY
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id); try c.encode(name, forKey: .name); try c.encode(enabled, forKey: .enabled)
        try c.encode(opacity, forKey: .opacity); try c.encode(settings, forKey: .settings)
        try c.encode(filled, forKey: .filled); try c.encode(invert, forKey: .invert)
        try c.encode(strokes, forKey: .strokes); try c.encode(gradients, forKey: .gradients); try c.encode(luma, forKey: .luma)
        try c.encodeIfPresent(aiMask, forKey: .aiMask); try c.encode(aiInvert, forKey: .aiInvert)
        try c.encode(kind, forKey: .kind)
        try c.encodeIfPresent(sourceDX, forKey: .sourceDX); try c.encodeIfPresent(sourceDY, forKey: .sourceDY)
    }

    static let neutral = EditSettings()
    var hasAdjustments: Bool { settings != Layer.neutral }
    /// Does something where the mask is painted.
    var hasEffect: Bool { isRetouch ? sourceDX != nil : hasAdjustments }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        name = (try? c.decode(String.self, forKey: .name)) ?? "Layer"
        enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? true
        opacity = (try? c.decode(Double.self, forKey: .opacity)) ?? 100
        if let s = try? c.decode(EditSettings.self, forKey: .settings) {
            settings = s
        } else if let a = try? c.decode(LayerAdjust.self, forKey: .adjust) {
            // Layers saved by version 0.1.30 had a few sliders of their own.
            settings = a.asSettings
        }
        filled = (try? c.decode(Bool.self, forKey: .filled)) ?? false
        invert = (try? c.decode(Bool.self, forKey: .invert)) ?? false
        strokes = (try? c.decode([MaskStroke].self, forKey: .strokes)) ?? []
        gradients = (try? c.decode([MaskGradient].self, forKey: .gradients)) ?? []
        luma = (try? c.decode(LumaRange.self, forKey: .luma)) ?? LumaRange()
        aiMask = try? c.decode(Data.self, forKey: .aiMask)
        aiInvert = (try? c.decode(Bool.self, forKey: .aiInvert)) ?? false
        kind = (try? c.decode(LayerKind.self, forKey: .kind)) ?? .adjust
        sourceDX = try? c.decode(Double.self, forKey: .sourceDX)
        sourceDY = try? c.decode(Double.self, forKey: .sourceDY)
    }
}

// MARK: - Rendering

enum Layers {
    private static let lumaKernel = CIColorKernel(source: """
    kernel vec4 capLumaRange(__sample m, __sample s, float lo, float hi, float f, float inv) {
        vec3 c = clamp(s.rgb, 0.0, 1.0);
        float lin = dot(c, vec3(0.2126, 0.7152, 0.0722));
        float l = mix(lin * 12.92, 1.055 * pow(max(lin, 0.0), 1.0 / 2.4) - 0.055, step(0.0031308, lin));
        float a = mix(smoothstep(lo - f, lo, l), 1.0, step(lo, 0.0));
        float b = mix(1.0 - smoothstep(hi, hi + f, l), 1.0, step(1.0, hi));
        float w = a * b;
        w = mix(w, 1.0 - w, inv);
        float v = m.r * w;
        return vec4(v, v, v, 1.0);
    }
    """)

    private static let scaleKernel = CIColorKernel(source: """
    kernel vec4 capMaskScale(__sample m, float k, float inv) {
        float v = clamp(mix(m.r, 1.0 - m.r, inv), 0.0, 1.0) * k;
        return vec4(v, v, v, 1.0);
    }
    """)

    private static let overlayKernel = CIColorKernel(source: """
    kernel vec4 capMaskOverlay(__sample s, __sample m) {
        float a = clamp(m.r, 0.0, 1.0) * 0.55;
        return vec4(mix(s.rgb, vec3(1.0, 0.1, 0.1), a), s.a);
    }
    """)

    static func isNeeded(_ s: EditSettings) -> Bool {
        s.layers.contains { $0.enabled && $0.hasMask && $0.hasEffect && $0.opacity > 0 }
    }

    /// Full size of the uncropped photo the masks are drawn on, and where the crop sits in it.
    static func frame(_ s: EditSettings, _ img: CIImage) -> (size: CGSize, offset: CGPoint) {
        let e = img.extent
        let c = s.crop
        if c.isFull { return (e.size, .zero) }
        let w = e.width / CGFloat(max(0.0001, c.width))
        let h = e.height / CGFloat(max(0.0001, c.height))
        return (CGSize(width: w, height: h),
                CGPoint(x: (CGFloat(c.x) * w).rounded(), y: (CGFloat(1 - c.y - c.height) * h).rounded()))
    }

    /// Applies every layer on top of the background adjustments.
    static func apply(_ s: EditSettings, _ input: CIImage, _ ctx: RenderContext, pxScale: CGFloat = 1) -> CIImage {
        guard isNeeded(s) else { return input }
        var img = input
        let e = input.extent
        for layer in s.layers where layer.enabled && layer.hasMask && layer.hasEffect && layer.opacity > 0 {
            guard let mask = mask(layer, s, base: img) else { continue }
            let adjusted = layer.isRetouch ? retouch(layer, s, img, mask: mask) : adjust(layer.settings, background: s, img, ctx, pxScale: pxScale)
            img = adjusted.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: img,
                kCIInputMaskImageKey: mask,
            ]).cropped(to: e)
        }
        return img
    }

    /// The painted / gradient / automatic parts of a layer's mask in the uncropped frame of `size`
    /// (origin bottom-left), before luma range, invert and opacity.
    static func rawMask(_ layer: Layer, size: CGSize) -> CIImage {
        // In the uncropped frame, origin at bottom-left.
        var m = CIImage(color: CIColor(red: layer.filled ? 1 : 0, green: layer.filled ? 1 : 0, blue: layer.filled ? 1 : 0))
            .cropped(to: CGRect(origin: .zero, size: size))

        if let png = layer.aiMask, var ai = AutoMask.image(png, id: layer.id, size: size) {
            if layer.aiInvert {
                ai = ai.applyingFilter("CIColorInvert")
            }
            m = ai.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: m])
        }
        for g in layer.gradients {
            if let gi = gradient(g, size: size) {
                m = gi.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: m])
            }
        }
        if !layer.strokes.isEmpty, let painted = strokesImage(layer, size: size) {
            m = paint(painted, onto: m)
        }
        return m
    }

    /// The layer's mask over `base` (the image as it is before this layer), opacity included.
    static func mask(_ layer: Layer, _ s: EditSettings, base: CIImage, includeOpacity: Bool = true) -> CIImage? {
        let e = base.extent
        let (size, offset) = frame(s, base)
        guard size.width >= 2, size.height >= 2 else { return nil }
        var m = rawMask(layer, size: size)
        // Into the cropped photo's coordinates.
        m = m.transformed(by: CGAffineTransform(translationX: e.minX - offset.x, y: e.minY - offset.y))
            .cropped(to: e)

        if layer.luma.enabled, let k = lumaKernel {
            let l = layer.luma
            m = k.apply(extent: e, arguments: [m, base, l.low / 100, l.high / 100,
                                               max(0.002, l.falloff / 100 * 0.5), l.invert ? 1.0 : 0.0]) ?? m
        }
        if let k = scaleKernel {
            m = k.apply(extent: e, arguments: [m, includeOpacity ? layer.opacity / 100 : 1.0,
                                               layer.invert ? 1.0 : 0.0]) ?? m
        }
        return m
    }

    /// The edited photo with the selected layer's mask shown in red.
    static func overlay(_ edited: CIImage, _ layer: Layer, _ s: EditSettings) -> CIImage {
        guard let m = mask(layer, s, base: edited, includeOpacity: false), let k = overlayKernel else { return edited }
        return k.apply(extent: edited.extent, arguments: [edited, m]) ?? edited
    }

    private static func gradient(_ g: MaskGradient, size: CGSize) -> CIImage? {
        let p0 = CGPoint(x: CGFloat(g.x0) * size.width, y: CGFloat(1 - g.y0) * size.height)
        let p1 = CGPoint(x: CGFloat(g.x1) * size.width, y: CGFloat(1 - g.y1) * size.height)
        let on = CIColor(red: 1, green: 1, blue: 1), off = CIColor(red: 0, green: 0, blue: 0)
        let rect = CGRect(origin: .zero, size: size)
        switch g.kind {
        case .linear:
            return CIFilter(name: "CISmoothLinearGradient", parameters: [
                "inputPoint0": CIVector(cgPoint: p0), "inputPoint1": CIVector(cgPoint: p1),
                "inputColor0": g.invert ? off : on, "inputColor1": g.invert ? on : off,
            ])?.outputImage?.cropped(to: rect)
        case .radial:
            // A circle of radius 1000 around the origin, stretched into the ellipse.
            let rx = g.ellipse ? max(1, abs(p1.x - p0.x)) : max(1, hypot(p1.x - p0.x, p1.y - p0.y))
            let ry = g.ellipse ? max(1, abs(p1.y - p0.y)) : rx
            let unit: CGFloat = 1000
            let inner = unit * CGFloat(1 - min(0.98, g.feather / 100))
            return CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": CIVector(x: 0, y: 0), "inputRadius0": inner, "inputRadius1": unit,
                "inputColor0": g.invert ? off : on, "inputColor1": g.invert ? on : off,
            ])?.outputImage?
                .transformed(by: CGAffineTransform(scaleX: rx / unit, y: ry / unit)
                    .concatenating(CGAffineTransform(translationX: p0.x, y: p0.y)))
                .cropped(to: rect)
        }
    }

    private static let paintKernel = CIColorKernel(source: """
    kernel vec4 capMaskPaint(__sample m, __sample p) {
        float v = max(m.r, p.r) * (1.0 - p.g);
        return vec4(v, v, v, 1.0);
    }
    """)

    /// Painted strokes: red = painted amount, green = erased amount. m' = max(m, red) * (1 - green).
    private static func paint(_ painted: CIImage, onto m: CIImage) -> CIImage {
        paintKernel?.apply(extent: m.extent, arguments: [m, painted]) ?? m
    }

    private static let cache = NSCache<NSString, CIImage>()
    private static let stampCache = NSCache<NSString, CGImage>()

    /// A soft round brush tip (white center, black outside, no transparency), drawn once
    /// per size and hardness and reused for every stamp.
    private static func softTip(radius r: CGFloat, hardness: Double) -> CGImage? {
        let d = max(2, Int((r * 2).rounded(.up)))
        let key = "\(d)-\(Int(hardness))" as NSString
        if let s = stampCache.object(forKey: key) { return s }
        let gray = CGColorSpace(name: CGColorSpace.linearGray)!
        let hard = CGFloat(min(0.98, max(0, hardness / 100)))
        // Smooth falloff from the hard core to the edge.
        let locs: [CGFloat] = [0, hard, hard + (1 - hard) * 0.25, hard + (1 - hard) * 0.5, hard + (1 - hard) * 0.75, 1]
        let vals: [CGFloat] = [1, 1, 0.84, 0.5, 0.16, 0]
        var comps: [CGFloat] = []
        for v in vals { comps += [v, 1] }
        guard let c = CGContext(data: nil, width: d, height: d, bitsPerComponent: 8, bytesPerRow: 0,
                                space: gray, bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let g = CGGradient(colorSpace: gray, colorComponents: comps, locations: locs, count: locs.count) else { return nil }
        c.setFillColor(gray: 0, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: d, height: d))
        let center = CGPoint(x: CGFloat(d) / 2, y: CGFloat(d) / 2)
        c.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: CGFloat(d) / 2, options: [])
        let img = c.makeImage()
        if let img = img { stampCache.setObject(img, forKey: key) }
        return img
    }

    private final class RasterState {
        var strokes: [MaskStroke] = []
        let paint: CGContext
        let erase: CGContext
        init(paint: CGContext, erase: CGContext) { self.paint = paint; self.erase = erase }
    }
    private static var rasterStates: [String: RasterState] = [:]
    private static let rasterLock = NSLock()

    private static func drawStroke(_ st: MaskStroke, paint paintCtx: CGContext, erase eraseCtx: CGContext,
                                   w: Int, h: Int, longPx: CGFloat) {

            let r = max(1, CGFloat(st.radius) * longPx)
            var pts: [CGPoint] = []
            var i = 0
            while i + 1 < st.points.count {
                pts.append(CGPoint(x: CGFloat(st.points[i]) * CGFloat(w), y: CGFloat(1 - st.points[i + 1]) * CGFloat(h)))
                i += 2
            }
            guard let first = pts.first, let tip = softTip(radius: r, hardness: st.hardness) else { return }
            // Stamp along the path, a fifth of the radius apart.
            var stamps = [first]
            let step = max(1, r * 0.2)
            if pts.count > 1 {
                for j in 1..<pts.count {
                    let p0 = pts[j - 1], p1 = pts[j]
                    let n = max(1, Int(hypot(p1.x - p0.x, p1.y - p0.y) / step))
                    for k in 1...n {
                        let t = CGFloat(k) / CGFloat(n)
                        stamps.append(CGPoint(x: p0.x + (p1.x - p0.x) * t, y: p0.y + (p1.y - p0.y) * t))
                    }
                }
            }
            // The stroke's own shape: the brightest stamp wins (Lighten), so soft edges stay
            // soft instead of adding up to a hard line.
            let minX = stamps.map(\.x).min()! - r - 1, maxX = stamps.map(\.x).max()! + r + 1
            let minY = stamps.map(\.y).min()! - r - 1, maxY = stamps.map(\.y).max()! + r + 1
            let bx = max(0, floor(minX)), by = max(0, floor(minY))
            let bw = Int(min(CGFloat(w), ceil(maxX)) - bx), bh = Int(min(CGFloat(h), ceil(maxY)) - by)
            guard bw > 0, bh > 0 else { return }
            let gray = CGColorSpace(name: CGColorSpace.linearGray)!
            guard let scratch = CGContext(data: nil, width: bw, height: bh, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: gray, bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            scratch.setFillColor(gray: 0, alpha: 1)
            scratch.fill(CGRect(x: 0, y: 0, width: bw, height: bh))
            scratch.setBlendMode(.lighten)
            scratch.interpolationQuality = .low
            for p in stamps {
                scratch.draw(tip, in: CGRect(x: p.x - r - bx, y: p.y - r - by, width: r * 2, height: r * 2))
            }
            guard let shape = scratch.makeImage(), let provider = shape.dataProvider,
                  let inverted = CGImage(width: bw, height: bh, bitsPerComponent: 8, bitsPerPixel: 8,
                                         bytesPerRow: shape.bytesPerRow, space: gray,
                                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                         provider: provider, decode: [1, 0], shouldInterpolate: false,
                                         intent: .defaultIntent) else { return }
            // Laid on the mask with the flow: painting raises it toward the shape (Lighten),
            // erasing lowers it (Darken with the inverted shape).
            let rect = CGRect(x: bx, y: by, width: CGFloat(bw), height: CGFloat(bh))
            func lay(_ c: CGContext, _ img: CGImage, _ mode: CGBlendMode) {
                c.saveGState()
                c.setBlendMode(mode)
                c.setAlpha(CGFloat(st.flow / 100))
                c.draw(img, in: rect)
                c.restoreGState()
            }
            if st.erase {
                lay(paintCtx, inverted, .darken)
                lay(eraseCtx, shape, .lighten)
            } else {
                lay(paintCtx, shape, .lighten)
                lay(eraseCtx, inverted, .darken)
            }
    }

    /// Rasterizes the strokes in order (each paint or erase applies on top of the previous ones).
    private static func strokesImage(_ layer: Layer, size: CGSize) -> CIImage? {
        let key = "\(layer.id)-\(layer.strokes.hashValue)-\(Int(size.width))x\(Int(size.height))" as NSString
        if let hit = cache.object(forKey: key) { return hit }

        let long = max(size.width, size.height)
        let scale = min(1, 1536 / long)
        let w = max(2, Int(size.width * scale)), h = max(2, Int(size.height * scale))
        let rgb = CGColorSpace(name: CGColorSpace.linearSRGB)!
        func context() -> CGContext? {
            let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: rgb,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            c?.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
            c?.fill(CGRect(x: 0, y: 0, width: w, height: h))
            c?.interpolationQuality = .low
            return c
        }
        // `paint` holds what the strokes painted; `erase` what they erased from the rest of the
        // mask (gradients, fill). A later paint stroke clears earlier erasing.
        // The canvases are kept per layer: a new stroke is drawn on top, not the whole mask again.
        rasterLock.lock()
        defer { rasterLock.unlock() }
        let stateKey = "\(layer.id)-\(w)x\(h)"
        var state = rasterStates[stateKey]
        if let s = state, !(layer.strokes.count >= s.strokes.count && Array(layer.strokes.prefix(s.strokes.count)) == s.strokes) {
            state = nil
        }
        if state == nil {
            guard let p = context(), let e = context() else { return nil }
            state = RasterState(paint: p, erase: e)
        }
        guard let st8 = state else { return nil }
        let paintCtx = st8.paint, eraseCtx = st8.erase
        let longPx = CGFloat(max(w, h))
        for st in layer.strokes.dropFirst(st8.strokes.count) {
            drawStroke(st, paint: paintCtx, erase: eraseCtx, w: w, h: h, longPx: longPx)
        }
        st8.strokes = layer.strokes
        rasterStates[stateKey] = st8
        // Keep memory in check: only a few layers' canvases stay around.
        if rasterStates.count > 4 {
            for k in rasterStates.keys where k != stateKey { rasterStates[k] = nil; if rasterStates.count <= 4 { break } }
        }
        guard let pcg = paintCtx.makeImage(), let ecg = eraseCtx.makeImage() else { return nil }
        // Paint -> red, erase -> green.
        let p = CIImage(cgImage: pcg).applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
        ])
        let er = CIImage(cgImage: ecg).applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 1, y: 0, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
        ])
        let img = p.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: er])
            .transformed(by: CGAffineTransform(scaleX: size.width / CGFloat(w), y: size.height / CGFloat(h)))
            .cropped(to: CGRect(origin: .zero, size: size))
        cache.setObject(img, forKey: key)
        return img
    }

    /// rgb = image × weight, a = weight, where weight = 1 − mask (outside the painted spot).
    private static let weightKernel = CIColorKernel(source: """
    kernel vec4 capHealWeight(__sample s, __sample m) {
        // Anything the brush touches at all counts as the spot; only what is outside it gives color.
        float w = 1.0 - smoothstep(0.0, 0.04, m.r);
        return vec4(s.rgb * w, w);
    }
    """)

    /// Weighted blur divided by the blurred weight; where nothing outside is near, the plain blur.
    private static let normalizeKernel = CIColorKernel(source: """
    kernel vec4 capHealNormalize(__sample b, __sample plain) {
        vec3 c = b.a > 0.0005 ? b.rgb / b.a : plain.rgb;
        return vec4(c, 1.0);
    }
    """)

    private static let healKernel = CIColorKernel(source: """
    kernel vec4 capHeal(__sample src, __sample blurDst, __sample blurSrc) {
        // Texture from the source, color and brightness from the target's surroundings.
        return vec4(max(src.rgb + blurDst.rgb - blurSrc.rgb, vec3(0.0)), src.a);
    }
    """)

    /// Healing / cloning: the image moved so the source lands on the painted spot
    /// (the mask limits it later). Healing also takes the surroundings' color and brightness.
    static func retouch(_ layer: Layer, _ s: EditSettings, _ img: CIImage, mask: CIImage) -> CIImage {
        guard let dx = layer.sourceDX, let dy = layer.sourceDY else { return img }
        let e = img.extent
        let (size, _) = frame(s, img)
        // Normalized offsets are top-left based; Core Image's y goes up.
        let shift = CGAffineTransform(translationX: -CGFloat(dx) * size.width, y: CGFloat(dy) * size.height)
        let longPx = max(size.width, size.height)
        let r = layer.strokes.map(\.radius).max() ?? 0.02
        // Work only around what is painted (the mask is empty elsewhere, and the blend keeps the photo there).
        var work = e
        if layer.aiMask == nil && !layer.filled && layer.gradients.isEmpty && !layer.invert,
           let box = paintedBounds(layer) {
            let (_, offset) = frame(s, img)
            let pad = CGFloat(r) * longPx * 4
            let rect = CGRect(x: e.minX - offset.x + box.minX * size.width - pad,
                              y: e.minY - offset.y + (1 - box.maxY) * size.height - pad,
                              width: box.width * size.width + 2 * pad, height: box.height * size.height + 2 * pad)
            work = rect.intersection(e).integral
            if work.isEmpty { return img }
        }
        let src = img.clampedToExtent().transformed(by: shift).cropped(to: work)
        guard layer.kind == .heal, let k = healKernel else { return src }
        // Blur about as wide as the brush, so only fine texture comes from the source.
        let radius = max(2, CGFloat(r) * longPx)
        func blur(_ i: CIImage) -> CIImage {
            i.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius]).cropped(to: work)
        }
        // The surroundings' color, leaving out the painted spot itself (the blemish):
        // blur(image × outside) / blur(outside).
        guard let wk = weightKernel, let nk = normalizeKernel,
              let weighted = wk.apply(extent: e, arguments: [img, mask]) else { return src }
        let b = blur(weighted)
        let plain = blur(img)
        let blurDst = nk.apply(extent: work, arguments: [b, plain]) ?? plain
        // The source's own blur, taken around the source spot.
        let srcWork = work.offsetBy(dx: CGFloat(dx) * size.width, dy: -CGFloat(dy) * size.height).intersection(e)
        let blurAtSource = srcWork.isEmpty ? plain : img.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius]).cropped(to: srcWork)
        let blurSrc = blurAtSource.clampedToExtent().transformed(by: shift).cropped(to: work)
        return k.apply(extent: work, arguments: [src, blurDst, blurSrc]) ?? src
    }

    /// Bounds of the painted strokes (normalized, top-left origin), brush size included.
    static func paintedBounds(_ layer: Layer) -> CGRect? {
        var minX = 1.0, minY = 1.0, maxX = 0.0, maxY = 0.0
        for st in layer.strokes where !st.erase {
            var i = 0
            while i + 1 < st.points.count {
                minX = min(minX, st.points[i] - st.radius); maxX = max(maxX, st.points[i] + st.radius)
                minY = min(minY, st.points[i + 1] - st.radius); maxY = max(maxY, st.points[i + 1] + st.radius)
                i += 2
            }
        }
        guard maxX >= minX else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// The layer's own adjustments, applied to the whole image (the mask limits them later).
    /// White balance in a layer is relative to the Background's.
    static func adjust(_ layerSettings: EditSettings, background: EditSettings, _ input: CIImage,
                       _ ctx: RenderContext, pxScale: CGFloat) -> CIImage {
        var ls = layerSettings
        ls.layers = []
        ls.spots = []
        ls.baseCurve = .standard
        var lctx = ctx
        lctx.asShotKelvin = background.wbKelvin ?? ctx.asShotKelvin
        lctx.asShotTint = background.wbTint ?? ctx.asShotTint
        var img = Pipeline.tone(ls, input, lctx)
        img = Pipeline.local(ls, img)
        img = Detail.apply(ls, img, pxScale: pxScale)
        return img
    }
}
