import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// A saved look: only the adjustments it changes, applied on top of a photo's own.
struct UserStyle: Identifiable, Equatable {
    var id: String { url.path }
    var name: String
    var url: URL
    /// Partial EditSettings as JSON (only the keys the style sets).
    var values: [String: Any]

    static func == (a: UserStyle, b: UserStyle) -> Bool { a.url == b.url && a.name == b.name }
}

/// Custom styles, kept as small JSON files in ~/Library/Application Support/Capture/Styles.
/// Capture One .costyle files can be imported (their basic tone, curve, levels, B&W and grain parts).
final class StyleStore: ObservableObject {
    static let shared = StyleStore()
    @Published private(set) var styles: [UserStyle] = []
    @Published var status = ""

    static let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Capture/Styles", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// Parts of the settings a style never touches: framing, lens and photo-specific retouching.
    static let excludedKeys: Set<String> = [
        "wbKelvin", "wbTint",
        "crop", "rotationSteps", "straighten", "flip", "keystoneV", "keystoneH", "keystoneAmount", "keystoneAspect",
        "layers", "spots", "portrait", "normalize", "hazeColor",
        "lensProfile", "profileDistortion", "profileLight", "profileTCA", "distortion", "hideDistorted",
        "lightFalloff", "sharpnessFalloff", "caEnabled", "caRed", "caBlue", "diffraction", "defringe",
    ]

    private init() { reload() }

    func reload() {
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.directory, includingPropertiesForKeys: nil)) ?? []
        var list: [UserStyle] = []
        for f in files where f.pathExtension == "capstyle" {
            guard let data = try? Data(contentsOf: f),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let values = obj["settings"] as? [String: Any] else { continue }
            let name = (obj["name"] as? String) ?? f.deletingPathExtension().lastPathComponent
            list.append(UserStyle(name: name, url: f, values: values))
        }
        styles = list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: - Settings <-> partial JSON

    static func dictionary(_ s: EditSettings) -> [String: Any] {
        guard let data = try? JSONEncoder().encode(s),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return obj
    }

    /// The keys where `s` differs from untouched settings (framing and lens left out).
    static func changes(_ s: EditSettings) -> [String: Any] {
        let mine = dictionary(s), plain = dictionary(EditSettings())
        var out: [String: Any] = [:]
        for (k, v) in mine where !excludedKeys.contains(k) {
            if let p = plain[k], NSDictionary(dictionary: [k: p]).isEqual(to: [k: v]) { continue }
            out[k] = v
        }
        return out
    }

    /// `s` with the style's values laid over it.
    static func applying(_ style: UserStyle, to s: EditSettings) -> EditSettings? {
        var d = dictionary(s)
        for (k, v) in style.values where !excludedKeys.contains(k) { d[k] = v }
        guard let data = try? JSONSerialization.data(withJSONObject: d),
              let out = try? JSONDecoder().decode(EditSettings.self, from: data) else { return nil }
        return out
    }

    // MARK: - Files

    private func fileURL(for name: String) -> URL {
        let safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        var url = Self.directory.appendingPathComponent(safe).appendingPathExtension("capstyle")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = Self.directory.appendingPathComponent("\(safe) \(n)").appendingPathExtension("capstyle")
            n += 1
        }
        return url
    }

    @discardableResult
    func save(name: String, values: [String: Any]) -> Bool {
        let obj: [String: Any] = ["name": name, "version": 1, "settings": values]
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) else { return false }
        do { try data.write(to: fileURL(for: name), options: .atomic) } catch { return false }
        reload()
        return true
    }

    func delete(_ style: UserStyle) {
        try? FileManager.default.trashItem(at: style.url, resultingItemURL: nil)
        reload()
    }

    func rename(_ style: UserStyle, to name: String) {
        let values = style.values
        try? FileManager.default.removeItem(at: style.url)
        save(name: name, values: values)
    }

    /// Imports .capstyle and Capture One .costyle files (several at once).
    func importFiles(_ urls: [URL]) {
        var ok = 0, failed = 0
        for u in urls {
            if u.pathExtension.lowercased() == "costyle", let (name, s) = Self.parseCOStyle(u) {
                let values = Self.changes(s)
                if save(name: name, values: values) { ok += 1 } else { failed += 1 }
            } else if u.pathExtension.lowercased() == "capstyle",
                      let data = try? Data(contentsOf: u),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let values = obj["settings"] as? [String: Any] {
                let name = (obj["name"] as? String) ?? u.deletingPathExtension().lastPathComponent
                if save(name: name, values: values) { ok += 1 } else { failed += 1 }
            } else {
                failed += 1
            }
        }
        status = failed == 0 ? "Imported \(ok) style\(ok == 1 ? "" : "s")."
                             : "Imported \(ok), could not read \(failed)."
    }

    // MARK: - Capture One .costyle

    /// Reads the parts of a Capture One style this app has a match for. Color Editor corrections
    /// and color balance wheels are not carried over.
    static func parseCOStyle(_ url: URL) -> (String, EditSettings)? {
        guard let data = try? Data(contentsOf: url), let doc = try? XMLDocument(data: data) else { return nil }
        var kv: [String: String] = [:]
        for node in (try? doc.nodes(forXPath: "//E")) ?? [] {
            guard let el = node as? XMLElement,
                  let k = el.attribute(forName: "K")?.stringValue,
                  let v = el.attribute(forName: "V")?.stringValue else { continue }
            kv[k] = v
        }
        guard !kv.isEmpty else { return nil }
        let name = kv["Name"].flatMap { $0.isEmpty ? nil : $0 } ?? url.deletingPathExtension().lastPathComponent
        var s = EditSettings()
        func num(_ k: String) -> Double? { kv[k].flatMap { Double($0.trimmingCharacters(in: .whitespaces)) } }
        func list(_ k: String) -> [Double]? {
            guard let v = kv[k] else { return nil }
            let parts = v.split(separator: ";").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            return parts.isEmpty ? nil : parts
        }
        func curve(_ k: String) -> [CurvePoint]? {
            guard let v = kv[k] else { return nil }
            var pts: [CurvePoint] = []
            for pair in v.split(separator: ";") {
                let xy = pair.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                if xy.count == 2 { pts.append(CurvePoint(x: min(1, max(0, xy[0])), y: min(1, max(0, xy[1])))) }
            }
            pts.sort { $0.x < $1.x }
            // Points too close together would make the curve jump.
            var clean: [CurvePoint] = []
            for p in pts where clean.last.map({ p.x - $0.x >= 0.005 }) ?? true { clean.append(p) }
            return clean.count >= 2 ? clean : nil
        }
        func clamp(_ v: Double, _ lo: Double = -100, _ hi: Double = 100) -> Double { min(hi, max(lo, v)) }

        if let v = num("Exposure") { s.exposure = clamp(v, -4, 4) }
        if let v = num("Contrast") { s.contrast = clamp(v) }
        if let v = num("Brightness") { s.brightness = clamp(v) }
        if let v = num("Saturation") { s.saturation = clamp(v) }
        // Capture One: positive Highlight / White recover (darken); positive Shadow / Black lift.
        if let v = num("HighlightRecoveryEx") ?? num("HighlightRecovery") { s.highlights = clamp(-v) }
        if let v = num("ShadowRecovery") { s.shadows = clamp(v) }
        if let v = num("WhiteRecovery") { s.whites = clamp(-v) }
        if let v = num("BlackRecovery") { s.blacks = clamp(v) }
        if let v = num("Clarity") ?? num("ClarityAmount") { s.clarity = clamp(v) }
        if let v = num("ClarityStructure") { s.structure = clamp(v) }
        if let v = num("ClarityMethod") {
            let methods: [ClarityMethod] = [.natural, .punch, .neutral, .classic]
            s.clarityMethod = methods[min(methods.count - 1, max(0, Int(v)))]
        }
        if let c = curve("GradationCurve") { s.curves.rgb = c }
        if let c = curve("GradationCurveY") { s.curves.luma = c }
        if let c = curve("GradationCurveRed") { s.curves.red = c }
        if let c = curve("GradationCurveGreen") { s.curves.green = c }
        if let c = curve("GradationCurveBlue") { s.curves.blue = c }

        // Levels: "red;green;blue;rgb" for input black / white and output black / white.
        let sh = list("Shadow"), hi = list("Highlight"), ts = list("TargetShadow"), th = list("TargetHighlight")
        func levels(_ i: Int) -> LevelsChannel {
            var ch = LevelsChannel()
            if let a = sh, a.count > i { ch.inBlack = min(0.9, max(0, a[i])) }
            if let a = hi, a.count > i { ch.inWhite = min(1, max(ch.inBlack + 0.05, a[i])) }
            if let a = ts, a.count > i { ch.outBlack = min(0.9, max(0, a[i])) }
            if let a = th, a.count > i { ch.outWhite = min(1, max(ch.outBlack + 0.05, a[i])) }
            return ch
        }
        s.levels.red = levels(0); s.levels.green = levels(1); s.levels.blue = levels(2); s.levels.rgb = levels(3)

        if let v = num("BwEnabled") { s.blackWhite.enabled = v != 0 }
        if let v = num("BwRed") { s.blackWhite.red = clamp(v) }
        if let v = num("BwYellow") { s.blackWhite.yellow = clamp(v) }
        if let v = num("BwGreen") { s.blackWhite.green = clamp(v) }
        if let v = num("BwCyan") { s.blackWhite.cyan = clamp(v) }
        if let v = num("BwBlue") { s.blackWhite.blue = clamp(v) }
        if let v = num("BwMagenta") { s.blackWhite.magenta = clamp(v) }
        if let v = num("BwLightHue") { s.blackWhite.highlightHue = v }
        if let v = num("BwLightSaturation") { s.blackWhite.highlightSaturation = clamp(v, 0, 100) }
        if let v = num("BwDarkHue") { s.blackWhite.shadowHue = v }
        if let v = num("BwDarkSaturation") { s.blackWhite.shadowSaturation = clamp(v, 0, 100) }

        if let v = num("FilmGrainAmount") { s.grainImpact = clamp(v, 0, 100) }
        if let v = num("FilmGrainGranularity") { s.grainSize = clamp(v, 0, 100) }
        if let v = num("FilmGrainType") {
            let types: [GrainType] = [.fine, .silver, .soft, .cubic, .tabular, .harsh]
            s.grainType = types[min(types.count - 1, max(0, Int(v)))]
        }
        if let v = num("VignettingAmount") { s.vignette = clamp(v * 25) }
        if let v = num("DehazeAmount") { s.dehaze = clamp(v) }
        return (name, s)
    }
}

// MARK: - Panel

/// Styles: save the current look, import Capture One styles, click one to apply it.
struct StylesSection: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var store = StyleStore.shared
    @State private var hovered: String?

    var body: some View {
        PanelSection(title: "Styles", onReset: nil) {
            HStack(spacing: 6) {
                Button { saveCurrent() } label: {
                    Label("Save Style…", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity)
                }
                .help("Save this photo's adjustments as a style (crop, lens and retouching are left out)")
                Button { importStyles() } label: {
                    Label("Import…", systemImage: "tray.and.arrow.down").frame(maxWidth: .infinity)
                }
                .help("Import Capture One styles (.costyle) or styles saved by this app")
            }
            .controlSize(.small)
            .font(.system(size: 11))
            if !store.status.isEmpty {
                Text(store.status).font(.caption2).foregroundColor(.secondary)
            }
            if store.styles.isEmpty {
                Text("No custom styles yet. Save your adjustments as a style, or import .costyle files from Capture One.")
                    .font(.caption2).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Custom Styles").font(.system(size: 11, weight: .semibold)).foregroundColor(.secondary)
                        .padding(.bottom, 3)
                    ForEach(store.styles) { st in
                        Text(st.name)
                            .font(.system(size: 12))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(hovered == st.id ? Color.white.opacity(0.12) : Color.clear)
                            .contentShape(Rectangle())
                            .onHover { hovered = $0 ? st.id : (hovered == st.id ? nil : hovered) }
                            .onTapGesture { model.applyStyle(st) }
                            .help("Click to apply")
                            .contextMenu {
                                Button("Apply") { model.applyStyle(st) }
                                Button("Rename…") { rename(st) }
                                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([st.url]) }
                                Divider()
                                Button("Delete") { store.delete(st) }
                            }
                    }
                }
                .padding(.vertical, 4)
                .background(Color(white: 0.1), in: RoundedRectangle(cornerRadius: 4))
                Text("Click a style to apply it; ⌘Z undoes. Right-click to rename or delete.")
                    .font(.caption2).foregroundColor(.secondary)
            }
        }
    }

    private func ask(_ title: String, _ initial: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = initial
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    private func saveCurrent() {
        let values = StyleStore.changes(model.settings)
        guard !values.isEmpty else {
            store.status = "This photo has no adjustments to save."
            return
        }
        guard let name = ask("Save Style", "My Style") else { return }
        store.status = store.save(name: name, values: values) ? "Saved “\(name)”." : "Could not save the style."
    }

    private func rename(_ st: UserStyle) {
        guard let name = ask("Rename Style", st.name), name != st.name else { return }
        store.rename(st, to: name)
    }

    private func importStyles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "Choose Capture One styles (.costyle)"
        var types: [UTType] = []
        if let t = UTType(filenameExtension: "costyle") { types.append(t) }
        if let t = UTType(filenameExtension: "capstyle") { types.append(t) }
        if !types.isEmpty { panel.allowedContentTypes = types }
        guard panel.runModal() == .OK else { return }
        store.importFiles(panel.urls)
    }
}
