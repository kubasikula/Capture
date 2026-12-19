import Foundation
import SwiftUI
import AppKit
import CoreImage

enum CompareMode: String, CaseIterable, Identifiable {
    case after = "After"
    case before = "Before"
    case split = "Split"
    var id: String { rawValue }
}

final class AppModel: ObservableObject {
    // Browsing
    @Published var folder: URL?
    @Published var files: [URL] = []
    @Published var selected: URL?

    // Current photo
    @Published var settings = EditSettings() {
        didSet {
            guard settings != oldValue else { return }
            if !suppressHistory { recordUndo(oldValue) }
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
    @Published var cropMode = false { didSet { scheduleRender() } }
    @Published var splitPosition: CGFloat = 0.5
    @Published var cropAspect: CropAspect = .free {
        didSet { applyCropAspect() }
    }
    @Published var showExport = false
    @Published var exportStatus: String?
    @Published var rawEngine: RawEngine = RawEngine(rawValue: UserDefaults.standard.string(forKey: "rawEngine") ?? "") ?? .apple {
        didSet {
            UserDefaults.standard.set(rawEngine.rawValue, forKey: "rawEngine")
            clearCache()
            if let url = selected { open(url, force: true) }
        }
    }

    private var loaded: LoadedImage?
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
    private let loadQueue = DispatchQueue(label: "capture.load", qos: .userInitiated)
    private let previewQueue = DispatchQueue(label: "capture.preview", qos: .userInteractive)
    private let prefetchQueue = DispatchQueue(label: "capture.prefetch", qos: .utility)
    private let exportQueue = DispatchQueue(label: "capture.export", qos: .userInitiated)
    private let generationLock = NSLock()
    private var generation = 0
    private var saveWork: DispatchWorkItem?
    private var loadToken = 0

    var hasImage: Bool { loaded != nil }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var canPaste: Bool { clipboard != nil && hasImage }

    init() {
        if let path = UserDefaults.standard.string(forKey: "lastFolder") {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            if FileManager.default.fileExists(atPath: url.path) {
                setFolder(url, select: nil)
            }
        }
    }

    // MARK: - Opening

    func showOpenPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose a folder of photos or a single photo"
        panel.prompt = "Open"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        if isDir.boolValue {
            setFolder(url, select: nil)
        } else {
            setFolder(url.deletingLastPathComponent(), select: url)
        }
    }

    func setFolder(_ url: URL, select file: URL?) {
        folder = url
        UserDefaults.standard.set(url.path, forKey: "lastFolder")
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        files = contents.filter(ImageLoader.isSupported)
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        if let file = file {
            open(file)
        } else if let first = files.first {
            open(first)
        } else {
            clearImage()
        }
    }

    func open(_ url: URL, force: Bool = false) {
        if !force && url == selected && loaded != nil { return }
        flushSave()
        selected = url
        errorMessage = nil
        cropMode = false
        loaded = nil
        loadToken += 1
        let token = loadToken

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
            let preview = ImageLoader.embeddedPreview(for: url)
            let hist = preview.map { Renderer.shared.histogram(of: $0) }
            let info = ImageLoader.shotInfo(for: url)
            DispatchQueue.main.async {
                guard token == self.loadToken else { return }
                self.shotInfoCache[url] = info
                self.shotInfo = info
                if self.isLoading, let preview = preview {
                    self.afterImage = preview
                    self.beforeImage = nil
                    self.histogram = hist ?? Histogram()
                }
            }
        }
        // 2. Decode the RAW at preview size.
        let engine = rawEngine
        loadQueue.async { [weak self] in
            guard let self = self, self.isCurrentLoad(token) else { return }
            let result = Result { try ImageLoader.load(url: url, preferred: engine) }
            DispatchQueue.main.async {
                if case .success(let image) = result { self.store(image) }
                guard token == self.loadToken else { return }
                self.isLoading = false
                switch result {
                case .success(let image):
                    self.apply(image, shotInfo: self.shotInfoCache[url] ?? self.shotInfo)
                    self.prefetchNeighbors()
                case .failure(let error):
                    self.clearImage()
                    self.errorMessage = "Could not open \(url.lastPathComponent).\n\(error.localizedDescription)"
                }
            }
        }
    }

    private func isCurrentLoad(_ token: Int) -> Bool {
        var current = 0
        DispatchQueue.main.sync { current = self.loadToken }
        return current == token
    }

    private func apply(_ image: LoadedImage, shotInfo info: ShotInfo) {
        loaded = image
        engineName = image.engine
        pixelSize = image.pixelSize
        shotInfo = info
        undoStack.removeAll()
        redoStack.removeAll()
        suppressHistory = true
        settings = EditStore.load(for: image.url) ?? EditSettings()
        suppressHistory = false
        saveWork?.cancel()
        scheduleRender()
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
        let candidates = [i + 1, i - 1, i + 2].filter { files.indices.contains($0) }.map { files[$0] }
        let engine = rawEngine
        for url in candidates where cache[url] == nil && !prefetching.contains(url) {
            prefetching.insert(url)
            prefetchQueue.async { [weak self] in
                guard let self = self else { return }
                // Skip if the user has moved far away in the meantime.
                var wanted = false
                DispatchQueue.main.sync {
                    if let s = self.selected, let a = self.files.firstIndex(of: s), let b = self.files.firstIndex(of: url) {
                        wanted = abs(a - b) <= 2 && engine == self.rawEngine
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
        settings = s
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
        let geo = Pipeline.rotatedAndStraightened(s, p).extent.size
        guard let ratio = cropAspect.ratio(imageSize: geo) else { return }
        let rn = CropMath.normalizedRatio(ratio, imageSize: geo)
        settings.crop = CropMath.fit(ratio: rn, inside: settings.crop)
    }

    func copySettings() { clipboard = settings }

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
        guard let url = selected, loaded != nil else { return }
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
        if let url = selected, loaded != nil { EditStore.save(settings, for: url) }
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
        guard let proxy = loaded?.proxy else { return }
        let g = nextGeneration()
        var s = settings
        if cropMode { s.crop = .full }
        let needsBefore = compareMode != .after && !cropMode
        renderQueue.async { [weak self] in
            guard let self = self, self.isCurrent(g) else { return }
            let renderer = Renderer.shared
            let after = renderer.renderForDisplay(Pipeline.apply(s, to: proxy))
            var before: CGImage?
            if needsBefore {
                before = renderer.renderForDisplay(Pipeline.apply(s.geometryOnly, to: proxy))
            }
            let hist = after.map { renderer.histogram(of: $0) } ?? Histogram()
            DispatchQueue.main.async {
                guard self.isCurrent(g) else { return }
                self.afterImage = after
                self.beforeImage = before
                self.histogram = hist
            }
        }
    }

    // MARK: - Export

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
        exportQueue.async { [weak self] in
            var message: String
            do {
                let full = try loaded.makeFull()
                try Renderer.shared.export(full: full, settings: s, source: source, to: target, options: options)
                message = "Exported \(target.lastPathComponent)"
            } catch {
                message = "Export failed: \(error.localizedDescription)"
            }
            DispatchQueue.main.async {
                self?.exportStatus = message
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                    if self?.exportStatus == message { self?.exportStatus = nil }
                }
            }
        }
    }
}
