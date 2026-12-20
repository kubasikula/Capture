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

    private func ab(_ key: WritableKeyPath<LayerAdjust, Double>) -> Binding<Double> {
        Binding(get: { model.selectedLayer?.adjust[keyPath: key] ?? 0 },
                set: { v in model.editLayer { $0.adjust[keyPath: key] = v } })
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
                Button { model.showMask.toggle() } label: {
                    Image(systemName: "eye.circle").frame(width: 22, height: 20)
                }
                .buttonStyle(.plain)
                .foregroundColor(model.showMask ? .accentColor : .primary)
                .help("Display Mask (M)")
                Spacer()
                Menu {
                    Button("New Empty Layer") { model.addLayer() }
                    Button("New Filled Layer") { model.addLayer(filled: true) }
                } label: { Image(systemName: "plus") }
                .menuStyle(.borderlessButton)
                .frame(width: 30)
                .help("Add a layer")
                Button { model.deleteSelectedLayer() } label: { Image(systemName: "minus") }
                    .buttonStyle(.plain)
                    .disabled(layer == nil)
                    .help("Delete the selected layer")
            }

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

                Divider()
                Text("Layer adjustments").font(.caption).foregroundColor(.secondary)
                ValueSlider(title: "Exposure", value: ab(\.exposure), range: -4...4, format: "%+.2f",
                            resetValue: 0, onReset: nil, track: nil)
                ValueSlider(title: "Contrast", value: ab(\.contrast), range: -100...100, format: "%+.0f",
                            resetValue: 0, onReset: nil, track: nil)
                ValueSlider(title: "Brightness", value: ab(\.brightness), range: -100...100, format: "%+.0f",
                            resetValue: 0, onReset: nil, track: nil)
                ValueSlider(title: "Saturation", value: ab(\.saturation), range: -100...100, format: "%+.0f",
                            resetValue: 0, onReset: nil, track: nil)
                ValueSlider(title: "Highlights", value: ab(\.highlights), range: -100...100, format: "%+.0f",
                            resetValue: 0, onReset: nil, track: nil)
                ValueSlider(title: "Shadows", value: ab(\.shadows), range: -100...100, format: "%+.0f",
                            resetValue: 0, onReset: nil, track: nil)
                ValueSlider(title: "Temperature", value: ab(\.temperature), range: -100...100, format: "%+.0f",
                            resetValue: 0, onReset: nil, track: [Color(red: 0.3, green: 0.5, blue: 1), Color(red: 1, green: 0.8, blue: 0.3)])
                ValueSlider(title: "Tint", value: ab(\.tint), range: -100...100, format: "%+.0f",
                            resetValue: 0, onReset: nil, track: [Color.green, Color(red: 0.9, green: 0.3, blue: 0.9)])
                ValueSlider(title: "Clarity", value: ab(\.clarity), range: -100...100, format: "%+.0f",
                            resetValue: 0, onReset: nil, track: nil)
                ValueSlider(title: "Dehaze", value: ab(\.dehaze), range: -100...100, format: "%+.0f",
                            resetValue: 0, onReset: nil, track: nil)
                ValueSlider(title: "Sharpness", value: ab(\.sharpness), range: 0...100, format: "%.0f",
                            resetValue: 0, onReset: nil, track: nil)
                if !l.hasMask {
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
        return HStack(spacing: 6) {
            if let on = enabled, let id = id {
                Toggle("", isOn: Binding(get: { on }, set: { v in
                    if let i = model.settings.layers.firstIndex(where: { $0.id == id }) { model.settings.layers[i].enabled = v }
                }))
                .labelsHidden()
                .toggleStyle(.checkbox)
            } else {
                Spacer().frame(width: 16)
            }
            Text(title).font(.system(size: 12)).lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(selected ? Color(white: 0.32) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            model.selectedLayerID = id
            if id == nil && model.pickMode.isMaskTool { model.pickMode = .none }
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
                    let p = uncropped(v.location)
                    if isBrush {
                        if !dragging { model.beginStroke(at: p) } else { model.continueStroke(to: p) }
                    } else {
                        let a = uncropped(v.startLocation)
                        gradientID = model.setGradient(from: a, to: p, id: dragging ? gradientID : nil)
                    }
                    dragging = true
                    hover = v.location
                }
                .onEnded { _ in
                    dragging = false
                    gradientID = nil
                }
        )
    }

    private var hint: String {
        switch model.pickMode {
        case .maskBrush: return "Paint where the layer applies · M shows the mask · Esc to stop"
        case .maskErase: return "Paint to erase the mask · Esc to stop"
        case .maskLinear: return "Drag from full effect to none · Esc to stop"
        case .maskRadial: return "Drag from the center outward · Esc to stop"
        default: return ""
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
            let r = hypot(b.x - a.x, b.y - a.y)
            let inner = r * CGFloat(1 - min(0.98, g.feather / 100))
            Circle().stroke(Color.white.opacity(0.8), lineWidth: 1)
                .frame(width: r * 2, height: r * 2).position(a).allowsHitTesting(false)
            Circle().stroke(Color.white.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                .frame(width: inner * 2, height: inner * 2).position(a).allowsHitTesting(false)
        }
    }
}
