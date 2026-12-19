import SwiftUI
import AppKit

struct HistogramView: View {
    let histogram: Histogram

    var body: some View {
        GeometryReader { geo in
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(Color(white: 0.07))
                if !histogram.isEmpty {
                    curve(histogram.luma, in: geo.size).fill(Color.white.opacity(0.18))
                    curve(histogram.red, in: geo.size).fill(Color.red.opacity(0.45))
                    curve(histogram.green, in: geo.size).fill(Color.green.opacity(0.4))
                    curve(histogram.blue, in: geo.size).fill(Color.blue.opacity(0.5))
                }
                HStack {
                    clipDot(histogram.clippedShadows, color: .blue)
                    Spacer()
                    clipDot(histogram.clippedHighlights, color: .red)
                }
                .frame(maxHeight: .infinity, alignment: .top)
                .padding(5)
            }
            .blendMode(.normal)
        }
    }

    private func clipDot(_ amount: Float, color: Color) -> some View {
        Circle()
            .fill(amount > 0.005 ? color : Color.white.opacity(0.15))
            .frame(width: 7, height: 7)
            .help(String(format: "%.1f%% clipped", amount * 100))
    }

    private func curve(_ bins: [Float], in size: CGSize) -> Path {
        Path { p in
            guard bins.count > 1 else { return }
            let step = size.width / CGFloat(bins.count - 1)
            let inset: CGFloat = 4
            let h = size.height - inset
            p.move(to: CGPoint(x: 0, y: size.height))
            for (i, v) in bins.enumerated() {
                p.addLine(to: CGPoint(x: CGFloat(i) * step, y: size.height - CGFloat(v) * h))
            }
            p.addLine(to: CGPoint(x: size.width, y: size.height))
            p.closeSubpath()
        }
    }
}

/// Shutter, aperture, ISO and focal length, shown under the histogram.
struct ShotInfoBar: View {
    let info: ShotInfo

    var body: some View {
        HStack(spacing: 0) {
            cell(info.shutterText, icon: "timer")
            cell(info.apertureText, icon: "camera.aperture")
            cell(info.isoText, icon: nil)
            cell(info.focalText, icon: nil)
            if let bias = info.biasText { cell(bias, icon: nil) }
        }
        .font(.system(size: 11, weight: .medium).monospacedDigit())
        .padding(.vertical, 5)
        .background(Color(white: 0.07), in: RoundedRectangle(cornerRadius: 6))
        .opacity(info.isEmpty ? 0.4 : 1)
    }

    private func cell(_ text: String?, icon: String?) -> some View {
        HStack(spacing: 3) {
            if let icon = icon {
                Image(systemName: icon).font(.system(size: 9)).foregroundColor(.secondary)
            }
            Text(text ?? "–")
        }
        .frame(maxWidth: .infinity)
    }
}

/// Tone curve editor.
/// Click on the curve to add a point, drag to move it.
/// Double-click a point, or drag it out of the box, to remove it.
struct CurveEditor: View {
    @Binding var points: [CurvePoint]
    var color: Color = .white
    var histogram: [Float] = []

    @State private var dragIndex: Int?
    @State private var removing = false
    @State private var lastTap: (index: Int, time: Date)?
    @State private var grabOffset: CGSize = .zero
    @State private var hoverIndex: Int?

    private let maxPoints = 16

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(Color(white: 0.08))
                if !histogram.isEmpty {
                    histogramPath(size).fill(Color.white.opacity(0.08))
                }
                grid(size).stroke(Color.white.opacity(0.08), lineWidth: 1)
                Path { p in
                    p.move(to: CGPoint(x: 0, y: size.height))
                    p.addLine(to: CGPoint(x: size.width, y: 0))
                }
                .stroke(Color.white.opacity(0.15), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                curvePath(size).stroke(color, lineWidth: 1.5)
                ForEach(points.indices, id: \.self) { i in
                    Circle()
                        .fill(dragIndex == i ? (removing ? Color.red : Color.accentColor) : color)
                        .overlay(Circle().stroke(Color.black.opacity(0.6), lineWidth: 1))
                        .frame(width: hoverIndex == i || dragIndex == i ? 13 : 10,
                               height: hoverIndex == i || dragIndex == i ? 13 : 10)
                        .position(viewPoint(points[i], size))
                        .opacity(dragIndex == i && removing ? 0.5 : 1)
                }
            }
            .contentShape(Rectangle())
            .overlay(CurveHoverTracker { loc in
                hoverIndex = loc.flatMap { hit($0, size) }
            })
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if dragIndex == nil {
                            dragIndex = hit(value.startLocation, size) ?? addPoint(at: value.startLocation, size)
                            if let i = dragIndex, points.indices.contains(i) {
                                // Keep the point where it is; move it by the mouse movement only.
                                let v = viewPoint(points[i], size)
                                grabOffset = CGSize(width: v.x - value.startLocation.x, height: v.y - value.startLocation.y)
                            }
                        }
                        guard let i = dragIndex else { return }
                        // Hold ⌥ (Option) for fine adjustment.
                        let fine: CGFloat = NSEvent.modifierFlags.contains(.option) ? 0.25 : 1
                        let loc = CGPoint(x: value.startLocation.x + grabOffset.width + value.translation.width * fine,
                                          y: value.startLocation.y + grabOffset.height + value.translation.height * fine)
                        move(i, to: loc, size)
                    }
                    .onEnded { value in
                        defer { dragIndex = nil; removing = false }
                        guard let i = dragIndex else { return }
                        if removing {
                            remove(i)
                            return
                        }
                        let moved = hypot(value.translation.width, value.translation.height)
                        if moved < 3 {
                            if let last = lastTap, last.index == i, Date().timeIntervalSince(last.time) < 0.4 {
                                remove(i)
                                lastTap = nil
                            } else {
                                lastTap = (i, Date())
                            }
                        } else {
                            lastTap = nil
                        }
                    }
            )
        }
    }

    private func isEndpoint(_ i: Int) -> Bool { i == 0 || i == points.count - 1 }

    private func viewPoint(_ p: CurvePoint, _ size: CGSize) -> CGPoint {
        CGPoint(x: CGFloat(p.x) * size.width, y: (1 - CGFloat(p.y)) * size.height)
    }

    private func hit(_ loc: CGPoint, _ size: CGSize) -> Int? {
        var best: Int?
        var bestDist = CGFloat.greatestFiniteMagnitude
        for (i, p) in points.enumerated() {
            let v = viewPoint(p, size)
            let d = hypot(v.x - loc.x, v.y - loc.y)
            if d < bestDist { bestDist = d; best = i }
        }
        if bestDist <= 16 { return best }
        // A click on the curve line right next to a point grabs that point too.
        if let b = best {
            let v = viewPoint(points[b], size)
            let curveY = (1 - CGFloat(CurveSpline(points).value(at: Double(loc.x / max(1, size.width))))) * size.height
            if abs(v.x - loc.x) < 22 && abs(curveY - loc.y) < 10 { return b }
        }
        return nil
    }

    /// Adds a point on the curve at the clicked horizontal position.
    private func addPoint(at loc: CGPoint, _ size: CGSize) -> Int? {
        guard points.count < maxPoints else { return nil }
        let x = Double(min(max(0, loc.x / size.width), 1))
        guard let insertAt = points.firstIndex(where: { $0.x > x }), insertAt > 0 else { return nil }
        if x - points[insertAt - 1].x < 0.02 || points[insertAt].x - x < 0.02 { return nil }
        let y = min(1, max(0, CurveSpline(points).value(at: x)))
        var p = points
        p.insert(CurvePoint(x: x, y: y), at: insertAt)
        points = p
        return insertAt
    }

    private func remove(_ i: Int) {
        guard !isEndpoint(i), points.indices.contains(i) else { return }
        var p = points
        p.remove(at: i)
        points = p
    }

    private func move(_ i: Int, to loc: CGPoint, _ size: CGSize) {
        guard points.indices.contains(i) else { return }
        // Dragging a middle point well outside the box marks it for removal.
        let outside: CGFloat = 24
        removing = !isEndpoint(i) && (loc.y < -outside || loc.y > size.height + outside
                                      || loc.x < -outside || loc.x > size.width + outside)
        if removing { return }

        var p = points
        let y = Double(min(max(0, 1 - loc.y / size.height), 1))
        var x = Double(min(max(0, loc.x / size.width), 1))
        let lo = i > 0 ? p[i - 1].x + 0.01 : 0
        let hi = i < p.count - 1 ? p[i + 1].x - 0.01 : 1
        x = min(max(x, lo), hi)
        p[i] = CurvePoint(x: x, y: y)
        points = p
    }

    private func grid(_ size: CGSize) -> Path {
        Path { p in
            for i in 1...3 {
                let x = size.width * CGFloat(i) / 4
                let y = size.height * CGFloat(i) / 4
                p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: size.height))
                p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y))
            }
        }
    }

    private func histogramPath(_ size: CGSize) -> Path {
        Path { p in
            guard histogram.count > 1 else { return }
            let step = size.width / CGFloat(histogram.count - 1)
            p.move(to: CGPoint(x: 0, y: size.height))
            for (i, v) in histogram.enumerated() {
                p.addLine(to: CGPoint(x: CGFloat(i) * step, y: size.height - CGFloat(v) * size.height * 0.9))
            }
            p.addLine(to: CGPoint(x: size.width, y: size.height))
            p.closeSubpath()
        }
    }

    /// The same curve the image uses, sampled for drawing.
    private func curvePath(_ size: CGSize) -> Path {
        let spline = CurveSpline(points)
        return Path { path in
            let samples = 128
            for s in 0...samples {
                let x = Double(s) / Double(samples)
                let y = min(1, max(0, spline.value(at: x)))
                let pt = CGPoint(x: CGFloat(x) * size.width, y: (1 - CGFloat(y)) * size.height)
                if s == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
            }
        }
    }
}

/// Reports the mouse position over the curve without taking clicks (nil when the mouse leaves).
struct CurveHoverTracker: NSViewRepresentable {
    let onMove: (CGPoint?) -> Void

    func makeNSView(context: Context) -> TrackerView {
        let v = TrackerView()
        v.onMove = onMove
        return v
    }

    func updateNSView(_ nsView: TrackerView, context: Context) { nsView.onMove = onMove }

    final class TrackerView: NSView {
        var onMove: ((CGPoint?) -> Void)?
        private var area: NSTrackingArea?
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let a = area { removeTrackingArea(a) }
            let a = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                   owner: self, userInfo: nil)
            addTrackingArea(a)
            area = a
        }
        override func mouseMoved(with event: NSEvent) { onMove?(convert(event.locationInWindow, from: nil)) }
        override func mouseExited(with event: NSEvent) { onMove?(nil) }
    }
}
