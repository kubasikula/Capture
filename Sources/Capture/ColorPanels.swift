import SwiftUI

private let rainbow: [Color] = stride(from: 0.0, through: 360.0, by: 30).map {
    let (r, g, b) = HSL.toRGB($0, 1, 0.5)
    return Color(red: r, green: g, blue: b)
}

private func hueColor(_ h: Double, s: Double = 0.75, l: Double = 0.5) -> Color {
    let (r, g, b) = HSL.toRGB(h, s, l)
    return Color(red: r, green: g, blue: b)
}

/// Small tab bar used inside sections.
struct SectionTabs<T: Hashable>: View {
    let items: [(T, String)]
    @Binding var selection: T

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items.indices, id: \.self) { i in
                let (value, title) = items[i]
                Button { selection = value } label: {
                    VStack(spacing: 3) {
                        Text(title)
                            .font(.system(size: 11, weight: selection == value ? .semibold : .regular))
                            .foregroundColor(selection == value ? .accentColor : .secondary)
                        Rectangle()
                            .fill(selection == value ? Color.accentColor : Color.clear)
                            .frame(height: 2)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private func eyedropperButton(_ model: AppModel, _ mode: PickMode, help: String) -> some View {
    Button {
        model.pickMode = model.pickMode == mode ? .none : mode
    } label: {
        Image(systemName: "eyedropper")
            .foregroundColor(model.pickMode == mode ? .accentColor : .secondary)
    }
    .buttonStyle(.plain)
    .help(help)
}

private func hslSliders(_ binding: Binding<HSLAdjust>) -> some View {
    VStack(spacing: 4) {
        ValueSlider(title: "Hue", value: binding.hue, range: -100...100, format: "%+.0f", resetValue: 0)
        ValueSlider(title: "Saturation", value: binding.saturation, range: -100...100, format: "%+.0f", resetValue: 0)
        ValueSlider(title: "Lightness", value: binding.lightness, range: -100...100, format: "%+.0f", resetValue: 0)
    }
}

// MARK: - Base characteristics

struct BaseCharacteristicsSection: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        PanelSection(title: "Base Characteristics", onReset: { model.settings.baseCurve = .standard }) {
            Picker("Profile", selection: $model.rawEngine) {
                ForEach(RawEngine.allCases) { Text($0.rawValue).tag($0) }
            }
            .help("RAW engine that turns the sensor data into colors")
            Picker("Curve", selection: $model.settings.baseCurve) {
                ForEach(BaseCurve.allCases) { Text($0.rawValue).tag($0) }
            }
            HStack {
                Text("Engine").font(.system(size: 12)).foregroundColor(.secondary)
                Spacer()
                Text(model.engineName.isEmpty ? "–" : model.engineName).font(.system(size: 12))
            }
        }
    }
}

// MARK: - Color editor

struct ColorEditorSection: View {
    enum Tab: Hashable { case basic, advanced, skin }
    @EnvironmentObject var model: AppModel
    @State private var tab: Tab = .basic

    var body: some View {
        PanelSection(title: "Color Editor", onReset: {
            model.settings.colorBasic = Array(repeating: HSLAdjust(), count: ColorRange.allCases.count)
            model.settings.colorAdvanced = []
            model.settings.skinTone = SkinToneSettings()
        }) {
            SectionTabs(items: [(.basic, "Basic"), (.advanced, "Advanced"), (.skin, "Skin Tone")], selection: $tab)
            switch tab {
            case .basic: basic
            case .advanced: advanced
            case .skin: skin
            }
        }
    }

    private var basic: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                ForEach(ColorRange.allCases.dropFirst()) { r in swatch(r) }
                swatch(.all)
            }
            Text(model.selectedColorRange.name).font(.system(size: 11)).foregroundColor(.secondary)
            hslSliders(Binding(
                get: { model.settings.colorBasic[model.selectedColorRange.rawValue] },
                set: { model.settings.colorBasic[model.selectedColorRange.rawValue] = $0 }
            ))
            HStack {
                Spacer()
                eyedropperButton(model, .colorBasic, help: "Pick a color in the photo to select its range")
            }
        }
    }

    private func swatch(_ r: ColorRange) -> some View {
        let selected = model.selectedColorRange == r
        let edited = !model.settings.colorBasic[r.rawValue].isZero
        return Button { model.selectedColorRange = r } label: {
            Group {
                if r == .all {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(AngularGradient(colors: rainbow, center: .center))
                } else {
                    RoundedRectangle(cornerRadius: 3).fill(hueColor(r.center))
                }
            }
            .frame(width: 20, height: 20)
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(selected ? Color.white : Color.clear, lineWidth: 2))
            .overlay(alignment: .bottomTrailing) {
                if edited { Circle().fill(Color.white).frame(width: 5, height: 5).offset(x: 2, y: 2) }
            }
        }
        .buttonStyle(.plain)
        .help(r.name)
    }

    private var advanced: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Pick colors in the photo to add ranges.").font(.caption).foregroundColor(.secondary)
                Spacer()
                eyedropperButton(model, .colorAdvanced, help: "Pick a color to add a custom range")
            }
            ForEach(model.settings.colorAdvanced) { range in
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 3).fill(hueColor(range.center)).frame(width: 18, height: 18)
                    Text(String(format: "Hue %.0f°", range.center)).font(.system(size: 12))
                    Spacer()
                    Button {
                        model.settings.colorAdvanced.removeAll { $0.id == range.id }
                    } label: { Image(systemName: "trash") }
                    .buttonStyle(.plain).foregroundColor(.secondary)
                }
                .padding(4)
                .background(model.selectedAdvancedID == range.id ? Color(white: 0.25) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
                .onTapGesture { model.selectedAdvancedID = range.id }
            }
            if let id = model.selectedAdvancedID,
               let i = model.settings.colorAdvanced.firstIndex(where: { $0.id == id }) {
                ValueSlider(title: "Range", value: Binding(
                    get: { model.settings.colorAdvanced[i].halfWidth },
                    set: { model.settings.colorAdvanced[i].halfWidth = $0 }
                ), range: 5...90, format: "%.0f°", resetValue: 25)
                hslSliders(Binding(
                    get: { model.settings.colorAdvanced[i].adjust },
                    set: { model.settings.colorAdvanced[i].adjust = $0 }
                ))
            }
        }
    }

    private var skin: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(hueColor(model.settings.skinTone.center, s: model.settings.skinTone.targetSaturation,
                                   l: model.settings.skinTone.targetLightness))
                    .frame(width: 22, height: 22)
                Text("Skin color").font(.system(size: 12))
                Spacer()
                eyedropperButton(model, .skinTone, help: "Pick a typical skin tone")
            }
            ValueSlider(title: "Range", value: $model.settings.skinTone.halfWidth, range: 5...60, format: "%.0f°", resetValue: 25)
            hslSliders($model.settings.skinTone.adjust)
            Text("UNIFORMITY").font(.system(size: 10, weight: .semibold)).foregroundColor(.secondary).padding(.top, 4)
            ValueSlider(title: "Hue", value: $model.settings.skinTone.uniformHue, range: 0...100, format: "%.0f", resetValue: 0)
            ValueSlider(title: "Saturation", value: $model.settings.skinTone.uniformSaturation, range: 0...100, format: "%.0f", resetValue: 0)
            ValueSlider(title: "Lightness", value: $model.settings.skinTone.uniformLightness, range: 0...100, format: "%.0f", resetValue: 0)
        }
    }
}

// MARK: - Color balance

struct ColorBalanceSection: View {
    enum Tab: Hashable { case master, threeWay, shadow, midtone, highlight }
    @EnvironmentObject var model: AppModel
    @State private var tab: Tab = .threeWay

    var body: some View {
        PanelSection(title: "Color Balance", onReset: { model.settings.colorBalance = ColorBalanceSettings() }) {
            SectionTabs(items: [(.master, "Master"), (.threeWay, "3-Way"), (.shadow, "Shadow"),
                                (.midtone, "Midtone"), (.highlight, "Highlight")], selection: $tab)
            switch tab {
            case .master: single($model.settings.colorBalance.master)
            case .shadow: single($model.settings.colorBalance.shadow)
            case .midtone: single($model.settings.colorBalance.midtone)
            case .highlight: single($model.settings.colorBalance.highlight)
            case .threeWay:
                HStack(alignment: .top, spacing: 6) {
                    small("Shadow", $model.settings.colorBalance.shadow)
                    small("Midtone", $model.settings.colorBalance.midtone)
                    small("Highlight", $model.settings.colorBalance.highlight)
                }
            }
        }
    }

    private func single(_ wheel: Binding<ColorWheel>) -> some View {
        VStack(spacing: 6) {
            ColorWheelView(wheel: wheel).frame(width: 190, height: 190)
            ValueSlider(title: "Lightness", value: wheel.lightness, range: -100...100, format: "%+.0f", resetValue: 0)
            HStack {
                Text(String(format: "Hue %.0f°   Amount %.0f", wheel.wrappedValue.angle, wheel.wrappedValue.amount * 100))
                    .font(.system(size: 11).monospacedDigit()).foregroundColor(.secondary)
                Spacer()
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func small(_ title: String, _ wheel: Binding<ColorWheel>) -> some View {
        VStack(spacing: 4) {
            ColorWheelView(wheel: wheel).frame(width: 84, height: 84)
            Text(title).font(.system(size: 10)).foregroundColor(.secondary)
            ResettableSlider(value: wheel.lightness, range: -100...100, resetValue: 0, track: nil,
                             onReset: { wheel.wrappedValue.lightness = 0 })
                .frame(height: 16)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Hue ring with a draggable point: direction = color, distance from center = amount.
struct ColorWheelView: View {
    @Binding var wheel: ColorWheel
    @State private var lastClick: Date?

    var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            let radius = size / 2 - 6
            let c = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let a = wheel.angle * .pi / 180
            let knob = CGPoint(x: c.x + CGFloat(cos(a) * wheel.amount) * radius,
                               y: c.y + CGFloat(sin(a) * wheel.amount) * radius)
            ZStack {
                Circle()
                    .strokeBorder(AngularGradient(colors: rainbow, center: .center), lineWidth: 4)
                    .frame(width: radius * 2 + 4, height: radius * 2 + 4)
                Circle()
                    .fill(RadialGradient(colors: [Color(white: 0.2), Color(white: 0.12)], center: .center,
                                         startRadius: 0, endRadius: radius))
                    .frame(width: radius * 2 - 4, height: radius * 2 - 4)
                Circle()
                    .stroke(Color.white, lineWidth: 1.5)
                    .background(Circle().fill(hueColor(wheel.angle, s: wheel.amount, l: 0.5)))
                    .frame(width: 11, height: 11)
                    .position(knob)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        let dx = Double(v.location.x - c.x), dy = Double(v.location.y - c.y)
                        let dist = min(1, (dx * dx + dy * dy).squareRoot() / Double(radius))
                        var ang = atan2(dy, dx) * 180 / .pi
                        if ang < 0 { ang += 360 }
                        wheel.angle = ang
                        wheel.amount = dist
                    }
                    .onEnded { v in
                        if abs(v.translation.width) < 2 && abs(v.translation.height) < 2 {
                            let now = Date()
                            if let last = lastClick, now.timeIntervalSince(last) < 0.35 {
                                wheel.amount = 0
                                lastClick = nil
                            } else { lastClick = now }
                        }
                    }
            )
            .help("Drag to tint, double-click to reset")
        }
    }
}

// MARK: - Black & white

struct BlackWhiteSection: View {
    enum Tab: Hashable { case sensitivity, split }
    @EnvironmentObject var model: AppModel
    @State private var tab: Tab = .sensitivity

    var body: some View {
        PanelSection(title: "Black & White", onReset: { model.settings.blackWhite = BlackWhiteSettings() },
                     startExpanded: false) {
            Toggle("Enable Black & White", isOn: $model.settings.blackWhite.enabled)
            SectionTabs(items: [(.sensitivity, "Color Sensitivity"), (.split, "Split Tones")], selection: $tab)
            switch tab {
            case .sensitivity:
                ValueSlider(title: "Red", value: $model.settings.blackWhite.red, range: -100...100, format: "%+.0f", resetValue: 0)
                ValueSlider(title: "Yellow", value: $model.settings.blackWhite.yellow, range: -100...100, format: "%+.0f", resetValue: 0)
                ValueSlider(title: "Green", value: $model.settings.blackWhite.green, range: -100...100, format: "%+.0f", resetValue: 0)
                ValueSlider(title: "Cyan", value: $model.settings.blackWhite.cyan, range: -100...100, format: "%+.0f", resetValue: 0)
                ValueSlider(title: "Blue", value: $model.settings.blackWhite.blue, range: -100...100, format: "%+.0f", resetValue: 0)
                ValueSlider(title: "Magenta", value: $model.settings.blackWhite.magenta, range: -100...100, format: "%+.0f", resetValue: 0)
            case .split:
                Text("HIGHLIGHTS").font(.system(size: 10, weight: .semibold)).foregroundColor(.secondary)
                ValueSlider(title: "Hue", value: $model.settings.blackWhite.highlightHue, range: 0...360, format: "%.0f°",
                            resetValue: 40, track: rainbow)
                ValueSlider(title: "Saturation", value: $model.settings.blackWhite.highlightSaturation, range: 0...100,
                            format: "%.0f", resetValue: 0)
                Text("SHADOWS").font(.system(size: 10, weight: .semibold)).foregroundColor(.secondary)
                ValueSlider(title: "Hue", value: $model.settings.blackWhite.shadowHue, range: 0...360, format: "%.0f°",
                            resetValue: 220, track: rainbow)
                ValueSlider(title: "Saturation", value: $model.settings.blackWhite.shadowSaturation, range: 0...100,
                            format: "%.0f", resetValue: 0)
            }
        }
    }
}

// MARK: - Normalize

struct NormalizeSection: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        PanelSection(title: "Normalize", onReset: { model.settings.normalize = NormalizeSettings() },
                     startExpanded: false) {
            Text("1. On the reference photo, pick the color to match (optional; without it the area becomes neutral gray). 2. On this photo, pick the area that should get that color.")
                .font(.caption).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                swatch(model.normalizeTarget)
                Text("Target").font(.system(size: 12))
                Spacer()
                eyedropperButton(model, .normalizeTarget, help: "Pick the target color")
                Button("Clear") { model.normalizeTarget = nil }
                    .controlSize(.small)
                    .disabled(model.normalizeTarget == nil)
            }
            HStack(spacing: 10) {
                swatch(model.settings.normalize.source)
                Text(model.settings.normalize.isActive ? "Normalized" : "Area to normalize").font(.system(size: 12))
                Spacer()
                eyedropperButton(model, .normalizeSource, help: "Pick the area to normalize")
            }
        }
    }

    private func swatch(_ c: RGBColor?) -> some View {
        Group {
            if let c = c {
                // Stored linear: show roughly as display color.
                RoundedRectangle(cornerRadius: 3).fill(Color(red: pow(c.r, 1 / 2.2), green: pow(c.g, 1 / 2.2), blue: pow(c.b, 1 / 2.2)))
            } else {
                RoundedRectangle(cornerRadius: 3).stroke(Color(white: 0.5), lineWidth: 1)
            }
        }
        .frame(width: 20, height: 20)
    }
}
