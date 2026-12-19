import SwiftUI
import AppKit

/// Bar above the photo: RGB values under the pointer.
struct ViewerHeader: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 14) {
            Text(model.selected?.lastPathComponent ?? "")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .lineLimit(1)
            Spacer()
            RGBReadout(hover: model.hover)
        }
        .padding(.horizontal, 12)
        .frame(height: 26)
        .background(Color(white: 0.13))
    }
}

struct RGBReadout: View {
    @ObservedObject var hover: HoverModel

    var body: some View {
        HStack(spacing: 10) {
            value(hover.rgb?.r, color: Color(red: 1, green: 0.42, blue: 0.42))
            value(hover.rgb?.g, color: Color(red: 0.45, green: 0.9, blue: 0.5))
            value(hover.rgb?.b, color: Color(red: 0.5, green: 0.65, blue: 1))
            value(hover.luma, color: .primary)
        }
        .font(.system(size: 12, weight: .semibold).monospacedDigit())
        .help("RGB and luminance (0–255) under the pointer")
    }

    private func value(_ v: Int?, color: Color) -> some View {
        Text(v.map(String.init) ?? "–")
            .foregroundColor(v == nil ? .secondary : color)
            .frame(width: 28, alignment: .trailing)
    }
}

/// Bar under the photo: camera settings, file name and rating.
struct ViewerInfoBar: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var ratings = RatingStore.shared

    var body: some View {
        let info = model.shotInfo
        HStack(spacing: 16) {
            HStack(spacing: 12) {
                ForEach([info.isoText, info.shutterText, info.apertureText, info.focalText, info.biasText]
                            .compactMap { $0 }, id: \.self) { Text($0) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(model.selected?.lastPathComponent ?? "")
                .lineLimit(1)
                .truncationMode(.middle)
            HStack {
                Spacer()
                if let url = model.selected {
                    StarRatingView(rating: ratings.rating(for: url)) { model.setRating($0, for: url) }
                }
            }
            .frame(maxWidth: .infinity)
        }
        .font(.system(size: 12).monospacedDigit())
        .foregroundColor(Color(white: 0.75))
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(Color(white: 0.13))
    }
}

struct StarRatingView: View {
    let rating: Int
    var size: CGFloat = 12
    let onSet: (Int) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(1...5, id: \.self) { n in
                Image(systemName: n <= rating ? "star.fill" : "circle.fill")
                    .font(.system(size: n <= rating ? size : size * 0.35))
                    .foregroundColor(n <= rating ? Color(red: 1, green: 0.8, blue: 0.3) : Color(white: 0.45))
                    .frame(width: size + 2, height: size + 2)
                    .contentShape(Rectangle())
                    .onTapGesture { onSet(n == rating ? 0 : n) }
            }
        }
        .help("Rating (keys 0–5)")
    }
}

/// Reports the mouse position (top-left origin) without taking clicks away from the views below.
struct MouseTrackingView: NSViewRepresentable {
    let onMove: (CGPoint?) -> Void

    func makeNSView(context: Context) -> TrackingNSView {
        let v = TrackingNSView()
        v.onMove = onMove
        return v
    }

    func updateNSView(_ nsView: TrackingNSView, context: Context) {
        nsView.onMove = onMove
    }

    final class TrackingNSView: NSView {
        var onMove: ((CGPoint?) -> Void)?
        private var area: NSTrackingArea?

        override var isFlipped: Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let a = area { removeTrackingArea(a) }
            let a = NSTrackingArea(rect: bounds,
                                   options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                   owner: self, userInfo: nil)
            addTrackingArea(a)
            area = a
        }

        override func mouseMoved(with event: NSEvent) {
            onMove?(convert(event.locationInWindow, from: nil))
        }

        override func mouseDragged(with event: NSEvent) {
            onMove?(convert(event.locationInWindow, from: nil))
        }

        override func mouseExited(with event: NSEvent) {
            onMove?(nil)
        }

        // Let clicks fall through to the views underneath.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// Transparent layer that catches one click for the white balance or levels pickers.
struct PickerOverlay: View {
    @EnvironmentObject var model: AppModel
    let imageRect: CGRect

    var body: some View {
        ZStack(alignment: .top) {
            Color.white.opacity(0.001)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .named("viewer"))
                        .onEnded { v in
                            let p = CGPoint(x: (v.location.x - imageRect.minX) / max(1, imageRect.width),
                                            y: (v.location.y - imageRect.minY) / max(1, imageRect.height))
                            guard p.x >= 0, p.y >= 0, p.x <= 1, p.y <= 1 else { return }
                            model.pick(at: p)
                        }
                )
                .onHover { inside in
                    if inside { NSCursor.crosshair.push() } else { NSCursor.pop() }
                }
            HStack(spacing: 10) {
                Image(systemName: "eyedropper")
                Text(hint)
                Button("Cancel") { model.pickMode = .none }
                    .keyboardShortcut(.cancelAction)
            }
            .font(.system(size: 12))
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
            .padding(.top, 12)
        }
        .onDisappear { NSCursor.arrow.set() }
    }

    private var hint: String {
        switch model.pickMode {
        case .whiteBalance: return "Click something that should be neutral gray"
        case .levelsBlack: return "Click the point that should be black"
        case .levelsWhite: return "Click the point that should be white"
        case .none: return ""
        }
    }
}
