import SwiftUI

/// Largest rectangle with the image's aspect ratio that fits in `container`, centered.
func fittedRect(imageSize: CGSize, in container: CGSize, padding: CGFloat = 16) -> CGRect {
    let avail = CGSize(width: max(1, container.width - padding * 2), height: max(1, container.height - padding * 2))
    guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
    let scale = min(avail.width / imageSize.width, avail.height / imageSize.height)
    let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
    return CGRect(
        x: (container.width - size.width) / 2,
        y: (container.height - size.height) / 2,
        width: size.width,
        height: size.height
    )
}

enum ViewerBackground: String, CaseIterable, Identifiable {
    case black = "Black"
    case darkest = "Dark Gray"
    case dark = "Gray 25 %"
    case mid = "Gray 50 %"
    case light = "Gray 75 %"
    case white = "White"
    var id: String { rawValue }
    var gray: Double {
        switch self {
        case .black: return 0
        case .darkest: return 0.09
        case .dark: return 0.25
        case .mid: return 0.5
        case .light: return 0.75
        case .white: return 1
        }
    }
}

/// What part of the photo the viewer shows sharply at the current zoom.
struct DetailRequest: Equatable {
    var region: CGRect      // normalized, top-left origin
    var pixels: CGSize
}

struct ViewerView: View {
    @EnvironmentObject var model: AppModel
    @AppStorage("viewerBackground") private var background: ViewerBackground = .darkest
    @State private var panStart: CGPoint?
    @State private var lastClick: Date?
    @State private var pinchStart: CGFloat?
    @State private var showZoomFlash = false
    @AppStorage("gridShow") private var gridShow = false
    @State private var zoomFlashToken = 0

    private var backing: CGFloat { NSScreen.main?.backingScaleFactor ?? 1 }

    var body: some View {
        ZStack {
            Color(white: background.gray)
            if let after = model.afterImage {
                GeometryReader { geo in
                    let size = CGSize(width: after.width, height: after.height)
                    let fit = fittedRect(imageSize: size, in: geo.size)
                    let rect = zoomedRect(fit: fit, imageSize: size, view: geo.size)
                    ZStack(alignment: .topLeading) {
                        content(after: after, rect: rect, view: geo.size)
                        if let detail = model.detail, model.zoom != nil, !model.cropMode,
                           model.compareMode == .after, let r = detailViewRect(detail.region, in: rect) {
                            Image(decorative: detail.image, scale: 1)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: r.width, height: r.height)
                                .offset(x: r.minX, y: r.minY)
                        }
                        // Pan, double-click and pinch.
                        Color.clear
                            .contentShape(Rectangle())
                            .gesture(panGesture(rect: rect, fit: fit, view: geo.size))
                            .simultaneousGesture(pinchGesture(fit: fit))
                        MouseTrackingView(cursor: model.tool == .hand && model.zoom != nil && model.pickMode == .none
                                          && !model.cropMode ? NSCursor.openHand : nil) { loc in
                            model.hoverAt(loc.map {
                                CGPoint(x: ($0.x - rect.minX) / max(1, rect.width),
                                        y: ($0.y - rect.minY) / max(1, rect.height))
                            })
                        }
                        .frame(width: geo.size.width, height: geo.size.height)
                        if model.pickMode == .spot && !model.cropMode {
                            SpotOverlay(imageRect: rect)
                                .frame(width: geo.size.width, height: geo.size.height)
                        } else if model.pickMode.isMaskTool && !model.cropMode {
                            MaskOverlay(imageRect: rect)
                                .frame(width: geo.size.width, height: geo.size.height)
                        } else if model.pickMode != .none && !model.cropMode {
                            PickerOverlay(imageRect: rect)
                                .frame(width: geo.size.width, height: geo.size.height)
                        } else if model.tool == .zoom && !model.cropMode {
                            PickCatcher(cursor: NSEvent.modifierFlags.contains(.option) ? ZoomCursor.zoomOut : ZoomCursor.zoomIn,
                                        onDrag: { start, dx, ended in
                                // Drag right to zoom in, left to zoom out, around the point where the drag began.
                                if !model.isZoomDragging {
                                    let p = CGPoint(x: (start.x - rect.minX) / max(1, rect.width),
                                                    y: (start.y - rect.minY) / max(1, rect.height))
                                    model.zoomCenter = CGPoint(x: min(max(p.x, 0), 1), y: min(max(p.y, 0), 1))
                                    model.beginZoomDrag()
                                }
                                model.zoomDrag(by: dx)
                                if ended { model.endZoomDrag() }
                            }) { loc, flags in
                                let p = CGPoint(x: (loc.x - rect.minX) / max(1, rect.width),
                                                y: (loc.y - rect.minY) / max(1, rect.height))
                                model.zoomCenter = CGPoint(x: min(max(p.x, 0), 1), y: min(max(p.y, 0), 1))
                                if flags.contains(.option) { model.zoomOut() } else { model.zoomIn() }
                            }
                            .frame(width: geo.size.width, height: geo.size.height)
                        } else if model.cropMode {
                            CropOverlay(imageRect: rect, imagePixelSize: size)
                        } else if model.compareMode == .split, model.beforeImage != nil {
                            SplitHandle(imageRect: rect)
                        }
                        if gridShow && !model.cropMode {
                            GridLines(rect: rect)
                        }
                        // Space held: drag moves the zoomed photo, whatever tool is active.
                        if model.spaceHeld && model.zoom != nil {
                            Color.clear
                                .contentShape(Rectangle())
                                .gesture(panGesture(rect: rect, fit: fit, view: geo.size))
                                .frame(width: geo.size.width, height: geo.size.height)
                        }
                        DetailRequester(request: detailRequest(rect: rect, view: geo.size, proxySize: size))
                        RegionReporter(region: visibleRegion(rect: rect, view: geo.size))
                    }
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                    .clipped()
                    .coordinateSpace(name: "viewer")
                    .onAppear { model.fitZoom = fitZoom(fit) }
                    .onChange(of: fit) { model.fitZoom = fitZoom($0) }
                }
                .overlay(alignment: .topLeading) { badge }
                .overlay(alignment: .bottomTrailing) { zoomBadge }
                .overlay { zoomFlash }
                .overlay(alignment: .bottom) {
                    if model.cropMode { StraightenBar().padding(.bottom, 14) }
                }
            } else if !model.isLoading {
                emptyState
            }

            if model.isLoading || model.isLoadingDetail {
                if model.afterImage == nil {
                    ProgressView("Decoding RAW…")
                        .padding(16)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
                } else {
                    VStack {
                        HStack {
                            Spacer()
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text(model.isLoading ? "Preview · decoding RAW…" : "Loading full resolution…")
                                    .font(.caption)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(.ultraThinMaterial, in: Capsule())
                        }
                        Spacer()
                    }
                    .padding(12)
                }
            }
            if let status = model.exportStatus {
                VStack {
                    Spacer()
                    VStack(spacing: 6) {
                        Text(status)
                        if let p = model.exportProgress {
                            ProgressView(value: min(1, max(0, p)))
                                .progressViewStyle(.linear)
                                .frame(width: 240)
                            Text("\(Int((min(1, max(0, p)) * 100).rounded())) %")
                                .font(.caption).monospacedDigit().foregroundColor(.secondary)
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                        .padding(.bottom, 60)
                }
            }
        }
        .contextMenu {
            Button("Fit") { model.zoom = nil }
            Button("100 %") { model.setZoom(1) }
            Divider()
            Picker("Background", selection: $background) {
                ForEach(ViewerBackground.allCases) { Text($0.rawValue).tag($0) }
            }
        }
    }

    // MARK: - Zoom geometry

    /// Image pixels shown per screen pixel when the photo fits the window.
    private func fitZoom(_ fit: CGRect) -> CGFloat {
        let fullWidth = model.fullWidth(forProxyWidth: CGFloat(model.afterImage?.width ?? 1))
        return fit.width * backing / max(1, fullWidth)
    }

    private func zoomedRect(fit: CGRect, imageSize: CGSize, view: CGSize) -> CGRect {
        guard let zoom = model.zoom, !model.cropMode else { return fit }
        let fullWidth = model.fullWidth(forProxyWidth: imageSize.width)
        let w = fullWidth * zoom / backing
        let h = w * imageSize.height / max(1, imageSize.width)
        var c = model.zoomCenter
        // Keep the photo covering the view when it is larger than the view.
        if w > view.width {
            let half = view.width / 2 / w
            c.x = min(max(c.x, half), 1 - half)
        } else { c.x = 0.5 }
        if h > view.height {
            let half = view.height / 2 / h
            c.y = min(max(c.y, half), 1 - half)
        } else { c.y = 0.5 }
        return CGRect(x: view.width / 2 - c.x * w, y: view.height / 2 - c.y * h, width: w, height: h)
    }

    private func detailRequest(rect: CGRect, view: CGSize, proxySize: CGSize) -> DetailRequest? {
        guard model.zoom != nil, !model.cropMode, rect.width * backing > proxySize.width * 1.05 else { return nil }
        let visible = rect.intersection(CGRect(origin: .zero, size: view))
        guard !visible.isEmpty else { return nil }
        let region = CGRect(x: (visible.minX - rect.minX) / rect.width,
                            y: (visible.minY - rect.minY) / rect.height,
                            width: visible.width / rect.width,
                            height: visible.height / rect.height)
        return DetailRequest(region: region,
                             pixels: CGSize(width: (visible.width * backing).rounded(), height: (visible.height * backing).rounded()))
    }

    private func detailViewRect(_ region: CGRect, in rect: CGRect) -> CGRect? {
        CGRect(x: rect.minX + region.minX * rect.width, y: rect.minY + region.minY * rect.height,
               width: region.width * rect.width, height: region.height * rect.height)
    }

    // MARK: - Gestures

    private func panGesture(rect: CGRect, fit: CGRect, view: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("viewer"))
            .onChanged { v in
                guard model.zoom != nil else { return }
                if panStart == nil { panStart = model.zoomCenter }
                guard let start = panStart else { return }
                model.zoomCenter = CGPoint(x: start.x - v.translation.width / max(1, rect.width),
                                           y: start.y - v.translation.height / max(1, rect.height))
            }
            .onEnded { v in
                // Keep the stored center inside the allowed range.
                if model.zoom != nil {
                    let w = rect.width, h = rect.height
                    var c = model.zoomCenter
                    c.x = w > view.width ? min(max(c.x, view.width / 2 / w), 1 - view.width / 2 / w) : 0.5
                    c.y = h > view.height ? min(max(c.y, view.height / 2 / h), 1 - view.height / 2 / h) : 0.5
                    model.zoomCenter = c
                }
                panStart = nil
                guard abs(v.translation.width) < 3, abs(v.translation.height) < 3 else { lastClick = nil; return }
                let now = Date()
                if let last = lastClick, now.timeIntervalSince(last) < 0.35 {
                    lastClick = nil
                    // Double-click: fit <-> 100 % at the clicked point.
                    if model.zoom == nil {
                        let p = CGPoint(x: (v.location.x - rect.minX) / max(1, rect.width),
                                        y: (v.location.y - rect.minY) / max(1, rect.height))
                        model.zoomCenter = CGPoint(x: min(max(p.x, 0), 1), y: min(max(p.y, 0), 1))
                        model.setZoom(1)
                    } else {
                        model.zoom = nil
                    }
                } else {
                    lastClick = now
                }
            }
    }

    private func pinchGesture(fit: CGRect) -> some Gesture {
        MagnificationGesture()
            .onChanged { m in
                if pinchStart == nil { pinchStart = model.zoom ?? model.fitZoom }
                guard let start = pinchStart else { return }
                model.setZoom(start * m)
            }
            .onEnded { _ in pinchStart = nil }
    }

    @ViewBuilder
    private func content(after: CGImage, rect: CGRect, view: CGSize) -> some View {
        let showBefore = model.compareMode == .before && !model.cropMode
        let main = (showBefore ? model.beforeImage : nil) ?? after
        // Only the part that is on screen is drawn. Zoomed in, the whole photo would be a huge
        // picture for the window to redraw on every slider move, which froze the sliders.
        let part = visiblePart(main, rect: rect, view: view)
        Image(decorative: part.image, scale: 1)
            .resizable()
            .interpolation(.high)
            .frame(width: part.frame.width, height: part.frame.height)
            .offset(x: part.frame.minX, y: part.frame.minY)

        if model.compareMode == .split, !model.cropMode, let before = model.beforeImage {
            // Before on the left side of the divider, after on the right.
            Image(decorative: before, scale: 1)
                .resizable()
                .interpolation(.high)
                .frame(width: rect.width, height: rect.height)
                .mask(
                    HStack(spacing: 0) {
                        Rectangle().frame(width: rect.width * model.splitPosition)
                        Spacer(minLength: 0)
                    }
                )
                .offset(x: rect.minX, y: rect.minY)
        }
    }

    /// The piece of `image` that falls inside the window, and where to draw it.
    private func visiblePart(_ image: CGImage, rect: CGRect, view: CGSize) -> (image: CGImage, frame: CGRect) {
        let visible = rect.intersection(CGRect(origin: .zero, size: view).insetBy(dx: -2, dy: -2))
        guard !visible.isNull, rect.width > 0, rect.height > 0,
              visible.width < rect.width - 1 || visible.height < rect.height - 1 else { return (image, rect) }
        let sx = CGFloat(image.width) / rect.width, sy = CGFloat(image.height) / rect.height
        let px = CGRect(x: (visible.minX - rect.minX) * sx, y: (visible.minY - rect.minY) * sy,
                        width: visible.width * sx, height: visible.height * sy)
            .integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !px.isEmpty, let cropped = image.cropping(to: px) else { return (image, rect) }
        return (cropped, CGRect(x: rect.minX + px.minX / sx, y: rect.minY + px.minY / sy,
                                width: px.width / sx, height: px.height / sy))
    }

    private var zoomText: String {
        model.zoom == nil ? "Fit · \(model.zoomPercent) %" : "\(model.zoomPercent) %"
    }

    private var zoomBadge: some View {
        Text(zoomText)
            .font(.system(size: 11, weight: .semibold).monospacedDigit())
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Color.black.opacity(0.55), in: Capsule())
            .foregroundColor(.white)
            .padding(10)
            .allowsHitTesting(false)
    }

    /// Big percentage shown briefly while the zoom changes.
    private var zoomFlash: some View {
        Text("\(model.zoomPercent) %")
            .font(.system(size: 30, weight: .semibold).monospacedDigit())
            .foregroundColor(.white)
            .padding(.horizontal, 18).padding(.vertical, 8)
            .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
            .opacity(showZoomFlash ? 1 : 0)
            .animation(.easeOut(duration: 0.25), value: showZoomFlash)
            .allowsHitTesting(false)
            .onChange(of: model.zoom) { _ in
                showZoomFlash = true
                zoomFlashToken += 1
                let t = zoomFlashToken
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                    if t == zoomFlashToken { showZoomFlash = false }
                }
            }
    }

    private func visibleRegion(rect: CGRect, view: CGSize) -> CGRect {
        guard model.zoom != nil else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        let visible = rect.intersection(CGRect(origin: .zero, size: view))
        guard !visible.isEmpty, rect.width > 0, rect.height > 0 else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        return CGRect(x: (visible.minX - rect.minX) / rect.width, y: (visible.minY - rect.minY) / rect.height,
                      width: visible.width / rect.width, height: visible.height / rect.height)
    }

    private var badge: some View {
        Group {
            if model.compareMode == .before && !model.cropMode {
                label("Before")
            } else if model.compareMode == .split && !model.cropMode {
                label("Before  |  After")
            }
        }
        .padding(12)
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Color.black.opacity(0.6), in: Capsule())
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "camera.aperture")
                .font(.system(size: 56, weight: .thin))
                .foregroundColor(.secondary)
            if let error = model.errorMessage {
                Text(error)
                    .multilineTextAlignment(.center)
                    .foregroundColor(.orange)
                    .frame(maxWidth: 420)
            } else {
                Text("Open a folder of photos to start")
                    .font(.title3)
                    .foregroundColor(.secondary)
            }
            Button("Open…") { model.showOpenPanel() }
                .keyboardShortcut(.defaultAction)
        }
    }
}

/// Draggable divider for the split before/after view.
struct SplitHandle: View {
    @EnvironmentObject var model: AppModel
    let imageRect: CGRect

    var body: some View {
        let x = imageRect.minX + imageRect.width * model.splitPosition
        ZStack {
            Rectangle()
                .fill(Color.white)
                .frame(width: 2, height: imageRect.height)
            Circle()
                .fill(Color.white)
                .frame(width: 22, height: 22)
                .overlay(Image(systemName: "arrow.left.and.right").font(.system(size: 10, weight: .bold)).foregroundColor(.black))
        }
        .frame(width: 24, height: imageRect.height)
        .contentShape(Rectangle())
        .position(x: x, y: imageRect.midY)
        .gesture(
            DragGesture(coordinateSpace: .named("viewer"))
                .onChanged { value in
                    let p = (value.location.x - imageRect.minX) / max(1, imageRect.width)
                    model.splitPosition = min(1, max(0, p))
                }
        )
    }
}

/// Straighten slider shown at the bottom of the viewer in crop mode.
struct StraightenBar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "level")
            Slider(value: $model.settings.straighten, in: -45...45)
                .frame(width: 260)
            Text(String(format: "%+.1f°", model.settings.straighten))
                .monospacedDigit()
                .frame(width: 52, alignment: .trailing)
            Button("Reset") {
                model.settings.straighten = 0
                model.settings.crop = .full
            }
            Button("Done") { model.cropMode = false }
                .keyboardShortcut(.return, modifiers: [])
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
    }
}

/// Invisible helper that tells the model which part of the photo to render sharply.
struct DetailRequester: View {
    @EnvironmentObject var model: AppModel
    let request: DetailRequest?

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .onAppear { model.requestDetail(request) }
            .onChange(of: request) { model.requestDetail($0) }
    }
}

struct RegionReporter: View {
    @EnvironmentObject var model: AppModel
    let region: CGRect

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .onAppear { update(region) }
            .onChange(of: region) { update($0) }
    }

    private func update(_ r: CGRect) {
        if abs(r.minX - model.visibleRegion.minX) > 0.001 || abs(r.minY - model.visibleRegion.minY) > 0.001
            || abs(r.width - model.visibleRegion.width) > 0.001 || abs(r.height - model.visibleRegion.height) > 0.001 {
            model.visibleRegion = r
        }
    }
}
