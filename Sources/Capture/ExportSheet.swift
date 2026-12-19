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
    }
}
