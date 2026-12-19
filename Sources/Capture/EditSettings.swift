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

/// Every adjustment the user can make. Stored separately from the original file,
/// which is never modified.
struct EditSettings: Codable, Equatable {
    // Light
    var exposure: Double = 0        // EV, -4...4
    var brightness: Double = 0      // -100...100
    var contrast: Double = 0        // -100...100
    var highlights: Double = 0      // -100...100
    var shadows: Double = 0         // -100...100

    // White balance (relative to the camera's as-shot balance)
    var temperature: Double = 0     // -100...100
    var tint: Double = 0            // -100...100

    // Color
    var saturation: Double = 0      // -100...100
    var vibrance: Double = 0        // -100...100

    // Detail
    var sharpening: Double = 0      // 0...100
    var noiseReduction: Double = 0  // 0...100

    // Tone curve (5 points, x ascending)
    var curve: [CurvePoint] = EditSettings.defaultCurve

    // Geometry
    var rotationSteps: Int = 0      // quarter turns clockwise, 0...3
    var straighten: Double = 0      // degrees, -45...45
    var crop: NormalizedRect = .full

    static let defaultCurve: [CurvePoint] = [
        CurvePoint(x: 0, y: 0),
        CurvePoint(x: 0.25, y: 0.25),
        CurvePoint(x: 0.5, y: 0.5),
        CurvePoint(x: 0.75, y: 0.75),
        CurvePoint(x: 1, y: 1),
    ]

    var isCurveDefault: Bool { curve == EditSettings.defaultCurve }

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
