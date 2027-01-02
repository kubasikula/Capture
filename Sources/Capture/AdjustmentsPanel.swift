import SwiftUI
import AppKit

enum AdjustPage: String { case lens, color, exposure, details }

struct AdjustmentsPanel: View {
    let page: AdjustPage
    @EnvironmentObject var model: AppModel
    @State private var curveChannel: CurveChannel = .rgb
    @ObservedObject private var order = SectionOrder.shared
    @State private var sectionFrames: [String: CGRect] = [:]
    @State private var draggingID: String?
    @State private var dragOffset: CGFloat = 0
    @State private var hoverTarget: String?

    /// The section a dragged section would land on, given how far it was dragged.
    private func dropTarget(_ id: String, _ dy: CGFloat) -> String? {
        guard let frame = sectionFrames[id], abs(dy) > 8 else { return nil }
        let mid = frame.midY + dy
        let others = order.ids(for: page).filter { $0 != id }.compactMap { o in sectionFrames[o].map { (o, $0) } }
        guard !others.isEmpty else { return nil }
        let target = others.first { $0.1.minY <= mid && mid <= $0.1.maxY }
            ?? others.min { abs($0.1.midY - mid) < abs($1.1.midY - mid) }!
        return target.0
    }

    /// Whether the dragged section goes below (true) or above (false) the target.
    private func dropsBelow(_ target: String) -> Bool {
        guard let d = draggingID else { return false }
        let ids = order.ids(for: page)
        return (ids.firstIndex(of: d) ?? 0) < (ids.firstIndex(of: target) ?? 0)
    }

    private func finishDrag(_ id: String, _ dy: CGFloat) {
        defer { draggingID = nil; dragOffset = 0; hoverTarget = nil }
        if let target = dropTarget(id, dy) { order.move(id, onto: target, in: page) }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Always visible.
            VStack(spacing: 6) {
                HistogramView(histogram: model.histogram)
                    .frame(height: 120)
                ShotInfoBar(info: model.shotInfo)
            }
            .padding(10)
            .background(Color(white: 0.12))
            Divider()

            if page != .lens, let l = model.selectedLayer {
                HStack(spacing: 6) {
                    Image(systemName: "square.3.stack.3d")
                    Text("Editing layer “\(l.name)”").font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Spacer()
                    Button("Background") { model.selectedLayerID = nil }
                        .font(.system(size: 11))
                        .help("Go back to editing the whole photo")
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Color.accentColor.opacity(0.25))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(order.ids(for: page), id: \.self) { id in
                        section(id)
                            .environment(\.editsBackground, page == .lens || Self.backgroundOnly.contains(id))
                            .environment(\.panelReorder, PanelReorder(
                                id: id, page: page, order: order,
                                changed: { dy in
                                    draggingID = id
                                    dragOffset = dy
                                    hoverTarget = dropTarget(id, dy)
                                },
                                ended: { dy in finishDrag(id, dy) }))
                            .background(GeometryReader { g in
                                Color.clear.preference(key: SectionFramesKey.self,
                                                       value: [id: g.frame(in: .named("sections"))])
                            })
                            .overlay(alignment: hoverTarget == id && dropsBelow(id) ? .bottom : .top) {
                                if hoverTarget == id {
                                    // Where the dragged tool will be inserted.
                                    RoundedRectangle(cornerRadius: 2)
                                        .fill(Color.accentColor)
                                        .frame(height: 4)
                                        .offset(y: dropsBelow(id) ? 6 : -6)
                                        .shadow(color: Color.accentColor.opacity(0.8), radius: 4)
                                }
                            }
                            .opacity(draggingID == id ? 0.75 : 1)
                            .offset(y: draggingID == id ? dragOffset : 0)
                            .zIndex(draggingID == id ? 1 : 0)
                            .shadow(color: .black.opacity(draggingID == id ? 0.6 : 0), radius: 10)
                    }
                    infoBlock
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
                .padding(10)
                .coordinateSpace(name: "sections")
                .onPreferenceChange(SectionFramesKey.self) { sectionFrames = $0 }
                .disabled(model.selected == nil)
            }
        }
        .background(Color(white: 0.14))
    }

    // MARK: - Pages (sections can be reordered by dragging their title)

    /// Sections that always edit the Background, also while a layer is selected.
    static let backgroundOnly: Set<String> = ["styles", "base", "spots", "navigator", "focus", "settings", "layers", "portrait"]

    static let defaultOrder: [AdjustPage: [String]] = [
        .lens: ["lensCorrection", "purple", "crop", "rotation", "keystone", "grid"],
        .color: ["styles", "layers", "base", "wb", "colorEditor", "colorBalance", "bw", "normalize"],
        .exposure: ["layers", "exposure", "hdr", "levels", "curve", "clarity", "dehaze", "vignette"],
        .details: ["navigator", "focus", "layers", "sharpening", "noise", "grain", "spots", "portrait", "moire", "settings"],
    ]

    @ViewBuilder private func section(_ id: String) -> some View {
        switch id {
        case "styles": StylesSection()
        case "base": BaseCharacteristicsSection()
        case "wb": whiteBalance
        case "colorEditor": ColorEditorSection()
        case "colorBalance": ColorBalanceSection()
        case "bw": BlackWhiteSection()
        case "normalize": NormalizeSection()
        case "exposure": exposureSection
        case "hdr": hdrSection
        case "levels": levelsSection
        case "curve": curveSection
        case "clarity": claritySection
        case "dehaze": dehazeSection
        case "vignette": vignetteSection
        case "navigator": NavigatorSection()
        case "focus": FocusSection()
        case "sharpening": SharpeningSection()
        case "noise": NoiseReductionSection()
        case "grain": FilmGrainSection()
        case "spots": SpotRemovalSection()
        case "layers": LayersSection()
        case "moire": MoireSection()
        case "portrait": PortraitSection()
        case "lensCorrection": LensCorrectionSection()
        case "purple": PurpleFringingSection()
        case "crop": CropSection()
        case "rotation": RotationFlipSection()
        case "keystone": KeystoneSection()
        case "grid": GridSection()
        case "settings": settingsSection
        default: EmptyView()
        }
    }

    private var exposureSection: some View {
        PanelSection(title: "Exposure", onReset: {
            model.target.exposure = 0
            model.target.contrast = 0
            model.target.brightness = 0
            model.target.saturation = 0
            model.target.vibrance = 0
        }) {
            AdjustSlider(title: "Exposure", key: \.exposure, range: -4...4, format: "%+.2f")
            AdjustSlider(title: "Contrast", key: \.contrast)
            AdjustSlider(title: "Brightness", key: \.brightness)
            AdjustSlider(title: "Saturation", key: \.saturation)
            AdjustSlider(title: "Vibrance", key: \.vibrance)
        }
    }

    private var hdrSection: some View {
        PanelSection(title: "High Dynamic Range", onReset: {
            model.target.highlights = 0
            model.target.shadows = 0
            model.target.whites = 0
            model.target.blacks = 0
        }) {
            AdjustSlider(title: "Highlight", key: \.highlights)
            AdjustSlider(title: "Shadow", key: \.shadows)
            AdjustSlider(title: "White", key: \.whites)
            AdjustSlider(title: "Black", key: \.blacks)
        }
    }

    private var levelsSection: some View {
        PanelSection(title: "Levels", onReset: { model.target.levels = Levels() }) {
            LevelsEditor()
        }
    }

    private var claritySection: some View {
        PanelSection(title: "Clarity", onReset: {
            model.target.clarity = 0
            model.target.structure = 0
            model.target.clarityMethod = .natural
        }) {
            Picker("Method", selection: $model.target.clarityMethod) {
                ForEach(ClarityMethod.allCases) { Text($0.rawValue).tag($0) }
            }
            AdjustSlider(title: "Clarity", key: \.clarity)
            AdjustSlider(title: "Structure", key: \.structure)
        }
    }

    private var dehazeSection: some View {
        PanelSection(title: "Dehaze", onReset: {
            model.target.dehaze = 0
            model.target.hazeColor = nil
        }) {
            AdjustSlider(title: "Amount", key: \.dehaze)
            HStack {
                Text("Haze Tone").font(.system(size: 12))
                Spacer()
                Picker("", selection: hazeAuto) {
                    Text("Auto").tag(true)
                    Text("Custom").tag(false)
                }
                .labelsHidden()
                .frame(width: 100)
                ColorPicker("", selection: hazeColor, supportsOpacity: false)
                    .labelsHidden()
                    .disabled(model.target.hazeColor == nil)
            }
        }
    }

    private var vignetteSection: some View {
        PanelSection(title: "Vignetting", onReset: {
            model.target.vignette = 0
            model.target.vignetteMethod = .ellipticOnCrop
        }) {
            AdjustSlider(title: "Amount", key: \.vignette)
            Picker("Method", selection: $model.target.vignetteMethod) {
                ForEach(VignetteMethod.allCases) { Text($0.rawValue).tag($0) }
            }
        }
    }

    private var settingsSection: some View {
        PanelSection(title: "Settings", onReset: nil, startExpanded: false) {
            Picker("RAW engine", selection: $model.rawEngine) {
                ForEach(RawEngine.allCases) { Text($0.rawValue).tag($0) }
            }
            Text("If a photo does not open with one engine, Capture tries the other one automatically.")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !model.lastOpenInfo.isEmpty {
                Text(model.lastOpenInfo)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            if !model.editTiming.isEmpty {
                Text(model.editTiming)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - White balance

    private var whiteBalance: some View {
        PanelSection(title: "White Balance", onReset: {
            model.target.wbKelvin = nil
            model.target.wbTint = nil
        }, accessory: AnyView(
            Button { model.pickMode = model.pickMode == .whiteBalance ? .none : .whiteBalance } label: {
                Image(systemName: "eyedropper")
            }
            .buttonStyle(.plain)
            .foregroundColor(model.pickMode == .whiteBalance ? .accentColor : .secondary)
            .help("Pick a neutral gray point in the photo")
        )) {
            HStack {
                Text("Mode").font(.system(size: 12))
                Spacer()
                Text(model.target.wbKelvin == nil && model.target.wbTint == nil ? "As Shot" : "Custom")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
            }
            ValueSlider(
                title: "Kelvin",
                value: Binding(
                    get: { model.target.wbKelvin ?? model.targetBaseKelvin },
                    set: { model.target.wbKelvin = $0.rounded() }
                ),
                range: 2000...15000,
                format: "%.0f",
                resetValue: model.targetBaseKelvin,
                onReset: { model.target.wbKelvin = nil },
                track: [Color(red: 0.3, green: 0.5, blue: 1), Color(red: 1, green: 0.85, blue: 0.3)]
            )
            ValueSlider(
                title: "Tint",
                value: Binding(
                    get: { model.target.wbTint ?? model.targetBaseTint },
                    set: { model.target.wbTint = ($0 * 10).rounded() / 10 }
                ),
                range: -100...100,
                format: "%.1f",
                resetValue: model.targetBaseTint,
                onReset: { model.target.wbTint = nil },
                track: [Color(red: 0.3, green: 0.85, blue: 0.4), Color(red: 0.9, green: 0.35, blue: 0.85)]
            )
        }
    }

    // MARK: - Curve

    private var curveSection: some View {
        PanelSection(title: "Curve", onReset: {
            model.target.curves[curveChannel] = ToneCurves.identity
        }) {
            Picker("Channel", selection: $curveChannel) {
                ForEach(CurveChannel.allCases) { ch in
                    Text(ch.rawValue).tag(ch)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            CurveEditor(
                points: Binding(
                    get: { model.target.curves[curveChannel] },
                    set: { model.target.curves[curveChannel] = $0 }
                ),
                color: curveColor,
                histogram: curveHistogram
            )
            .frame(height: 230)
            .overlay(CurvePointerLine(hover: model.hover, channel: curveChannel,
                                      points: model.target.curves[curveChannel], readout: false)
                        .allowsHitTesting(false))
            CurvePointerLine(hover: model.hover, channel: curveChannel,
                             points: model.target.curves[curveChannel], readout: true)
            Text("Click to add a point. Double-click a point or drag it out to remove it. Hold ⌥ for fine moves.")
                .font(.caption2)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var curveColor: Color {
        switch curveChannel {
        case .rgb, .luma: return .white
        case .red: return Color(red: 1, green: 0.4, blue: 0.4)
        case .green: return Color(red: 0.4, green: 0.9, blue: 0.5)
        case .blue: return Color(red: 0.45, green: 0.6, blue: 1)
        }
    }

    private var curveHistogram: [Float] {
        switch curveChannel {
        case .rgb, .luma: return model.histogram.luma
        case .red: return model.histogram.red
        case .green: return model.histogram.green
        case .blue: return model.histogram.blue
        }
    }

    // MARK: - Dehaze

    private var hazeAuto: Binding<Bool> {
        Binding(
            get: { model.target.hazeColor == nil },
            set: { auto in
                model.target.hazeColor = auto ? nil : (model.target.hazeColor ?? RGBColor(r: 0.75, g: 0.78, b: 0.82))
            }
        )
    }

    private var hazeColor: Binding<CGColor> {
        Binding(
            get: {
                let c = model.target.hazeColor ?? RGBColor(r: 0.8, g: 0.8, b: 0.8)
                return CGColor(srgbRed: CGFloat(c.r), green: CGFloat(c.g), blue: CGFloat(c.b), alpha: 1)
            },
            set: { cg in
                guard let srgb = cg.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil),
                      let comps = srgb.components, comps.count >= 3 else { return }
                model.target.hazeColor = RGBColor(r: Double(comps[0]), g: Double(comps[1]), b: Double(comps[2]))
            }
        )
    }

    // MARK: - Info

    private var infoBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let camera = model.shotInfo.camera {
                Text([camera, model.shotInfo.lens].compactMap { $0 }.joined(separator: "  ·  "))
                    .lineLimit(2)
            }
            if model.pixelSize != .zero {
                Text("\(Int(model.pixelSize.width)) × \(Int(model.pixelSize.height))  ·  \(model.engineName)"
                     + (model.shotInfo.date.map { "  ·  \($0)" } ?? ""))
            }
        }
        .font(.caption)
        .foregroundColor(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 4)
    }
}

struct PanelSection<Content: View>: View {
    let title: String
    let onReset: (() -> Void)?
    var startExpanded = true
    var accessory: AnyView? = nil
    @ViewBuilder let content: () -> Content
    @State private var expanded: Bool?
    @Environment(\.panelReorder) private var reorder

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
                if let r = reorder {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color(white: 0.6))
                        .frame(width: 26, height: 20)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                            .onChanged { r.changed($0.translation.height) }
                            .onEnded { r.ended($0.translation.height) })
                        .onHover { inside in
                            if inside { NSCursor.openHand.push() } else { NSCursor.pop() }
                        }
                        .help("Drag up or down to move this tool")
                }
                if let accessory = accessory, isOpen { accessory }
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
        .contextMenu {
            if let r = reorder {
                Button("Move Up") { r.order.step(r.id, by: -1, in: r.page) }
                Button("Move Down") { r.order.step(r.id, by: 1, in: r.page) }
                Button("Move to Top") { r.order.step(r.id, by: -100, in: r.page) }
                Button("Move to Bottom") { r.order.step(r.id, by: 100, in: r.page) }
                Divider()
                Button("Restore Default Order") { r.order.reset(r.page) }
            }
        }
    }
}

struct AdjustSlider: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.editsBackground) private var background
    let title: String
    let key: WritableKeyPath<EditSettings, Double>
    var range: ClosedRange<Double> = -100...100
    var format: String = "%+.0f"
    var track: [Color]? = nil

    var body: some View {
        ValueSlider(
            title: title,
            value: Binding(
                get: { background ? model.settings[keyPath: key] : model.target[keyPath: key] },
                set: { if background { model.settings[keyPath: key] = $0 } else { model.target[keyPath: key] = $0 } }
            ),
            range: range,
            format: format,
            resetValue: 0,
            onReset: nil,
            track: track
        )
    }
}

struct ValueSlider: View {
    let title: String
    @Binding var value: Double
    var range: ClosedRange<Double>
    var format: String
    var resetValue: Double
    var onReset: (() -> Void)?
    var track: [Color]?

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 12))
                .frame(width: 78, alignment: .trailing)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { reset() }
                .help("Double-click to reset")
            ResettableSlider(value: $value, range: range, resetValue: resetValue, track: track, onReset: reset)
                .frame(height: 18)
            Text(valueText)
                .font(.system(size: 11).monospacedDigit())
                .foregroundColor(abs(value - resetValue) < 0.0001 ? .secondary : .primary)
                .frame(width: 44, alignment: .trailing)
                .onTapGesture(count: 2) { reset() }
        }
    }

    private func reset() {
        if let onReset = onReset { onReset() } else { value = resetValue }
    }

    private var valueText: String {
        if format == "%+.0f" && abs(value) < 0.5 { return "0" }
        return String(format: format, value)
    }
}

/// Slider drawn by Capture: click or drag to set, double-click anywhere on it to reset.
struct ResettableSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let resetValue: Double
    let track: [Color]?
    let onReset: () -> Void

    @State private var grabOffset: CGFloat?
    @State private var lastClick: Date?
    @State private var live: Double?
    @State private var lastSent = Date.distantPast

    /// The knob follows the pointer at once; the photo is updated at most 30 times a second.
    private func send(_ v: Double, force: Bool = false) {
        live = v
        let now = Date()
        if force || now.timeIntervalSince(lastSent) > 1.0 / 30 {
            lastSent = now
            value = v
        }
    }

    var body: some View {
        GeometryReader { geo in
            let shown = live ?? value
            let w = geo.size.width
            let knob: CGFloat = 12
            let usable = max(1, w - knob)
            let fraction = CGFloat((shown - range.lowerBound) / (range.upperBound - range.lowerBound))
            let x = knob / 2 + min(1, max(0, fraction)) * usable
            let zeroFraction = CGFloat((min(max(resetValue, range.lowerBound), range.upperBound) - range.lowerBound)
                                       / (range.upperBound - range.lowerBound))
            let zx = knob / 2 + zeroFraction * usable
            ZStack(alignment: .leading) {
                Group {
                    if let colors = track {
                        LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing).opacity(0.75)
                    } else {
                        Color(white: 0.32)
                    }
                }
                .frame(height: 3)
                .clipShape(Capsule())
                .padding(.horizontal, knob / 2)
                if track == nil {
                    Rectangle()
                        .fill(Color(white: 0.75))
                        .frame(width: abs(x - zx), height: 3)
                        .offset(x: min(x, zx))
                }
                Circle()
                    .fill(Color(white: 0.85))
                    .overlay(Circle().stroke(Color.black.opacity(0.4), lineWidth: 0.5))
                    .frame(width: knob, height: knob)
                    .offset(x: x - knob / 2)
            }
            .frame(width: w, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        if grabOffset == nil {
                            // Grabbing the knob keeps it under the pointer; clicking the track jumps there.
                            grabOffset = abs(v.startLocation.x - x) <= knob * 1.2 ? v.startLocation.x - x : 0
                        }
                        let px = v.location.x - (grabOffset ?? 0)
                        let f = Double(min(1, max(0, (px - knob / 2) / usable)))
                        let moved = abs(v.translation.width) > 0.5
                        if moved || grabOffset == 0 {
                            send(range.lowerBound + f * (range.upperBound - range.lowerBound))
                        }
                    }
                    .onEnded { v in
                        if let l = live { send(l, force: true) }
                        live = nil
                        grabOffset = nil
                        if abs(v.translation.width) < 2 && abs(v.translation.height) < 2 {
                            let now = Date()
                            if let last = lastClick, now.timeIntervalSince(last) < 0.35 {
                                onReset()
                                lastClick = nil
                            } else {
                                lastClick = now
                            }
                        } else {
                            lastClick = nil
                        }
                    }
            )
        }
    }
}

// MARK: - Section order

/// The user's order of tool sections in each tab, kept between launches.
final class SectionOrder: ObservableObject {
    static let shared = SectionOrder()
    @Published private var stored: [String: [String]]

    private init() {
        stored = (UserDefaults.standard.dictionary(forKey: "sectionOrder") as? [String: [String]]) ?? [:]
    }

    func ids(for page: AdjustPage) -> [String] {
        let defaults = AdjustmentsPanel.defaultOrder[page] ?? []
        var ids = (stored[page.rawValue] ?? []).filter { defaults.contains($0) }
        for d in defaults where !ids.contains(d) {
            // A section not placed by the user yet goes after its default neighbor.
            if let i = defaults.firstIndex(of: d), i > 0, let after = ids.firstIndex(of: defaults[i - 1]) {
                ids.insert(d, at: after + 1)
            } else {
                ids.insert(d, at: min(ids.count, defaults.firstIndex(of: d) ?? ids.count))
            }
        }
        return ids
    }

    private func save(_ ids: [String], for page: AdjustPage) {
        stored[page.rawValue] = ids
        UserDefaults.standard.set(stored, forKey: "sectionOrder")
    }

    /// Puts `id` right before `target`, or after it when moving down.
    func move(_ id: String, onto target: String, in page: AdjustPage) {
        var ids = ids(for: page)
        guard id != target, let from = ids.firstIndex(of: id), let to = ids.firstIndex(of: target) else { return }
        ids.remove(at: from)
        let dest = ids.firstIndex(of: target)! + (from < to ? 1 : 0)
        ids.insert(id, at: dest)
        withAnimation(.easeInOut(duration: 0.15)) { save(ids, for: page) }
    }

    func step(_ id: String, by delta: Int, in page: AdjustPage) {
        var ids = ids(for: page)
        guard let i = ids.firstIndex(of: id) else { return }
        let j = min(ids.count - 1, max(0, i + delta))
        guard i != j else { return }
        ids.remove(at: i)
        ids.insert(id, at: j)
        withAnimation(.easeInOut(duration: 0.15)) { save(ids, for: page) }
    }

    func reset(_ page: AdjustPage) {
        withAnimation(.easeInOut(duration: 0.15)) { save(AdjustmentsPanel.defaultOrder[page] ?? [], for: page) }
    }
}

struct PanelReorder {
    let id: String
    let page: AdjustPage
    let order: SectionOrder
    var changed: (CGFloat) -> Void = { _ in }
    var ended: (CGFloat) -> Void = { _ in }
}

struct SectionFramesKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

private struct PanelReorderKey: EnvironmentKey {
    static let defaultValue: PanelReorder? = nil
}

extension EnvironmentValues {
    var panelReorder: PanelReorder? {
        get { self[PanelReorderKey.self] }
        set { self[PanelReorderKey.self] = newValue }
    }
}

private struct EditsBackgroundKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True for tools that always change the Background (lens, crop, spots...), not the selected layer.
    var editsBackground: Bool {
        get { self[EditsBackgroundKey.self] }
        set { self[EditsBackgroundKey.self] = newValue }
    }
}


/// Where the spot under the mouse pointer in the photo sits on the curve: a vertical line at its
/// input value, or (readout) the Input / Output numbers. Watches only the pointer, so moving the
/// mouse does not redraw the panel.
struct CurvePointerLine: View {
    @ObservedObject var hover: HoverModel
    let channel: CurveChannel
    let points: [CurvePoint]
    let readout: Bool

    /// The photo shows the curve's output; find the input that gives it (the curve is searched, not assumed straight).
    private var values: (input: Double, output: Double)? {
        guard let c = hover.rgb else { return nil }
        let out: Double
        switch channel {
        case .rgb, .luma: out = Double(hover.luma ?? 0) / 255
        case .red: out = Double(c.r) / 255
        case .green: out = Double(c.g) / 255
        case .blue: out = Double(c.b) / 255
        }
        let spline = CurveSpline(points)
        var best = out, bestErr = Double.greatestFiniteMagnitude
        for i in 0...255 {
            let x = Double(i) / 255
            let e = abs(min(1, max(0, spline.value(at: x))) - out)
            // Among equal matches keep the one nearest the output value (flat curve parts).
            if e < bestErr - 1e-9 || (abs(e - bestErr) <= 1e-9 && abs(x - out) < abs(best - out)) { bestErr = e; best = x }
        }
        return (best, out)
    }

    var body: some View {
        let v = values
        if readout {
            HStack(spacing: 18) {
                Text("Input: " + (v.map { String(Int(($0.input * 255).rounded())) } ?? "–"))
                Text("Output: " + (v.map { String(Int(($0.output * 255).rounded())) } ?? "–"))
                Spacer()
            }
            .font(.caption.monospacedDigit())
            .foregroundColor(.secondary)
        } else {
            GeometryReader { geo in
                if let v = v {
                    Path { p in
                        let x = CGFloat(v.input) * geo.size.width
                        p.move(to: CGPoint(x: x, y: 0))
                        p.addLine(to: CGPoint(x: x, y: geo.size.height))
                    }
                    .stroke(Color.orange, lineWidth: 1)
                }
            }
        }
    }
}
