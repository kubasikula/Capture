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

/// Every adjustment the user can make. Stored separately from the original file,
/// which is never modified.
struct EditSettings: Codable, Equatable {
    // Light
    var exposure: Double = 0        // EV, -4...4
    var brightness: Double = 0      // -100...100
    var contrast: Double = 0        // -100...100
    var highlights: Double = 0      // -100...100
    var shadows: Double = 0         // -100...100
    var whites: Double = 0          // -100...100
    var blacks: Double = 0          // -100...100

    // White balance (relative to the camera's as-shot balance)
    var temperature: Double = 0     // -100...100
    var tint: Double = 0            // -100...100

    // Color
    var saturation: Double = 0      // -100...100
    var vibrance: Double = 0        // -100...100

    // Detail
    var sharpening: Double = 0      // 0...100
    var noiseReduction: Double = 0  // 0...100

    // Tone curves
    var curves = ToneCurves()

    // Geometry
    var rotationSteps: Int = 0      // quarter turns clockwise, 0...3
    var straighten: Double = 0      // degrees, -45...45
    var crop: NormalizedRect = .full

    init() {}

    /// Missing keys fall back to defaults, so edits saved by older versions still load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func d(_ key: CodingKeys) -> Double { (try? c.decodeIfPresent(Double.self, forKey: key)) ?? 0 }
        exposure = d(.exposure)
        brightness = d(.brightness)
        contrast = d(.contrast)
        highlights = d(.highlights)
        shadows = d(.shadows)
        whites = d(.whites)
        blacks = d(.blacks)
        temperature = d(.temperature)
        tint = d(.tint)
        saturation = d(.saturation)
        vibrance = d(.vibrance)
        sharpening = d(.sharpening)
        noiseReduction = d(.noiseReduction)
        curves = (try? c.decodeIfPresent(ToneCurves.self, forKey: .curves)) ?? ToneCurves()
        rotationSteps = (try? c.decodeIfPresent(Int.self, forKey: .rotationSteps)) ?? 0
        straighten = d(.straighten)
        crop = (try? c.decodeIfPresent(NormalizedRect.self, forKey: .crop)) ?? .full
    }

    /// The same settings with tonal and color edits removed but geometry kept.
    /// Used for the "Before" view.
    var geometryOnly: EditSettings {
        var s = EditSettings()
        s.rotationSteps = rotationSteps
        s.straighten = straighten
        s.crop = crop
        return s
    }

    var isDefault: Bool { self == EditSettings() }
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

    static func save(_ settings: EditSettings, for url: URL) {
        let target = fileURL(for: url)
        if settings.isDefault {
            try? FileManager.default.removeItem(at: target)
            return
        }
        if let data = try? JSONEncoder().encode(settings) {
            try? data.write(to: target, options: .atomic)
        }
    }

    static func hasEdits(for url: URL) -> Bool {
        FileManager.default.fileExists(atPath: fileURL(for: url).path)
    }
}
