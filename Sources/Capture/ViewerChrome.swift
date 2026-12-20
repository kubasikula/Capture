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
            if model.buildTotal > 0 && model.buildDone < model.buildTotal {
                HStack(spacing: 6) {
                    ProgressView(value: Double(model.buildDone), total: Double(model.buildTotal))
                        .progressViewStyle(.linear)
                        .frame(width: 70)
                    Text("Building previews \(model.buildDone)/\(model.buildTotal)")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                }
                .help("Capture prepares every photo of the folder in the background, so they open quickly.")
            }
            RGBReadout(hover: model.hover)
        }
        .padding(.horizontal, 12)
        .frame(height: 26)
        .background(Color(white: 0.13))
    }
}

struct ZoomControls: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 6) {
            Button { model.zoomOut() } label: { Image(systemName: "minus.magnifyingglass") }
                .help("Zoom out (⌘−)")
            Menu {
                Button("Fit") { model.zoom = nil }
                ForEach(AppModel.zoomSteps, id: \.self) { z in
                    Button("\(Int((z * 100).rounded())) %") { model.setZoom(z) }
                }
            } label: {
                Text(model.zoom == nil ? "Fit" : "\(model.zoomPercent) %")
                    .font(.system(size: 11).monospacedDigit())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            Button { model.zoomIn() } label: { Image(systemName: "plus.magnifyingglass") }
                .help("Zoom in (⌘+)")
        }
        .buttonStyle(.plain)
        .foregroundColor(.secondary)
        .disabled(!model.hasImage || model.cropMode)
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
    @ObservedObject private var ratings = PhotoMetaStore.shared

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
                    ColorTagMenu(tag: ratings.colorTag(for: url)) { model.setColorTag($0, for: url) }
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
    var cursor: NSCursor? = nil
    let onMove: (CGPoint?) -> Void

    func makeNSView(context: Context) -> TrackingNSView {
        let v = TrackingNSView()
        v.onMove = onMove
        v.cursor = cursor
        return v
    }

    func updateNSView(_ nsView: TrackingNSView, context: Context) {
        nsView.onMove = onMove
        nsView.cursor = cursor
    }

    final class TrackingNSView: NSView {
        var onMove: ((CGPoint?) -> Void)?
        var cursor: NSCursor?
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
            cursor?.set()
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

/// Eyedropper mouse cursor.
enum EyedropperCursor {
    static let cursor: NSCursor = {
        let size = NSSize(width: 24, height: 24)
        guard let symbol = NSImage(systemSymbolName: "eyedropper", accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 17, weight: .medium)) else {
            return NSCursor.crosshair
        }
        func tinted(_ color: NSColor) -> NSImage {
            let img = NSImage(size: symbol.size)
            img.lockFocus()
            symbol.draw(in: NSRect(origin: .zero, size: symbol.size))
            color.set()
            NSRect(origin: .zero, size: symbol.size).fill(using: .sourceAtop)
            img.unlockFocus()
            return img
        }
        let dark = tinted(.black)
        let light = tinted(.white)
        let image = NSImage(size: size)
        image.lockFocus()
        let origin = NSPoint(x: (size.width - symbol.size.width) / 2, y: (size.height - symbol.size.height) / 2)
        // Dark outline so the cursor shows on light and dark photos.
        for dx in [-1.0, 0, 1.0] {
            for dy in [-1.0, 0, 1.0] where dx != 0 || dy != 0 {
                dark.draw(at: NSPoint(x: origin.x + dx, y: origin.y + dy), from: .zero, operation: .sourceOver, fraction: 0.9)
            }
        }
        light.draw(at: origin, from: .zero, operation: .sourceOver, fraction: 1)
        image.unlockFocus()
        // The tip of the eyedropper is the bottom-left corner.
        return NSCursor(image: image, hotSpot: NSPoint(x: origin.x + 1, y: size.height - origin.y - 1))
    }()
}

enum ZoomCursor {
    static let zoomIn = make("plus.magnifyingglass")
    static let zoomOut = make("minus.magnifyingglass")

    private static func make(_ name: String) -> NSCursor {
        let size = NSSize(width: 24, height: 24)
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 16, weight: .medium)) else {
            return NSCursor.crosshair
        }
        func tinted(_ color: NSColor) -> NSImage {
            let img = NSImage(size: symbol.size)
            img.lockFocus()
            symbol.draw(in: NSRect(origin: .zero, size: symbol.size))
            color.set()
            NSRect(origin: .zero, size: symbol.size).fill(using: .sourceAtop)
            img.unlockFocus()
            return img
        }
        let image = NSImage(size: size)
        image.lockFocus()
        let o = NSPoint(x: (size.width - symbol.size.width) / 2, y: (size.height - symbol.size.height) / 2)
        let dark = tinted(.black)
        for dx in [-1.0, 1.0] { for dy in [-1.0, 1.0] {
            dark.draw(at: NSPoint(x: o.x + dx, y: o.y + dy), from: .zero, operation: .sourceOver, fraction: 0.9)
        } }
        tinted(.white).draw(at: o, from: .zero, operation: .sourceOver, fraction: 1)
        image.unlockFocus()
        return NSCursor(image: image, hotSpot: NSPoint(x: size.width * 0.42, y: size.height * 0.42))
    }
}

/// AppKit view that shows the eyedropper cursor and reports one click.
struct PickCatcher: NSViewRepresentable {
    var cursor: NSCursor = EyedropperCursor.cursor
    /// When set, a horizontal drag reports (start point, distance dragged, finished) instead of a click.
    var onDrag: ((CGPoint, CGFloat, Bool) -> Void)? = nil
    let onClick: (CGPoint, NSEvent.ModifierFlags) -> Void

    func makeNSView(context: Context) -> CatcherView {
        let v = CatcherView()
        v.onClick = onClick
        v.onDrag = onDrag
        v.cursor = cursor
        return v
    }

    func updateNSView(_ nsView: CatcherView, context: Context) {
        nsView.onClick = onClick
        nsView.onDrag = onDrag
        nsView.cursor = cursor
        nsView.window?.invalidateCursorRects(for: nsView)
    }

    final class CatcherView: NSView {
        var onClick: ((CGPoint, NSEvent.ModifierFlags) -> Void)?
        var onDrag: ((CGPoint, CGFloat, Bool) -> Void)?
        var cursor: NSCursor = EyedropperCursor.cursor
        private var downPoint: CGPoint?
        private var downFlags: NSEvent.ModifierFlags = []
        private var dragging = false
        private var area: NSTrackingArea?

        override var isFlipped: Bool { true }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: cursor)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let a = area { removeTrackingArea(a) }
            let a = NSTrackingArea(rect: bounds,
                                   options: [.cursorUpdate, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                                   owner: self, userInfo: nil)
            addTrackingArea(a)
            area = a
        }

        override func cursorUpdate(with event: NSEvent) { cursor.set() }
        override func mouseMoved(with event: NSEvent) { cursor.set() }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            let p = convert(event.locationInWindow, from: nil)
            if onDrag == nil {
                onClick?(p, event.modifierFlags)
            } else {
                downPoint = p
                downFlags = event.modifierFlags
                dragging = false
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start = downPoint, let onDrag = onDrag else { return }
            let p = convert(event.locationInWindow, from: nil)
            let dx = p.x - start.x
            if !dragging && hypot(dx, p.y - start.y) > 3 { dragging = true }
            if dragging { onDrag(start, dx, false) }
        }

        override func mouseUp(with event: NSEvent) {
            guard let start = downPoint else { return }
            downPoint = nil
            if dragging {
                let p = convert(event.locationInWindow, from: nil)
                onDrag?(start, p.x - start.x, true)
            } else {
                onClick?(start, downFlags)
            }
            dragging = false
        }
    }
}

/// Catches one click for the white balance or levels pickers.
struct PickerOverlay: View {
    @EnvironmentObject var model: AppModel
    let imageRect: CGRect

    var body: some View {
        ZStack(alignment: .top) {
            PickCatcher { loc, _ in
                let p = CGPoint(x: (loc.x - imageRect.minX) / max(1, imageRect.width),
                                y: (loc.y - imageRect.minY) / max(1, imageRect.height))
                guard p.x >= 0, p.y >= 0, p.x <= 1, p.y <= 1 else { return }
                model.pick(at: p)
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
        case .colorBasic: return "Click a color to select its range"
        case .colorAdvanced: return "Click colors to add ranges · Esc to stop"
        case .skinTone: return "Click a typical skin tone"
        case .normalizeTarget: return "Click the reference color (on the photo to match)"
        case .normalizeSource: return "Click the area to normalize"
        case .spot: return "Click a spot to remove it · drag circles to adjust · ⌥-click deletes · Esc to stop"
        case .maskBrush, .maskErase, .maskLinear, .maskRadial: return ""
        case .none: return ""
        }
    }
}

/// Color tag square that opens a menu of tags.
struct ColorTagMenu: View {
    let tag: ColorTag
    var size: CGFloat = 12
    let onSet: (ColorTag) -> Void

    var body: some View {
        Button {
            ClosureMenu.popUp(ColorTag.allCases.map { t in
                (t.name, t == tag, { onSet(t) })
            })
        } label: {
            ColorTagSwatch(tag: tag, size: size)
                .frame(width: size + 6, height: size + 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Color tag")
    }
}

/// Pops up a plain AppKit menu at the mouse pointer.
final class ClosureMenu: NSObject {
    private static var current: ClosureMenu?
    private var actions: [() -> Void] = []

    static func popUp(_ items: [(String, Bool, () -> Void)]) {
        let holder = ClosureMenu()
        let menu = NSMenu()
        for (i, item) in items.enumerated() {
            let mi = NSMenuItem(title: item.0, action: #selector(run(_:)), keyEquivalent: "")
            mi.target = holder
            mi.tag = i
            mi.state = item.1 ? .on : .off
            holder.actions.append(item.2)
            menu.addItem(mi)
        }
        current = holder
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    @objc private func run(_ sender: NSMenuItem) {
        actions[sender.tag]()
        ClosureMenu.current = nil
    }
}
