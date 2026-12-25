import SwiftUI

struct ContentView: View {
    @EnvironmentObject var model: AppModel

    private var toolSelection: Binding<Int> {
        Binding(
            get: { model.pickMode == .whiteBalance ? 2 : (model.tool == .zoom ? 1 : 0) },
            set: { v in
                switch v {
                case 2: model.pickMode = .whiteBalance
                case 1: model.pickMode = .none; model.tool = .zoom
                default: model.pickMode = .none; model.tool = .hand
                }
            }
        )
    }

    var body: some View {
        HStack(spacing: 0) {
            if !model.fullScreenView {
                LeftPanel()
                    .frame(width: 320)
                Divider()
            }
            VStack(spacing: 0) {
                if !model.fullScreenView { ViewerHeader() }
                ViewerView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if !model.fullScreenView { ViewerInfoBar() }
            }
            if !model.fullScreenView {
                Divider()
                FilmstripView()
                    .frame(width: 210)
            }
        }
        .background(Color(white: 0.11))
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button { model.showOpenPanel() } label: {
                    Label("Open", systemImage: "folder")
                }
                .help("Open a folder, or import only the photos you select (⌘O)")
            }
            ToolbarItemGroup(placement: .principal) {
                Picker("Compare", selection: $model.compareMode) {
                    ForEach(CompareMode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 200)
                .disabled(!model.hasImage || model.cropMode)
                .help("Compare with the unedited photo (⌘Y)")
                ZoomControls()
                    .padding(.leading, 12)
                Picker("Tool", selection: toolSelection) {
                    Image(systemName: "hand.raised").help("Hand: drag to move a zoomed photo (H)").tag(0)
                    Image(systemName: "plus.magnifyingglass").help("Zoom: click to zoom in, ⌥-click to zoom out (Z)").tag(1)
                    Image(systemName: "eyedropper").help("White balance picker (W)").tag(2)
                }
                .pickerStyle(.segmented)
                .frame(width: 110)
                .padding(.leading, 12)
                .disabled(!model.hasImage)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button { model.rotate(clockwise: false) } label: {
                    Label("Rotate Left", systemImage: "rotate.left")
                }
                .disabled(!model.hasImage)
                .help("Rotate left (⌘[)")
                Button { model.rotate(clockwise: true) } label: {
                    Label("Rotate Right", systemImage: "rotate.right")
                }
                .disabled(!model.hasImage)
                .help("Rotate right (⌘])")
                Toggle(isOn: $model.exposureWarning) {
                    Label("Exposure Warning", systemImage: "exclamationmark.triangle")
                }
                .disabled(!model.hasImage)
                .help("Show clipped highlights in red (⌘⇧W)")
                Toggle(isOn: $model.cropMode) {
                    Label("Crop", systemImage: "crop")
                }
                .disabled(!model.hasImage)
                .help("Crop and straighten (⌘K)")
                Button { model.showExport = true } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .disabled(!model.hasImage)
                .help("Export JPEG or TIFF (⌘E)")
            }
        }
        .navigationTitle(model.selected?.lastPathComponent ?? "Capture")
        .sheet(isPresented: $model.showExport) {
            ExportSheet().environmentObject(model)
        }
    }
}
