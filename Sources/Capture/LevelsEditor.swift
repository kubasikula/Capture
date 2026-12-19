import SwiftUI

/// Levels: black, midtone and white input points plus output range, per channel.
struct LevelsEditor: View {
    @EnvironmentObject var model: AppModel
    @State private var dragging: Handle?
    @State private var dragStart: LevelsChannel?

    enum Handle { case black, mid, white, outBlack, outWhite }

    private var target: LevelsTarget { model.levelsTarget }

    private var channel: LevelsChannel {
        get { model.settings.levels[target] }
        nonmutating set { model.settings.levels[target] = newValue }
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                numberField(Binding(get: { channel.outBlack }, set: { var c = channel; c.outBlack = min($0, c.outWhite - 0.02); channel = c }))
                    .help("Output black")
                Picker("", selection: $model.levelsTarget) {
                    ForEach(LevelsTarget.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                numberField(Binding(get: { channel.outWhite }, set: { var c = channel; c.outWhite = max($0, c.outBlack + 0.02); channel = c }))
                    .help("Output white")
            }

            GeometryReader { geo in
                let w = geo.size.width
                let h = geo.size.height
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 4).fill(Color(white: 0.08))
                    histogramPath(CGSize(width: w, height: h - 12))
                        .offset(y: 0)
                        .fill(histogramColor.opacity(0.35))
                    marker(x: CGFloat(channel.inBlack) * w, h: h, fill: .black)
                    marker(x: CGFloat(midPosition) * w, h: h, fill: Color(white: 0.5))
                    marker(x: CGFloat(channel.inWhite) * w, h: h, fill: .white)
                    topMarker(x: CGFloat(channel.outBlack) * w, fill: .black)
                    topMarker(x: CGFloat(channel.outWhite) * w, fill: .white)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            if dragging == nil {
                                dragStart = channel
                                let x = v.startLocation.x / max(1, w)
                                dragging = v.startLocation.y < 16 ? nearestOutputHandle(to: x) : nearestHandle(to: x)
                            }
                            move(to: Double(min(max(0, v.location.x / max(1, w)), 1)))
                        }
                        .onEnded { _ in dragging = nil; dragStart = nil }
                )
            }
            .frame(height: 96)

            HStack(spacing: 6) {
                numberField(Binding(get: { channel.inBlack }, set: { var c = channel; c.inBlack = min($0, c.inWhite - 0.02); channel = c }))
                    .help("Input black")
                pickerButton(.levelsBlack, help: "Pick the black point in the photo")
                Spacer()
                TextField("", value: Binding(
                    get: { channel.gamma },
                    set: { var c = channel; c.gamma = min(9.99, max(0.1, $0)); channel = c }
                ), formatter: Self.gammaFormatter)
                .frame(width: 46)
                .multilineTextAlignment(.center)
                .help("Midtone (gamma)")
                Spacer()
                pickerButton(.levelsWhite, help: "Pick the white point in the photo")
                numberField(Binding(get: { channel.inWhite }, set: { var c = channel; c.inWhite = max($0, c.inBlack + 0.02); channel = c }))
                    .help("Input white")
            }
            HStack {
                Button("Auto") { model.autoLevels() }
                    .help("Set black and white points from the histogram")
                Spacer()
                Button("Reset \(target.rawValue)") { channel = LevelsChannel() }
            }
            .controlSize(.small)
        }
    }

    // MARK: - Pieces

    private static let gammaFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.minimumFractionDigits = 2
        f.maximumFractionDigits = 2
        return f
    }()

    /// A 0...1 value shown as 0...255.
    private func numberField(_ value: Binding<Double>) -> some View {
        TextField("", value: Binding<Int>(
            get: { Int((value.wrappedValue * 255).rounded()) },
            set: { value.wrappedValue = Double(min(255, max(0, $0))) / 255 }
        ), formatter: NumberFormatter())
        .frame(width: 38)
        .multilineTextAlignment(.center)
    }

    private func pickerButton(_ mode: PickMode, help: String) -> some View {
        Button {
            model.pickMode = model.pickMode == mode ? .none : mode
        } label: {
            Image(systemName: "eyedropper")
                .foregroundColor(model.pickMode == mode ? .accentColor : (mode == .levelsBlack ? Color(white: 0.55) : .white))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func marker(x: CGFloat, h: CGFloat, fill: Color) -> some View {
        ZStack(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.35)).frame(width: 1, height: h - 10)
            Path { p in
                p.move(to: CGPoint(x: 6, y: h - 11))
                p.addLine(to: CGPoint(x: 12, y: h - 1))
                p.addLine(to: CGPoint(x: 0, y: h - 1))
                p.closeSubpath()
            }
            .fill(fill)
            .overlay(
                Path { p in
                    p.move(to: CGPoint(x: 6, y: h - 11))
                    p.addLine(to: CGPoint(x: 12, y: h - 1))
                    p.addLine(to: CGPoint(x: 0, y: h - 1))
                    p.closeSubpath()
                }
                .stroke(Color(white: 0.7), lineWidth: 0.5)
            )
            .frame(width: 12, height: h)
        }
        .frame(width: 12, height: h)
        .offset(x: x - 6)
    }

    /// Output handle: a triangle pointing down from the top edge.
    private func topMarker(x: CGFloat, fill: Color) -> some View {
        let shape = Path { p in
            p.move(to: CGPoint(x: 0, y: 1))
            p.addLine(to: CGPoint(x: 12, y: 1))
            p.addLine(to: CGPoint(x: 6, y: 11))
            p.closeSubpath()
        }
        return shape.fill(fill)
            .overlay(shape.stroke(Color(white: 0.7), lineWidth: 0.5))
            .frame(width: 12, height: 12)
            .offset(x: x - 6)
    }

    private var histogramColor: Color {
        switch target {
        case .rgb: return .white
        case .red: return .red
        case .green: return .green
        case .blue: return .blue
        }
    }

    private func histogramPath(_ size: CGSize) -> Path {
        let bins: [Float]
        switch target {
        case .rgb: bins = model.histogram.luma
        case .red: bins = model.histogram.red
        case .green: bins = model.histogram.green
        case .blue: bins = model.histogram.blue
        }
        return Path { p in
            guard bins.count > 1 else { return }
            let step = size.width / CGFloat(bins.count - 1)
            p.move(to: CGPoint(x: 0, y: size.height))
            for (i, v) in bins.enumerated() {
                p.addLine(to: CGPoint(x: CGFloat(i) * step, y: size.height - CGFloat(v) * (size.height - 4)))
            }
            p.addLine(to: CGPoint(x: size.width, y: size.height))
            p.closeSubpath()
        }
    }

    // MARK: - Handle math

    /// Input value that maps to 50 % output.
    private var midPosition: Double {
        let c = channel
        return c.inBlack + (c.inWhite - c.inBlack) * pow(0.5, c.gamma)
    }

    private func nearestHandle(to x: Double) -> Handle {
        let c = channel
        let candidates: [(Handle, Double)] = [(.black, c.inBlack), (.mid, midPosition), (.white, c.inWhite)]
        return candidates.min { abs($0.1 - x) < abs($1.1 - x) }!.0
    }

    private func nearestOutputHandle(to x: Double) -> Handle {
        abs(channel.outBlack - x) <= abs(channel.outWhite - x) ? .outBlack : .outWhite
    }

    private func move(to x: Double) {
        guard let handle = dragging else { return }
        var c = channel
        switch handle {
        case .black:
            c.inBlack = min(x, c.inWhite - 0.02)
        case .white:
            c.inWhite = max(x, c.inBlack + 0.02)
        case .outBlack:
            c.outBlack = min(x, c.outWhite - 0.02)
        case .outWhite:
            c.outWhite = max(x, c.outBlack + 0.02)
        case .mid:
            let t = min(0.98, max(0.02, (x - c.inBlack) / max(0.001, c.inWhite - c.inBlack)))
            c.gamma = min(9.99, max(0.1, log(t) / log(0.5)))
        }
        channel = c
    }
}
