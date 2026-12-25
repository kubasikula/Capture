import SwiftUI
import AppKit

// MARK: - Navigator

/// Small overview of the photo; the frame shows the zoomed part. Drag it to move around.
struct NavigatorSection: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        PanelSection(title: "Navigator", onReset: nil) {
            if let img = model.afterImage {
                let aspect = CGFloat(img.width) / max(1, CGFloat(img.height))
                let h: CGFloat = 180
                let w = min(280, h * aspect)
                let hh = w / aspect
                ZStack(alignment: .topLeading) {
                    Image(decorative: img, scale: 1)
                        .resizable()
                        .interpolation(.medium)
                        .frame(width: w, height: hh)
                    if model.zoom != nil {
                        let r = model.visibleRegion
                        Rectangle()
                            .stroke(Color.white, lineWidth: 1.5)
                            .background(Rectangle().stroke(Color.black.opacity(0.6), lineWidth: 3))
                            .frame(width: max(4, r.width * w), height: max(4, r.height * hh))
                            .offset(x: r.minX * w, y: r.minY * hh)
                    }
                }
                .frame(width: w, height: hh)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    let p = CGPoint(x: min(max(v.location.x / w, 0), 1), y: min(max(v.location.y / hh, 0), 1))
                    model.zoomCenter = p
                    if model.zoom == nil { model.setZoom(1) }
                })
                .help("Drag to move around the zoomed photo. Click to zoom to 100 % there.")
                .frame(maxWidth: .infinity)
            } else {
                Text("No photo").font(.caption).foregroundColor(.secondary)
            }
        }
    }
}

// MARK: - Focus

/// 100 % view of the spot under the mouse, to judge sharpness without zooming.
struct FocusSection: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        PanelSection(title: "Focus", onReset: nil) {
            ZStack {
                Color(white: 0.08)
                if let img = model.focusImage {
                    Image(decorative: img, scale: NSScreen.main?.backingScaleFactor ?? 1)
                        .interpolation(.none)
                } else {
                    Text("Move the mouse over the photo")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .frame(width: AppModel.focusSize.width, height: AppModel.focusSize.height)
            .clipped()
            .frame(maxWidth: .infinity)
            .onAppear { model.focusActive = true }
            .onDisappear { model.focusActive = false }
            Text("Shows the photo at 100 % where the mouse is.")
                .font(.caption2)
                .foregroundColor(.secondary)
        }
    }
}

// MARK: - Sharpening, noise, grain, moiré

struct SharpeningSection: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        PanelSection(title: "Sharpening", onReset: {
            model.target.sharpening = 0
            model.target.sharpenRadius = 0.8
            model.target.sharpenThreshold = 1
            model.target.haloSuppression = 0
        }) {
            AdjustSlider(title: "Amount", key: \.sharpening, range: 0...1000, format: "%.0f")
            AdjustSlider(title: "Radius", key: \.sharpenRadius, range: 0.2...2.5, format: "%.1f")
            AdjustSlider(title: "Threshold", key: \.sharpenThreshold, range: 0...10, format: "%.1f")
            AdjustSlider(title: "Halo Suppression", key: \.haloSuppression, range: 0...100, format: "%.0f")
            Text("Sharpening is easiest to judge at 100 % or in Focus.")
                .font(.caption2)
                .foregroundColor(.secondary)
        }
    }
}

struct NoiseReductionSection: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        PanelSection(title: "Noise Reduction", onReset: {
            model.target.noiseReduction = 0
            model.target.nrDetails = 50
            model.target.nrColor = 0
            model.target.nrSinglePixel = 0
        }) {
            AdjustSlider(title: "Luminance", key: \.noiseReduction, range: 0...100, format: "%.0f")
            AdjustSlider(title: "Details", key: \.nrDetails, range: 0...100, format: "%.0f")
            AdjustSlider(title: "Color", key: \.nrColor, range: 0...100, format: "%.0f")
            AdjustSlider(title: "Single Pixel", key: \.nrSinglePixel, range: 0...100, format: "%.0f")
        }
    }
}

struct FilmGrainSection: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        PanelSection(title: "Film Grain", onReset: {
            model.target.grainType = .fine
            model.target.grainImpact = 0
            model.target.grainSize = 50
        }) {
            Picker("Type", selection: $model.target.grainType) {
                ForEach(GrainType.allCases) { Text($0.rawValue).tag($0) }
            }
            AdjustSlider(title: "Impact", key: \.grainImpact, range: 0...100, format: "%.0f")
            AdjustSlider(title: "Granularity", key: \.grainSize, range: 0...100, format: "%.0f")
        }
    }
}

struct MoireSection: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        PanelSection(title: "Moire", onReset: {
            model.target.moireAmount = 0
            model.target.moirePattern = 8
        }) {
            AdjustSlider(title: "Amount", key: \.moireAmount, range: 0...100, format: "%.0f")
            AdjustSlider(title: "Pattern", key: \.moirePattern, range: 1...30, format: "%.0f")
        }
    }
}

// MARK: - Portrait

struct PortraitSection: View {
    @EnvironmentObject var model: AppModel
    /// Which eye the Eyes sliders change: 0 both, 1 left, 2 right (as seen in the photo).
    @State private var eye = 0
    /// Which skin the Skin Tone sliders change: 0 all, 1 face, 2 body.
    @State private var skinScope = 0

    private func toneBinding(_ key: WritableKeyPath<SkinTone, Double>) -> Binding<Double> {
        Binding(
            get: {
                let p = model.settings.portrait
                return skinScope == 2 ? p.toneBody[keyPath: key] : p.toneFace[keyPath: key]
            },
            set: { v in
                if skinScope != 2 { model.settings.portrait.toneFace[keyPath: key] = v }
                if skinScope != 1 { model.settings.portrait.toneBody[keyPath: key] = v }
            })
    }

    private func eyeBinding(_ left: WritableKeyPath<PortraitSettings, Double>,
                            _ right: WritableKeyPath<PortraitSettings, Double>) -> Binding<Double> {
        Binding(
            get: {
                let p = model.settings.portrait
                return eye == 2 ? p[keyPath: right] : eye == 1 ? p[keyPath: left] : max(p[keyPath: left], p[keyPath: right])
            },
            set: { v in
                if eye != 2 { model.settings.portrait[keyPath: left] = v }
                if eye != 1 { model.settings.portrait[keyPath: right] = v }
            })
    }

    var body: some View {
        PanelSection(title: "Portrait", onReset: {
            model.settings.portrait = PortraitSettings()
        }) {
            HStack {
                Text(status).font(.caption2).foregroundColor(.secondary)
                Spacer()
                Button("Find Faces") { model.detectFacesIfNeeded(force: true) }
                    .font(.caption2)
            }
            Text("Face Skin").font(.caption).foregroundColor(.secondary).padding(.top, 2)
            AdjustSlider(title: "Blemishes", key: \.portrait.blemishes, range: 0...100, format: "%.0f")
            AdjustSlider(title: "Dark Circles", key: \.portrait.darkCircles, range: 0...100, format: "%.0f")
            AdjustSlider(title: "Even Skin", key: \.portrait.evenSkin, range: 0...100, format: "%.0f")
            AdjustSlider(title: "Contour", key: \.portrait.contour, range: 0...100, format: "%.0f")
            Text("Hair").font(.caption).foregroundColor(.secondary).padding(.top, 2)
            AdjustSlider(title: "Clean Up", key: \.portrait.hair, range: 0...100, format: "%.0f")
            HStack {
                Text("Eyes").font(.caption).foregroundColor(.secondary)
                Spacer()
                Picker("", selection: $eye) {
                    Text("Both").tag(0); Text("Left").tag(1); Text("Right").tag(2)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 150)
            }
            .padding(.top, 2)
            ValueSlider(title: "Iris", value: eyeBinding(\.irisLeft, \.irisRight), range: 0...100,
                        format: "%.0f", resetValue: 0, onReset: nil, track: nil)
            ValueSlider(title: "Whites", value: eyeBinding(\.whitesLeft, \.whitesRight), range: 0...100,
                        format: "%.0f", resetValue: 0, onReset: nil, track: nil)
            Text("Teeth").font(.caption).foregroundColor(.secondary).padding(.top, 2)
            AdjustSlider(title: "Whiten", key: \.portrait.teeth, range: 0...100, format: "%.0f")
            HStack {
                Text("Skin Tone").font(.caption).foregroundColor(.secondary)
                Spacer()
                Picker("", selection: $skinScope) {
                    Text("All").tag(0); Text("Face").tag(1); Text("Body").tag(2)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 150)
            }
            .padding(.top, 2)
            ValueSlider(title: "Uniformity", value: toneBinding(\.uniformity), range: 0...100,
                        format: "%.0f", resetValue: 0, onReset: nil, track: nil)
            ValueSlider(title: "Temperature", value: toneBinding(\.temperature), range: -100...100,
                        format: "%+.0f", resetValue: 0, onReset: nil, track: [.blue, .gray, .orange])
            ValueSlider(title: "Tint", value: toneBinding(\.tint), range: -100...100,
                        format: "%+.0f", resetValue: 0, onReset: nil, track: [.green, .gray, .pink])
            ValueSlider(title: "Saturation", value: toneBinding(\.saturation), range: -100...100,
                        format: "%+.0f", resetValue: 0, onReset: nil, track: nil)
            ValueSlider(title: "Lightness", value: toneBinding(\.lightness), range: -100...100,
                        format: "%+.0f", resetValue: 0, onReset: nil, track: nil)
        }
        .onAppear { model.detectFacesIfNeeded() }
        .onChange(of: model.selected) { _ in model.detectFacesIfNeeded() }
        .onChange(of: model.isLoading) { _ in model.detectFacesIfNeeded() }
        .onChange(of: model.settings.portrait.hasAdjustments) { _ in model.detectFacesIfNeeded() }
        .onChange(of: model.settings.portrait.toneBody.isNeutral) { _ in model.detectFacesIfNeeded() }
    }

    private var status: String {
        if model.portraitStatus.hasPrefix("Looking") { return model.portraitStatus }
        if !model.portraitStatus.isEmpty, model.settings.portrait.faces == nil { return model.portraitStatus }
        guard let faces = model.settings.portrait.faces else { return "Faces are found when you move a slider." }
        return faces.isEmpty ? "No face found." : faces.count == 1 ? "1 face found." : "\(faces.count) faces found."
    }
}

// MARK: - Spot removal

struct SpotRemovalSection: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        PanelSection(title: "Spot Removal", onReset: { model.settings.spots = [] }, accessory: AnyView(
            Button { model.pickMode = model.pickMode == .spot ? .none : .spot } label: {
                Image(systemName: "bandage")
            }
            .buttonStyle(.plain)
            .foregroundColor(model.pickMode == .spot ? .accentColor : .secondary)
            .help("Remove spots: click them on the photo")
        )) {
            HStack {
                Button(model.pickMode == .spot ? "Done" : "Remove Spots…") {
                    model.pickMode = model.pickMode == .spot ? .none : .spot
                }
                Spacer()
                Text("\(model.settings.spots.count) spot\(model.settings.spots.count == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            ValueSlider(title: "Size", value: Binding(
                get: { model.spotRadius * 1000 },
                set: { v in
                    model.spotRadius = v / 1000
                    if let id = model.selectedSpotID, let i = model.settings.spots.firstIndex(where: { $0.id == id }) {
                        model.settings.spots[i].radius = v / 1000
                    }
                }
            ), range: 2...60, format: "%.0f", resetValue: 12)
            HStack {
                Button("Delete Selected") { model.deleteSpot(model.selectedSpotID) }
                    .disabled(model.selectedSpotID == nil)
                Spacer()
                Button("Clear All") { model.settings.spots = []; model.selectedSpotID = nil }
                    .disabled(model.settings.spots.isEmpty)
            }
            Text("Click a dust spot to cover it from nearby. Drag the dashed circle to choose where the fix is copied from.")
                .font(.caption2)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Spot editing on the photo: click adds, drag moves a spot or its source, ⌥-click deletes.
struct SpotOverlay: View {
    @EnvironmentObject var model: AppModel
    let imageRect: CGRect

    private enum Grab { case target(UUID), source(UUID) }
    @State private var grab: Grab?
    @State private var grabOffset: CGSize = .zero
    @State private var hover: CGPoint?

    private var crop: NormalizedRect { model.settings.crop }

    /// Uncropped normalized point -> view point.
    private func viewPoint(_ x: Double, _ y: Double) -> CGPoint {
        CGPoint(x: imageRect.minX + CGFloat((x - crop.x) / crop.width) * imageRect.width,
                y: imageRect.minY + CGFloat((y - crop.y) / crop.height) * imageRect.height)
    }

    /// View point -> uncropped normalized point.
    private func uncropped(_ p: CGPoint) -> CGPoint {
        model.uncropped(CGPoint(x: (p.x - imageRect.minX) / max(1, imageRect.width),
                                y: (p.y - imageRect.minY) / max(1, imageRect.height)))
    }

    /// Spot radius in view points.
    private func viewRadius(_ r: Double) -> CGFloat {
        let size = model.uncroppedSize
        let long = max(size.width, size.height)
        let viewPerPixel = imageRect.width / max(1, size.width * CGFloat(crop.width))
        return CGFloat(r) * long * viewPerPixel
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear.contentShape(Rectangle())
            ForEach(model.settings.spots) { spot in
                let t = viewPoint(spot.x, spot.y)
                let src = viewPoint(spot.sourceX, spot.sourceY)
                let r = viewRadius(spot.radius)
                let selected = model.selectedSpotID == spot.id
                Path { p in p.move(to: src); p.addLine(to: t) }
                    .stroke(Color.white.opacity(0.5), lineWidth: 1)
                Circle()
                    .stroke(Color.white.opacity(0.8), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .frame(width: r * 2, height: r * 2)
                    .position(src)
                Circle()
                    .stroke(selected ? Color.accentColor : Color.white, lineWidth: selected ? 2 : 1.5)
                    .background(Circle().stroke(Color.black.opacity(0.5), lineWidth: 3))
                    .frame(width: r * 2, height: r * 2)
                    .position(t)
            }
            if let h = hover, grab == nil {
                let r = viewRadius(model.spotRadius)
                Circle()
                    .stroke(Color.white.opacity(0.7), lineWidth: 1)
                    .frame(width: r * 2, height: r * 2)
                    .position(h)
                    .allowsHitTesting(false)
            }
            Text(hintText)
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
                    if grab == nil { startGrab(at: v.startLocation) }
                    guard let g = grab else { return }
                    let p = uncropped(CGPoint(x: v.location.x + grabOffset.width, y: v.location.y + grabOffset.height))
                    switch g {
                    case .target(let id):
                        if let i = model.settings.spots.firstIndex(where: { $0.id == id }) {
                            var sp = model.settings.spots[i]
                            sp.x = Double(p.x)
                            sp.y = Double(p.y)
                            model.settings.spots[i] = sp
                        }
                    case .source(let id):
                        if let i = model.settings.spots.firstIndex(where: { $0.id == id }) {
                            var sp = model.settings.spots[i]
                            sp.sourceX = Double(p.x)
                            sp.sourceY = Double(p.y)
                            model.settings.spots[i] = sp
                        }
                    }
                }
                .onEnded { v in
                    defer { grab = nil }
                    let moved = hypot(v.translation.width, v.translation.height)
                    if NSEvent.modifierFlags.contains(.option), moved < 3, let id = hitSpot(v.startLocation) {
                        model.deleteSpot(id)
                        return
                    }
                    if grab == nil && moved < 3 {
                        model.addSpot(at: uncropped(v.startLocation))
                    }
                }
        )
    }

    private var hintText: String {
        "Click a spot to remove it · drag circles to adjust · ⌥-click deletes · Esc when done"
    }

    private func hitSpot(_ loc: CGPoint) -> UUID? {
        for spot in model.settings.spots.reversed() {
            let t = viewPoint(spot.x, spot.y)
            if hypot(t.x - loc.x, t.y - loc.y) <= max(6, viewRadius(spot.radius)) { return spot.id }
        }
        return nil
    }

    private func startGrab(at loc: CGPoint) {
        if NSEvent.modifierFlags.contains(.option) { return }
        for spot in model.settings.spots.reversed() {
            let r = max(6, viewRadius(spot.radius))
            let t = viewPoint(spot.x, spot.y)
            let s = viewPoint(spot.sourceX, spot.sourceY)
            if hypot(s.x - loc.x, s.y - loc.y) <= r {
                grab = .source(spot.id)
                grabOffset = CGSize(width: s.x - loc.x, height: s.y - loc.y)
                model.selectedSpotID = spot.id
                return
            }
            if hypot(t.x - loc.x, t.y - loc.y) <= r {
                grab = .target(spot.id)
                grabOffset = CGSize(width: t.x - loc.x, height: t.y - loc.y)
                model.selectedSpotID = spot.id
                return
            }
        }
    }
}
