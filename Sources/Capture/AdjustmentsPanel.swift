import SwiftUI

struct AdjustmentsPanel: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HistogramView(histogram: model.histogram)
                    .frame(height: 110)
                infoBlock

                PanelSection(title: "Light", onReset: resetLight) {
                    AdjustSlider(title: "Exposure", key: \.exposure, range: -4...4, format: "%+.2f EV")
                    AdjustSlider(title: "Brightness", key: \.brightness)
                    AdjustSlider(title: "Contrast", key: \.contrast)
                    AdjustSlider(title: "Highlights", key: \.highlights)
                    AdjustSlider(title: "Shadows", key: \.shadows)
                }

                PanelSection(title: "White Balance", onReset: {
                    model.settings.temperature = 0
                    model.settings.tint = 0
                }) {
                    AdjustSlider(title: "Temperature", key: \.temperature,
                                 track: [Color(red: 0.3, green: 0.5, blue: 1), Color(red: 1, green: 0.8, blue: 0.3)])
                    AdjustSlider(title: "Tint", key: \.tint,
                                 track: [Color(red: 0.3, green: 0.85, blue: 0.4), Color(red: 0.9, green: 0.35, blue: 0.85)])
                }

                PanelSection(title: "Color", onReset: {
                    model.settings.saturation = 0
                    model.settings.vibrance = 0
                }) {
                    AdjustSlider(title: "Saturation", key: \.saturation)
                    AdjustSlider(title: "Vibrance", key: \.vibrance)
                }

                PanelSection(title: "Curve", onReset: { model.settings.curve = EditSettings.defaultCurve }) {
                    CurveEditor(points: $model.settings.curve)
                        .frame(height: 220)
                }

                PanelSection(title: "Detail", onReset: {
                    model.settings.sharpening = 0
                    model.settings.noiseReduction = 0
                }) {
                    AdjustSlider(title: "Sharpening", key: \.sharpening, range: 0...100)
                    AdjustSlider(title: "Noise Reduction", key: \.noiseReduction, range: 0...100)
                }

                PanelSection(title: "Crop & Rotate", onReset: model.resetGeometry) {
                    Picker("Aspect", selection: $model.cropAspect) {
                        ForEach(CropAspect.allCases) { Text($0.rawValue).tag($0) }
                    }
                    AdjustSlider(title: "Straighten", key: \.straighten, range: -45...45, format: "%+.1f°")
                    HStack {
                        Button { model.rotate(clockwise: false) } label: { Image(systemName: "rotate.left") }
                        Button { model.rotate(clockwise: true) } label: { Image(systemName: "rotate.right") }
                        Spacer()
                        Button(model.cropMode ? "Done" : "Crop…") { model.cropMode.toggle() }
                    }
                }

                PanelSection(title: "Settings", onReset: nil, startExpanded: false) {
                    Picker("RAW engine", selection: $model.rawEngine) {
                        ForEach(RawEngine.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Text("If a photo does not open with one engine, Capture tries the other one automatically.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack {
                    Button("Copy") { model.copySettings() }
                        .help("Copy adjustments (⇧⌘C)")
                    Button("Paste") { model.pasteSettings() }
                        .disabled(!model.canPaste)
                        .help("Paste adjustments onto this photo (⇧⌘V)")
                    Spacer()
                    Button("Reset All") { model.resetAll() }
                }
                .padding(.top, 4)
            }
            .padding(12)
            .disabled(!model.hasImage)
        }
        .background(Color(white: 0.14))
    }

    private var infoBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(model.metadata, id: \.self) { line in
                Text(line)
            }
            if model.pixelSize != .zero {
                Text("\(Int(model.pixelSize.width)) × \(Int(model.pixelSize.height))  ·  \(model.engineName)")
            }
        }
        .font(.caption)
        .foregroundColor(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func resetLight() {
        model.settings.exposure = 0
        model.settings.brightness = 0
        model.settings.contrast = 0
        model.settings.highlights = 0
        model.settings.shadows = 0
    }
}

struct PanelSection<Content: View>: View {
    let title: String
    let onReset: (() -> Void)?
    var startExpanded = true
    @ViewBuilder let content: () -> Content
    @State private var expanded: Bool?

    var body: some View {
        let isOpen = expanded ?? startExpanded
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button {
                    expanded = !isOpen
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .frame(width: 10)
                        Text(title.uppercased())
                            .font(.system(size: 11, weight: .semibold))
                            .tracking(0.6)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Spacer()
                if let onReset = onReset, isOpen {
                    Button(action: onReset) {
                        Image(systemName: "arrow.counterclockwise")
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(.secondary)
                    .help("Reset \(title)")
                }
            }
            if isOpen {
                content()
            }
        }
        .padding(10)
        .background(Color(white: 0.17), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct AdjustSlider: View {
    @EnvironmentObject var model: AppModel
    let title: String
    let key: WritableKeyPath<EditSettings, Double>
    var range: ClosedRange<Double> = -100...100
    var format: String = "%+.0f"
    var track: [Color]? = nil

    var body: some View {
        let binding = Binding<Double>(
            get: { model.settings[keyPath: key] },
            set: { model.settings[keyPath: key] = $0 }
        )
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(valueText(binding.wrappedValue))
                    .monospacedDigit()
                    .foregroundColor(binding.wrappedValue == 0 ? .secondary : .primary)
            }
            .font(.system(size: 12))
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { binding.wrappedValue = 0 }
            .help("Double-click to reset")

            Slider(value: binding, in: range)
                .controlSize(.small)
                .background(
                    Group {
                        if let colors = track {
                            LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
                                .frame(height: 3)
                                .clipShape(Capsule())
                                .opacity(0.8)
                        }
                    }
                )
        }
    }

    private func valueText(_ v: Double) -> String {
        if format == "%+.0f" && abs(v) < 0.5 { return "0" }
        return String(format: format, v)
    }
}
