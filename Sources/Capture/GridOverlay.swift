import SwiftUI

enum GridType: String, CaseIterable, Identifiable {
    case thirds = "Rule of Thirds"
    case rectangular = "Rectangular"
    case golden = "Golden Ratio"
    case diagonal = "Diagonal"
    var id: String { rawValue }
}

enum GridColors {
    static let all: [Color] = [.black, .white, .red, .yellow, Color(red: 1, green: 0, blue: 1), .cyan]
}

/// Guide lines drawn over a rectangle of the viewer.
struct GridLines: View {
    let rect: CGRect
    @AppStorage("gridType") private var type: GridType = .thirds
    @AppStorage("gridLong") private var longCount = 3
    @AppStorage("gridShort") private var shortCount = 3
    @AppStorage("gridColor") private var colorIndex = 1

    var body: some View {
        let color = GridColors.all[min(max(colorIndex, 0), GridColors.all.count - 1)]
        Path { p in
            let r = rect
            func v(_ f: CGFloat) { p.move(to: CGPoint(x: r.minX + r.width * f, y: r.minY)); p.addLine(to: CGPoint(x: r.minX + r.width * f, y: r.maxY)) }
            func h(_ f: CGFloat) { p.move(to: CGPoint(x: r.minX, y: r.minY + r.height * f)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY + r.height * f)) }
            switch type {
            case .thirds:
                v(1 / 3); v(2 / 3); h(1 / 3); h(2 / 3)
            case .golden:
                v(0.382); v(0.618); h(0.382); h(0.618)
            case .rectangular:
                let landscape = r.width >= r.height
                let cols = max(1, landscape ? longCount : shortCount)
                let rows = max(1, landscape ? shortCount : longCount)
                if cols > 1 { for i in 1..<cols { v(CGFloat(i) / CGFloat(cols)) } }
                if rows > 1 { for i in 1..<rows { h(CGFloat(i) / CGFloat(rows)) } }
            case .diagonal:
                p.move(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
                p.move(to: CGPoint(x: r.maxX, y: r.minY)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
                v(1 / 3); v(2 / 3); h(1 / 3); h(2 / 3)
            }
        }
        .stroke(color.opacity(0.8), lineWidth: 1)
        .shadow(color: .black.opacity(colorIndex == 0 ? 0 : 0.6), radius: 0.5)
        .allowsHitTesting(false)
    }
}

struct GridSection: View {
    @AppStorage("gridType") private var type: GridType = .thirds
    @AppStorage("gridLong") private var longCount = 3
    @AppStorage("gridShort") private var shortCount = 3
    @AppStorage("gridColor") private var colorIndex = 1
    @AppStorage("gridFollowCrop") private var followCrop = true
    @AppStorage("gridShow") private var show = false

    var body: some View {
        PanelSection(title: "Grid", onReset: {
            type = .thirds; longCount = 3; shortCount = 3; colorIndex = 1; followCrop = true; show = false
        }) {
            Picker("Type", selection: $type) {
                ForEach(GridType.allCases) { Text($0.rawValue).tag($0) }
            }
            if type == .rectangular {
                Stepper("Long Edge: \(longCount)", value: $longCount, in: 1...20)
                    .font(.system(size: 12))
                Stepper("Short Edge: \(shortCount)", value: $shortCount, in: 1...20)
                    .font(.system(size: 12))
            }
            HStack(spacing: 8) {
                Text("Color").font(.system(size: 12))
                Spacer()
                ForEach(GridColors.all.indices, id: \.self) { i in
                    Button { colorIndex = i } label: {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(GridColors.all[i])
                            .frame(width: 18, height: 18)
                            .overlay(RoundedRectangle(cornerRadius: 3)
                                .stroke(colorIndex == i ? Color.accentColor : Color.gray.opacity(0.5), lineWidth: colorIndex == i ? 2 : 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            Toggle("Follow Crop", isOn: $followCrop).font(.system(size: 12))
            Toggle("Show", isOn: $show).font(.system(size: 12))
                .help("Show the grid over the photo (also while not cropping)")
        }
    }
}
