import SwiftUI
import AppKit

enum CropAspect: String, CaseIterable, Identifiable {
    case free = "Free"
    case original = "Original"
    case square = "1:1"
    case r3x2 = "3:2"
    case r2x3 = "2:3"
    case r4x3 = "4:3"
    case r3x4 = "3:4"
    case r5x4 = "5:4"
    case r4x5 = "4:5"
    case r16x9 = "16:9"
    case r9x16 = "9:16"
    case r65x24 = "65:24"
    var id: String { rawValue }

    /// Width divided by height in pixels, or nil for a free crop.
    func ratio(imageSize: CGSize) -> CGFloat? {
        switch self {
        case .free: return nil
        case .original: return imageSize.height > 0 ? imageSize.width / imageSize.height : nil
        case .square: return 1
        case .r3x2: return 3.0 / 2
        case .r2x3: return 2.0 / 3
        case .r4x3: return 4.0 / 3
        case .r3x4: return 3.0 / 4
        case .r5x4: return 5.0 / 4
        case .r4x5: return 4.0 / 5
        case .r16x9: return 16.0 / 9
        case .r9x16: return 9.0 / 16
        case .r65x24: return 65.0 / 24
        }
    }
}

enum CropMath {
    /// Normalized width/height ratio that gives the pixel ratio `pixelRatio` on an image of `size`.
    static func normalizedRatio(_ pixelRatio: CGFloat, imageSize: CGSize) -> CGFloat {
        pixelRatio * imageSize.height / max(1, imageSize.width)
    }

    /// Largest rect with the ratio, centered inside `r`.
    static func fit(ratio rn: CGFloat, inside r: NormalizedRect) -> NormalizedRect {
        var w = r.width
        var h = w / Double(rn)
        if h > r.height {
            h = r.height
            w = h * Double(rn)
        }
        return NormalizedRect(x: r.x + (r.width - w) / 2, y: r.y + (r.height - h) / 2, width: w, height: h)
    }
}

/// Crop rectangle with draggable corners, drawn over the uncropped image.
struct CropOverlay: View {
    @EnvironmentObject var model: AppModel
    let imageRect: CGRect
    let imagePixelSize: CGSize

    @State private var dragStart: NormalizedRect?
    @AppStorage("cropShowGrid") private var showGrid = true
    @AppStorage("gridFollowCrop") private var followCrop = true

    private var crop: NormalizedRect { model.settings.crop }

    private var cropViewRect: CGRect {
        CGRect(
            x: imageRect.minX + CGFloat(crop.x) * imageRect.width,
            y: imageRect.minY + CGFloat(crop.y) * imageRect.height,
            width: CGFloat(crop.width) * imageRect.width,
            height: CGFloat(crop.height) * imageRect.height
        )
    }

    var body: some View {
        let r = cropViewRect
        ZStack(alignment: .topLeading) {
            // Darken everything outside the crop.
            Path { p in
                p.addRect(imageRect)
                p.addRect(r)
            }
            .fill(Color.black.opacity(0.6), style: FillStyle(eoFill: true))
            .allowsHitTesting(false)

            if showGrid {
                GridLines(rect: followCrop ? r : imageRect)
            }

            Text("Drag the corners or sides · Enter crops the photo · Esc cancels")
                .font(.caption)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(.ultraThinMaterial, in: Capsule())
                .position(x: imageRect.midX, y: imageRect.minY + 20)
                .allowsHitTesting(false)

            // Move area.
            Rectangle()
                .fill(Color.white.opacity(0.001))
                .frame(width: r.width, height: r.height)
                .border(Color.white, width: 1)
                .offset(x: r.minX, y: r.minY)
                .gesture(moveGesture)

            ForEach(0..<4, id: \.self) { side in
                edgeHandle(side: side, in: r)
            }
            ForEach(0..<4, id: \.self) { corner in
                handle(corner: corner, in: r)
            }
        }
    }

    private func handle(corner: Int, in r: CGRect) -> some View {
        let x = corner % 2 == 0 ? r.minX : r.maxX
        let y = corner < 2 ? r.minY : r.maxY
        return Rectangle()
            .fill(Color.white)
            .frame(width: 14, height: 14)
            .overlay(Rectangle().stroke(Color.black.opacity(0.5), lineWidth: 1))
            .position(x: x, y: y)
            .gesture(cornerGesture(corner))
    }

    /// Side handles: 0 top, 1 bottom, 2 left, 3 right. A wide invisible strip along the whole side
    /// is draggable; a short white bar in the middle shows where.
    private func edgeHandle(side: Int, in r: CGRect) -> some View {
        let horizontal = side < 2
        let x = horizontal ? r.midX : (side == 2 ? r.minX : r.maxX)
        let y = horizontal ? (side == 0 ? r.minY : r.maxY) : r.midY
        let stripLong = max(0, (horizontal ? r.width : r.height) - 28)
        return ZStack {
            Rectangle()
                .fill(Color.white.opacity(0.001))
                .frame(width: horizontal ? stripLong : 14, height: horizontal ? 14 : stripLong)
            Rectangle()
                .fill(Color.white)
                .frame(width: horizontal ? 26 : 6, height: horizontal ? 6 : 26)
                .overlay(Rectangle().stroke(Color.black.opacity(0.5), lineWidth: 1))
        }
        .position(x: x, y: y)
        .onHover { inside in
            (inside ? (horizontal ? NSCursor.resizeUpDown : NSCursor.resizeLeftRight) : NSCursor.arrow).set()
        }
        .gesture(edgeGesture(side))
    }

    private func edgeGesture(_ side: Int) -> some Gesture {
        DragGesture(coordinateSpace: .named("viewer"))
            .onChanged { value in
                let start = dragStart ?? crop
                if dragStart == nil { dragStart = start }
                let minSize = 0.03
                var x = start.x, y = start.y, w = start.width, h = start.height
                let dx = Double(value.translation.width / imageRect.width)
                let dy = Double(value.translation.height / imageRect.height)
                switch side {
                case 0: // top: bottom stays
                    let bottom = start.y + start.height
                    y = min(max(0, start.y + dy), bottom - minSize); h = bottom - y
                case 1:
                    h = min(max(minSize, start.height + dy), 1 - start.y)
                case 2: // left: right stays
                    let right = start.x + start.width
                    x = min(max(0, start.x + dx), right - minSize); w = right - x
                default:
                    w = min(max(minSize, start.width + dx), 1 - start.x)
                }
                if let pr = model.cropAspect.ratio(imageSize: imagePixelSize) {
                    // Keep the ratio: the other side grows or shrinks around its middle.
                    let rn = Double(CropMath.normalizedRatio(pr, imageSize: imagePixelSize))
                    if side < 2 {
                        let cx = start.x + start.width / 2
                        let maxW = 2 * min(cx, 1 - cx)
                        w = h * rn
                        if w > maxW { w = maxW; h = w / rn; if side == 0 { y = start.y + start.height - h } }
                        x = cx - w / 2
                    } else {
                        let cy = start.y + start.height / 2
                        let maxH = 2 * min(cy, 1 - cy)
                        h = w / rn
                        if h > maxH { h = maxH; w = h * rn; if side == 2 { x = start.x + start.width - w } }
                        y = cy - h / 2
                    }
                }
                model.settings.crop = NormalizedRect(x: x, y: y, width: w, height: h)
            }
            .onEnded { _ in dragStart = nil }
    }

    private var moveGesture: some Gesture {
        DragGesture(coordinateSpace: .named("viewer"))
            .onChanged { value in
                let start = dragStart ?? crop
                if dragStart == nil { dragStart = start }
                var n = start
                n.x = min(max(0, start.x + Double(value.translation.width / imageRect.width)), 1 - start.width)
                n.y = min(max(0, start.y + Double(value.translation.height / imageRect.height)), 1 - start.height)
                model.settings.crop = n
            }
            .onEnded { _ in dragStart = nil }
    }

    private func cornerGesture(_ corner: Int) -> some Gesture {
        DragGesture(coordinateSpace: .named("viewer"))
            .onChanged { value in
                let start = dragStart ?? crop
                if dragStart == nil { dragStart = start }
                let left = corner % 2 == 0
                let top = corner < 2
                // The opposite corner stays fixed.
                let ax = left ? start.x + start.width : start.x
                let ay = top ? start.y + start.height : start.y
                let cx0 = left ? start.x : start.x + start.width
                let cy0 = top ? start.y : start.y + start.height
                let px = min(max(0, cx0 + Double(value.translation.width / imageRect.width)), 1)
                let py = min(max(0, cy0 + Double(value.translation.height / imageRect.height)), 1)

                let minSize = 0.03
                var w = max(minSize, left ? ax - px : px - ax)
                var h = max(minSize, top ? ay - py : py - ay)
                let availW = left ? ax : 1 - ax
                let availH = top ? ay : 1 - ay

                if let pr = model.cropAspect.ratio(imageSize: imagePixelSize) {
                    let rn = Double(CropMath.normalizedRatio(pr, imageSize: imagePixelSize))
                    w = max(w, h * rn)
                    h = w / rn
                    if w > availW { w = availW; h = w / rn }
                    if h > availH { h = availH; w = h * rn }
                } else {
                    w = min(w, availW)
                    h = min(h, availH)
                }
                model.settings.crop = NormalizedRect(
                    x: left ? ax - w : ax,
                    y: top ? ay - h : ay,
                    width: w,
                    height: h
                )
            }
            .onEnded { _ in dragStart = nil }
    }
}
