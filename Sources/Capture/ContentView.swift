import SwiftUI

struct ContentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ViewerView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                AdjustmentsPanel()
                    .frame(width: 310)
            }
            Divider()
            FilmstripView()
                .frame(height: 104)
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
