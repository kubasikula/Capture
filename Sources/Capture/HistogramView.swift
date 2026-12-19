import SwiftUI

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

/// Five-point tone curve. Drag points to shape the curve, double-click to reset.
struct CurveEditor: View {
    @Binding var points: [CurvePoint]
    @State private var dragIndex: Int?

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(Color(white: 0.08))
                grid(size).stroke(Color.white.opacity(0.08), lineWidth: 1)
                Path { p in
                    p.move(to: CGPoint(x: 0, y: size.height))
                    p.addLine(to: CGPoint(x: size.width, y: 0))
                }
                .stroke(Color.white.opacity(0.15), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                curvePath(size).stroke(Color.white, lineWidth: 1.5)
                ForEach(points.indices, id: \.self) { i in
                    Circle()
                        .fill(dragIndex == i ? Color.accentColor : Color.white)
                        .frame(width: 10, height: 10)
                        .position(viewPoint(points[i], size))
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        if dragIndex == nil {
                            dragIndex = nearest(to: value.startLocation, size)
                        }
                        guard let i = dragIndex else { return }
                        move(i, to: value.location, size)
                    }
                    .onEnded { _ in dragIndex = nil }
            )
            .onTapGesture(count: 2) { points = EditSettings.defaultCurve }
        }
    }

    private func viewPoint(_ p: CurvePoint, _ size: CGSize) -> CGPoint {
        CGPoint(x: CGFloat(p.x) * size.width, y: (1 - CGFloat(p.y)) * size.height)
    }

    private func nearest(to loc: CGPoint, _ size: CGSize) -> Int? {
        var best: Int?
        var bestDist = CGFloat.greatestFiniteMagnitude
        for (i, p) in points.enumerated() {
            let v = viewPoint(p, size)
            let d = hypot(v.x - loc.x, v.y - loc.y)
            if d < bestDist { bestDist = d; best = i }
        }
        return bestDist < 30 ? best : nil
    }

    private func move(_ i: Int, to loc: CGPoint, _ size: CGSize) {
        var p = points
        let y = Double(min(max(0, 1 - loc.y / size.height), 1))
        var x = Double(min(max(0, loc.x / size.width), 1))
        if i == 0 { x = 0 } else if i == p.count - 1 { x = 1 } else {
            x = min(max(x, p[i - 1].x + 0.02), p[i + 1].x - 0.02)
        }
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

    /// Smooth curve through the points (Catmull-Rom), drawn for display.
    private func curvePath(_ size: CGSize) -> Path {
        let pts = points.map { viewPoint($0, size) }
        return Path { path in
            guard pts.count >= 2 else { return }
            path.move(to: pts[0])
            for i in 0..<(pts.count - 1) {
                let p0 = pts[max(0, i - 1)]
                let p1 = pts[i]
                let p2 = pts[i + 1]
                let p3 = pts[min(pts.count - 1, i + 2)]
                let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
                let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
                path.addCurve(to: p2, control1: c1, control2: c2)
            }
        }
    }
}
