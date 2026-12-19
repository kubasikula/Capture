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

struct ViewerView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ZStack {
            Color(white: 0.09)
            if let after = model.afterImage {
                GeometryReader { geo in
                    let size = CGSize(width: after.width, height: after.height)
                    let rect = fittedRect(imageSize: size, in: geo.size)
                    ZStack(alignment: .topLeading) {
                        content(after: after, rect: rect)
                        MouseTrackingView { loc in
                            model.hoverAt(loc.map {
                                CGPoint(x: ($0.x - rect.minX) / max(1, rect.width),
                                        y: ($0.y - rect.minY) / max(1, rect.height))
                            })
                        }
                        .frame(width: geo.size.width, height: geo.size.height)
                        if model.pickMode != .none && !model.cropMode {
                            PickerOverlay(imageRect: rect)
                                .frame(width: geo.size.width, height: geo.size.height)
                        } else if model.cropMode {
                            CropOverlay(imageRect: rect, imagePixelSize: size)
                        } else if model.compareMode == .split, model.beforeImage != nil {
                            SplitHandle(imageRect: rect)
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                    .coordinateSpace(name: "viewer")
                }
                .overlay(alignment: .topLeading) { badge }
                .overlay(alignment: .bottom) {
                    if model.cropMode { StraightenBar().padding(.bottom, 14) }
                }
            } else if !model.isLoading {
                emptyState
            }

            if model.isLoading {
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
                                Text("Preview · decoding RAW…").font(.caption)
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
                    Text(status)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 60)
                }
            }
        }
    }

    @ViewBuilder
    private func content(after: CGImage, rect: CGRect) -> some View {
        let showBefore = model.compareMode == .before && !model.cropMode
        let main = (showBefore ? model.beforeImage : nil) ?? after
        Image(decorative: main, scale: 1)
            .resizable()
            .interpolation(.high)
            .frame(width: rect.width, height: rect.height)
            .offset(x: rect.minX, y: rect.minY)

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
