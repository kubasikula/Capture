import SwiftUI

/// Layers: local adjustments painted or drawn as gradients onto the photo.
struct LayersSection: View {
    @EnvironmentObject var model: AppModel
    @State private var showLuma = false

    private var layer: Layer? { model.selectedLayer }

    private func lb(_ key: WritableKeyPath<Layer, Double>, _ fallback: Double = 0) -> Binding<Double> {
        Binding(get: { model.selectedLayer?[keyPath: key] ?? fallback },
                set: { v in model.editLayer { $0[keyPath: key] = v } })
    }

    private func toolButton(_ mode: PickMode, _ icon: String, _ help: String) -> some View {
        Button { model.chooseMaskTool(mode) } label: {
            Image(systemName: icon).frame(width: 22, height: 20)
        }
        .buttonStyle(.plain)
        .foregroundColor(model.pickMode == mode ? .accentColor : .primary)
        .help(help)
    }

    var body: some View {
        PanelSection(title: "Layers", onReset: {
            model.settings.layers = []
            model.selectedLayerID = nil
            if model.pickMode.isMaskTool { model.pickMode = .none }
        }) {
            ValueSlider(title: "Opacity", value: lb(\.opacity, 100), range: 0...100, format: "%.0f",
                        resetValue: 100, onReset: nil, track: nil)
                .disabled(layer == nil)

            // Automatic masks: each makes a new layer.
            HStack(spacing: 4) {
                Button { model.autoMask(.subject) } label: { Label("Subject", systemImage: "person.crop.square") }
                Button { model.autoMask(.background) } label: { Label("Background", systemImage: "photo") }
                Button { model.autoMask(.people) } label: { Label("People", systemImage: "person.2") }
            }
            .font(.system(size: 11))
            .controlSize(.small)
            if !model.autoMaskStatus.isEmpty {
                Text(model.autoMaskStatus).font(.caption2).foregroundColor(.secondary)
            }

            // Layer list, Background first.
            VStack(spacing: 1) {
                row(title: "Background", id: nil, enabled: nil)
                ForEach(model.settings.layers) { l in
                    row(title: l.name, id: l.id, enabled: l.enabled)
                }
            }
            .background(Color(white: 0.1), in: RoundedRectangle(cornerRadius: 4))

            HStack(spacing: 6) {
                toolButton(.maskBrush, "paintbrush.pointed", "Draw Mask (B)")
                toolButton(.maskErase, "eraser", "Erase Mask (E)")
                toolButton(.maskLinear, "rectangle.lefthalf.inset.filled", "Linear Gradient Mask (L)")
                toolButton(.maskRadial, "circle.circle", "Radial Gradient Mask (T)")
                Button { model.addRetouchLayer(.heal) } label: {
                    Image(systemName: "bandage").frame(width: 22, height: 20)
                }
                .buttonStyle(.plain)
                .foregroundColor(layer?.kind == .heal ? .accentColor : .primary)
                .help("Draw Healing Mask (Q): paint over something to remove it")
                Button { model.addRetouchLayer(.clone) } label: {
                    Image(systemName: "doc.on.doc").frame(width: 22, height: 20)
                }
                .buttonStyle(.plain)
                .foregroundColor(layer?.kind == .clone ? .accentColor : .primary)
                .help("Draw Cloning Mask (S): ⌥-click the source, then paint")
                Button { model.showMask.toggle() } label: {
                    Image(systemName: "eye.circle").frame(width: 22, height: 20)
                }
                .buttonStyle(.plain)
                .foregroundColor(model.showMask ? .accentColor : .primary)
                .help("Display Mask (M)")
                Spacer()
            }

            // Add / delete: large, labelled buttons.
            HStack(spacing: 6) {
                Button { model.addLayer() } label: {
                    Label("New Layer", systemImage: "plus.square.on.square").frame(maxWidth: .infinity)
                }
                .contextMenu {
                    Button("New Empty Layer") { model.addLayer() }
                    Button("New Filled Layer") { model.addLayer(filled: true) }
                }
                .help("Add an empty layer (right-click for a filled one)")
                Button(role: .destructive) { model.deleteSelectedLayer() } label: {
                    Label("Delete Layer", systemImage: "trash").frame(maxWidth: .infinity)
                }
                .disabled(layer == nil)
                .help("Delete the selected layer")
            }
            .controlSize(.regular)
            .font(.system(size: 12))

            if let l = layer {
                HStack {
                    TextField("Name", text: Binding(get: { model.selectedLayer?.name ?? "" },
                                                    set: { v in model.editLayer { $0.name = v } }))
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))
                    Menu("Mask") {
                        Button("Fill Mask") { model.editLayer { $0.filled = true; $0.strokes = []; $0.gradients = [] } }
                        Button("Clear Mask") { model.editLayer { $0.filled = false; $0.strokes = []; $0.gradients = [] } }
                        Button(l.invert ? "Don't Invert Mask" : "Invert Mask") { model.editLayer { $0.invert.toggle() } }
                        Button("Remove Gradients") { model.editLayer { $0.gradients = [] } }
                        if l.aiMask != nil {
                            Button("Remove Automatic Mask") { model.editLayer { $0.aiMask = nil } }
                        }
                        if l.hasMask {
                            Divider()
                            Menu("Refine Mask") {
                                Button("Fine Edges (hair)") { model.refineMask(radius: 4) }
                                Button("Medium Edges") { model.refineMask(radius: 10) }
                                Button("Wide Edges") { model.refineMask(radius: 20) }
                            }
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .frame(width: 60)
                }

                if model.pickMode == .maskBrush || model.pickMode == .maskErase {
                    ValueSlider(title: "Size", value: Binding(get: { model.brushRadius * 1000 },
                                                              set: { model.brushRadius = $0 / 1000 }),
                                range: 2...300, format: "%.0f", resetValue: 40, onReset: nil, track: nil)
                    ValueSlider(title: "Hardness", value: $model.brushHardness, range: 0...100, format: "%.0f",
                                resetValue: 50, onReset: nil, track: nil)
                    ValueSlider(title: "Flow", value: $model.brushFlow, range: 1...100, format: "%.0f",
                                resetValue: 100, onReset: nil, track: nil)
                }

                DisclosureGroup(isExpanded: $showLuma) {
                    Toggle("Use Luma Range", isOn: Binding(get: { model.selectedLayer?.luma.enabled ?? false },
                                                           set: { v in model.editLayer { $0.luma.enabled = v } }))
                        .font(.system(size: 12))
                    ValueSlider(title: "Shadows", value: lb(\.luma.low), range: 0...100, format: "%.0f",
                                resetValue: 0, onReset: nil, track: nil)
                    ValueSlider(title: "Highlights", value: lb(\.luma.high, 100), range: 0...100, format: "%.0f",
                                resetValue: 100, onReset: nil, track: nil)
                    ValueSlider(title: "Falloff", value: lb(\.luma.falloff, 20), range: 0...100, format: "%.0f",
                                resetValue: 20, onReset: nil, track: nil)
                    Toggle("Invert Range", isOn: Binding(get: { model.selectedLayer?.luma.invert ?? false },
                                                         set: { v in model.editLayer { $0.luma.invert = v } }))
                        .font(.system(size: 12))
                } label: {
                    Text("Luma Range").font(.system(size: 12))
                }

                if l.isRetouch {
                    Text(l.kind == .heal
                         ? "Paint over what should go away. The texture comes from a nearby spot (chosen automatically) and takes on the color and brightness around it. ⌥-click to pick the source yourself."
                         : "⌥-click the spot to copy from, then paint where it should go. ⌥-click again to move the source.")
                        .font(.caption2).foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if l.sourceDX != nil {
                        Button("Choose Source Automatically") {
                            model.editLayer { $0.sourceDX = nil; $0.sourceDY = nil }
                            if let cur = model.selectedLayer {
                                let a = model.autoSource(for: cur)
                                model.editLayer { $0.sourceDX = a.0; $0.sourceDY = a.1 }
                            }
                        }
                        .controlSize(.small)
                    }
                } else {
                    Text("While this layer is selected, every tool in the Color, Exposure and Details tabs changes this layer only.")
                        .font(.caption2).foregroundColor(.secondary)
                }
                if !l.hasMask && !l.isRetouch {
                    Text("Paint with B or draw a gradient with L / T to choose where this layer applies.")
                        .font(.caption2).foregroundColor(.secondary)
                }
            } else {
                Text("Background holds the normal adjustments. Add a layer (+) or press B to paint a local adjustment.")
                    .font(.caption2).foregroundColor(.secondary)
            }
        }
    }

    private func row(title: String, id: UUID?, enabled: Bool?) -> some View {
        let selected = model.selectedLayerID == id
        let l = id.flatMap { i in model.settings.layers.first { $0.id == i } }
        return HStack(spacing: 8) {
            if let on = enabled, let id = id {
                // Show / hide the layer.
                Button {
                    if let i = model.settings.layers.firstIndex(where: { $0.id == id }) { model.settings.layers[i].enabled.toggle() }
                } label: {
                    Image(systemName: on ? "eye" : "eye.slash")
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundColor(on ? .primary : .secondary)
                .help(on ? "Hide this layer" : "Show this layer")
            } else {
                Image(systemName: "photo").frame(width: 24, height: 22).foregroundColor(.secondary)
            }
            Text(title).font(.system(size: 12)).lineLimit(1)
                .foregroundColor(enabled == false ? .secondary : .primary)
            if let l = l, l.hasMask {
                Image(systemName: l.aiMask != nil ? "sparkles" : "circle.lefthalf.filled")
                    .font(.system(size: 10)).foregroundColor(.secondary)
                    .help("This layer has a mask")
            }
            Spacer()
            if let id = id {
                // Delete right on the row: a big target, always in the same place.
                Button {
                    model.selectedLayerID = id
                    model.deleteSelectedLayer()
                } label: {
                    Image(systemName: "trash")
                        .frame(width: 26, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundColor(.secondary)
                .help("Delete this layer")
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 5)
        .background(selected ? Color.accentColor.opacity(0.35) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            model.selectedLayerID = id
            if id == nil && model.pickMode.isMaskTool { model.pickMode = .none }
        }
        .contextMenu {
            if let id = id {
                Button("Delete Layer") { model.selectedLayerID = id; model.deleteSelectedLayer() }
                Button(enabled == true ? "Hide Layer" : "Show Layer") {
                    if let i = model.settings.layers.firstIndex(where: { $0.id == id }) { model.settings.layers[i].enabled.toggle() }
                }
            }
        }
    }
}

/// Drawing a layer's mask on the photo: brush, eraser, linear and radial gradients.
struct MaskOverlay: View {
    @EnvironmentObject var model: AppModel
    let imageRect: CGRect
    @State private var hover: CGPoint?
    @State private var dragging = false
    @State private var gradientID: UUID?
    /// The stroke being painted, in view points, drawn at once for smooth feedback;
    /// it is handed to the photo a few times a second (and fully on release).
    @State private var live: [CGPoint] = []
    @State private var pending: [CGPoint] = []
    @State private var liveGradient: (CGPoint, CGPoint)?
    @State private var pickingSource = false

    private var isRetouchLayer: Bool { model.selectedLayer?.isRetouch == true }

    /// Where a healing / cloning layer takes its pixels from: a dashed circle and a line to the painted spot.
    @ViewBuilder private func sourceMarker(_ l: Layer) -> some View {
        let r = max(6, viewRadius(l.strokes.last?.radius ?? model.brushRadius))
        if let c = model.paintedCenter(l), let dx = l.sourceDX, let dy = l.sourceDY {
            let a = viewPoint(Double(c.x), Double(c.y))
            let b = viewPoint(Double(c.x) + dx, Double(c.y) + dy)
            Path { p in p.move(to: a); p.addLine(to: b) }
                .stroke(Color.white.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .allowsHitTesting(false)
            Circle().stroke(Color.white, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                .background(Circle().stroke(Color.black.opacity(0.4), lineWidth: 3))
                .frame(width: r * 2, height: r * 2).position(b).allowsHitTesting(false)
            Text("Source").font(.system(size: 10)).padding(2)
                .background(Color.black.opacity(0.5)).position(x: b.x, y: b.y - r - 9).allowsHitTesting(false)
        } else if let s = model.pendingSource {
            let b = viewPoint(Double(s.x), Double(s.y))
            Circle().stroke(Color.white, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                .frame(width: r * 2, height: r * 2).position(b).allowsHitTesting(false)
            Text("Source").font(.system(size: 10)).padding(2)
                .background(Color.black.opacity(0.5)).position(x: b.x, y: b.y - r - 9).allowsHitTesting(false)
        }
    }

    private var crop: NormalizedRect { model.cropMode ? .full : model.settings.crop }

    private func viewPoint(_ x: Double, _ y: Double) -> CGPoint {
        CGPoint(x: imageRect.minX + CGFloat((x - crop.x) / crop.width) * imageRect.width,
                y: imageRect.minY + CGFloat((y - crop.y) / crop.height) * imageRect.height)
    }

    private func uncropped(_ p: CGPoint) -> CGPoint {
        model.uncropped(CGPoint(x: (p.x - imageRect.minX) / max(1, imageRect.width),
                                y: (p.y - imageRect.minY) / max(1, imageRect.height)))
    }

    private func viewRadius(_ r: Double) -> CGFloat {
        let size = model.uncroppedSize
        let long = max(size.width, size.height)
        let viewPerPixel = imageRect.width / max(1, size.width * CGFloat(crop.width))
        return CGFloat(r) * long * viewPerPixel
    }

    private var isBrush: Bool { model.pickMode == .maskBrush || model.pickMode == .maskErase }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear.contentShape(Rectangle())
            if let layer = model.selectedLayer {
                ForEach(layer.gradients) { g in guide(g) }
            }
            if let g = liveGradient {
                liveGuide(g.0, g.1)
            }
            if isBrush, live.count > 0 {
                let r = viewRadius(model.brushRadius)
                Path { p in
                    p.move(to: live[0])
                    for q in live.dropFirst() { p.addLine(to: q) }
                    if live.count == 1 { p.addLine(to: CGPoint(x: live[0].x + 0.1, y: live[0].y)) }
                }
                .stroke(model.pickMode == .maskErase ? Color.white : Color.red,
                        style: StrokeStyle(lineWidth: r * 2 * CGFloat(0.55 + 0.45 * model.brushHardness / 100),
                                           lineCap: .round, lineJoin: .round))
                // Soft edges and strength as the brush will paint them.
                .blur(radius: r * CGFloat(1 - model.brushHardness / 100) * 0.45)
                .opacity(0.15 + 0.35 * model.brushFlow / 100)
                .allowsHitTesting(false)
            }
            if let l = model.selectedLayer, l.isRetouch {
                sourceMarker(l)
            }
            if isBrush, let h = hover {
                let r = viewRadius(model.brushRadius)
                Circle()
                    .stroke(Color.white.opacity(0.85), lineWidth: 1)
                    .background(Circle().stroke(Color.black.opacity(0.4), lineWidth: 3))
                    .frame(width: r * 2, height: r * 2)
                    .position(h)
                    .allowsHitTesting(false)
            }
            Text(hint)
                .font(.caption)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(.ultraThinMaterial, in: Capsule())
                .frame(maxWidth: .infinity)
                .padding(.top, 12)
                .allowsHitTesting(false)
        }
        .overlay(CurveHoverTracker { hover = $0 })
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { v in
                    // ⌥ with a healing / cloning layer: pick the source instead of painting.
                    if !dragging, pickingSource || (isRetouchLayer && NSEvent.modifierFlags.contains(.option)) {
                        pickingSource = true
                        hover = v.location
                        return
                    }
                    // While dragging only the stroke or the gradient outline is drawn, which is
                    // instant; the photo is recalculated once, when the mouse is released.
                    if !dragging { model.maskDrawing = true }
                    if isBrush {
                        if !dragging { live = [v.location]; pending = [uncropped(v.location)] }
                        else if let last = live.last, hypot(v.location.x - last.x, v.location.y - last.y) >= 1 {
                            live.append(v.location)
                            pending.append(uncropped(v.location))
                        }
                    } else {
                        liveGradient = (v.startLocation, v.location)
                    }
                    dragging = true
                    hover = v.location
                }
                .onEnded { v in
                    if pickingSource {
                        pickingSource = false
                        model.setRetouchSource(uncropped(v.location))
                        return
                    }
                    if isBrush, let first = pending.first {
                        model.beginStroke(at: first, then: Array(pending.dropFirst()))
                    } else if !isBrush {
                        _ = model.setGradient(from: uncropped(v.startLocation), to: uncropped(v.location), id: nil)
                    }
                    pending = []
                    live = []
                    liveGradient = nil
                    dragging = false
                    gradientID = nil
                    model.maskDrawing = false
                }
        )
    }

    private var hint: String {
        switch model.pickMode {
        case .maskBrush:
            switch model.selectedLayer?.kind {
            case .heal?: return "Paint over what should go away · ⌥-click picks the source · Esc to stop"
            case .clone?: return "⌥-click the spot to copy from, then paint · Esc to stop"
            default: return "Paint where the layer applies · M shows the mask · Esc to stop"
            }
        case .maskErase: return "Paint to erase the mask · Esc to stop"
        case .maskLinear: return "Drag from full effect to none · Esc to stop"
        case .maskRadial: return "Drag from the center outward (ellipse; ⇧ for a circle) · Esc to stop"
        default: return ""
        }
    }

    /// Outline of the gradient being dragged (view points).
    @ViewBuilder private func liveGuide(_ a: CGPoint, _ b: CGPoint) -> some View {
        if model.pickMode == .maskRadial {
            let circle = NSEvent.modifierFlags.contains(.shift)
            let rx = circle ? hypot(b.x - a.x, b.y - a.y) : abs(b.x - a.x)
            let ry = circle ? rx : abs(b.y - a.y)
            Ellipse().fill(Color.red.opacity(0.25))
                .overlay(Ellipse().stroke(Color.white, lineWidth: 1))
                .frame(width: rx * 2, height: ry * 2).position(a).allowsHitTesting(false)
        } else {
            let dx = b.x - a.x, dy = b.y - a.y
            let len = max(1, hypot(dx, dy))
            let nx = -dy / len * 2000, ny = dx / len * 2000
            Path { p in
                p.move(to: CGPoint(x: a.x - nx, y: a.y - ny)); p.addLine(to: CGPoint(x: a.x + nx, y: a.y + ny))
                p.move(to: CGPoint(x: b.x - nx, y: b.y - ny)); p.addLine(to: CGPoint(x: b.x + nx, y: b.y + ny))
            }
            .stroke(Color.white, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder private func guide(_ g: MaskGradient) -> some View {
        let a = viewPoint(g.x0, g.y0), b = viewPoint(g.x1, g.y1)
        switch g.kind {
        case .linear:
            // Lines across the photo at the start and end, perpendicular to the drag.
            let dx = b.x - a.x, dy = b.y - a.y
            let len = max(1, hypot(dx, dy))
            let nx = -dy / len * 2000, ny = dx / len * 2000
            Path { p in
                p.move(to: CGPoint(x: a.x - nx, y: a.y - ny)); p.addLine(to: CGPoint(x: a.x + nx, y: a.y + ny))
                p.move(to: CGPoint(x: b.x - nx, y: b.y - ny)); p.addLine(to: CGPoint(x: b.x + nx, y: b.y + ny))
            }
            .stroke(Color.white.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
            .clipped()
            .allowsHitTesting(false)
        case .radial:
            let rx = g.ellipse ? abs(b.x - a.x) : hypot(b.x - a.x, b.y - a.y)
            let ry = g.ellipse ? abs(b.y - a.y) : rx
            let k = CGFloat(1 - min(0.98, g.feather / 100))
            Ellipse().stroke(Color.white.opacity(0.8), lineWidth: 1)
                .frame(width: rx * 2, height: ry * 2).position(a).allowsHitTesting(false)
            Ellipse().stroke(Color.white.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                .frame(width: rx * 2 * k, height: ry * 2 * k).position(a).allowsHitTesting(false)
        }
    }
}
