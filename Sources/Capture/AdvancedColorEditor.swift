import SwiftUI

/// Advanced color editor: a color wheel with the selected range drawn as a slice
/// (drag its edges to change hue width and saturation span), Smoothness and H/S/L,
/// and a list of ranges with on/off, the picked color and ΔH ΔS ΔL.
struct AdvancedColorEditor: View {
    @EnvironmentObject var model: AppModel

    private var index: Int? {
        guard let id = model.selectedAdvancedID else { return nil }
        return model.settings.colorAdvanced.firstIndex { $0.id == id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomTrailing) {
                ColorRangeWheel(ranges: $model.settings.colorAdvanced, selectedID: $model.selectedAdvancedID)
                    .frame(height: 230)
                    .frame(maxWidth: .infinity)
                Button {
                    model.pickMode = model.pickMode == .colorAdvanced ? .none : .colorAdvanced
                } label: {
                    Image(systemName: "eyedropper")
                        .font(.system(size: 14))
                        .foregroundColor(model.pickMode == .colorAdvanced ? .accentColor : .secondary)
                }
                .buttonStyle(.plain)
                .help("Pick a color in the photo to add a new range (Esc to stop)")
            }

            Toggle("View selected color range", isOn: $model.viewColorRange)
                .font(.system(size: 12))
                .help("Shows the selected range in color and everything else in gray")
            if let i = index {
                let r = Binding(
                    get: { model.settings.colorAdvanced[i] },
                    set: { model.settings.colorAdvanced[i] = $0 }
                )
                ValueSlider(title: "Smoothness", value: r.smoothness, range: 0...100, format: "%.0f", resetValue: 20)
                ValueSlider(title: "Hue", value: r.adjust.hue, range: -100...100, format: "%.1f", resetValue: 0)
                ValueSlider(title: "Saturation", value: r.adjust.saturation, range: -100...100, format: "%.1f", resetValue: 0)
                ValueSlider(title: "Lightness", value: r.adjust.lightness, range: -100...100, format: "%.1f", resetValue: 0)
            } else {
                Text("Use the color picker and click a color in the photo to create a range.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            rangeList
        }
    }

    private var rangeList: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Spacer().frame(width: 58)
                Text("ΔH").frame(maxWidth: .infinity)
                Text("ΔS").frame(maxWidth: .infinity)
                Text("ΔL").frame(maxWidth: .infinity)
                Spacer().frame(width: 22)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundColor(.secondary)
            .frame(height: 22)
            .background(Color(white: 0.18))

            ForEach(model.settings.colorAdvanced) { range in
                row(range)
            }
            HStack(spacing: 12) {
                Button {
                    var r = CustomColorRange(center: 0, saturation: 0.6, lightness: 0.5)
                    if let i = index {
                        r.center = (model.settings.colorAdvanced[i].center + 60).truncatingRemainder(dividingBy: 360)
                    }
                    model.settings.colorAdvanced.append(r)
                    model.selectedAdvancedID = r.id
                } label: { Image(systemName: "plus") }
                .help("Add a range")
                Button {
                    if let i = index {
                        model.settings.colorAdvanced.remove(at: i)
                        model.selectedAdvancedID = model.settings.colorAdvanced.last?.id
                    }
                } label: { Image(systemName: "minus") }
                .disabled(index == nil)
                .help("Delete the selected range")
                Spacer()
            }
            .buttonStyle(.plain)
            .foregroundColor(.secondary)
            .padding(.top, 6)
        }
    }

    private func row(_ range: CustomColorRange) -> some View {
        let selected = model.selectedAdvancedID == range.id
        let (r, g, b) = HSL.toRGB(range.center, range.pickedSaturation, range.pickedLightness)
        return HStack(spacing: 0) {
            Button {
                if let i = model.settings.colorAdvanced.firstIndex(where: { $0.id == range.id }) {
                    model.settings.colorAdvanced[i].enabled.toggle()
                }
            } label: {
                Image(systemName: range.enabled ? "checkmark.square.fill" : "square")
                    .foregroundColor(range.enabled ? .accentColor : .secondary)
            }
            .buttonStyle(.plain)
            .frame(width: 26)
            Circle()
                .fill(Color(red: r, green: g, blue: b))
                .frame(width: 18, height: 18)
                .overlay(Circle().stroke(Color.black.opacity(0.4), lineWidth: 1))
                .frame(width: 32)
            Text(String(format: "%.1f", range.adjust.hue)).frame(maxWidth: .infinity)
            Text(String(format: "%.1f", range.adjust.saturation)).frame(maxWidth: .infinity)
            Text(String(format: "%.1f", range.adjust.lightness)).frame(maxWidth: .infinity)
            Spacer().frame(width: 22)
        }
        .font(.system(size: 12).monospacedDigit())
        .frame(height: 26)
        .background(selected ? Color(white: 0.32) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture { model.selectedAdvancedID = range.id }
        .contextMenu {
            Button(range.enabled ? "Turn Off" : "Turn On") {
                if let i = model.settings.colorAdvanced.firstIndex(where: { $0.id == range.id }) {
                    model.settings.colorAdvanced[i].enabled.toggle()
                }
            }
            Button("Reset Adjustments") {
                if let i = model.settings.colorAdvanced.firstIndex(where: { $0.id == range.id }) {
                    model.settings.colorAdvanced[i].adjust = HSLAdjust()
                }
            }
            Divider()
            Button("Delete Range") {
                model.settings.colorAdvanced.removeAll { $0.id == range.id }
                if model.selectedAdvancedID == range.id { model.selectedAdvancedID = model.settings.colorAdvanced.last?.id }
            }
        }
    }
}

/// Hue around the ring (red on the right, counter-clockwise), saturation from the center out.
struct ColorRangeWheel: View {
    @Binding var ranges: [CustomColorRange]
    @Binding var selectedID: UUID?

    private enum Handle { case startHue, endHue, inner, outer, body }
    @State private var dragging: Handle?
    @State private var dragStartHue: Double = 0
    @State private var dragStartCenter: Double = 0

    private var index: Int? {
        guard let id = selectedID else { return nil }
        return ranges.firstIndex { $0.id == id }
    }

    var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            let c = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let R = size / 2 - 10
            ZStack {
                // Ring and faint disc.
                Circle()
                    .strokeBorder(AngularGradient(colors: Self.ringColors, center: .center), lineWidth: 5)
                    .frame(width: R * 2 + 5, height: R * 2 + 5)
                    .position(c)
                Circle()
                    .fill(AngularGradient(colors: Self.ringColors, center: .center))
                    .opacity(0.12)
                    .frame(width: R * 2, height: R * 2)
                    .position(c)

                // Other ranges, faint.
                ForEach(ranges) { r in
                    if r.id != selectedID {
                        slice(r, c: c, R: R)
                            .stroke(Color.white.opacity(r.enabled ? 0.25 : 0.1), lineWidth: 1)
                    }
                }

                // Selected range.
                if let i = index {
                    let r = ranges[i]
                    slice(r, c: c, R: R)
                        .fill(Color.white.opacity(0.12))
                    slice(r, c: c, R: R)
                        .stroke(Color.white, lineWidth: 1.5)
                    // Picked color.
                    Circle()
                        .fill(Color.white)
                        .frame(width: 6, height: 6)
                        .position(point(hue: r.center, radius: R * r.pickedSaturation, c: c))
                    // Handles.
                    handle(at: point(hue: r.center - r.halfWidth, radius: R * r.satHigh, c: c))
                    handle(at: point(hue: r.center + r.halfWidth, radius: R * r.satHigh, c: c))
                    handle(at: point(hue: r.center, radius: R * r.satHigh, c: c))
                    handle(at: point(hue: r.center, radius: R * r.satLow, c: c))
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in drag(v, c: c, R: R) }
                    .onEnded { _ in dragging = nil }
            )
        }
    }

    private static let ringColors: [Color] = stride(from: 360.0, through: 0, by: -15).map {
        let (r, g, b) = HSL.toRGB($0, 1, 0.5)
        return Color(red: r, green: g, blue: b)
    }

    private func point(hue: Double, radius: CGFloat, c: CGPoint) -> CGPoint {
        let a = hue * .pi / 180
        return CGPoint(x: c.x + radius * CGFloat(cos(a)), y: c.y - radius * CGFloat(sin(a)))
    }

    private func slice(_ r: CustomColorRange, c: CGPoint, R: CGFloat) -> Path {
        var p = Path()
        let steps = 40
        let a0 = r.center - r.halfWidth, a1 = r.center + r.halfWidth
        let rin = max(1, R * r.satLow), rout = R * r.satHigh
        for k in 0...steps {
            let h = a0 + (a1 - a0) * Double(k) / Double(steps)
            let pt = point(hue: h, radius: rout, c: c)
            if k == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        for k in stride(from: steps, through: 0, by: -1) {
            let h = a0 + (a1 - a0) * Double(k) / Double(steps)
            p.addLine(to: point(hue: h, radius: rin, c: c))
        }
        p.closeSubpath()
        return p
    }

    private func handle(at p: CGPoint) -> some View {
        Circle()
            .fill(Color.white)
            .frame(width: 9, height: 9)
            .overlay(Circle().stroke(Color.black.opacity(0.5), lineWidth: 1))
            .position(p)
    }

    private func polar(_ p: CGPoint, c: CGPoint) -> (hue: Double, radius: CGFloat) {
        let dx = Double(p.x - c.x), dy = Double(c.y - p.y)
        var h = atan2(dy, dx) * 180 / .pi
        if h < 0 { h += 360 }
        return (h, CGFloat(sqrt(dx * dx + dy * dy)))
    }

    private func drag(_ v: DragGesture.Value, c: CGPoint, R: CGFloat) {
        if dragging == nil {
            // Start: find what was grabbed.
            let loc = v.startLocation
            if let i = index {
                let r = ranges[i]
                func near(_ p: CGPoint) -> Bool { hypot(p.x - loc.x, p.y - loc.y) < 12 }
                if near(point(hue: r.center - r.halfWidth, radius: R * r.satHigh, c: c)) { dragging = .startHue }
                else if near(point(hue: r.center + r.halfWidth, radius: R * r.satHigh, c: c)) { dragging = .endHue }
                else if near(point(hue: r.center, radius: R * r.satHigh, c: c)) { dragging = .outer }
                else if near(point(hue: r.center, radius: R * r.satLow, c: c)) { dragging = .inner }
                else if r.weight(hue: polar(loc, c: c).hue, saturation: Double(polar(loc, c: c).radius / R)) > 0.5 {
                    dragging = .body
                    dragStartHue = polar(loc, c: c).hue
                    dragStartCenter = r.center
                }
            }
            if dragging == nil {
                // Clicked another range? Select it.
                let (h, rad) = polar(loc, c: c)
                if let hit = ranges.last(where: { $0.weight(hue: h, saturation: Double(rad / R)) > 0.5 }) {
                    selectedID = hit.id
                    dragging = .body
                    dragStartHue = h
                    dragStartCenter = hit.center
                } else {
                    return
                }
            }
        }
        guard let i = index, let mode = dragging else { return }
        var r = ranges[i]
        let (h, rad) = polar(v.location, c: c)
        let sat = Double(min(1, max(0, rad / R)))
        switch mode {
        case .startHue:
            let end = r.center + r.halfWidth
            var span = (end - h).truncatingRemainder(dividingBy: 360)
            if span < 0 { span += 360 }
            span = min(340, max(4, span))
            r.halfWidth = span / 2
            r.center = end - span / 2
        case .endHue:
            let start = r.center - r.halfWidth
            var span = (h - start).truncatingRemainder(dividingBy: 360)
            if span < 0 { span += 360 }
            span = min(340, max(4, span))
            r.halfWidth = span / 2
            r.center = start + span / 2
        case .outer:
            r.satHigh = max(r.satLow + 0.05, sat)
        case .inner:
            r.satLow = min(r.satHigh - 0.05, sat)
        case .body:
            r.center = dragStartCenter + HSL.hueDistance(h, dragStartHue)
        }
        r.center = (r.center.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        if r != ranges[i] { ranges[i] = r }
    }
}
