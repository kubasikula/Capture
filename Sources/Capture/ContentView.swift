import SwiftUI

struct ContentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 0) {
            LeftPanel()
                .frame(width: 320)
            Divider()
            VStack(spacing: 0) {
                ViewerHeader()
                ViewerView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                ViewerInfoBar()
            }
            Divider()
            FilmstripView()
                .frame(width: 210)
        }
        .background(Color(white: 0.11))
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button { model.showOpenPanel() } label: {
                    Label("Open", systemImage: "folder")
                }
                .help("Open a folder or photo (⌘O)")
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
