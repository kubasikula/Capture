import Foundation
import SwiftUI
import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

enum PickMode: Equatable {
    case none
    case whiteBalance
    case levelsBlack
    case levelsWhite
    case colorBasic
    case colorAdvanced
    case skinTone
    case normalizeTarget
    case normalizeSource
    case spot
    case maskBrush
    case maskErase
    case maskLinear
    case maskRadial

    var isMaskTool: Bool { self == .maskBrush || self == .maskErase || self == .maskLinear || self == .maskRadial }
}

/// What a plain click-drag on the photo does.
enum CursorTool: String {
    case hand, zoom
}

/// Pixel values under the mouse pointer. Kept apart from AppModel so that
/// moving the mouse does not redraw the whole window.
final class HoverModel: ObservableObject {
    @Published var rgb: (r: Int, g: Int, b: Int)?
    var luma: Int? {
        guard let c = rgb else { return nil }
        return Int((0.2126 * Double(c.r) + 0.7152 * Double(c.g) + 0.0722 * Double(c.b)).rounded())
    }
}

enum CompareMode: String, CaseIterable, Identifiable {
    case after = "After"
    case before = "Before"
    case split = "Split"
    var id: String { rawValue }
}

final class AppModel: ObservableObject {
    // Browsing
    @Published var folder: URL?
    @Published private(set) var source: PhotoSource?
    @Published private(set) var sourceFiles: [URL] = []
    /// The photos shown in the browser: the folder or album, after filters.
    @Published var files: [URL] = []
    @Published private(set) var facts: [URL: PhotoFacts] = [:]
    @Published var filters = FilterState() { didSet { if filters != oldValue { refilter() } } }
    @Published var selected: URL?

    // Current photo
    @Published var settings = EditSettings() {
        didSet {
            guard settings != oldValue else { return }
            if !suppressHistory { recordUndo(oldValue) }
            updateLens()
            scheduleRender()
            scheduleSave()
        }
    }
    @Published private(set) var afterImage: CGImage?
    @Published private(set) var beforeImage: CGImage?
    @Published private(set) var histogram = Histogram()
    @Published private(set) var isLoading = false
    @Published private(set) var engineName = ""
    @Published private(set) var shotInfo = ShotInfo()
    @Published private(set) var pixelSize: CGSize = .zero
    @Published var errorMessage: String?

    // View state
    @Published var compareMode: CompareMode = .after { didSet { scheduleRender() } }
    @Published var cropMode = false {
        didSet {
            if cropMode && !oldValue { cropBeforeEdit = settings.crop }
            scheduleRender()
        }
    }
    private var cropBeforeEdit: NormalizedRect?

    /// Leaves crop mode and puts the crop back as it was.
    func cancelCrop() {
        if let c = cropBeforeEdit { settings.crop = c }
        cropMode = false
    }
    @Published var splitPosition: CGFloat = 0.5
    @Published var cropAspect: CropAspect = .original {
        didSet { applyCropAspect() }
    }
    @Published var pickMode: PickMode = .none { didSet { if pickMode.isMaskTool != oldValue.isMaskTool { scheduleRender() } } }
    @Published var tool: CursorTool = .hand
    @Published var selectedColorRange: ColorRange = .red
    @Published var selectedAdvancedID: UUID? { didSet { if viewColorRange { scheduleRender() } } }
    /// Advanced color editor: show only the selected range in color, the rest in gray.
    @Published var viewColorRange = false { didSet { scheduleRender() } }
    var viewedRange: CustomColorRange? {
        guard viewColorRange, let id = selectedAdvancedID else { return nil }
        return settings.colorAdvanced.first { $0.id == id }
    }
    /// Color picked as the Normalize target; kept across photos so it can be applied to others.
    @Published var normalizeTarget: RGBColor?
    @Published var levelsTarget: LevelsTarget = .rgb
    @Published var exposureWarning = false { didSet { scheduleRender() } }
    let hover = HoverModel()
    private var afterPixels: (data: Data, width: Int, height: Int, bytesPerRow: Int)?
    // Zoom: nil = fit, otherwise image pixels per screen pixel (1 = 100 %)
    @Published var zoom: CGFloat? { didSet { if zoom == nil { detail = nil } } }
    @Published var zoomCenter = CGPoint(x: 0.5, y: 0.5)
    var fitZoom: CGFloat = 0.25
    @Published private(set) var detail: (image: CGImage, region: CGRect)?
    @Published private(set) var isLoadingDetail = false
    private var lastDetailRequest: DetailRequest?
    private var detailWork: DispatchWorkItem?
    private var detailGeneration = 0
    /// Generation of the zoomed view on screen; a quick view may show even if a newer one is on its way.
    private var detailShownGeneration = 0
    private var fullImage: (url: URL, image: CIImage)?
    // Below the photo being opened, so a full-resolution decode never slows down opening.
    private let detailQueue = DispatchQueue(label: "capture.detail", qos: .utility)
    @Published var showExport = false
    @Published var exportStatus: String?
    /// 0...1 while a photo is exported, nil otherwise.
    @Published var exportProgress: Double?
    private var lastExportRenderSeconds: Double = 4
    @Published var rawEngine: RawEngine = RawEngine(rawValue: UserDefaults.standard.string(forKey: "rawEngine") ?? "") ?? .apple {
        didSet {
            UserDefaults.standard.set(rawEngine.rawValue, forKey: "rawEngine")
            clearCache()
            if let url = selected { open(url, force: true) }
            startPreviewBuilder()
        }
    }

    private var loaded: LoadedImage?
    /// Lens profile in use for the current photo and the one found from its EXIF.
    @Published private(set) var activeLens: LensCorrection?
    @Published private(set) var detectedLensName: String?
    private var lensKey = ""

    /// Works out the lens profile correction from the photo's lens, focal length and aperture.
    func updateLens() {
        let info = shotInfo
        let key = "\(settings.lensProfile)|\(info.lens ?? "")|\(info.focalLength ?? 0)|\(info.aperture ?? 0)"
        guard key != lensKey else { return }
        lensKey = key
        let detected = LensProfiles.match(info.lens)
        let entry: LensProfiles.Entry?
        switch settings.lensProfile {
        case "none": entry = nil
        case "auto": entry = detected
        default: entry = LensProfiles.entry(named: settings.lensProfile)
        }
        let lc = entry.map { LensProfiles.correction(for: $0, focal: info.focalLength, aperture: info.aperture) }
        if detectedLensName != detected?.name { detectedLensName = detected?.name }
        if activeLens != lc { activeLens = lc }
        if loaded != nil, loaded?.context.lens != lc { loaded?.context.lens = lc }
    }
    private var cache: [URL: LoadedImage] = [:]
    private var cacheOrder: [URL] = []
    private var shotInfoCache: [URL: ShotInfo] = [:]
    private var prefetching: Set<URL> = []
    private var clipboard: EditSettings?

    // Undo
    private var undoStack: [EditSettings] = []
    private var redoStack: [EditSettings] = []
    private var lastUndoPush = Date.distantPast
    private var suppressHistory = false

    // Rendering
    private let renderQueue = DispatchQueue(label: "capture.render", qos: .userInteractive)
    private let loadQueue = DispatchQueue(label: "capture.load", qos: .userInitiated, attributes: .concurrent)
    private let previewQueue = DispatchQueue(label: "capture.preview", qos: .userInteractive)
    private let prefetchQueue = DispatchQueue(label: "capture.prefetch", qos: .utility, attributes: .concurrent)
    private let exportQueue = DispatchQueue(label: "capture.export", qos: .userInitiated)
    private let generationLock = NSLock()
    private var generation = 0
    private var saveWork: DispatchWorkItem?
    private var loadToken = 0

    var hasImage: Bool { loaded != nil }
    var asShotKelvin: Double { loaded?.context.asShotKelvin ?? 5500 }
    var asShotTint: Double { loaded?.context.asShotTint ?? 0 }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var canPaste: Bool { clipboard != nil && hasImage }

    private var keyMonitor: Any?
    private var clickMonitor: Any?
    /// True after the user clicked into a text field, until they click elsewhere or press Return.
    var userIsTyping = false
    @Published var fullScreenView = false
    /// Part of the photo visible in the viewer (normalized, top-left origin). Full photo when not zoomed.
    @Published var visibleRegion = CGRect(x: 0, y: 0, width: 1, height: 1)
    /// Focus tool: 100 % view around the mouse.
    @Published var focusImage: CGImage?
    var focusActive = false
    private var focusWork: DispatchWorkItem?
    private var focusPoint: CGPoint?
    /// Spot removal brush size, as a fraction of the photo's long side.
    @Published var spotRadius: Double = 0.012
    // Layers
    /// The layer being edited; nil = Background (the normal adjustments).
    @Published var selectedLayerID: UUID? { didSet { if selectedLayerID != oldValue { scheduleRender() } } }
    @Published var showMask = false { didSet { scheduleRender() } }
    /// True while the user is painting or dragging a gradient: the mask shows in red only then.
    @Published var maskDrawing = false { didSet { if maskDrawing != oldValue { scheduleRender() } } }
    @Published var brushRadius: Double = 0.04
    @Published var brushHardness: Double = 50
    @Published var brushFlow: Double = 100
    @Published var selectedSpotID: UUID?
    /// How the current photo was opened, for the Settings panel.
    @Published var lastOpenInfo = ""
    /// How long the last redraws took while editing (shown in Settings).
    @Published var editTiming = ""
    private var timingPreview = 0.0, timingZoomQuick = 0.0, timingZoomSharp = 0.0, timingCopy = 0.0

    private func updateEditTiming() {
        var parts = [String(format: "preview %.0f ms", timingPreview * 1000)]
        if timingZoomQuick > 0 { parts.append(String(format: "zoom quick %.0f ms", timingZoomQuick * 1000)) }
        if timingZoomSharp > 0 { parts.append(String(format: "zoom sharp %.0f ms", timingZoomSharp * 1000)) }
        if timingCopy > 0 { parts.append(String(format: "zoom copy %.1f s", timingCopy)) }
        editTiming = "Last redraw: " + parts.joined(separator: ", ")
    }
    @Published var isUpgrading = false
    @Published var caStatus = ""
    private var openStarted = Date()
    /// The photo whose adjustments `settings` holds.
    private var settingsURL: URL?
    private var openTiming = ""
    private func openStartedAt(_ token: Int) -> Date {
        var d = Date()
        DispatchQueue.main.sync { d = self.openStarted }
        return d
    }
    private var renderedSaveWork: DispatchWorkItem?
    /// Background preview building for the whole folder.
    @Published var buildDone = 0
    @Published var buildTotal = 0
    private var buildGeneration = 0
    private let buildQueue = DispatchQueue(label: "capture.build", qos: .utility)
    private var enteredFullScreenForView = false

    init() {
        // Typing mode is on only after a click that lands in a text field.
        // A click anywhere else ends it and takes focus away from any text field,
        // so single-key shortcuts (W, Z, H, F, 0–5) keep working.
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown]) { [weak self] event in
            guard let self = self else { return event }
            if event.type == .leftMouseDown {
                let inText = Self.isTextField(at: event)
                self.userIsTyping = inText
                if !inText, let window = event.window {
                    DispatchQueue.main.async {
                        if let tv = window.firstResponder as? NSTextView, tv.isFieldEditor {
                            window.makeFirstResponder(nil)
                        }
                    }
                }
            } else if event.keyCode == 36 || event.keyCode == 53 { // Return, Esc
                DispatchQueue.main.async { self.userIsTyping = false }
            }
            return event
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self = self else { return event }
            if event.keyCode == 49 { return self.handleSpace(event) ? nil : event }
            guard event.type == .keyDown else { return event }
            return self.handleShortcut(event) ? nil : event
        }
        // Start where the user left off: the last album or folder, on the last photo.
        let d = UserDefaults.standard
        let lastPhoto = d.string(forKey: "lastPhoto").map { URL(fileURLWithPath: $0) }
            .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        if let idString = d.string(forKey: "lastAlbum"), let id = UUID(uuidString: idString),
           let album = LibraryStore.shared.albums.first(where: { $0.id == id }) {
            openAlbum(album, select: lastPhoto.flatMap { album.paths.contains($0.path) ? $0 : nil })
        } else if let path = d.string(forKey: "lastFolder") {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            if FileManager.default.fileExists(atPath: url.path) {
                let inFolder = lastPhoto.flatMap {
                    $0.deletingLastPathComponent().standardizedFileURL.path == url.standardizedFileURL.path ? $0 : nil
                }
                setFolder(url, select: inFolder)
            }
        }
    }

    // MARK: - Single-key shortcuts

    private static func isTextField(at event: NSEvent) -> Bool {
        guard let window = event.window, let content = window.contentView else { return false }
        var view = content.hitTest(event.locationInWindow)
        while let v = view {
            if let tf = v as? NSTextField { return tf.isEditable }
            if let tv = v as? NSTextView { return tv.isEditable }
            view = v.superview
        }
        return false
    }

    /// Physical number-row keys, so ratings work on any keyboard layout (e.g. Czech, where they type ě š č…).
    private static let digitKeyCodes: [UInt16: Int] = [29: 0, 18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 82: 0, 83: 1, 84: 2, 85: 3, 86: 4, 87: 5]

    /// Space held down: the zoomed photo can be dragged around (like the hand tool).
    @Published var spaceHeld = false

    private func handleSpace(_ event: NSEvent) -> Bool {
        if event.type == .keyUp {
            guard spaceHeld else { return false }
            spaceHeld = false
            NSCursor.pop()
            return true
        }
        guard NSApp.modalWindow == nil, event.window?.attachedSheet == nil else { return false }
        if userIsTyping, let tv = event.window?.firstResponder as? NSTextView, tv.isFieldEditor { return false }
        guard zoom != nil else { return false }
        if !spaceHeld {
            spaceHeld = true
            NSCursor.openHand.push()
        }
        return true   // also swallows key repeats
    }

    /// Returns true when the key was used as a shortcut.
    private func handleShortcut(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control])
        guard NSApp.modalWindow == nil, event.window?.isSheet != true, event.window?.attachedSheet == nil else { return false }
        if userIsTyping, let tv = event.window?.firstResponder as? NSTextView, tv.isFieldEditor { return false }
        // ⌘1 / ⌘2: exposure −/+ 0.1 EV (physical keys, so it works on any keyboard layout).
        if mods == [.command], !event.modifierFlags.contains(.shift), event.keyCode == 18 || event.keyCode == 19 {
            guard hasImage else { return true }
            let step = event.keyCode == 18 ? -0.1 : 0.1
            settings.exposure = min(4, max(-4, ((settings.exposure + step) * 100).rounded() / 100))
            return true
        }
        guard mods.isEmpty else { return false }
        // Arrow keys: previous / next photo in the browser.
        switch event.keyCode {
        case 123, 126: selectNext(-1); return true  // left, up
        case 124, 125: selectNext(1); return true   // right, down
        default: break
        }
        guard !event.isARepeat || event.keyCode == 53 else { return false }
        let chars = (event.charactersIgnoringModifiers ?? "").lowercased()
        if event.keyCode == 36 || event.keyCode == 76 { // Return, Enter: confirm the crop
            if cropMode { cropMode = false; return true }
            return false
        }
        if event.keyCode == 53 { // Esc
            if cropMode { cancelCrop(); return true }
            if fullScreenView { setFullScreenView(false); return true }
            if pickMode != .none { pickMode = .none; return true }
            return false
        }
        if event.modifierFlags.contains(.shift) { return false }
        switch chars {
        case "w":
            pickMode = pickMode == .whiteBalance ? .none : .whiteBalance
        case "z":
            pickMode = .none
            tool = .zoom
        case "h":
            pickMode = .none
            tool = .hand
        case "f":
            setFullScreenView(!fullScreenView)
        case "b":
            guard selected != nil else { return false }
            chooseMaskTool(.maskBrush)
        case "e":
            guard selected != nil else { return false }
            chooseMaskTool(.maskErase)
        case "l":
            guard selected != nil else { return false }
            chooseMaskTool(.maskLinear)
        case "t":
            guard selected != nil else { return false }
            chooseMaskTool(.maskRadial)
        case "m":
            guard selected != nil else { return false }
            showMask.toggle()
        case "c":
            guard selected != nil else { return false }
            pickMode = .none
            cropMode.toggle()
        case "q":
            guard selected != nil else { return false }
            addRetouchLayer(.heal)
        case "s":
            guard selected != nil else { return false }
            addRetouchLayer(.clone)
        default:
            let n = Self.digitKeyCodes[event.keyCode] ?? Int(chars)
            guard let n = n, (0...5).contains(n), selected != nil else { return false }
            setRating(n)
        }
        if let w = event.window, let tv = w.firstResponder as? NSTextView, tv.isFieldEditor {
            w.makeFirstResponder(nil)
        }
        return true
    }

    /// Shows only the photo, filling the screen (F). Esc or F again returns.
    func setFullScreenView(_ on: Bool) {
        guard on != fullScreenView else { return }
        fullScreenView = on
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        window.toolbar?.isVisible = !on
        let isFull = window.styleMask.contains(.fullScreen)
        if on && !isFull {
            enteredFullScreenForView = true
            window.toggleFullScreen(nil)
        } else if !on && isFull && enteredFullScreenForView {
            enteredFullScreenForView = false
            window.toggleFullScreen(nil)
        }
    }

    // MARK: - Opening

    func showOpenPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = "Choose a whole folder, or select only the photos you want (⌘-click, Shift-click)"
        panel.prompt = "Import"
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        importChosen(panel.urls)
    }

    /// Import Photos…: only the photos picked one by one.
    func showImportPhotosPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedFileTypes = Array(ImageLoader.rawExtensions.union(ImageLoader.bitmapExtensions))
        panel.message = "Select the photos to import (⌘-click to pick several, ⌘A for all)"
        panel.prompt = "Import"
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        importChosen(panel.urls)
    }

    /// A folder opens as a folder. Chosen photos go into a new album of their own, so the
    /// browser shows just them and not everything else in their folder.
    private func importChosen(_ urls: [URL]) {
        var folders: [URL] = [], photos: [URL] = []
        for url in urls {
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
            if isDir.boolValue { folders.append(url) } else if ImageLoader.isSupported(url) { photos.append(url) }
        }
        if photos.isEmpty {
            for f in folders.dropFirst() { LibraryStore.shared.addFolder(f) }
            if let f = folders.first { setFolder(f, select: nil) }
            return
        }
        let df = DateFormatter()
        df.dateFormat = "d.M.yyyy HH:mm"
        let base = photos[0].deletingLastPathComponent().lastPathComponent
        let album = LibraryStore.shared.createAlbum(named: "\(base) – \(df.string(from: Date()))")
        LibraryStore.shared.add(photos, to: album.id)
        if let a = LibraryStore.shared.albums.first(where: { $0.id == album.id }) {
            openAlbum(a, select: photos.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }.first)
        }
    }

    func setFolder(_ url: URL, select file: URL?) {
        folder = url
        source = .folder(url)
        UserDefaults.standard.set(url.path, forKey: "lastFolder")
        UserDefaults.standard.removeObject(forKey: "lastAlbum")
        LibraryStore.shared.addFolder(url)
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        setSourceFiles(contents.filter(ImageLoader.isSupported), select: file)
    }

    func openAlbum(_ album: Album, select file: URL? = nil) {
        folder = nil
        source = .album(album.id)
        UserDefaults.standard.set(album.id.uuidString, forKey: "lastAlbum")
        let urls = album.paths.map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        setSourceFiles(urls, select: file)
    }

    private func setSourceFiles(_ urls: [URL], select file: URL?) {
        sourceFiles = urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        filters = FilterState()
        refilter()
        loadFacts(for: sourceFiles)
        if let file = file {
            open(file)
        } else if let sel = selected, files.contains(sel) {
            // keep the current photo
        } else if let first = files.first {
            open(first)
        } else {
            selected = nil
            clearImage()
        }
        startPreviewBuilder()
    }

    /// Decodes every photo of the folder in the background and keeps its preview on disk,
    /// so later each photo opens almost instantly. Pauses while the user's photo is loading.
    func startPreviewBuilder() {
        buildGeneration += 1
        let gen = buildGeneration
        let engine = rawEngine
        var urls = files
        if let sel = selected, let i = urls.firstIndex(of: sel) {
            // Nearest to the current photo first.
            urls = urls.indices.sorted { abs($0 - i) < abs($1 - i) || (abs($0 - i) == abs($1 - i) && $0 > $1) }.map { urls[$0] }
        }
        buildTotal = 0
        buildDone = 0
        buildQueue.async { [weak self] in
            // Only photos without a saved preview need work; nothing to show if all are ready.
            let todo = urls.filter { !ProxyCache.contains($0, preferred: engine) }
            DispatchQueue.main.async {
                guard let self = self, self.buildGeneration == gen else { return }
                self.buildTotal = todo.count
            }
            for url in todo {
                var skip = false
                while true {
                    var stop = false, busy = false
                    DispatchQueue.main.sync {
                        guard let self = self else { stop = true; return }
                        stop = self.buildGeneration != gen || self.rawEngine != engine
                        busy = self.isLoading || self.isUpgrading || self.isLoadingDetail
                        skip = self.cache[url] != nil
                    }
                    if stop { return }
                    if !busy { break }
                    Thread.sleep(forTimeInterval: 0.3)
                }
                if !skip && !ProxyCache.contains(url, preferred: engine) {
                    autoreleasepool {
                        _ = try? ImageLoader.load(url: url, preferred: engine, storeNow: true)
                    }
                }
                DispatchQueue.main.async {
                    guard let self = self, self.buildGeneration == gen else { return }
                    self.buildDone += 1
                }
            }
        }
    }

    /// Applies the filters to the current folder or album.
    func refilter() {
        let meta = PhotoMetaStore.shared
        let f = filters
        let search = f.search.trimmingCharacters(in: .whitespaces).lowercased()
        files = sourceFiles.filter { url in
            if !search.isEmpty {
                let facts = self.facts[url]
                let words = meta.meta(for: url).keywords + (facts?.keywords ?? [])
                let hit = url.lastPathComponent.lowercased().contains(search)
                    || words.contains { $0.lowercased().contains(search) }
                if !hit { return false }
            }
            let m = meta.meta(for: url)
            if !f.colorTags.isEmpty && !f.colorTags.contains(m.colorTag) { return false }
            if !f.ratings.isEmpty && !f.ratings.contains(m.rating) { return false }
            let facts = self.facts[url]
            if !f.isos.isEmpty && !(facts?.iso.map { f.isos.contains($0) } ?? false) { return false }
            if !f.days.isEmpty && !(facts?.day.map { f.days.contains($0) } ?? false) { return false }
            if !f.keywords.isEmpty {
                let words = Set(m.keywords + (facts?.keywords ?? []))
                if words.isDisjoint(with: f.keywords) { return false }
            }
            return true
        }
    }

    private func loadFacts(for urls: [URL]) {
        let missing = urls.filter { facts[$0] == nil }
        guard !missing.isEmpty else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var found: [URL: PhotoFacts] = [:]
            for u in missing { found[u] = FactsReader.facts(for: u) }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.facts.merge(found) { a, _ in a }
                if self.filters.isActive { self.refilter() }
            }
        }
    }

    func open(_ url: URL, force: Bool = false) {
        if !force && url == selected && loaded != nil { return }
        flushSave()
        selected = url
        UserDefaults.standard.set(url.path, forKey: "lastPhoto")
        errorMessage = nil
        cropMode = false
        loaded = nil
        detail = nil
        fullImage = nil
        detailQueue.async { [weak self] in self?.detailCopy = nil }
        quickLock.lock(); quickCopy = nil; quickLock.unlock()
        loadToken += 1
        let token = loadToken
        setLiveToken(token)
        // A full-resolution decode for the previous photo (Focus, 100 %) is no longer needed.
        LibRawDecoder.cancelFullDecodes()
        // Show this photo's adjustments right away, before its preview has finished loading.
        undoStack.removeAll()
        redoStack.removeAll()
        suppressHistory = true
        settings = EditStore.load(for: url) ?? EditSettings()
        suppressHistory = false
        settingsURL = url
        saveWork?.cancel()
        openStarted = Date()
        openTiming = "via background preparation"
        focusImage = nil
        focusPoint = nil
        selectedLayerID = nil
        caStatus = ""

        if let cached = cache[url] {
            isLoading = false
            apply(cached, shotInfo: shotInfoCache[url] ?? ShotInfo())
            prefetchNeighbors()
            return
        }

        isLoading = true
        // 1. Show the JPEG embedded in the file right away.
        previewQueue.async { [weak self] in
            guard let self = self, self.isCurrentLoad(token) else { return }
            // The last edited view of this photo if there is one, else the camera's JPEG.
            let preview = RenderedCache.load(url) ?? ImageLoader.embeddedPreview(for: url)
            DispatchQueue.main.async {
                guard token == self.loadToken, self.isLoading, let preview = preview else { return }
                self.afterImage = preview
                self.beforeImage = nil
                self.detail = nil
            }
            let hist = preview.map { Renderer.shared.histogram(of: $0) }
            let info = ImageLoader.shotInfo(for: url)
            DispatchQueue.main.async {
                guard token == self.loadToken else { return }
                self.shotInfoCache[url] = info
                self.shotInfo = info
                self.updateLens()
                if self.isLoading, preview != nil { self.histogram = hist ?? Histogram() }
            }
        }
        // 2. Decode the RAW at preview size, unless a background prefetch is already doing it.
        let engine = rawEngine
        loadQueue.async { [weak self] in
            guard let self = self, self.isCurrentLoad(token) else { return }
            let waited = Date().timeIntervalSince(self.openStartedAt(token))
            let t0 = Date()
            // Draft mode measured slower than normal decoding at preview size, so it is not used.
            // Photos the user skipped past (arrow keys) stop decoding instead of holding up the next one.
            let result = Result { try ImageLoader.load(url: url, preferred: engine, user: true,
                                                       cancel: { [weak self] in self?.isStale(token) ?? true }) }
            let took = Date().timeIntervalSince(t0)
            DispatchQueue.main.async {
                guard token == self.loadToken else {
                    if case .success(let image) = result, !image.isDraft { self.store(image) }
                    return
                }
                let detail = (try? result.get())?.timing ?? ""
                self.openTiming = String(format: "queue %.1f s, load %.1f s", waited, took)
                    + (detail.isEmpty ? "" : "\n" + detail)
                    + (self.isLoadingDetail ? "\nfull-resolution decode was running" : "")
                if case .success(let image) = result, !image.isDraft { self.store(image) }
                guard token == self.loadToken else { return }
                self.isLoading = false
                switch result {
                case .success(let image):
                    self.apply(image, shotInfo: self.shotInfoCache[url] ?? self.shotInfo)
                    if image.isDraft { self.upgradeDraft(url, engine: engine) } else { self.prefetchNeighbors() }
                case .failure(let error):
                    self.clearImage()
                    self.errorMessage = "Could not open \(url.lastPathComponent).\n\(error.localizedDescription)"
                }
            }
        }
    }

    private let liveLock = NSLock()
    private var liveToken = 0
    private func setLiveToken(_ t: Int) { liveLock.lock(); liveToken = t; liveLock.unlock() }
    /// Thread-safe: has the user moved on from the photo opened with `token`?
    private func isStale(_ t: Int) -> Bool { liveLock.lock(); defer { liveLock.unlock() }; return liveToken != t }

    private func isCurrentLoad(_ token: Int) -> Bool {
        var current = 0
        DispatchQueue.main.sync { current = self.loadToken }
        return current == token
    }

    private func apply(_ image: LoadedImage, shotInfo info: ShotInfo) {
        let secs = Date().timeIntervalSince(openStarted)
        lastOpenInfo = String(format: "%@ in %.1f s (%@)\n%@",
                              image.fromCache ? "Opened from saved preview" : (image.isDraft ? "Quick RAW preview" : "Decoded RAW"),
                              secs, image.engine, openTiming) + "\n" + SystemInfo.memoryText()
        loaded = image
        lensKey = ""
        engineName = image.engine
        pixelSize = image.pixelSize
        shotInfo = info
        if settingsURL != image.url {
            undoStack.removeAll()
            redoStack.removeAll()
            suppressHistory = true
            settings = EditStore.load(for: image.url) ?? EditSettings()
            suppressHistory = false
            settingsURL = image.url
            saveWork?.cancel()
        }
        // Otherwise keep the settings shown since open(), including edits made while loading.
        updateLens()
        scheduleRender()
    }

    /// Replaces a quick draft preview with the full-quality one, keeping edits and undo.
    private func upgradeDraft(_ url: URL, engine: RawEngine) {
        DispatchQueue.main.async { self.isUpgrading = true }
        loadQueue.async { [weak self] in
            let image = try? ImageLoader.load(url: url, preferred: engine, storeNow: true)
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isUpgrading = false
                if let image = image, !image.isDraft, engine == self.rawEngine {
                    self.store(image)
                    if self.selected == url, self.loaded?.isDraft == true {
                        self.loaded = image
                        self.lensKey = ""
                        self.updateLens()
                        self.scheduleRender()
                    }
                }
                if self.selected == url { self.prefetchNeighbors() }
            }
        }
    }

    // MARK: - Cache and prefetch

    private func store(_ image: LoadedImage) {
        cache[image.url] = image
        cacheOrder.removeAll { $0 == image.url }
        cacheOrder.append(image.url)
        while cacheOrder.count > 7 {
            let old = cacheOrder.removeFirst()
            if old != selected { cache[old] = nil } else { cacheOrder.append(old) }
        }
    }

    private func clearCache() {
        cache.removeAll()
        cacheOrder.removeAll()
    }

    /// Decodes the next and previous photos in the background so switching is instant.
    private func prefetchNeighbors() {
        guard let sel = selected, let i = files.firstIndex(of: sel) else { return }
        let candidates = [i + 1, i - 1].filter { files.indices.contains($0) }.map { files[$0] }
        let engine = rawEngine
        for url in candidates where cache[url] == nil && !prefetching.contains(url) {
            prefetching.insert(url)
            prefetchQueue.async { [weak self] in
                guard let self = self else { return }
                // Skip if the user has moved far away in the meantime.
                var wanted = false
                DispatchQueue.main.sync {
                    if let s = self.selected, let a = self.files.firstIndex(of: s), let b = self.files.firstIndex(of: url) {
                        wanted = abs(a - b) <= 1 && engine == self.rawEngine && self.loaded != nil
                    }
                }
                let image = wanted ? (try? ImageLoader.load(url: url, preferred: engine)) : nil
                let info = wanted ? ImageLoader.shotInfo(for: url) : nil
                DispatchQueue.main.async {
                    self.prefetching.remove(url)
                    if let image = image, engine == self.rawEngine {
                        self.store(image)
                        if let info = info { self.shotInfoCache[url] = info }
                    }
                    // The user opened this photo while it was being prefetched.
                    if self.selected == url && self.loaded == nil {
                        if let image = image, engine == self.rawEngine {
                            self.isLoading = false
                            self.apply(image, shotInfo: self.shotInfoCache[url] ?? self.shotInfo)
                            self.prefetchNeighbors()
                        } else {
                            self.open(url, force: true)
                        }
                    }
                }
            }
        }
    }

    private func clearImage() {
        loaded = nil
        afterImage = nil
        beforeImage = nil
        histogram = Histogram()
        engineName = ""
        shotInfo = ShotInfo()
        pixelSize = .zero
    }

    func selectNext(_ delta: Int) {
        guard !files.isEmpty else { return }
        let index = selected.flatMap { files.firstIndex(of: $0) } ?? -1
        let next = min(max(0, index + delta), files.count - 1)
        open(files[next])
    }

    // MARK: - Editing helpers

    func resetAll() { settings = EditSettings() }

    func resetTone() {
        var s = EditSettings()
        s.rotationSteps = settings.rotationSteps
        s.straighten = settings.straighten
        s.crop = settings.crop
        s.portrait.faces = settings.portrait.faces  // faces belong to this photo
        s.portrait.personMask = settings.portrait.personMask
        settings = s
        detectFacesIfNeeded()
    }

    func resetGeometry() {
        var s = settings
        s.rotationSteps = 0
        s.straighten = 0
        s.crop = .full
        settings = s
    }

    func rotate(clockwise: Bool) {
        var s = settings
        s.rotationSteps = ((s.rotationSteps + (clockwise ? 1 : 3)) % 4)
        // A crop no longer matches after a quarter turn; swap it to follow the image.
        let c = s.crop
        if !c.isFull {
            s.crop = clockwise
                ? NormalizedRect(x: 1 - c.y - c.height, y: c.x, width: c.height, height: c.width)
                : NormalizedRect(x: c.y, y: 1 - c.x - c.width, width: c.height, height: c.width)
        }
        settings = s
    }

    /// Fits the current crop to the chosen aspect ratio.
    func applyCropAspect() {
        guard let p = loaded?.proxy else { return }
        var s = settings
        s.crop = .full
        let geo = Pipeline.rotatedAndStraightened(s, p, lens: loaded?.context.lens).extent.size
        guard let ratio = cropAspect.ratio(imageSize: geo) else { return }
        let rn = CropMath.normalizedRatio(ratio, imageSize: geo)
        settings.crop = CropMath.fit(ratio: rn, inside: settings.crop)
    }

    func copySettings() { clipboard = settings }

    /// Lays a custom style over this photo's adjustments (one undo step).
    func applyStyle(_ style: UserStyle) {
        guard hasImage, let s = StyleStore.applying(style, to: settings) else { return }
        settings = s
    }

    /// Pastes tone and color, keeping this photo's own crop and rotation.
    func pasteSettings() {
        guard var s = clipboard else { return }
        s.rotationSteps = settings.rotationSteps
        s.straighten = settings.straighten
        s.crop = settings.crop
        settings = s
    }

    // MARK: - Undo

    private func recordUndo(_ previous: EditSettings) {
        let now = Date()
        if now.timeIntervalSince(lastUndoPush) > 0.6 {
            undoStack.append(previous)
            if undoStack.count > 200 { undoStack.removeFirst() }
            redoStack.removeAll()
        }
        lastUndoPush = now
    }

    func undo() {
        guard let prev = undoStack.popLast() else { return }
        redoStack.append(settings)
        suppressHistory = true
        settings = prev
        suppressHistory = false
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(settings)
        suppressHistory = true
        settings = next
        suppressHistory = false
    }

    // MARK: - Saving edits

    private func scheduleSave() {
        guard let url = selected, settingsURL == url else { return }
        saveWork?.cancel()
        let s = settings
        let work = DispatchWorkItem { EditStore.save(s, for: url) }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    func flushSave() {
        guard let work = saveWork else { return }
        work.cancel()
        saveWork = nil
        if let url = selected, settingsURL == url { EditStore.save(settings, for: url) }
    }

    // MARK: - Rendering

    private func nextGeneration() -> Int {
        generationLock.lock(); defer { generationLock.unlock() }
        generation += 1
        return generation
    }

    private func isCurrent(_ g: Int) -> Bool {
        generationLock.lock(); defer { generationLock.unlock() }
        return g == generation
    }

    func scheduleRender() {
        guard let loaded = loaded else { return }
        let proxy = loaded.proxy
        let ctx = loaded.context
        let g = nextGeneration()
        var s = settings
        if cropMode { s.crop = .full }
        let needsBefore = compareMode != .after && !cropMode
        let warn = exposureWarning
        let rangeView = viewedRange
        let maskLayer = (showMask || maskDrawing) ? selectedLayer : nil
        if zoom != nil, lastDetailRequest != nil { requestDetail(lastDetailRequest, quick: true) }
        renderQueue.async { [weak self] in
            guard let self = self, self.isCurrent(g) else { return }
            let started = Date()
            let renderer = Renderer.shared
            let edited = Pipeline.apply(s, to: proxy, context: ctx)
            let clean = renderer.renderForDisplay(edited)
            var after = warn ? renderer.renderForDisplay(Pipeline.exposureWarning(edited)) : clean
            if let r = rangeView { after = renderer.renderForDisplay(ColorCube.rangeView(r, edited)) }
            if let layer = maskLayer { after = renderer.renderForDisplay(Layers.overlay(edited, layer, s)) }
            var before: CGImage?
            if needsBefore {
                before = renderer.renderForDisplay(Pipeline.apply(s.geometryOnly, to: proxy, context: ctx))
            }
            let hist = clean.map { renderer.histogram(of: $0) } ?? Histogram()
            let pixels = clean.flatMap { cg -> (Data, Int, Int, Int)? in
                guard let d = cg.dataProvider?.data as Data? else { return nil }
                return (d, cg.width, cg.height, cg.bytesPerRow)
            }
            let took = Date().timeIntervalSince(started)
            DispatchQueue.main.async {
                self.timingPreview = took
                self.updateEditTiming()
                guard self.isCurrent(g) else { return }
                self.afterImage = after
                self.beforeImage = before
                self.histogram = hist
                if let clean = clean, let url = self.selected { self.saveRendered(clean, for: url) }
                self.afterPixels = pixels.map { (data: $0.0, width: $0.1, height: $0.2, bytesPerRow: $0.3) }
            }
        }
    }

    /// Keeps the latest edited view on disk so the photo appears instantly next time.
    private func saveRendered(_ image: CGImage, for url: URL) {
        renderedSaveWork?.cancel()
        let work = DispatchWorkItem { RenderedCache.save(image, for: url) }
        renderedSaveWork = work
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    /// Measures the chromatic aberration of this photo and sets the corrections.
    func autoChromatic() {
        guard let loaded = loaded else { return }
        caStatus = "Analyzing…"
        let source = fullImage?.url == loaded.url ? fullImage!.image : loaded.proxy
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = ChromaticAnalyzer.analyze(source)
            DispatchQueue.main.async {
                guard let self = self, self.loaded?.url == loaded.url else { return }
                if let r = result {
                    var s = self.settings
                    s.caEnabled = true
                    s.caRed = r.red
                    s.caBlue = r.blue
                    self.settings = s
                    self.caStatus = String(format: "Auto: red %+.1f, blue %+.1f", r.red, r.blue)
                } else {
                    self.caStatus = "Not enough sharp edges to measure"
                }
            }
        }
    }

    // MARK: - Focus (100 % loupe)

    func setFocusPoint(_ p: CGPoint?) {
        guard focusActive, let p = p, p.x >= 0, p.y >= 0, p.x <= 1, p.y <= 1 else { return }
        focusPoint = p
        focusWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.renderFocus() }
        focusWork = work
        // The first focus view of a photo needs the slow full-resolution decode:
        // start it only once the pointer rests, not while just passing over the photo.
        let ready = fullImage?.url != nil && fullImage?.url == loaded?.url
        DispatchQueue.main.asyncAfter(deadline: .now() + (ready ? 0.15 : 1.5), execute: work)
    }

    func refreshFocus() { if focusActive { renderFocus() } }

    static let focusSize = CGSize(width: 290, height: 190)

    private func renderFocus() {
        guard let loaded = loaded, let p = focusPoint else { return }
        // Don't start the slow full-resolution decode while the photo itself is still loading.
        if fullImage?.url != loaded.url && (isLoading || isUpgrading) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.renderFocus() }
            return
        }
        let s = settings
        let backing = NSScreen.main?.backingScaleFactor ?? 1
        let px = CGSize(width: Self.focusSize.width * backing, height: Self.focusSize.height * backing)
        let cachedFull = fullImage?.url == loaded.url ? fullImage?.image : nil
        detailQueue.async { [weak self] in
            guard let self = self else { return }
            var full = cachedFull
            if full == nil {
                DispatchQueue.main.async { self.isLoadingDetail = true }
                full = try? LibRawDecoder.cancellableFull { try loaded.makeFull() }
                DispatchQueue.main.async {
                    self.isLoadingDetail = false
                    if let f = full { self.fullImage = (loaded.url, f) }
                }
            }
            guard let fullImage = full else { return }
            let edited = Pipeline.apply(s, to: fullImage, context: loaded.context)
            let e = edited.extent
            let cx = e.minX + p.x * e.width, cy = e.minY + (1 - p.y) * e.height
            var rect = CGRect(x: cx - px.width / 2, y: cy - px.height / 2, width: px.width, height: px.height).integral
            rect.origin.x = min(max(rect.minX, e.minX), e.maxX - rect.width)
            rect.origin.y = min(max(rect.minY, e.minY), e.maxY - rect.height)
            let cg = Renderer.shared.renderForDisplay(edited.cropped(to: rect.intersection(e)))
            DispatchQueue.main.async {
                if self.loaded?.url == loaded.url { self.focusImage = cg }
            }
        }
    }

    // MARK: - Spot removal

    /// Converts a point on the displayed (cropped) photo to the uncropped photo.
    func uncropped(_ p: CGPoint) -> CGPoint {
        let c = cropMode ? NormalizedRect.full : settings.crop
        return CGPoint(x: c.x + Double(p.x) * c.width, y: c.y + Double(p.y) * c.height)
    }

    /// Size of the rotated, uncropped photo in pixels of the preview.
    var uncroppedSize: CGSize {
        guard let loaded = loaded else { return CGSize(width: 3, height: 2) }
        let e = loaded.proxy.extent
        return ((settings.rotationSteps % 2) != 0) ? CGSize(width: e.height, height: e.width) : e.size
    }

    /// Adds a spot at a point of the uncropped photo and picks a nearby source automatically.
    func addSpot(at u: CGPoint) {
        let size = uncroppedSize
        let long = max(size.width, size.height)
        let r = spotRadius
        let dx = r * 2.4 * Double(long / max(1, size.width))
        let dy = r * 2.4 * Double(long / max(1, size.height))
        let candidates = [CGPoint(x: u.x + dx, y: u.y), CGPoint(x: u.x - dx, y: u.y),
                          CGPoint(x: u.x, y: u.y + dy), CGPoint(x: u.x, y: u.y - dy)]
        let src = candidates.first { $0.x > dx / 2 && $0.x < 1 - dx / 2 && $0.y > dy / 2 && $0.y < 1 - dy / 2 } ?? candidates[0]
        let spot = Spot(x: Double(u.x), y: Double(u.y), sourceX: Double(src.x), sourceY: Double(src.y), radius: r)
        settings.spots.append(spot)
        selectedSpotID = spot.id
    }

    // MARK: - Layers

    var selectedLayer: Layer? { settings.layers.first { $0.id == selectedLayerID } }

    /// White balance a layer starts from: the Background's (as shot for the Background itself).
    var targetBaseKelvin: Double { selectedLayer != nil ? (settings.wbKelvin ?? asShotKelvin) : asShotKelvin }
    var targetBaseTint: Double { selectedLayer != nil ? (settings.wbTint ?? asShotTint) : asShotTint }

    /// What the adjustment tools change: the selected layer's settings, or the Background.
    var target: EditSettings {
        get {
            if let id = selectedLayerID, let l = settings.layers.first(where: { $0.id == id }) { return l.settings }
            return settings
        }
        set {
            if let id = selectedLayerID, let i = settings.layers.firstIndex(where: { $0.id == id }) {
                var v = newValue
                v.layers = []
                settings.layers[i].settings = v
            } else {
                settings = newValue
            }
        }
    }

    func addLayer(filled: Bool = false) {
        var layer = Layer(name: "Layer \(settings.layers.count + 1)")
        layer.filled = filled
        settings.layers.append(layer)
        selectedLayerID = layer.id
    }

    /// Healing (Q) or cloning (S): a new layer of that kind with the brush ready.
    func addRetouchLayer(_ kind: LayerKind) {
        let n = settings.layers.filter { $0.kind == kind }.count + 1
        var layer = Layer(name: (kind == .heal ? "Healing " : "Cloning ") + "\(n)")
        layer.kind = kind
        settings.layers.append(layer)
        selectedLayerID = layer.id
        pendingSource = nil
        pickMode = .maskBrush
        tool = .hand
    }

    /// Source picked with ⌥-click before anything is painted (normalized, uncropped).
    @Published var pendingSource: CGPoint?

    /// Bounds of everything painted on a layer (stroke centers, normalized, uncropped).
    func paintedBox(_ l: Layer) -> CGRect? {
        var minX = 1.0, minY = 1.0, maxX = 0.0, maxY = 0.0
        for st in l.strokes where !st.erase {
            var i = 0
            while i + 1 < st.points.count {
                minX = min(minX, st.points[i]); maxX = max(maxX, st.points[i])
                minY = min(minY, st.points[i + 1]); maxY = max(maxY, st.points[i + 1])
                i += 2
            }
        }
        guard maxX >= minX else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Middle of everything painted on a layer (normalized, uncropped), nil when nothing is.
    func paintedCenter(_ l: Layer) -> CGPoint? {
        var minX = 1.0, minY = 1.0, maxX = 0.0, maxY = 0.0
        for st in l.strokes where !st.erase {
            var i = 0
            while i + 1 < st.points.count {
                minX = min(minX, st.points[i]); maxX = max(maxX, st.points[i])
                minY = min(minY, st.points[i + 1]); maxY = max(maxY, st.points[i + 1])
                i += 2
            }
        }
        guard maxX >= minX else { return nil }
        return CGPoint(x: (minX + maxX) / 2, y: (minY + maxY) / 2)
    }

    /// ⌥-click with a healing / cloning layer: where the pixels should come from.
    func setRetouchSource(_ p: CGPoint) {
        guard let l = selectedLayer, l.isRetouch else { return }
        if let c = paintedCenter(l) {
            editLayer { $0.sourceDX = Double(p.x - c.x); $0.sourceDY = Double(p.y - c.y) }
        } else {
            pendingSource = p
        }
    }

    /// Healing without a chosen source: tries spots around the painted area and takes the one whose
    /// surroundings match best (compared on the displayed photo).
    func autoSource(for l: Layer) -> (Double, Double) {
        var minX = 1.0, minY = 1.0, maxX = 0.0, maxY = 0.0, r = 0.02
        for st in l.strokes where !st.erase {
            r = max(r, st.radius)
            var i = 0
            while i + 1 < st.points.count {
                minX = min(minX, st.points[i]); maxX = max(maxX, st.points[i])
                minY = min(minY, st.points[i + 1]); maxY = max(maxY, st.points[i + 1])
                i += 2
            }
        }
        let size = uncroppedSize
        // Radius is a fraction of the long side; in normalized x / y units:
        let long = Double(max(size.width, size.height))
        let rx = r * long / Double(size.width), ry = r * long / Double(size.height)
        minX -= rx; maxX += rx; minY -= ry; maxY += ry
        let bw = maxX - minX, bh = maxY - minY
        let fallback = (bw * 1.3, 0.0)
        guard let px = afterPixels, px.width > 2, px.height > 2 else { return fallback }
        let c = settings.crop
        func luma(_ x: Double, _ y: Double) -> Double? {
            // Uncropped -> displayed (cropped) photo.
            let u = (x - c.x) / c.width, v = (y - c.y) / c.height
            guard u >= 0, v >= 0, u < 1, v < 1 else { return nil }
            let ix = Int(u * Double(px.width)), iy = Int(v * Double(px.height))
            let o = iy * px.bytesPerRow + ix * 4
            guard o + 2 < px.data.count else { return nil }
            return 0.3 * Double(px.data[o]) + 0.59 * Double(px.data[o + 1]) + 0.11 * Double(px.data[o + 2])
        }
        // Ring around the painted area: compared between target and candidate source.
        var ring: [(Double, Double)] = []
        let steps = 14
        for j in 0...steps {
            for i in 0...steps {
                let fx = Double(i) / Double(steps) * 1.8 - 0.4, fy = Double(j) / Double(steps) * 1.8 - 0.4
                if fx > 0.05 && fx < 0.95 && fy > 0.05 && fy < 0.95 { continue }
                ring.append((minX + fx * bw, minY + fy * bh))
            }
        }
        var best = fallback, bestScore = Double.greatestFiniteMagnitude
        for dist in [1.25, 1.9, 2.8] {
            for k in 0..<12 {
                let a = Double(k) / 12 * 2 * Double.pi
                // Same distance in pixels in every direction.
                let spanPx = max(bw * Double(size.width), bh * Double(size.height))
                let dx = cos(a) * dist * spanPx / Double(size.width)
                let dy = sin(a) * dist * spanPx / Double(size.height)
                // Whole source area must be on the photo.
                guard minX + dx >= c.x, maxX + dx <= c.x + c.width, minY + dy >= c.y, maxY + dy <= c.y + c.height else { continue }
                var sum = 0.0, n = 0
                for (x, y) in ring {
                    guard let t0 = luma(x, y), let s0 = luma(x + dx, y + dy) else { continue }
                    sum += abs(t0 - s0); n += 1
                }
                guard n > ring.count / 2 else { continue }
                let score = sum / Double(n) * (1 + 0.08 * dist)   // prefer nearby spots a little
                if score < bestScore { bestScore = score; best = (dx, dy) }
            }
        }
        return best
    }

    func deleteSelectedLayer() {
        guard let id = selectedLayerID else { return }
        settings.layers.removeAll { $0.id == id }
        selectedLayerID = nil
        if pickMode.isMaskTool { pickMode = .none }
    }

    /// Changes the selected layer (creating one first when Background is selected).
    func editLayer(_ change: (inout Layer) -> Void) {
        if selectedLayerID == nil || selectedLayer == nil { addLayer() }
        guard let i = settings.layers.firstIndex(where: { $0.id == selectedLayerID }) else { return }
        var l = settings.layers[i]
        change(&l)
        settings.layers[i] = l
    }

    /// Picks a mask tool (B, E, L, T). On Background a new layer is made to draw on.
    func chooseMaskTool(_ mode: PickMode) {
        if pickMode == mode { pickMode = .none; return }
        if selectedLayer == nil { addLayer() }
        pickMode = mode
        tool = .hand
    }

    /// Adds a whole painted stroke in one change (one recalculation, one undo step).
    func beginStroke(at p: CGPoint, then rest: [CGPoint] = []) {
        let erase = pickMode == .maskErase
        var st = MaskStroke(points: [Double(p.x), Double(p.y)], radius: brushRadius,
                            hardness: brushHardness, flow: brushFlow, erase: erase)
        for q in rest {
            let n = st.points.count
            let dx = Double(q.x) - st.points[n - 2], dy = Double(q.y) - st.points[n - 1]
            if (dx * dx + dy * dy).squareRoot() < st.radius * 0.1 { continue }
            st.points += [Double(q.x), Double(q.y)]
        }
        // Healing: a new spot away from what this layer already heals gets its own layer,
        // so each spot can take its pixels from its own place.
        if let l = selectedLayer, l.kind == .heal, !erase, l.sourceDX != nil, pendingSource == nil,
           let box = paintedBox(l) {
            let size = uncroppedSize
            let long = Double(max(size.width, size.height))
            let gapX = 3 * st.radius * long / Double(size.width), gapY = 3 * st.radius * long / Double(size.height)
            let far = st.points.enumerated().allSatisfy { i, v in
                i % 2 == 0 ? (v < box.minX - gapX || v > box.maxX + gapX) : true
            } || stride(from: 1, to: st.points.count, by: 2).allSatisfy { i in
                st.points[i] < box.minY - gapY || st.points[i] > box.maxY + gapY
            }
            if far { addRetouchLayer(.heal) }
        }
        editLayer { l in
            l.strokes.append(st)
            // Healing / cloning: the first stroke fixes where the pixels come from.
            if l.isRetouch && l.sourceDX == nil && !erase {
                if let src = pendingSource {
                    l.sourceDX = Double(src.x) - st.points[0]
                    l.sourceDY = Double(src.y) - st.points[1]
                } else {
                    let a = autoSource(for: l)
                    l.sourceDX = a.0; l.sourceDY = a.1
                }
            }
        }
        pendingSource = nil
    }

    func continueStroke(to points: [CGPoint]) {
        guard !points.isEmpty else { return }
        editLayer { l in
            guard var st = l.strokes.popLast() else { return }
            for p in points {
                let n = st.points.count
                if n >= 2 {
                    let dx = Double(p.x) - st.points[n - 2], dy = Double(p.y) - st.points[n - 1]
                    if (dx * dx + dy * dy).squareRoot() < st.radius * 0.1 { continue }
                }
                st.points += [Double(p.x), Double(p.y)]
            }
            l.strokes.append(st)
        }
    }

    func setGradient(from a: CGPoint, to b: CGPoint, id: UUID?) -> UUID {
        let kind: MaskGradientKind = pickMode == .maskRadial ? .radial : .linear
        var newID = id ?? UUID()
        editLayer { l in
            // Radial: an ellipse by default, a circle while Shift is held.
            let ellipse = kind == .radial && !NSEvent.modifierFlags.contains(.shift)
            if let id = id, let i = l.gradients.firstIndex(where: { $0.id == id }) {
                l.gradients[i].x1 = Double(b.x); l.gradients[i].y1 = Double(b.y)
                if l.gradients[i].kind == .radial { l.gradients[i].ellipse = ellipse }
            } else {
                let g = MaskGradient(id: newID, kind: kind, x0: Double(a.x), y0: Double(a.y), x1: Double(b.x), y1: Double(b.y),
                                     ellipse: ellipse)
                newID = g.id
                l.gradients.append(g)
            }
        }
        return newID
    }

    @Published var autoMaskStatus = ""

    /// Makes a new layer whose mask is found automatically (C1's Subject / Background / People).
    func autoMask(_ kind: AutoMask.Kind) {
        guard let loaded = loaded else { return }
        var s = settings
        s.crop = .full
        let proxy = loaded.proxy, lens = loaded.context.lens
        let names: [AutoMask.Kind: String] = [.subject: "Subject Mask", .background: "Background Mask", .people: "People Mask"]
        autoMaskStatus = "Finding \(kind.rawValue)…"
        let photo = selected
        renderQueue.async { [weak self] in
            let t = Date()
            let geo = Pipeline.rotatedAndStraightened(s, proxy, lens: lens)
            let png = AutoMask.compute(kind, image: geo)
            let secs = Date().timeIntervalSince(t)
            DispatchQueue.main.async {
                guard let self = self, self.selected == photo else { return }
                guard let png = png else {
                    self.autoMaskStatus = kind == .people ? "No people found." : "Nothing found."
                    return
                }
                var layer = Layer(name: names[kind] ?? "Mask")
                layer.aiMask = png
                layer.aiInvert = kind == .background
                self.settings.layers.append(layer)
                self.selectedLayerID = layer.id
                self.autoMaskStatus = String(format: "%@ found in %.1f s. Paint with B / E to refine.", names[kind] ?? "Mask", secs)
            }
        }
    }

    /// Refine Mask: the selected layer's whole mask (painted, gradients, automatic) is fitted to
    /// the edges in the photo and becomes one automatic mask that can still be painted on.
    func refineMask(radius: Int) {
        guard let loaded = loaded, let layer = selectedLayer, layer.hasMask else { return }
        var s = settings
        s.crop = .full
        let proxy = loaded.proxy, lens = loaded.context.lens
        let photo = selected, id = layer.id
        autoMaskStatus = "Refining mask…"
        renderQueue.async { [weak self] in
            let t = Date()
            let geo = Pipeline.rotatedAndStraightened(s, proxy, lens: lens)
            let raw = Layers.rawMask(layer, size: AutoMask.analysisSize(geo))
            let png = AutoMask.refine(mask: raw, photo: geo, radius: radius)
            let secs = Date().timeIntervalSince(t)
            DispatchQueue.main.async {
                guard let self = self, self.selected == photo,
                      let i = self.settings.layers.firstIndex(where: { $0.id == id }) else { return }
                guard let png = png else { self.autoMaskStatus = "Could not refine the mask."; return }
                var l = self.settings.layers[i]
                l.aiMask = png
                l.aiInvert = false
                l.filled = false
                l.strokes = []
                l.gradients = []
                self.settings.layers[i] = l
                self.autoMaskStatus = String(format: "Mask refined in %.1f s.", secs)
            }
        }
    }

    @Published var portraitStatus = ""
    private var detectingFaces: URL?

    /// Looks for faces (once per photo) so the Portrait sliders know where to work.
    func detectFacesIfNeeded(force: Bool = false) {
        guard let loaded = loaded, let photo = selected else { return }
        let p = settings.portrait
        let needFaces = force || (p.faces == nil && p.hasAdjustments)
        // Body skin (Skin Tone) also needs to know where the people are.
        let needPeople = !p.toneBody.isNeutral && (p.personMask == nil || force)
        guard needFaces || needPeople, detectingFaces != photo else { return }
        var s = settings
        s.crop = .full
        let proxy = loaded.proxy, lens = loaded.context.lens
        detectingFaces = photo
        portraitStatus = needFaces ? "Looking for faces…" : "Looking for people…"
        renderQueue.async { [weak self] in
            let geo = Pipeline.rotatedAndStraightened(s, proxy, lens: lens)
            let faces = needFaces ? Portrait.detect(geo) : nil
            let people = needPeople ? AutoMask.compute(.people, image: geo) : nil
            DispatchQueue.main.async {
                guard let self = self else { return }
                if self.detectingFaces == photo { self.detectingFaces = nil }
                guard self.selected == photo else { return }
                if let faces = faces { self.settings.portrait.faces = faces }
                if let people = people { self.settings.portrait.personMask = people }
                let n = self.settings.portrait.faces?.count ?? 0
                self.portraitStatus = n == 0 ? "No face found." : n == 1 ? "1 face found." : "\(n) faces found."
                if needPeople && people == nil { self.portraitStatus += " No body skin found." }
            }
        }
    }

    func deleteSpot(_ id: UUID?) {
        guard let id = id else { return }
        settings.spots.removeAll { $0.id == id }
        if selectedSpotID == id { selectedSpotID = settings.spots.last?.id }
    }

    // MARK: - Zoom

    static let zoomSteps: [CGFloat] = [0.125, 0.25, 0.33, 0.5, 0.67, 1, 1.5, 2, 3, 4]

    func setZoom(_ z: CGFloat) {
        let clamped = min(4, max(0.05, z))
        zoom = clamped <= fitZoom * 1.001 ? nil : clamped
    }

    func zoomIn() {
        let current = zoom ?? fitZoom
        setZoom(Self.zoomSteps.first { $0 > current * 1.01 } ?? 4)
    }

    func zoomOut() {
        let current = zoom ?? fitZoom
        if let z = Self.zoomSteps.last(where: { $0 < current * 0.99 }), z > fitZoom { setZoom(z) } else { zoom = nil }
    }

    private var zoomDragBase: CGFloat?
    var isZoomDragging: Bool { zoomDragBase != nil }

    func beginZoomDrag() { zoomDragBase = zoom ?? fitZoom }

    /// Continuous zoom: about 2× for every 150 points dragged to the right.
    func zoomDrag(by dx: CGFloat) {
        guard let base = zoomDragBase else { return }
        setZoom(base * pow(2, dx / 150))
    }

    func endZoomDrag() { zoomDragBase = nil }

    var zoomPercent: Int { Int(((zoom ?? fitZoom) * 100).rounded()) }

    /// Width in full-resolution pixels of an edited image whose preview is `w` pixels wide.
    func fullWidth(forProxyWidth w: CGFloat) -> CGFloat {
        guard let loaded = loaded else { return w }
        let proxyLong = max(loaded.proxy.extent.width, loaded.proxy.extent.height)
        let fullLong = max(loaded.pixelSize.width, loaded.pixelSize.height)
        guard proxyLong > 0, fullLong > 0 else { return w }
        return w * max(1, fullLong / proxyLong)
    }

    /// A smaller copy of the full photo for zoom levels below 100 %, kept for the current step.
    private var detailCopy: (url: URL, step: CGFloat, image: CIImage)?
    /// Half-size copy used while sliders move above 75 % zoom; made in the background.
    private var quickCopy: (url: URL, image: CIImage)?
    private var quickCopyBuilding: URL?
    private let quickLock = NSLock()
    private let quickQueue = DispatchQueue(label: "capture.quickcopy", qos: .utility)

    private func readyCopy(url: URL) -> CIImage? {
        quickLock.lock(); defer { quickLock.unlock() }
        return quickCopy?.url == url ? quickCopy?.image : nil
    }

    private func prepareCopy(_ full: CIImage, url: URL) {
        quickLock.lock()
        if quickCopy?.url == url || quickCopyBuilding == url { quickLock.unlock(); return }
        quickCopyBuilding = url
        quickLock.unlock()
        quickQueue.async { [weak self] in
            let t0 = Date()
            let img = Self.scaledCopy(full, step: 0.5)
            guard let self = self else { return }
            let took = Date().timeIntervalSince(t0)
            DispatchQueue.main.async { self.timingCopy = took; self.updateEditTiming() }
            self.quickLock.lock()
            if let img = img { self.quickCopy = (url, img) }
            if self.quickCopyBuilding == url { self.quickCopyBuilding = nil }
            self.quickLock.unlock()
        }
    }

    static func scaledCopy(_ full: CIImage, step: CGFloat) -> CIImage? {
        let e = full.extent
        let small = Pipeline.toOrigin(full.applyingFilter("CIBicubicScaleTransform", parameters: [
            kCIInputScaleKey: step, kCIInputAspectRatioKey: 1.0,
        ]))
        let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        let size = CGSize(width: (e.width * step).rounded(.down), height: (e.height * step).rounded(.down))
        guard let cg = Renderer.shared.renderInStrips(small, size: size, halfFloat: true, colorSpace: space) else { return nil }
        return CIImage(cgImage: cg, options: [.colorSpace: space])
    }

    private func detailSource(_ full: CIImage, url: URL, scale: CGFloat) -> CIImage {
        guard let step = [0.25, 0.35, 0.5, 0.7].map({ CGFloat($0) }).first(where: { $0 >= scale * 1.05 }) else { return full }
        if let c = detailCopy, c.url == url, c.step == step { return c.image }
        if step == 0.5, let q = readyCopy(url: url) { return q }   // same size as the quick copy
        guard let img = Self.scaledCopy(full, step: step) else { return full }
        detailCopy = (url, step, img)
        return img
    }

    /// `quick`: an edit is in progress (a slider is moving). Zoomed above 75 %, the view is then
    /// drawn from a half-size copy at once, and in full resolution when the edits pause.
    func requestDetail(_ request: DetailRequest?, quick: Bool = false) {
        lastDetailRequest = request
        detailWork?.cancel()
        detailGeneration += 1
        guard let request = request, let loaded = loaded else {
            detail = nil
            return
        }
        let gen = detailGeneration
        let s = settings
        let warn = exposureWarning
        let rangeView = viewedRange
        let work = DispatchWorkItem { [weak self] in
            self?.detailQueue.async {
                guard let self = self else { return }
                var stale = false
                DispatchQueue.main.sync { stale = gen != self.detailGeneration }
                if stale { return }
                let full: CIImage
                if let f = self.fullImage, f.url == loaded.url {
                    full = f.image
                } else {
                    DispatchQueue.main.async { self.isLoadingDetail = true }
                    guard let f = try? LibRawDecoder.cancellableFull({ try loaded.makeFull() }) else {
                        DispatchQueue.main.async { self.isLoadingDetail = false }
                        return
                    }
                    full = f
                    DispatchQueue.main.async {
                        self.fullImage = (loaded.url, f)
                        self.isLoadingDetail = false
                    }
                }
                // Zoomed out below ~75 %: work on a smaller copy of the full photo (made once per zoom
                // step), like the normal preview, instead of redoing the full 50 MP on every slider move.
                let started = Date()
                let geo = Pipeline.geometry(s, full, lens: loaded.context.lens).extent
                let wanted = request.pixels.width / max(1, request.region.width * geo.width)
                var source = self.detailSource(full, url: loaded.url, scale: wanted)
                var wasQuick = false
                if quick, source === full {
                    if let copy = self.readyCopy(url: loaded.url) {
                        source = copy
                        wasQuick = true
                    } else {
                        self.prepareCopy(full, url: loaded.url)
                    }
                }
                let edited = Pipeline.apply(s, to: source, context: loaded.context)
                let e = edited.extent
                let r = request.region
                let rect = CGRect(x: e.minX + r.minX * e.width, y: e.minY + (1 - r.maxY) * e.height,
                                  width: r.width * e.width, height: r.height * e.height).integral.intersection(e)
                guard rect.width >= 1, rect.height >= 1 else { return }
                let scale = request.pixels.width / rect.width
                var img = edited.cropped(to: rect)
                if scale < 0.999 {
                    img = img.applyingFilter("CILanczosScaleTransform", parameters: [
                        kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1.0,
                    ])
                } else if scale > 1.001 {
                    img = img.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                }
                if warn { img = Pipeline.exposureWarning(img) }
                if let r = rangeView { img = ColorCube.rangeView(r, img) }
                img = Pipeline.toOrigin(img)
                // In strips: stops as soon as a newer view is wanted, and leaves the GPU free in between.
                // While a slider moves (quick), every view is finished and shown, so the photo follows the
                // slider. The sharp view stops as soon as a newer one is wanted.
                let cg = Renderer.shared.renderInStrips(img, size: request.pixels, halfFloat: false,
                                                        colorSpace: Renderer.shared.displaySpace) {
                    if quick { return false }
                    var newer = false
                    DispatchQueue.main.sync { newer = gen != self.detailGeneration }
                    return newer
                }
                let took = Date().timeIntervalSince(started)
                DispatchQueue.main.async {
                    if wasQuick { self.timingZoomQuick = took } else { self.timingZoomSharp = took }
                    self.updateEditTiming()
                    guard let cg = cg, quick ? gen > self.detailShownGeneration : gen == self.detailGeneration else { return }
                    self.detailShownGeneration = gen
                    self.detail = (cg, request.region)
                    if wasQuick {
                        // Sharp version once the slider has rested a moment.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                            if gen == self.detailGeneration { self.requestDetail(request) }
                        }
                    }
                }
                if !quick, source === full { self.prepareCopy(full, url: loaded.url) }
            }
        }
        detailWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (quick ? 0.02 : 0.12), execute: work)
    }

    // MARK: - Pointer readout and pickers

    /// Updates the RGB readout for a normalized point (top-left origin) on the displayed image.
    func hoverAt(_ p: CGPoint?) {
        setFocusPoint(p)
        guard let p = p, let px = afterPixels, p.x >= 0, p.y >= 0, p.x <= 1, p.y <= 1 else {
            if hover.rgb != nil { hover.rgb = nil }
            return
        }
        let x = min(px.width - 1, Int(p.x * CGFloat(px.width)))
        let y = min(px.height - 1, Int(p.y * CGFloat(px.height)))
        let o = y * px.bytesPerRow + x * 4
        guard o + 2 < px.data.count else { return }
        let c = (r: Int(px.data[o]), g: Int(px.data[o + 1]), b: Int(px.data[o + 2]))
        if let h = hover.rgb, h.r == c.r, h.g == c.g, h.b == c.b { return }
        hover.rgb = c
    }

    /// Handles a click on the photo while a picker is active.
    func pick(at p: CGPoint) {
        guard let loaded = loaded else { return }
        let mode = pickMode
        let s = settings
        let ctx = loaded.context
        let proxy = loaded.proxy
        let target = levelsTarget
        renderQueue.async { [weak self] in
            let renderer = Renderer.shared
            switch mode {
            case .none, .spot, .maskBrush, .maskErase, .maskLinear, .maskRadial:
                return
            case .whiteBalance:
                // Sample before white balance, then solve for the neutral setting.
                var base = s
                base.wbKelvin = nil
                base.wbTint = nil
                var raw = Pipeline.geometry(base, proxy, lens: ctx.lens)
                if base.exposure != 0 {
                    raw = raw.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: base.exposure])
                }
                guard let c = renderer.sample(raw, at: p), c.r + c.g + c.b > 0.0005 else { return }
                let wb = renderer.whiteBalance(neutralizing: c, context: ctx)
                DispatchQueue.main.async {
                    self?.target.wbKelvin = (wb.kelvin).rounded()
                    self?.target.wbTint = (wb.tint * 10).rounded() / 10
                }
            case .colorBasic, .colorAdvanced, .skinTone:
                var base = s
                base.colorBasic = Array(repeating: HSLAdjust(), count: ColorRange.allCases.count)
                base.colorAdvanced = []
                base.skinTone = SkinToneSettings()
                base.colorBalance = ColorBalanceSettings()
                base.blackWhite.enabled = false
                let img = Pipeline.apply(base, to: proxy, context: ctx)
                guard let c = renderer.sample(img, at: p, linear: false) else { return }
                let hsl = HSL.fromRGB(min(1, max(0, c.r)), min(1, max(0, c.g)), min(1, max(0, c.b)))
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    switch mode {
                    case .colorBasic:
                        if hsl.s < 0.06 {
                            self.selectedColorRange = .all
                        } else {
                            self.selectedColorRange = ColorRange.allCases.dropFirst().min {
                                abs(HSL.hueDistance(hsl.h, $0.center)) < abs(HSL.hueDistance(hsl.h, $1.center))
                            } ?? .red
                        }
                    case .colorAdvanced:
                        let range = CustomColorRange(center: hsl.h, saturation: hsl.s, lightness: hsl.l)
                        self.target.colorAdvanced.append(range)
                        self.selectedAdvancedID = range.id
                    default:
                        self.target.skinTone.center = hsl.h
                        self.target.skinTone.targetSaturation = hsl.s
                        self.target.skinTone.targetLightness = hsl.l
                        self.pickMode = .none
                    }
                }
            case .normalizeTarget, .normalizeSource:
                // Sample after exposure and white balance, before Normalize itself.
                var raw = Pipeline.geometry(s, proxy, lens: ctx.lens)
                if s.exposure != 0 {
                    raw = raw.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: s.exposure])
                }
                raw = Pipeline.whiteBalance(raw, kelvin: s.wbKelvin, tint: s.wbTint, ctx)
                guard let c = renderer.sample(raw, at: p, radius: 5) else { return }
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    self.pickMode = .none
                    if mode == .normalizeTarget {
                        self.normalizeTarget = c
                    } else {
                        // Without a picked target, make the area neutral gray of the same brightness.
                        let gray = (c.r + c.g + c.b) / 3
                        self.target.normalize = NormalizeSettings(
                            source: c, target: self.normalizeTarget ?? RGBColor(r: gray, g: gray, b: gray))
                    }
                }
            case .levelsBlack, .levelsWhite:
                // Sample the photo without the current levels, in display (gamma) values.
                var base = s
                base.levels[target] = LevelsChannel()
                let img = Pipeline.apply(base, to: proxy, context: ctx)
                guard let c = renderer.sample(img, at: p, linear: false) else { return }
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    var ch = self.target.levels[target]
                    let value: Double
                    switch target {
                    case .rgb: value = mode == .levelsBlack ? min(c.r, c.g, c.b) : max(c.r, c.g, c.b)
                    case .red: value = c.r
                    case .green: value = c.g
                    case .blue: value = c.b
                    }
                    if mode == .levelsBlack {
                        ch.inBlack = min(max(0, value), ch.inWhite - 0.02)
                    } else {
                        ch.inWhite = max(min(1, value), ch.inBlack + 0.02)
                    }
                    self.target.levels[target] = ch
                }
            }
        }
    }

    /// Sets the black and white points so the darkest and brightest 0.1 % just clip.
    func autoLevels() {
        let h = histogram
        guard !h.isEmpty else { return }
        func bounds(_ bins: [Float]) -> (Double, Double) {
            let total = bins.reduce(0, +)
            guard total > 0 else { return (0, 1) }
            let cut = total * 0.001
            var acc: Float = 0
            var lo = 0
            for (i, v) in bins.enumerated() { acc += v; if acc > cut { lo = i; break } }
            acc = 0
            var hi = 255
            for (i, v) in bins.enumerated().reversed() { acc += v; if acc > cut { hi = i; break } }
            return (Double(lo) / 255, Double(max(hi, lo + 5)) / 255)
        }
        // Measured on the current result, so convert back through the existing levels.
        let current = settings.levels.rgb
        let (lo, hi) = bounds(h.luma)
        func inverse(_ y: Double) -> Double {
            current.inBlack + y * (current.inWhite - current.inBlack)
        }
        var ch = current
        ch.inBlack = max(0, inverse(lo))
        ch.inWhite = min(1, inverse(hi))
        settings.levels.rgb = ch
    }

    // MARK: - Ratings

    func setRating(_ value: Int, for url: URL? = nil) {
        guard let url = url ?? selected else { return }
        PhotoMetaStore.shared.update(url) { $0.rating = min(5, max(0, value)) }
        if filters.isActive { refilter() }
        objectWillChange.send()
    }

    func setColorTag(_ tag: ColorTag, for url: URL? = nil) {
        guard let url = url ?? selected else { return }
        PhotoMetaStore.shared.update(url) { $0.colorTag = tag }
        if filters.isActive { refilter() }
        objectWillChange.send()
    }

    func addKeyword(_ word: String, for url: URL? = nil) {
        let w = word.trimmingCharacters(in: .whitespaces)
        guard !w.isEmpty, let url = url ?? selected else { return }
        PhotoMetaStore.shared.update(url) { if !$0.keywords.contains(w) { $0.keywords.append(w) } }
        objectWillChange.send()
    }

    func removeKeyword(_ word: String, for url: URL? = nil) {
        guard let url = url ?? selected else { return }
        PhotoMetaStore.shared.update(url) { $0.keywords.removeAll { $0 == word } }
        if filters.isActive { refilter() }
        objectWillChange.send()
    }

    /// Asks for a name and creates an album, optionally with the current photo in it.
    func newAlbum(addingCurrent: Bool) {
        let alert = NSAlert()
        alert.messageText = "New Album"
        alert.informativeText = "Name of the album:"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = "Album \(LibraryStore.shared.albums.count + 1)"
        alert.accessoryView = field
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespaces)
        let album = LibraryStore.shared.createAlbum(named: name.isEmpty ? "Album" : name)
        if addingCurrent, let url = selected { LibraryStore.shared.add([url], to: album.id) }
    }

    func renameAlbum(_ album: Album) {
        let alert = NSAlert()
        alert.messageText = "Rename Album"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = album.name
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        LibraryStore.shared.rename(album.id, to: field.stringValue)
    }

    func addFolderToLibrary() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { LibraryStore.shared.addFolder(url) }
        if let first = panel.urls.first { setFolder(first, select: nil) }
    }

    // MARK: - Export

    /// Expected size of the exported file: the on-screen picture is encoded the same way
    /// and the result scaled to the export's pixel count.
    func estimateExportSize(_ o: ExportOptions, done: @escaping (String) -> Void) {
        guard let after = afterImage, let loaded = loaded else { done("not available"); return }
        let proxyLong = max(loaded.proxy.extent.width, loaded.proxy.extent.height)
        let fullLong = loaded.context.fullLongSide > 0 ? CGFloat(loaded.context.fullLongSide) : proxyLong
        let k = fullLong / max(1, proxyLong)
        // The picture on screen is the edited photo (cropped) at preview size.
        var w = CGFloat(after.width) * k, h = CGFloat(after.height) * k
        if o.limitSize {
            let sc = min(1, CGFloat(o.longSide) / max(w, h))
            w *= sc; h *= sc
        }
        let outW = Int(w.rounded()), outH = Int(h.rounded())
        DispatchQueue.global(qos: .userInitiated).async {
            let data = NSMutableData()
            let type: UTType = o.format == .jpeg ? .jpeg : .tiff
            var text = ""
            if let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) {
                var props: [CFString: Any] = [:]
                if o.format == .jpeg {
                    props[kCGImageDestinationLossyCompressionQuality] = o.quality / 100
                } else {
                    props[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFCompression: 5]
                }
                CGImageDestinationAddImage(dest, after, props as CFDictionary)
                if CGImageDestinationFinalize(dest) {
                    let previewPixels = Double(after.width * after.height)
                    let outPixels = Double(outW * outH)
                    var perPixel = Double(data.length) / max(1, previewPixels)
                    // A larger JPEG holds less detail per pixel, so it compresses a little better.
                    if o.format == .jpeg, outPixels > previewPixels { perPixel *= pow(previewPixels / outPixels, 0.2) }
                    var bytes = perPixel * outPixels
                    if o.format == .tiff16 { bytes *= 2 }  // twice the data per pixel
                    let f = ByteCountFormatter()
                    f.countStyle = .file
                    text = "About \(f.string(fromByteCount: Int64(bytes))) · \(outW) × \(outH) px"
                }
            }
            DispatchQueue.main.async { done(text) }
        }
    }

    func export(options: ExportOptions) {
        guard let loaded = loaded, let source = selected else { return }
        let panel = NSSavePanel()
        let base = source.deletingPathExtension().lastPathComponent
        panel.nameFieldStringValue = "\(base).\(options.format.fileExtension)"
        panel.directoryURL = source.deletingLastPathComponent()
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let target = panel.url else { return }

        let s = settings
        exportStatus = "Exporting \(target.lastPathComponent)…"
        exportProgress = 0
        // The bar: decoding 0-70 %, rendering 70-97 %, writing the file to 100 %. LibRaw reports
        // its steps; within a step without reports the bar creeps on, based on the last export.
        let progress = ExportProgress()
        progress.renderGuess = lastExportRenderSeconds
        let timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self = self, self.exportProgress != nil else { return }
            self.exportProgress = max(self.exportProgress ?? 0, progress.value)
        }
        exportQueue.async { [weak self] in
            var message: String
            do {
                progress.begin(.decoding)
                let full = try LibRawDecoder.reportingProgress({ progress.decoded($0) }) { try loaded.makeFull() }
                try Renderer.shared.export(full: full, settings: s, context: loaded.context,
                                           source: source, to: target, options: options,
                                           stage: { progress.begin($0) })
                message = "Exported \(target.lastPathComponent)"
            } catch {
                message = "Export failed: \(error.localizedDescription)"
            }
            let renderSeconds = progress.renderSeconds
            DispatchQueue.main.async {
                timer.invalidate()
                if let r = renderSeconds { self?.lastExportRenderSeconds = r }
                self?.exportProgress = message.hasPrefix("Exported") ? 1 : nil
                self?.exportStatus = message
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                    if self?.exportStatus == message { self?.exportStatus = nil; self?.exportProgress = nil }
                }
            }
        }
    }
}

/// How far an export is, read by a timer on the main thread.
final class ExportProgress {
    private let lock = NSLock()
    private var stage: ExportStage = .decoding
    private var stageStart = Date()
    private var reported = 0.0
    private var renderStart: Date?
    private var renderEnd: Date?
    var renderGuess: Double = 4

    func begin(_ s: ExportStage) {
        lock.lock(); defer { lock.unlock() }
        if s == .rendering { renderStart = Date() }
        if s == .writing { renderEnd = Date() }
        stage = s; stageStart = Date()
    }

    /// LibRaw's own progress, 0...1 of the decode.
    func decoded(_ f: Double) { lock.lock(); reported = max(reported, f * 0.7); lock.unlock() }

    var renderSeconds: Double? {
        lock.lock(); defer { lock.unlock() }
        guard let a = renderStart, let b = renderEnd else { return nil }
        return b.timeIntervalSince(a)
    }

    var value: Double {
        lock.lock(); defer { lock.unlock() }
        let t = Date().timeIntervalSince(stageStart)
        func creep(_ from: Double, _ to: Double, _ tau: Double) -> Double { from + (to - from) * (1 - exp(-t / max(0.5, tau))) }
        switch stage {
        case .decoding: return max(reported, creep(0, 0.68, 6))
        case .rendering: return creep(0.7, 0.96, renderGuess / 2)
        case .writing: return creep(0.97, 0.995, 0.5)
        }
    }
}
