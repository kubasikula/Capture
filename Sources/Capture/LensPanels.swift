import SwiftUI

struct LensCorrectionSection: View {
    @EnvironmentObject var model: AppModel

    private var autoTitle: String {
        if let name = model.detectedLensName { return "Auto (\(name))" }
        return "Auto"
    }

    var body: some View {
        PanelSection(title: "Lens Correction", onReset: {
            var s = model.settings
            s.distortion = 0; s.hideDistorted = true; s.lightFalloff = 0; s.sharpnessFalloff = 0
            s.caEnabled = false; s.caRed = 0; s.caBlue = 0; s.diffraction = false
            s.lensProfile = "auto"; s.profileDistortion = 100; s.profileLight = 100; s.profileTCA = true
            model.settings = s
        }) {
            Picker("Profile", selection: $model.settings.lensProfile) {
                Text(autoTitle).tag("auto")
                Text("None").tag("none")
                Divider()
                ForEach(LensProfiles.names, id: \.self) { Text($0).tag($0) }
            }
            .font(.system(size: 12))
            .help("Auto uses the lens written in the photo. Profiles from the Lensfun database (CC BY-SA 3.0).")
            if model.activeLens != nil {
                AdjustSlider(title: "Profile Distortion", key: \.profileDistortion, range: 0...100, format: "%.0f %%")
                AdjustSlider(title: "Profile Light Falloff", key: \.profileLight, range: 0...100, format: "%.0f %%")
                Toggle("Profile Color Fringes", isOn: $model.settings.profileTCA).font(.system(size: 12))
            } else if model.settings.lensProfile == "auto" {
                Text(model.shotInfo.lens.map { "No profile for \($0)" } ?? "The photo does not name its lens")
                    .font(.caption2).foregroundColor(.secondary)
            }
            HStack {
                Toggle("Chromatic Aberration", isOn: Binding(
                    get: { model.settings.caEnabled },
                    set: { on in
                        model.settings.caEnabled = on
                        // Measure automatically the first time it is turned on.
                        if on && model.settings.caRed == 0 && model.settings.caBlue == 0 { model.autoChromatic() }
                    }
                )).font(.system(size: 12))
                Spacer()
                Button("Auto") { model.autoChromatic() }
                    .help("Measure the color fringes on the edges of this photo and correct them")
            }
            if !model.caStatus.isEmpty {
                Text(model.caStatus).font(.caption2).foregroundColor(.secondary)
            }
            if model.settings.caEnabled {
                AdjustSlider(title: "Red / Cyan", key: \.caRed, range: -100...100, format: "%+.0f")
                AdjustSlider(title: "Blue / Yellow", key: \.caBlue, range: -100...100, format: "%+.0f")
            }
            Toggle("Diffraction Correction", isOn: $model.settings.diffraction).font(.system(size: 12))
            Toggle("Hide Distorted Areas", isOn: $model.settings.hideDistorted).font(.system(size: 12))
            AdjustSlider(title: "Distortion", key: \.distortion, range: -100...100, format: "%+.0f")
            AdjustSlider(title: "Sharpness Falloff", key: \.sharpnessFalloff, range: 0...100, format: "%.0f")
            AdjustSlider(title: "Light Falloff", key: \.lightFalloff, range: -100...100, format: "%+.0f")
        }
    }
}

struct PurpleFringingSection: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        PanelSection(title: "Purple Fringing", onReset: { model.settings.defringe = 0 }) {
            AdjustSlider(title: "Defringe", key: \.defringe, range: 0...100, format: "%.0f")
        }
    }
}

struct CropSection: View {
    @EnvironmentObject var model: AppModel
    @AppStorage("cropShowGrid") private var showGrid = true

    private var sizeText: String {
        let full = model.pixelSize
        guard full.width > 0 else { return "–" }
        let rotated = model.settings.rotationSteps % 2 != 0
        let w = (rotated ? full.height : full.width) * CGFloat(model.settings.crop.width)
        let h = (rotated ? full.width : full.height) * CGFloat(model.settings.crop.height)
        return "\(Int(w.rounded())) × \(Int(h.rounded())) px"
    }

    var body: some View {
        PanelSection(title: "Crop", onReset: { model.settings.crop = .full }) {
            HStack {
                Picker("Ratio", selection: $model.cropAspect) {
                    ForEach(CropAspect.allCases) { Text($0.rawValue).tag($0) }
                }
                Button { model.cropMode.toggle() } label: { Image(systemName: "crop") }
                    .foregroundColor(model.cropMode ? .accentColor : .primary)
                    .help("Crop (⌘K). Enter confirms, Esc cancels.")
            }
            HStack {
                Text("Size").font(.system(size: 12))
                Spacer()
                Text(sizeText).font(.system(size: 12).monospacedDigit()).foregroundColor(.secondary)
            }
            Toggle("Show Grid While Cropping", isOn: $showGrid).font(.system(size: 12))
            if model.cropMode {
                HStack {
                    Button("Cancel") { model.cancelCrop() }
                    Spacer()
                    Button("Crop") { model.cropMode = false }
                }
            }
        }
    }
}

struct RotationFlipSection: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        PanelSection(title: "Rotation & Flip", onReset: {
            var s = model.settings
            s.straighten = 0; s.rotationSteps = 0; s.flip = .none
            model.settings = s
        }) {
            AdjustSlider(title: "Angle", key: \.straighten, range: -45...45, format: "%+.1f°")
            HStack {
                Button("Left") { model.rotate(clockwise: false) }.frame(maxWidth: .infinity)
                Button("Right") { model.rotate(clockwise: true) }.frame(maxWidth: .infinity)
            }
            Picker("Flip", selection: $model.settings.flip) {
                ForEach(FlipMode.allCases) { Text($0.rawValue).tag($0) }
            }
        }
    }
}

struct KeystoneSection: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        PanelSection(title: "Keystone", onReset: {
            var s = model.settings
            s.keystoneV = 0; s.keystoneH = 0; s.keystoneAmount = 100; s.keystoneAspect = 0
            model.settings = s
        }) {
            AdjustSlider(title: "Vertical", key: \.keystoneV, range: -100...100, format: "%+.0f")
            AdjustSlider(title: "Horizontal", key: \.keystoneH, range: -100...100, format: "%+.0f")
            AdjustSlider(title: "Amount", key: \.keystoneAmount, range: 0...100, format: "%.0f")
            AdjustSlider(title: "Aspect", key: \.keystoneAspect, range: -100...100, format: "%+.0f")
            Text("Tip: turn on Grid → Show to line up verticals.")
                .font(.caption2).foregroundColor(.secondary)
        }
    }
}
