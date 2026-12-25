import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Started from a plain executable, make sure we behave like a normal app.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct CaptureApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var model = AppModel()
    @AppStorage("viewerBackground") private var viewerBackground: ViewerBackground = .darkest

    init() {
        Bench.runIfRequested()
    }

    var body: some Scene {
        WindowGroup("Capture") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 1000, minHeight: 640)
                .preferredColorScheme(.dark)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    model.flushSave()
                }
                .onOpenURL { url in
                    if url.isFileURL, ImageLoader.isSupported(url) {
                        model.setFolder(url.deletingLastPathComponent(), select: url)
                    }
                }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Folder or Photos…") { model.showOpenPanel() }
                    .keyboardShortcut("o", modifiers: .command)
                Button("Import Photos…") { model.showImportPhotosPanel() }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
            }
            CommandGroup(after: .newItem) {
                Button("Export…") { model.showExport = true }
                    .keyboardShortcut("e", modifiers: .command)
                    .disabled(!model.hasImage)
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo Adjustment") { model.undo() }
                    .keyboardShortcut("z", modifiers: .command)
                    .disabled(!model.canUndo)
                Button("Redo Adjustment") { model.redo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(!model.canRedo)
            }
            CommandMenu("Adjust") {
                Button("Copy Adjustments") { model.copySettings() }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    .disabled(!model.hasImage)
                Button("Paste Adjustments") { model.pasteSettings() }
                    .keyboardShortcut("v", modifiers: [.command, .shift])
                    .disabled(!model.canPaste)
                Divider()
                Button("Rotate Left") { model.rotate(clockwise: false) }
                    .keyboardShortcut("[", modifiers: .command)
                    .disabled(!model.hasImage)
                Button("Rotate Right") { model.rotate(clockwise: true) }
                    .keyboardShortcut("]", modifiers: .command)
                    .disabled(!model.hasImage)
                Button("Crop") { model.cropMode.toggle() }
                    .keyboardShortcut("k", modifiers: .command)
                    .disabled(!model.hasImage)
                Divider()
                Button("Exposure −0.1 EV") { model.settings.exposure = max(-4, ((model.settings.exposure - 0.1) * 100).rounded() / 100) }
                    .keyboardShortcut("1", modifiers: .command)
                    .disabled(!model.hasImage)
                Button("Exposure +0.1 EV") { model.settings.exposure = min(4, ((model.settings.exposure + 0.1) * 100).rounded() / 100) }
                    .keyboardShortcut("2", modifiers: .command)
                    .disabled(!model.hasImage)
                Divider()
                Button("Reset All Adjustments") { model.resetAll() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(!model.hasImage)
            }
            CommandGroup(after: .toolbar) {
                Divider()
                Button("Zoom In") { model.zoomIn() }
                    .keyboardShortcut("+", modifiers: .command)
                Button("Zoom Out") { model.zoomOut() }
                    .keyboardShortcut("-", modifiers: .command)
                Button("Fit to Window") { model.zoom = nil }
                    .keyboardShortcut("0", modifiers: .command)
                Button("Actual Size (100 %)") { model.setZoom(1) }
                    .keyboardShortcut("0", modifiers: [.command, .option])
                Divider()
                Picker("Viewer Background", selection: $viewerBackground) {
                    ForEach(ViewerBackground.allCases) { Text($0.rawValue).tag($0) }
                }
            }
            CommandMenu("Photo") {
                Button("Previous Photo") { model.selectNext(-1) }
                    .keyboardShortcut(.leftArrow, modifiers: .command)
                Button("Next Photo") { model.selectNext(1) }
                    .keyboardShortcut(.rightArrow, modifiers: .command)
                Divider()
                Button("Show Before / After") {
                    model.compareMode = model.compareMode == .after ? .before : .after
                }
                .keyboardShortcut("y", modifiers: .command)
                Button("Split Before / After") {
                    model.compareMode = model.compareMode == .split ? .after : .split
                }
                .keyboardShortcut("y", modifiers: [.command, .shift])
                Button("Exposure Warning") { model.exposureWarning.toggle() }
                    .keyboardShortcut("w", modifiers: [.command, .shift])
                Divider()
                Menu("Rating (keys 0–5)") {
                    ForEach(0...5, id: \.self) { n in
                        Button(n == 0 ? "No Rating" : String(repeating: "★", count: n)) { model.setRating(n) }
                    }
                }
                Menu("Color Tag") {
                    ForEach(ColorTag.allCases) { t in
                        Button(t.name) { model.setColorTag(t) }
                    }
                }
                Button("Add to New Album…") { model.newAlbum(addingCurrent: true) }
                    .disabled(model.selected == nil)
            }
        }
    }
}
