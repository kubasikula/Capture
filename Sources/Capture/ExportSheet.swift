import SwiftUI

struct ExportSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.presentationMode) private var presentationMode

    @AppStorage("export.format") private var format: ExportFormat = .jpeg
    @AppStorage("export.quality") private var quality: Double = 90
    @AppStorage("export.colorSpace") private var colorSpace: ExportColorSpace = .sRGB
    @AppStorage("export.limitSize") private var limitSize = false
    @AppStorage("export.longSide") private var longSide = 3000
    @AppStorage("export.keepMetadata") private var keepMetadata = true
    @State private var estimate = ""
    @State private var estimateRequest = 0

    private var options: ExportOptions {
        ExportOptions(format: format, quality: quality, colorSpace: colorSpace,
                      limitSize: limitSize, longSide: max(100, longSide), keepMetadata: keepMetadata)
    }

    private func updateEstimate() {
        estimateRequest += 1
        let n = estimateRequest
        model.estimateExportSize(options) { if n == estimateRequest { estimate = $0 } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Export").font(.title2.weight(.semibold))

            Form {
                Picker("Format", selection: $format) {
                    ForEach(ExportFormat.allCases) { Text($0.rawValue).tag($0) }
                }
                if format == .jpeg {
                    HStack {
                        Slider(value: $quality, in: 10...100, step: 1) { Text("Quality") }
                        Text("\(Int(quality))").monospacedDigit().frame(width: 32, alignment: .trailing)
                    }
                }
                Picker("Color space", selection: $colorSpace) {
                    ForEach(ExportColorSpace.allCases) { Text($0.rawValue).tag($0) }
                }
                Toggle("Limit size", isOn: $limitSize)
                if limitSize {
                    HStack {
                        Text("Long side")
                        TextField("", value: $longSide, formatter: NumberFormatter())
                            .frame(width: 80)
                        Text("px")
                    }
                }
                Toggle("Keep camera metadata (EXIF)", isOn: $keepMetadata)
            }

            HStack(spacing: 6) {
                Image(systemName: "doc").foregroundColor(.secondary)
                Text(estimate.isEmpty ? "Estimating file size…" : "Estimated file: \(estimate)")
                    .monospacedDigit()
            }
            .font(.callout)

            Text("The original file is never changed.")
                .font(.caption)
                .foregroundColor(.secondary)

            HStack {
                Spacer()
                Button("Cancel") { presentationMode.wrappedValue.dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Export…") {
                    let options = ExportOptions(
                        format: format,
                        quality: quality,
                        colorSpace: colorSpace,
                        limitSize: limitSize,
                        longSide: max(100, longSide),
                        keepMetadata: keepMetadata
                    )
                    presentationMode.wrappedValue.dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                        model.export(options: options)
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear { updateEstimate() }
        .onChange(of: format) { _ in updateEstimate() }
        .onChange(of: quality) { _ in updateEstimate() }
        .onChange(of: limitSize) { _ in updateEstimate() }
        .onChange(of: longSide) { _ in updateEstimate() }
    }
}
