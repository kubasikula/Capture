import Foundation
import SwiftUI
import ImageIO

private let supportFolder: URL = {
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    let dir = base.appendingPathComponent("Capture", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}()

private func pathKey(_ url: URL) -> String { url.standardizedFileURL.path }

// MARK: - Color tags

enum ColorTag: Int, CaseIterable, Identifiable, Codable {
    case none = 0, red, orange, yellow, green, blue, pink, purple
    var id: Int { rawValue }

    var name: String {
        switch self {
        case .none: return "None"
        case .red: return "Red"
        case .orange: return "Orange"
        case .yellow: return "Yellow"
        case .green: return "Green"
        case .blue: return "Blue"
        case .pink: return "Pink"
        case .purple: return "Purple"
        }
    }

    var color: Color {
        switch self {
        case .none: return Color.clear
        case .red: return Color(red: 0.86, green: 0.15, blue: 0.15)
        case .orange: return Color(red: 0.95, green: 0.55, blue: 0.12)
        case .yellow: return Color(red: 0.95, green: 0.85, blue: 0.2)
        case .green: return Color(red: 0.3, green: 0.78, blue: 0.3)
        case .blue: return Color(red: 0.2, green: 0.45, blue: 0.95)
        case .pink: return Color(red: 0.95, green: 0.35, blue: 0.75)
        case .purple: return Color(red: 0.55, green: 0.3, blue: 0.9)
        }
    }
}

/// Small square showing a color tag; empty outline for none.
struct ColorTagSwatch: View {
    let tag: ColorTag
    var size: CGFloat = 11

    var body: some View {
        RoundedRectangle(cornerRadius: 2)
            .fill(tag.color)
            .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color(white: tag == .none ? 0.5 : 0), lineWidth: tag == .none ? 1 : 0))
            .frame(width: size, height: size)
    }
}

// MARK: - Per-photo metadata kept by Capture

struct PhotoMeta: Codable, Equatable {
    var rating: Int = 0
    var colorTag: ColorTag = .none
    var keywords: [String] = []

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rating = (try? c.decodeIfPresent(Int.self, forKey: .rating)) ?? 0
        colorTag = (try? c.decodeIfPresent(ColorTag.self, forKey: .colorTag)) ?? .none
        keywords = (try? c.decodeIfPresent([String].self, forKey: .keywords)) ?? []
    }

    var isEmpty: Bool { rating == 0 && colorTag == .none && keywords.isEmpty }
}

/// Ratings, color tags and keywords per file. Never written into the photo itself.
final class PhotoMetaStore: ObservableObject {
    static let shared = PhotoMetaStore()
    @Published private(set) var items: [String: PhotoMeta] = [:]

    private let fileURL = supportFolder.appendingPathComponent("PhotoMeta.json")

    private init() {
        if let data = try? Data(contentsOf: fileURL),
           let dict = try? JSONDecoder().decode([String: PhotoMeta].self, from: data) {
            items = dict
        }
        // Ratings from version 0.1.4.
        let old = supportFolder.appendingPathComponent("Ratings.json")
        if let data = try? Data(contentsOf: old),
           let ratings = try? JSONDecoder().decode([String: Int].self, from: data) {
            for (k, v) in ratings where items[k] == nil {
                var m = PhotoMeta()
                m.rating = v
                items[k] = m
            }
            save()
            try? FileManager.default.removeItem(at: old)
        }
    }

    func meta(for url: URL) -> PhotoMeta { items[pathKey(url)] ?? PhotoMeta() }
    func rating(for url: URL) -> Int { meta(for: url).rating }
    func colorTag(for url: URL) -> ColorTag { meta(for: url).colorTag }

    func update(_ url: URL, _ change: (inout PhotoMeta) -> Void) {
        var m = meta(for: url)
        change(&m)
        items[pathKey(url)] = m.isEmpty ? nil : m
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}

// MARK: - Albums and folders

struct Album: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var paths: [String] = []
}

final class LibraryStore: ObservableObject {
    static let shared = LibraryStore()
    @Published var albums: [Album] = [] { didSet { save() } }
    @Published var folders: [String] = [] { didSet { save() } }

    private struct Stored: Codable {
        var albums: [Album]
        var folders: [String]
    }

    private let fileURL = supportFolder.appendingPathComponent("Library.json")
    private var loading = true

    private init() {
        if let data = try? Data(contentsOf: fileURL),
           let stored = try? JSONDecoder().decode(Stored.self, from: data) {
            albums = stored.albums
            folders = stored.folders
        }
        loading = false
    }

    private func save() {
        guard !loading else { return }
        if let data = try? JSONEncoder().encode(Stored(albums: albums, folders: folders)) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    func addFolder(_ url: URL) {
        let p = pathKey(url)
        if !folders.contains(p) { folders.append(p) }
    }

    func removeFolder(_ path: String) { folders.removeAll { $0 == path } }

    @discardableResult
    func createAlbum(named name: String) -> Album {
        let album = Album(name: name)
        albums.append(album)
        return album
    }

    func add(_ urls: [URL], to albumID: UUID) {
        guard let i = albums.firstIndex(where: { $0.id == albumID }) else { return }
        for u in urls where !albums[i].paths.contains(pathKey(u)) {
            albums[i].paths.append(pathKey(u))
        }
    }

    func remove(_ urls: [URL], from albumID: UUID) {
        guard let i = albums.firstIndex(where: { $0.id == albumID }) else { return }
        let keys = Set(urls.map(pathKey))
        albums[i].paths.removeAll { keys.contains($0) }
    }

    func rename(_ albumID: UUID, to name: String) {
        guard let i = albums.firstIndex(where: { $0.id == albumID }) else { return }
        albums[i].name = name
    }

    func delete(_ albumID: UUID) { albums.removeAll { $0.id == albumID } }

    static func photoCount(inFolder path: String) -> Int {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        let items = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil,
                                                                 options: [.skipsHiddenFiles])) ?? []
        return items.filter(ImageLoader.isSupported).count
    }
}

// MARK: - Filtering

/// What the browser shows: a folder or an album.
enum PhotoSource: Equatable {
    case folder(URL)
    case album(UUID)
}

/// Facts read from each photo's EXIF, for the filters.
struct PhotoFacts: Equatable {
    var iso: Int?
    var day: String?       // yyyy-MM-dd
    var keywords: [String] = []
}

struct FilterState: Equatable {
    var search = ""
    var colorTags: Set<ColorTag> = []
    var ratings: Set<Int> = []
    var days: Set<String> = []
    var keywords: Set<String> = []
    var isos: Set<Int> = []

    var isActive: Bool {
        !search.isEmpty || !colorTags.isEmpty || !ratings.isEmpty || !days.isEmpty || !keywords.isEmpty || !isos.isEmpty
    }
}

enum FactsReader {
    static func facts(for url: URL) -> PhotoFacts {
        var f = PhotoFacts()
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return f }
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        if let isoArr = exif[kCGImagePropertyExifISOSpeedRatings] as? [Double], let iso = isoArr.first {
            f.iso = Int(iso)
        }
        if let date = exif[kCGImagePropertyExifDateTimeOriginal] as? String, date.count >= 10 {
            // "2026:12:19 21:57:16" -> "2026-12-19"
            f.day = String(date.prefix(10)).replacingOccurrences(of: ":", with: "-")
        }
        let iptc = props[kCGImagePropertyIPTCDictionary] as? [CFString: Any] ?? [:]
        if let kw = iptc[kCGImagePropertyIPTCKeywords] as? [String] { f.keywords = kw }
        return f
    }
}
