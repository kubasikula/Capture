import Foundation
import CoreGraphics

/// A point on the tone curve, both coordinates in 0...1.
struct CurvePoint: Codable, Equatable {
    var x: Double
    var y: Double
}

/// Crop rectangle in normalized coordinates (0...1) with a top-left origin,
/// relative to the image after rotation and straightening.
struct NormalizedRect: Codable, Equatable {
    var x: Double = 0
    var y: Double = 0
    var width: Double = 1
    var height: Double = 1

    static let full = NormalizedRect()

    var isFull: Bool {
        x <= 0.0001 && y <= 0.0001 && width >= 0.9999 && height >= 0.9999
    }
}

enum CurveChannel: String, CaseIterable, Identifiable, Codable {
    case rgb = "RGB"
    case luma = "Luma"
    case red = "Red"
    case green = "Green"
    case blue = "Blue"
    var id: String { rawValue }
}

/// Tone curves. Each one is a list of points with ascending x, at least two.
struct ToneCurves: Codable, Equatable {
    static let identity: [CurvePoint] = [CurvePoint(x: 0, y: 0), CurvePoint(x: 1, y: 1)]

    var rgb: [CurvePoint] = ToneCurves.identity
    var luma: [CurvePoint] = ToneCurves.identity
    var red: [CurvePoint] = ToneCurves.identity
    var green: [CurvePoint] = ToneCurves.identity
    var blue: [CurvePoint] = ToneCurves.identity

    subscript(channel: CurveChannel) -> [CurvePoint] {
        get {
            switch channel {
            case .rgb: return rgb
            case .luma: return luma
            case .red: return red
            case .green: return green
            case .blue: return blue
            }
        }
        set {
            switch channel {
            case .rgb: rgb = newValue
            case .luma: luma = newValue
            case .red: red = newValue
            case .green: green = newValue
            case .blue: blue = newValue
            }
        }
    }

    static func isIdentity(_ points: [CurvePoint]) -> Bool {
        points.allSatisfy { abs($0.x - $0.y) < 0.0005 }
    }

    var isDefault: Bool { CurveChannel.allCases.allSatisfy { ToneCurves.isIdentity(self[$0]) } }
}

/// Input/output levels for one channel, all values 0...1.
struct LevelsChannel: Codable, Equatable {
    var inBlack: Double = 0
    var inWhite: Double = 1
    var gamma: Double = 1          // midtone, 0.1...10 (1 = neutral)
    var outBlack: Double = 0
    var outWhite: Double = 1

    var isIdentity: Bool {
        inBlack == 0 && inWhite == 1 && abs(gamma - 1) < 0.0001 && outBlack == 0 && outWhite == 1
    }

    func apply(_ x: Double) -> Double {
        let range = max(0.001, inWhite - inBlack)
        var v = min(1, max(0, (x - inBlack) / range))
        if abs(gamma - 1) > 0.0001 { v = pow(v, 1 / gamma) }
        return outBlack + v * (outWhite - outBlack)
    }
}

enum LevelsTarget: String, CaseIterable, Identifiable, Codable {
    case rgb = "RGB", red = "Red", green = "Green", blue = "Blue"
    var id: String { rawValue }
}

struct Levels: Codable, Equatable {
    var rgb = LevelsChannel()
    var red = LevelsChannel()
    var green = LevelsChannel()
    var blue = LevelsChannel()

    subscript(t: LevelsTarget) -> LevelsChannel {
        get {
            switch t {
            case .rgb: return rgb
            case .red: return red
            case .green: return green
            case .blue: return blue
            }
        }
        set {
            switch t {
            case .rgb: rgb = newValue
            case .red: red = newValue
            case .green: green = newValue
            case .blue: blue = newValue
            }
        }
    }

    var isIdentity: Bool { rgb.isIdentity && red.isIdentity && green.isIdentity && blue.isIdentity }
}

enum ClarityMethod: String, CaseIterable, Identifiable, Codable {
    case natural = "Natural", punch = "Punch", neutral = "Neutral", classic = "Classic"
    var id: String { rawValue }
}

enum VignetteMethod: String, CaseIterable, Identifiable, Codable {
    case ellipticOnCrop = "Elliptic on Crop"
    case circularOnCrop = "Circular on Crop"
    case circular = "Circular"
    var id: String { rawValue }
}

/// A color stored as linear RGB, 0...1.
struct RGBColor: Codable, Equatable {
    var r: Double
    var g: Double
    var b: Double
}

// MARK: - Color tools

enum BaseCurve: String, CaseIterable, Identifiable, Codable {
    case standard = "Auto (Standard)"
    case linear = "Linear Response"
    case filmStandard = "Film Standard"
    case filmHighContrast = "Film High Contrast"
    case filmExtraShadow = "Film Extra Shadow"
    var id: String { rawValue }
}

/// Hue (-100...100 = ±30°), saturation and lightness (-100...100) changes.
struct HSLAdjust: Codable, Equatable {
    var hue: Double = 0
    var saturation: Double = 0
    var lightness: Double = 0
    var isZero: Bool { hue == 0 && saturation == 0 && lightness == 0 }
}

/// The eight fixed color ranges of the Basic color editor (index 0 = all colors).
enum ColorRange: Int, CaseIterable, Identifiable {
    case all = 0, red, orange, yellow, green, cyan, blue, purple, magenta
    var id: Int { rawValue }
    var name: String {
        ["All Colors", "Red", "Orange", "Yellow", "Green", "Cyan", "Blue", "Purple", "Magenta"][rawValue]
    }
    /// Hue center in degrees.
    var center: Double { [0, 0, 30, 60, 120, 180, 225, 270, 315][rawValue] }
    var halfWidth: Double { [180, 25, 20, 25, 40, 30, 35, 30, 30][rawValue] }
}

/// A color range of the Advanced color editor: a slice of the color wheel
/// (hue from center − halfWidth to center + halfWidth, saturation from satLow to satHigh).
struct CustomColorRange: Codable, Equatable, Identifiable {
    var id = UUID()
    var enabled = true
    var center: Double          // hue in degrees
    var halfWidth: Double = 25  // degrees
    var satLow: Double = 0.08   // 0...1, inner edge of the slice
    var satHigh: Double = 1     // 0...1, outer edge of the slice
    var smoothness: Double = 20 // 0...100, how softly the edges fade
    var pickedSaturation: Double = 0.5
    var pickedLightness: Double = 0.5
    var adjust = HSLAdjust()

    init(center: Double, saturation: Double = 0.5, lightness: Double = 0.5) {
        self.center = center
        pickedSaturation = saturation
        pickedLightness = lightness
        satLow = max(0.03, min(0.6, saturation * 0.35))
    }

    enum CodingKeys: String, CodingKey {
        case id, enabled, center, halfWidth, satLow, satHigh, smoothness, pickedSaturation, pickedLightness, adjust
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? true
        center = (try? c.decode(Double.self, forKey: .center)) ?? 0
        halfWidth = (try? c.decode(Double.self, forKey: .halfWidth)) ?? 25
        satLow = (try? c.decode(Double.self, forKey: .satLow)) ?? 0.08
        satHigh = (try? c.decode(Double.self, forKey: .satHigh)) ?? 1
        smoothness = (try? c.decode(Double.self, forKey: .smoothness)) ?? 20
        pickedSaturation = (try? c.decode(Double.self, forKey: .pickedSaturation)) ?? 0.5
        pickedLightness = (try? c.decode(Double.self, forKey: .pickedLightness)) ?? 0.5
        adjust = (try? c.decode(HSLAdjust.self, forKey: .adjust)) ?? HSLAdjust()
    }

    /// How much a color belongs to this range, 0...1.
    func weight(hue h: Double, saturation s: Double) -> Double {
        let soft = smoothness / 100
        let hueFeather = 4 + soft * 50
        let d = abs(HSL.hueDistance(h, center)) - halfWidth
        let wh: Double = d <= 0 ? 1 : (d >= hueFeather ? 0 : 0.5 + 0.5 * cos(d / hueFeather * .pi))
        guard wh > 0 else { return 0 }
        let satFeather = 0.02 + soft * 0.25
        func edge(_ x: Double) -> Double { x <= 0 ? 1 : (x >= satFeather ? 0 : 0.5 + 0.5 * cos(x / satFeather * .pi)) }
        let ws = edge(satLow - s) * edge(s - satHigh)
        return wh * ws
    }
}

struct SkinToneSettings: Codable, Equatable {
    var center: Double = 25          // hue in degrees
    var halfWidth: Double = 25
    var targetSaturation: Double = 0.45
    var targetLightness: Double = 0.6
    var adjust = HSLAdjust()
    var uniformHue: Double = 0       // 0...100
    var uniformSaturation: Double = 0
    var uniformLightness: Double = 0
    var isZero: Bool { adjust.isZero && uniformHue == 0 && uniformSaturation == 0 && uniformLightness == 0 }
}

struct ColorWheel: Codable, Equatable {
    var angle: Double = 0       // hue in degrees
    var amount: Double = 0      // 0...1
    var lightness: Double = 0   // -100...100
    var isZero: Bool { amount == 0 && lightness == 0 }
}

struct ColorBalanceSettings: Codable, Equatable {
    var master = ColorWheel()
    var shadow = ColorWheel()
    var midtone = ColorWheel()
    var highlight = ColorWheel()
    var isZero: Bool { master.isZero && shadow.isZero && midtone.isZero && highlight.isZero }
}

struct BlackWhiteSettings: Codable, Equatable {
    var enabled = false
    var red: Double = 0
    var yellow: Double = 0
    var green: Double = 0
    var cyan: Double = 0
    var blue: Double = 0
    var magenta: Double = 0
    var highlightHue: Double = 40
    var highlightSaturation: Double = 0   // 0...100
    var shadowHue: Double = 220
    var shadowSaturation: Double = 0
}

struct NormalizeSettings: Codable, Equatable {
    var source: RGBColor?
    var target: RGBColor?
    var isActive: Bool { source != nil && target != nil }
}

/// Every adjustment the user can make. Stored separately from the original file,
/// which is never modified.
struct EditSettings: Codable, Equatable {
    // White balance: absolute values, nil = as shot
    var wbKelvin: Double?
    var wbTint: Double?

    // Exposure
    var exposure: Double = 0        // EV, -4...4
    var contrast: Double = 0        // -100...100
    var brightness: Double = 0      // -100...100
    var saturation: Double = 0      // -100...100
    var vibrance: Double = 0        // -100...100

    // High dynamic range
    var highlights: Double = 0      // -100...100
    var shadows: Double = 0         // -100...100
    var whites: Double = 0          // -100...100
    var blacks: Double = 0          // -100...100

    // Levels and curves
    var levels = Levels()
    var curves = ToneCurves()

    // Clarity
    var clarityMethod: ClarityMethod = .natural
    var clarity: Double = 0         // -100...100
    var structure: Double = 0       // -100...100

    // Dehaze
    var dehaze: Double = 0          // -100...100
    var hazeColor: RGBColor?        // nil = automatic

    // Vignetting
    var vignette: Double = 0        // -100...100
    var vignetteMethod: VignetteMethod = .ellipticOnCrop

    // Color
    var baseCurve: BaseCurve = .standard
    var colorBasic: [HSLAdjust] = Array(repeating: HSLAdjust(), count: ColorRange.allCases.count)
    var colorAdvanced: [CustomColorRange] = []
    var skinTone = SkinToneSettings()
    var colorBalance = ColorBalanceSettings()
    var blackWhite = BlackWhiteSettings()
    var normalize = NormalizeSettings()

    // Detail
    var sharpening: Double = 0      // Amount, 0...1000
    var sharpenRadius: Double = 0.8 // pixels, 0.2...2.5
    var sharpenThreshold: Double = 1 // 0...10
    var haloSuppression: Double = 0 // 0...100
    var noiseReduction: Double = 0  // Luminance, 0...100
    var nrDetails: Double = 50      // 0...100, detail kept by luminance noise reduction
    var nrColor: Double = 0         // 0...100
    var nrSinglePixel: Double = 0   // 0...100, hot/dead single pixels
    var grainType: GrainType = .fine
    var grainImpact: Double = 0     // 0...100
    var grainSize: Double = 50      // granularity, 0...100
    var moireAmount: Double = 0     // 0...100
    var moirePattern: Double = 8    // 1...30, pattern size
    var spots: [Spot] = []
    var portrait = PortraitSettings()

    // Layers (local adjustments with masks), applied in order on top of everything else above.
    var layers: [Layer] = []
    // Lens profile
    var lensProfile = "auto"            // "auto" (from the photo), "none", or a profile name
    var profileDistortion: Double = 100 // 0...100 %
    var profileLight: Double = 100      // 0...100 %
    var profileTCA = true
    // Lens
    var distortion: Double = 0          // -100...100
    var hideDistorted = true
    var lightFalloff: Double = 0        // -100...100, brightens (or darkens) the corners
    var sharpnessFalloff: Double = 0    // 0...100, sharpens toward the corners
    var caEnabled = false
    var caRed: Double = 0               // -100...100, red/cyan fringes
    var caBlue: Double = 0              // -100...100, blue/yellow fringes
    var diffraction = false
    var defringe: Double = 0            // 0...100, purple fringing
    // Keystone
    var keystoneV: Double = 0           // -100...100
    var keystoneH: Double = 0           // -100...100
    var keystoneAmount: Double = 100    // 0...100
    var keystoneAspect: Double = 0      // -100...100
    var flip: FlipMode = .none

    // Geometry
    var rotationSteps: Int = 0      // quarter turns clockwise, 0...3
    var straighten: Double = 0      // degrees, -45...45
    var crop: NormalizedRect = .full

    init() {}

    /// Missing keys fall back to defaults, so edits saved by older versions still load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        wbKelvin = (try? c.decodeIfPresent(Double.self, forKey: .wbKelvin)) ?? nil
        wbTint = (try? c.decodeIfPresent(Double.self, forKey: .wbTint)) ?? nil
        exposure = v(.exposure, 0.0)
        contrast = v(.contrast, 0.0)
        brightness = v(.brightness, 0.0)
        saturation = v(.saturation, 0.0)
        vibrance = v(.vibrance, 0.0)
        highlights = v(.highlights, 0.0)
        shadows = v(.shadows, 0.0)
        whites = v(.whites, 0.0)
        blacks = v(.blacks, 0.0)
        levels = v(.levels, Levels())
        curves = v(.curves, ToneCurves())
        clarityMethod = v(.clarityMethod, ClarityMethod.natural)
        clarity = v(.clarity, 0.0)
        structure = v(.structure, 0.0)
        dehaze = v(.dehaze, 0.0)
        hazeColor = (try? c.decodeIfPresent(RGBColor.self, forKey: .hazeColor)) ?? nil
        vignette = v(.vignette, 0.0)
        vignetteMethod = v(.vignetteMethod, VignetteMethod.ellipticOnCrop)
        baseCurve = v(.baseCurve, BaseCurve.standard)
        colorBasic = v(.colorBasic, Array(repeating: HSLAdjust(), count: ColorRange.allCases.count))
        if colorBasic.count != ColorRange.allCases.count {
            colorBasic = Array(repeating: HSLAdjust(), count: ColorRange.allCases.count)
        }
        colorAdvanced = v(.colorAdvanced, [CustomColorRange]())
        skinTone = v(.skinTone, SkinToneSettings())
        colorBalance = v(.colorBalance, ColorBalanceSettings())
        blackWhite = v(.blackWhite, BlackWhiteSettings())
        normalize = v(.normalize, NormalizeSettings())
        sharpening = v(.sharpening, 0.0)
        sharpenRadius = v(.sharpenRadius, 0.8)
        sharpenThreshold = v(.sharpenThreshold, 1.0)
        haloSuppression = v(.haloSuppression, 0.0)
        noiseReduction = v(.noiseReduction, 0.0)
        nrDetails = v(.nrDetails, 50.0)
        nrColor = v(.nrColor, 0.0)
        nrSinglePixel = v(.nrSinglePixel, 0.0)
        grainType = v(.grainType, GrainType.fine)
        grainImpact = v(.grainImpact, 0.0)
        grainSize = v(.grainSize, 50.0)
        moireAmount = v(.moireAmount, 0.0)
        moirePattern = v(.moirePattern, 8.0)
        spots = v(.spots, [Spot]())
        portrait = v(.portrait, PortraitSettings())
        layers = v(.layers, [Layer]())
        lensProfile = v(.lensProfile, "auto")
        profileDistortion = v(.profileDistortion, 100.0)
        profileLight = v(.profileLight, 100.0)
        profileTCA = v(.profileTCA, true)
        distortion = v(.distortion, 0.0)
        hideDistorted = v(.hideDistorted, true)
        lightFalloff = v(.lightFalloff, 0.0)
        sharpnessFalloff = v(.sharpnessFalloff, 0.0)
        caEnabled = v(.caEnabled, false)
        caRed = v(.caRed, 0.0)
        caBlue = v(.caBlue, 0.0)
        diffraction = v(.diffraction, false)
        defringe = v(.defringe, 0.0)
        keystoneV = v(.keystoneV, 0.0)
        keystoneH = v(.keystoneH, 0.0)
        keystoneAmount = v(.keystoneAmount, 100.0)
        keystoneAspect = v(.keystoneAspect, 0.0)
        flip = v(.flip, FlipMode.none)
        rotationSteps = v(.rotationSteps, 0)
        straighten = v(.straighten, 0.0)
        crop = v(.crop, NormalizedRect.full)
    }

    /// The same settings with tonal and color edits removed but geometry kept.
    /// Used for the "Before" view.
    var geometryOnly: EditSettings {
        var s = EditSettings()
        s.rotationSteps = rotationSteps
        s.flip = flip
        s.distortion = distortion
        s.hideDistorted = hideDistorted
        s.lensProfile = lensProfile
        s.profileDistortion = profileDistortion
        s.profileTCA = profileTCA
        s.profileLight = 0
        s.keystoneV = keystoneV
        s.keystoneH = keystoneH
        s.keystoneAmount = keystoneAmount
        s.keystoneAspect = keystoneAspect
        s.straighten = straighten
        s.crop = crop
        return s
    }

    var isDefault: Bool { self == EditSettings() }
}

enum FlipMode: String, Codable, CaseIterable, Identifiable {
    case none = "None"
    case horizontal = "Horizontal"
    case vertical = "Vertical"
    var id: String { rawValue }
}

enum GrainType: String, Codable, CaseIterable, Identifiable {
    case fine = "Fine Grain"
    case soft = "Soft Grain"
    case silver = "Silver Rich"
    case cubic = "Cubic Grain"
    case tabular = "Tabular Grain"
    case harsh = "Harsh Grain"
    var id: String { rawValue }
}

/// A healed spot. Positions are normalized (top-left origin) in the rotated and straightened,
/// uncropped photo; the radius is a fraction of the photo's long side.
struct Spot: Codable, Equatable, Identifiable {
    var id = UUID()
    var x: Double
    var y: Double
    var sourceX: Double
    var sourceY: Double
    var radius: Double
}

/// Saves edit settings in Application Support, keyed by the file's path,
/// so the original photo is never touched.
enum EditStore {
    private static var folder: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Capture/Edits", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private static func key(for url: URL) -> String {
        // FNV-1a 64-bit hash of the path: stable and short.
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in url.standardizedFileURL.path.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(format: "%016llx", hash)
    }

    private static func fileURL(for url: URL) -> URL {
        folder.appendingPathComponent(key(for: url) + ".json")
    }

    static func load(for url: URL) -> EditSettings? {
        guard let data = try? Data(contentsOf: fileURL(for: url)) else { return nil }
        return try? JSONDecoder().decode(EditSettings.self, from: data)
    }

    private static var existsCache: [String: Bool] = [:]
    private static let cacheLock = NSLock()

    static func save(_ settings: EditSettings, for url: URL) {
        let target = fileURL(for: url)
        cacheLock.lock()
        existsCache[url.path] = !settings.isDefault
        cacheLock.unlock()
        if settings.isDefault {
            try? FileManager.default.removeItem(at: target)
            return
        }
        if let data = try? JSONEncoder().encode(settings) {
            try? data.write(to: target, options: .atomic)
        }
    }

    /// Cached, because the browser asks for every photo on each redraw.
    static func hasEdits(for url: URL) -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let v = existsCache[url.path] { return v }
        let v = FileManager.default.fileExists(atPath: fileURL(for: url).path)
        existsCache[url.path] = v
        return v
    }
}
