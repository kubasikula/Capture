import Foundation
import CoreImage
import ImageIO
import AppKit

/// `Capture --bench <file>`: times every step of opening a photo and prints them.
enum Bench {
    static func runIfRequested() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--bench"), i + 1 < args.count else { return }
        run(URL(fileURLWithPath: args[i + 1]))
        exit(0)
    }

    private static var last = Date()
    private static func lap(_ label: String) {
        let now = Date()
        print(String(format: "%8.0f ms  %@", now.timeIntervalSince(last) * 1000, label))
        fflush(stdout)
        last = now
    }

    static func run(_ url: URL) {
        print("Benchmark: \(url.lastPathComponent), \((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0) bytes")
        print("CPU cores: \(ProcessInfo.processInfo.activeProcessorCount), Metal: \(MTLCreateSystemDefaultDeviceName())")
        last = Date()
        _ = Renderer.shared
        lap("CIContext setup")

        _ = ImageLoader.embeddedPreview(for: url)
        lap("embedded JPEG preview")
        _ = RenderedCache.load(url)
        lap("rendered JPEG cache read")
        let info = ImageLoader.shotInfo(for: url)
        lap("shot info (EXIF): \(info.isoText ?? "-") \(info.shutterText ?? "-")")

        // Apple RAW
        if let f = CIRAWFilter(imageURL: url) {
            lap("Apple CIRAWFilter init (native \(Int(f.nativeSize.width))x\(Int(f.nativeSize.height)))")
            for draft in [true, false] {
                guard let f2 = CIRAWFilter(imageURL: url) else { break }
                let n = f2.nativeSize
                f2.scaleFactor = Float(min(1, 2400 / max(n.width, n.height) * 1.05))
                f2.isDraftModeEnabled = draft
                if let out = f2.outputImage {
                    _ = Renderer.shared.makeProxy(from: out, maxSide: 2400)
                    lap("Apple RAW preview decode+render (draft: \(draft))")
                } else {
                    lap("Apple RAW: no output (draft: \(draft))")
                }
            }
        } else {
            lap("Apple CIRAWFilter: cannot open this file")
        }

        // As-shot white balance: LibRaw (camera multipliers + matrix) vs. Apple's own reading.
        do {
            let lr = LibRawDecoder.asShotWhiteBalance(url: url)
            lap(String(format: "white balance from LibRaw header: %.0f K, tint %.1f", lr?.kelvin ?? 0, lr?.tint ?? 0))
            if let f = CIRAWFilter(imageURL: url) {
                print(String(format: "  white balance from Apple RAW: %.0f K, tint %.1f", f.neutralTemperature, f.neutralTint))
            }
            // Sanity: D65 should be about 6504 K, tint ~0; a point above the black-body line is green (tint -).
            if let d65 = ColorTemperature.kelvinAndTint(x: 0.31271, y: 0.32902),
               let a = ColorTemperature.kelvinAndTint(x: 0.44757, y: 0.40745),
               let g = ColorTemperature.kelvinAndTint(x: 0.31271, y: 0.34) {
                print(String(format: "  check: D65 %.0f K tint %.1f, illuminant A %.0f K tint %.1f, greenish %.0f K tint %.1f",
                             d65.kelvin, d65.tint, a.kelvin, a.tint, g.kelvin, g.tint))
            }
        }

        // LibRaw
        LibRawDecoder.trace = { lap("  " + $0) }
        do {
            let (img, native) = try LibRawDecoder.decode(url: url, preview: true)
            lap("LibRaw preview decode total (native \(Int(native.width))x\(Int(native.height)), out \(Int(img.extent.width))x\(Int(img.extent.height)))")
            let proxy = Renderer.shared.makeProxy(from: img, maxSide: 2400)
            lap("makeProxy (downscale to 2400, half float)")
            _ = Renderer.shared.estimateHaze(proxy)
            lap("estimateHaze")
            let (fast, _) = try LibRawDecoder.decode(url: url, preview: true, proxyMaxSide: 2400)
            lap("LibRaw preview decode + CPU proxy total (\(Int(fast.extent.width))x\(Int(fast.extent.height)))")
            if let a = Renderer.shared.sample(proxy, at: CGPoint(x: 0.5, y: 0.5)),
               let b = Renderer.shared.sample(fast, at: CGPoint(x: 0.5, y: 0.5)) {
                print(String(format: "  center color CI proxy %.4f %.4f %.4f vs CPU proxy %.4f %.4f %.4f", a.r, a.g, a.b, b.r, b.g, b.b))
            }
        } catch {
            lap("LibRaw failed: \(error.localizedDescription)")
        }
        LibRawDecoder.trace = nil

        // Full loader path (decodes, caches), then a cached open.
        let engine: RawEngine = .apple
        do {
            let a = try ImageLoader.load(url: url, preferred: engine, storeNow: true)
            lap("ImageLoader.load uncached + store to disk cache (engine \(a.engine))")
            let b = try ImageLoader.load(url: url, preferred: engine)
            lap("ImageLoader.load from disk cache (fromCache: \(b.fromCache))")
            let edited = Pipeline.apply(EditSettings(), to: b.proxy, context: b.context)
            let cg = Renderer.shared.renderForDisplay(edited)
            lap("first render for display")
            _ = Renderer.shared.renderForDisplay(Pipeline.apply(EditSettings(), to: b.proxy, context: b.context))
            lap("second render for display")
            let info = ImageLoader.shotInfo(for: url)
            lap("shotInfo (lens: \(info.lens ?? "none"), \(info.focalLength ?? 0) mm, f/\(info.aperture ?? 0))")
            if let entry = LensProfiles.match(info.lens) {
                var ctx = b.context
                ctx.lens = LensProfiles.correction(for: entry, focal: info.focalLength, aperture: info.aperture)
                lap("lens profile match: \(entry.name) (of \(LensProfiles.all.count))")
                _ = Renderer.shared.renderForDisplay(Pipeline.apply(EditSettings(), to: b.proxy, context: ctx))
                lap("render with lens profile")
                _ = Renderer.shared.renderForDisplay(Pipeline.apply(EditSettings(), to: b.proxy, context: ctx))
                lap("render with lens profile again")
            } else {
                lap("no lens profile match (profiles loaded: \(LensProfiles.all.count))")
            }
            // Layers: +1 EV through a linear gradient (left full, right none) and a brush stroke.
            var ls = EditSettings()
            var layer = Layer(name: "Bench")
            layer.settings.exposure = 1
            layer.gradients = [MaskGradient(kind: .linear, x0: 0.1, y0: 0.5, x1: 0.4, y1: 0.5)]
            layer.strokes = [MaskStroke(points: [0.8, 0.2, 0.85, 0.25, 0.9, 0.3], radius: 0.05, hardness: 50, flow: 100, erase: false)]
            ls.layers = [layer]
            let base = Pipeline.apply(EditSettings(), to: b.proxy, context: b.context)
            let lay = Pipeline.apply(ls, to: b.proxy, context: b.context)
            _ = Renderer.shared.renderForDisplay(lay)
            lap("render with a layer (gradient + brush)")
            _ = Renderer.shared.renderForDisplay(Pipeline.apply(ls, to: b.proxy, context: b.context))
            lap("render with a layer again")
            // Brush profile: +1 EV through one horizontal stroke; brightness ratio - 1 = mask value.
            for (hard, flow) in [(0.0, 100.0), (100.0, 100.0), (50.0, 50.0)] {
                var bl = Layer(name: "Brush")
                bl.settings.exposure = 1
                bl.strokes = [MaskStroke(points: [0.2, 0.5, 0.8, 0.5], radius: 0.05, hardness: hard, flow: flow, erase: false)]
                var bs = EditSettings(); bs.layers = [bl]
                let out = Pipeline.apply(bs, to: b.proxy, context: b.context)
                let e = base.extent
                let rPx = 0.05 * Double(max(e.width, e.height))
                var line = String(format: "  brush hardness %.0f flow %.0f, mask at 0/0.3/0.6/0.9 r:", hard, flow)
                for f in [0.0, 0.3, 0.6, 0.9] {
                    let y = 0.5 + f * rPx / Double(e.height)
                    if let x0 = Renderer.shared.sample(base, at: CGPoint(x: 0.5, y: y), radius: 1),
                       let x1 = Renderer.shared.sample(out, at: CGPoint(x: 0.5, y: y), radius: 1) {
                        line += String(format: " %.2f", x1.g / max(0.0001, x0.g) - 1)
                    }
                }
                print(line)
            }
            // A heavily painted mask: 40 strokes of 60 points, then one more stroke added.
            var heavy = layer
            heavy.strokes = (0..<40).map { k in
                var pts: [Double] = []
                for j in 0..<60 { pts += [0.1 + Double(j) / 80, 0.1 + Double(k) / 50 + sin(Double(j) / 5) * 0.02] }
                return MaskStroke(points: pts, radius: 0.04, hardness: 50, flow: 100, erase: k % 7 == 6)
            }
            var hs = EditSettings(); hs.layers = [heavy]
            let th = Date()
            _ = Renderer.shared.renderForDisplay(Pipeline.apply(hs, to: b.proxy, context: b.context))
            print(String(format: "%8.0f ms  render with 40 painted strokes", Date().timeIntervalSince(th) * 1000))
            heavy.strokes.append(MaskStroke(points: [0.5, 0.5, 0.6, 0.6], radius: 0.05, hardness: 50, flow: 100, erase: false))
            hs.layers = [heavy]
            let th2 = Date()
            _ = Renderer.shared.renderForDisplay(Pipeline.apply(hs, to: b.proxy, context: b.context))
            print(String(format: "%8.0f ms  render after adding one more stroke", Date().timeIntervalSince(th2) * 1000))
            let th3 = Date()
            _ = Renderer.shared.renderForDisplay(Pipeline.apply(hs, to: b.proxy, context: b.context))
            print(String(format: "%8.0f ms  render again (mask cached, e.g. moving a slider)", Date().timeIntervalSince(th3) * 1000))
            for (name, p) in [("left (gradient full)", CGPoint(x: 0.05, y: 0.5)), ("middle (none)", CGPoint(x: 0.6, y: 0.6)),
                              ("brush", CGPoint(x: 0.85, y: 0.25))] {
                if let x = Renderer.shared.sample(base, at: p), let y = Renderer.shared.sample(lay, at: p) {
                    print(String(format: "  layer %@: green %.4f -> %.4f (x%.2f)", name, x.g, y.g, y.g / max(0.0001, x.g)))
                }
            }
            // Healing / cloning: a dark blemish painted into the photo, then healed and cloned away.
            do {
                let e0 = b.proxy.extent
                let long = max(e0.width, e0.height)
                let rPx = 0.012 * long
                let center = CGPoint(x: e0.midX, y: e0.midY)
                let dot = CIFilter(name: "CIRadialGradient", parameters: [
                    "inputCenter": CIVector(cgPoint: center), "inputRadius0": rPx * 0.6, "inputRadius1": rPx,
                    "inputColor0": CIColor(red: 0, green: 0, blue: 0, alpha: 1), "inputColor1": CIColor(red: 0, green: 0, blue: 0, alpha: 0),
                ])!.outputImage!.cropped(to: e0)
                let spotted = dot.composited(over: b.proxy)
                func lum(_ img: CIImage, _ x: Double, _ y: Double) -> Double {
                    guard let c = Renderer.shared.sample(img, at: CGPoint(x: x, y: y), radius: 1) else { return -1 }
                    return 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b
                }
                let ringAvg = [(0.5 + 0.03, 0.5), (0.5 - 0.03, 0.5), (0.5, 0.5 + 0.04), (0.5, 0.5 - 0.04)]
                    .map { lum(b.proxy, $0.0, $0.1) }.reduce(0, +) / 4
                let ringSrc = [(0.58 + 0.03, 0.5), (0.58 - 0.03, 0.5), (0.58, 0.5 + 0.04), (0.58, 0.5 - 0.04)]
                    .map { lum(b.proxy, $0.0, $0.1) }.reduce(0, +) / 4
                print(String(format: "  healing should give about source + (surroundings - source surroundings) = %.3f + (%.3f - %.3f) = %.3f",
                             lum(b.proxy, 0.58, 0.5), ringAvg, ringSrc, lum(b.proxy, 0.58, 0.5) + ringAvg - ringSrc))
                for kind in [LayerKind.heal, LayerKind.clone] {
                    var l = Layer(name: "retouch")
                    l.kind = kind
                    l.strokes = [MaskStroke(points: [0.5, 0.5], radius: 0.02, hardness: 60, flow: 100, erase: false)]
                    l.sourceDX = 0.08; l.sourceDY = 0
                    var rs = EditSettings(); rs.layers = [l]
                    let tr = Date()
                    let plain = Pipeline.apply(EditSettings(), to: spotted, context: b.context)
                    let fixed = Pipeline.apply(rs, to: spotted, context: b.context)
                    _ = Renderer.shared.renderForDisplay(fixed)
                    print(String(format: "%8.0f ms  %@: center luma %.3f -> %.3f (surroundings %.3f, source %.3f); far away %.4f -> %.4f",
                                 Date().timeIntervalSince(tr) * 1000, kind.rawValue,
                                 lum(plain, 0.5, 0.5), lum(fixed, 0.5, 0.5), ringAvg, lum(plain, 0.58, 0.5),
                                 lum(plain, 0.2, 0.2), lum(fixed, 0.2, 0.2)))
                }
            }
            if let cg = cg {
                _ = Renderer.shared.histogram(of: cg)
                lap("histogram")
                RenderedCache.save(cg, for: url)
                lap("save rendered JPEG")
            }
        } catch {
            lap("ImageLoader failed: \(error.localizedDescription)")
        }
        // Custom styles: Capture One .costyle import and applying a style.
        do {
            let xml = """
            <?xml version="1.0"?>
            <SL Engine="900">
                <E K="BwEnabled" V="1" /><E K="BwBlue" V="30" /><E K="Contrast" V="12" />
                <E K="ClarityMethod" V="2" /><E K="Clarity" V="-20" /><E K="FilmGrainAmount" V="45" />
                <E K="GradationCurve" V="0,0.039;0.5,0.55;1,1" /><E K="HighlightRecovery" V="10" />
                <E K="Shadow" V="0;0;0;0.05" /><E K="TargetHighlight" V="1;1;1;0.95" /><E K="Name" V="Test HP5" />
            </SL>
            """
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("bench.costyle")
            try? xml.write(to: tmp, atomically: true, encoding: .utf8)
            if let (name, s) = StyleStore.parseCOStyle(tmp) {
                let ch = StyleStore.changes(s)
                print("  costyle \"\(name)\": keys \(ch.keys.sorted().joined(separator: ", "))")
                var photo = EditSettings(); photo.exposure = 0.7; photo.crop = NormalizedRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5)
                let st = UserStyle(name: name, url: tmp, values: ch)
                if let out = StyleStore.applying(st, to: photo) {
                    print(String(format: "  applied: bw %@, contrast %.0f, clarity %.0f (%@), highlights %.0f, grain %.0f, curve points %d, levels in-black %.2f out-white %.2f, exposure kept %.1f, crop kept %@",
                                 out.blackWhite.enabled ? "on" : "off", out.contrast, out.clarity, out.clarityMethod.rawValue,
                                 out.highlights, out.grainImpact, out.curves.rgb.count, out.levels.rgb.inBlack, out.levels.rgb.outWhite,
                                 out.exposure, out.crop == photo.crop ? "yes" : "NO"))
                } else { print("  applying the style FAILED") }
            } else { print("  costyle parse FAILED") }
        }
        // Previews saved by older versions (NSData lzfse) must decode with the new decoder.
        var sample = Data(count: 26_000_000)
        sample.withUnsafeMutableBytes { b in
            let p = b.bindMemory(to: UInt16.self)
            for i in 0..<p.count { p[i] = UInt16(truncatingIfNeeded: 0x3800 &+ (i % 2400) &* 3 &+ (i * 7919) % 97) }
        }
        if let old = try? (sample as NSData).compressed(using: .lzfse) as Data {
            let t1 = Date()
            let dec = ProxyCache.lzfseDecode(old, size: sample.count)
            print(String(format: "%8.0f ms  new decoder on old-format preview (%d MB): %@", Date().timeIntervalSince(t1) * 1000,
                         old.count / 1_048_576, dec == sample ? "identical" : "MISMATCH"))
            let t2 = Date()
            _ = try? (old as NSData).decompressed(using: .lzfse)
            print(String(format: "%8.0f ms  old NSData decoder", Date().timeIntervalSince(t2) * 1000))
            let t3 = Date()
            let enc = ProxyCache.lzfseEncode(sample)
            print(String(format: "%8.0f ms  new encoder, round trip: %@", Date().timeIntervalSince(t3) * 1000,
                         enc.flatMap { ProxyCache.lzfseDecode($0, size: sample.count) } == sample ? "identical" : "MISMATCH"))
        }
        exportProgress(url)
        zoomed(url)
        masks(url)
        portrait(url)
        contention(url)
        browsing(url)
        print("done")
    }

    /// Automatic masks: time each and save them next to the sample for a look.
    private static func masks(_ url: URL) {
        print("---- automatic masks ----")
        guard let img = try? ImageLoader.load(url: url, preferred: .apple) else { return }
        let outDir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("masks")
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        if let cg = Renderer.shared.renderForDisplay(img.proxy.transformed(by: CGAffineTransform(scaleX: 0.25, y: 0.25))) {
            let rep = NSBitmapImageRep(cgImage: cg)
            try? rep.representation(using: .jpeg, properties: [:])?.write(to: outDir.appendingPathComponent("photo.jpg"))
            if let png = rep.representation(using: .png, properties: [:]) { print("  photo:"); ascii(png) }
        }
        for (label, kind, model) in [("people", AutoMask.Kind.people, ""), 
                                     ("subject-u2net", .subject, "SubjectU2Net")] {
            if !model.isEmpty { AutoMask.subjectModelName = model; _ = AutoMask.model(model) }
            let t = Date()
            let png = AutoMask.compute(kind, image: img.proxy)
            print(String(format: "%8.0f ms  %@ mask (%@)", Date().timeIntervalSince(t) * 1000, label,
                         png.map { "\($0.count / 1024) KB" } ?? "failed"))
            if let png = png { try? png.write(to: outDir.appendingPathComponent("\(label).png")) }
            if let png = png { ascii(png) }
            if let png = png { print("    edge pixels (soft 10-90 %): " + softShare(png)) }
            let t2 = Date()
            _ = AutoMask.compute(kind, image: img.proxy)
            print(String(format: "%8.0f ms  %@ mask again", Date().timeIntervalSince(t2) * 1000, label))
        }
        // Subject without the automatic edge fitting, and Refine Mask on the people mask.
        let keep = AutoMask.autoRefineRadius
        AutoMask.autoRefineRadius = 0
        if let raw = AutoMask.compute(.subject, image: img.proxy) {
            print("    subject unrefined, edge pixels: " + softShare(raw))
        }
        AutoMask.autoRefineRadius = keep
        if let ppl = AutoMask.compute(.people, image: img.proxy),
           let src = CGImageSourceCreateWithData(ppl as CFData, nil),
           let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) {
            for r in [4, 10, 20] {
                let t = Date()
                let out = AutoMask.refine(mask: CIImage(cgImage: cg, options: [.colorSpace: NSNull()]), photo: img.proxy, radius: r)
                print(String(format: "%8.0f ms  refine people r=%d, edge pixels: %@", Date().timeIntervalSince(t) * 1000, r,
                             out.map { softShare($0) } ?? "failed"))
                if r == 10, let out = out { ascii(out) }
            }
        }
    }

    /// The view zoomed to about 48 %: slider moves on the full photo vs. on a half-size copy.
    private static func zoomed(_ url: URL) {
        print("---- zoomed to 48 % ----")
        guard let img = try? ImageLoader.load(url: url, preferred: .libraw), let full = try? img.makeFull() else { return }
        let faces = Portrait.detect(Pipeline.rotatedAndStraightened(EditSettings(), img.proxy))
        var s = EditSettings()
        s.portrait.faces = faces
        s.portrait.hair = 50; s.portrait.evenSkin = 40
        let view = CGSize(width: 1800, height: 1200)
        func frame(_ source: CIImage) -> Double {
            let t = Date()
            let edited = Pipeline.apply(s, to: source, context: img.context)
            let e = edited.extent
            let scale = view.width / e.width * 2   // half of the photo across the view
            let rect = CGRect(x: e.minX, y: e.minY, width: e.width / 2, height: e.height / 2)
            let out = Pipeline.toOrigin(edited.cropped(to: rect).applyingFilter("CILanczosScaleTransform",
                                        parameters: [kCIInputScaleKey: min(1, scale), kCIInputAspectRatioKey: 1.0]))
            _ = Renderer.shared.renderForDisplay(out.cropped(to: CGRect(origin: .zero, size: view)))
            return Date().timeIntervalSince(t) * 1000
        }
        for i in 0..<3 { s.exposure = Double(i) * 0.2; print(String(format: "%8.0f ms  full photo, slider move %d", frame(full), i)) }
        let t = Date()
        let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        let e = full.extent
        let small = Pipeline.toOrigin(full.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: 0.5, kCIInputAspectRatioKey: 1.0]))
        guard let cg = Renderer.shared.context.createCGImage(small, from: CGRect(x: 0, y: 0, width: (e.width * 0.5).rounded(.down), height: (e.height * 0.5).rounded(.down)),
                                                             format: .RGBAh, colorSpace: space) else { return }
        let half = CIImage(cgImage: cg, options: [.colorSpace: space])
        print(String(format: "%8.0f ms  make half-size copy (once per zoom step)", Date().timeIntervalSince(t) * 1000))
        for i in 0..<4 { s.portrait.hair = 50 + Double(i) * 10; print(String(format: "%8.0f ms  half-size copy, slider move %d", frame(half), i)) }
        // Zoomed to 100 %: a 1800 × 1200 window on the full photo vs. the same window on the half-size copy.
        func window(_ source: CIImage, _ k: CGFloat) -> Double {
            let t = Date()
            let edited = Pipeline.apply(s, to: source, context: img.context)
            let e = edited.extent
            let w = view.width / k, h = view.height / k
            let rect = CGRect(x: e.midX - w / 2, y: e.midY - h / 2, width: w, height: h).integral
            var out = Pipeline.toOrigin(edited.cropped(to: rect))
            if k != 1 { out = out.transformed(by: CGAffineTransform(scaleX: k, y: k)) }
            _ = Renderer.shared.renderForDisplay(out.cropped(to: CGRect(origin: .zero, size: view)))
            return Date().timeIntervalSince(t) * 1000
        }
        // Strip rendering gives the same picture as one render, and how long it takes.
        do {
            let edited = Pipeline.toOrigin(Pipeline.apply(s, to: full, context: img.context))
            let rect = CGRect(x: 0, y: 0, width: 2400, height: 2000)
            var t0 = Date()
            let one = Renderer.shared.context.createCGImage(edited.cropped(to: rect), from: rect, format: .RGBA8,
                                                            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
            let tOne = Date().timeIntervalSince(t0) * 1000
            t0 = Date()
            let strips = Renderer.shared.renderInStrips(edited, size: rect.size, halfFloat: false,
                                                        colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
            let tStrips = Date().timeIntervalSince(t0) * 1000
            if let o = one, let st = strips, let a = o.dataProvider?.data as Data?, let b = st.dataProvider?.data as Data? {
                var diff = 0
                let w = min(o.width, st.width), h = min(o.height, st.height)
                for y in stride(from: 0, to: h, by: 7) { for x in stride(from: 0, to: w, by: 5) {
                    let i = y * o.bytesPerRow + x * 4, j = y * st.bytesPerRow + x * 4
                    if i < a.count && j < b.count { diff = max(diff, abs(Int(a[i]) - Int(b[j]))) }
                } }
                print(String(format: "    strips: one render %.0f ms, strips %.0f ms, largest difference %d", tOne, tStrips, diff))
            } else { print("    strips: could not compare (\(one?.bytesPerRow ?? 0) vs \(strips?.bytesPerRow ?? 0))") }
        }
        for i in 0..<3 { s.exposure = 0.1 * Double(i); print(String(format: "%8.0f ms  100 %%, full photo, slider move %d", window(full, 1), i)) }
        for i in 0..<3 { s.exposure = 0.1 * Double(i); print(String(format: "%8.0f ms  100 %%, quick (half-size copy), slider move %d", window(half, 2), i)) }
    }

    /// LibRaw's progress reports during a full decode (they drive the export bar).
    private static func exportProgress(_ url: URL) {
        print("---- export progress ----")
        var marks: [(Double, Double)] = []
        let t = Date()
        let lock = NSLock()
        _ = try? LibRawDecoder.reportingProgress({ f in
            lock.lock(); marks.append((Date().timeIntervalSince(t), f)); lock.unlock()
        }) { try LibRawDecoder.decode(url: url, preview: false) }
        print(String(format: "%8.0f ms  full decode, %d progress reports", Date().timeIntervalSince(t) * 1000, marks.count))
        var last = -1.0
        for (s, f) in marks where f - last >= 0.04 { print(String(format: "    %5.2f s  %3.0f %%", s, f * 100)); last = f }
    }

    /// Portrait retouching: faces found, time per render, and how much changes inside and outside the faces.
    private static func portrait(_ url: URL) {
        print("---- portrait ----")
        guard let img = try? ImageLoader.load(url: url, preferred: .apple) else { return }
        let proxy = img.proxy
        var t = Date()
        let faces = Portrait.detect(Pipeline.rotatedAndStraightened(EditSettings(), proxy))
        print(String(format: "%8.0f ms  find faces: %d", Date().timeIntervalSince(t) * 1000, faces.count))
        for f in faces {
            print(String(format: "    face at x %.2f y %.2f, %.2f × %.2f; eyes %d/%d points, lips %d, pupils %d/%d",
                         f.box[0], f.box[1], f.box[2], f.box[3], f.leftEye.count / 2, f.rightEye.count / 2,
                         f.innerLips.count / 2, f.leftPupil.count / 2, f.rightPupil.count / 2))
        }
        guard let face = faces.first else { return }
        let ctx = RenderContext()
        let e = proxy.extent
        let w = 768, h = Int(CGFloat(w) * e.height / e.width)
        func pixels(_ s: EditSettings) -> [UInt8] {
            let out = Pipeline.apply(s, to: proxy, context: ctx)
            let o = out.extent
            let small = out.transformed(by: CGAffineTransform(scaleX: CGFloat(w) / o.width, y: CGFloat(h) / o.height))
            var px = [UInt8](repeating: 0, count: w * h * 4)
            Renderer.shared.context.render(small, toBitmap: &px, rowBytes: w * 4,
                                           bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBA8,
                                           colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
            return px
        }
        var base = EditSettings()
        base.portrait.faces = faces
        // Skin target vs. the plain average color of the middle of the face.
        do {
            var ts = base
            ts.portrait.toneFace.uniformity = 50
            _ = Portrait.apply(ts, Pipeline.geometry(ts, proxy))
            var px = [Float](repeating: 0, count: 4)
            if let tg = Portrait.debugTarget {
                Renderer.shared.context.render(tg, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                                               format: .RGBAf, colorSpace: nil)
            }
            let g = Pipeline.geometry(ts, proxy)
            let ge = g.extent
            let fr = CGRect(x: ge.minX + CGFloat(face.box[0] + face.box[2] * 0.3) * ge.width,
                            y: ge.minY + CGFloat(face.box[1] + face.box[3] * 0.2) * ge.height,
                            width: CGFloat(face.box[2] * 0.4) * ge.width, height: CGFloat(face.box[3] * 0.3) * ge.height).integral
            var avg = [Float](repeating: 0, count: 4)
            let a = g.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: fr)])
            Renderer.shared.context.render(a, toBitmap: &avg, rowBytes: 16, bounds: a.extent, format: .RGBAf, colorSpace: nil)
            print(String(format: "    skin target %.3f %.3f %.3f, face middle average %.3f %.3f %.3f",
                         px[0], px[1], px[2], avg[0], avg[1], avg[2]))
        }
        let pt = Date()
        base.portrait.personMask = AutoMask.compute(.people, image: Pipeline.rotatedAndStraightened(EditSettings(), proxy))
        print(String(format: "%8.0f ms  person mask for body skin (%@)", Date().timeIntervalSince(pt) * 1000,
                     base.portrait.personMask == nil ? "none" : "found"))
        let before = pixels(base)
        // Face box in bitmap rows (top-down).
        let fx0 = Int(face.box[0] * Double(w)), fx1 = Int((face.box[0] + face.box[2]) * Double(w))
        let fy1 = h - Int(face.box[1] * Double(h)), fy0 = h - Int((face.box[1] + face.box[3] * 1.2) * Double(h))
        for (label, change) in [("blemishes", { (p: inout PortraitSettings) in p.blemishes = 100 }),
                                ("dark circles", { $0.darkCircles = 100 }), ("even skin", { $0.evenSkin = 100 }),
                                ("contour", { $0.contour = 100 }), ("hair", { $0.hair = 100 }),
                                ("left iris", { $0.irisLeft = 100 }), ("right iris", { $0.irisRight = 100 }),
                                ("eye whites", { $0.whitesLeft = 100; $0.whitesRight = 100 }), ("teeth", { $0.teeth = 100 }),
                                ("face uniformity", { $0.toneFace.uniformity = 100 }),
                                ("face temperature", { $0.toneFace.temperature = 100 }),
                                ("face lightness -", { $0.toneFace.lightness = -100 }),
                                ("body saturation", { $0.toneBody.saturation = 100 }),
                                ("body uniformity", { $0.toneBody.uniformity = 100 })] {
            var s = base
            change(&s.portrait)
            t = Date()
            let after = pixels(s)
            let ms = Date().timeIntervalSince(t) * 1000
            var inside = 0.0, inN = 0, outside = 0.0, outN = 0, maxIn = 0
            for y in 0..<h { for x in 0..<w {
                let i = (y * w + x) * 4
                let d = abs(Int(after[i]) - Int(before[i])) + abs(Int(after[i + 1]) - Int(before[i + 1])) + abs(Int(after[i + 2]) - Int(before[i + 2]))
                if x >= fx0 && x < fx1 && y >= max(0, fy0) && y < min(h, fy1) { inside += Double(d); inN += 1; maxIn = max(maxIn, d) }
                else { outside += Double(d); outN += 1 }
            } }
            print(String(format: "%8.0f ms  %@ 100: change inside face %.2f (max %d), outside %.3f", ms, label,
                         inside / Double(max(1, inN)), maxIn, outside / Double(max(1, outN))))
        }
        // Preview with retouching on: moving another slider should reuse the retouched image.
        var pctx = RenderContext()
        pctx.fullLongSide = Double(max(e.width, e.height)) * 3
        var ps = base
        ps.portrait.blemishes = 50; ps.portrait.evenSkin = 50; ps.portrait.hair = 50
        for (i, ev) in [0.0, 0.3, 0.6].enumerated() {
            ps.exposure = ev
            let t0 = Date()
            _ = Renderer.shared.renderForDisplay(Pipeline.apply(ps, to: proxy, context: pctx))
            print(String(format: "%8.0f ms  preview with retouching, exposure slider move %d", Date().timeIntervalSince(t0) * 1000, i))
        }
        for (i, v) in [20.0, 40.0, 60.0, 80.0].enumerated() {
            ps.portrait.hair = v
            let t0 = Date()
            _ = Renderer.shared.renderForDisplay(Pipeline.apply(ps, to: proxy, context: pctx))
            print(String(format: "%8.0f ms  preview, Hair Clean Up slider move %d", Date().timeIntervalSince(t0) * 1000, i))
        }
        // All at 50, for the look of it.
        var all = base
        all.portrait.blemishes = 50; all.portrait.darkCircles = 50; all.portrait.evenSkin = 50
        all.portrait.irisLeft = 50; all.portrait.whitesRight = 50; all.portrait.hair = 50; all.portrait.teeth = 50
        t = Date()
        _ = pixels(all)
        print(String(format: "%8.0f ms  everything at 50", Date().timeIntervalSince(t) * 1000))
    }

    /// Share of pixels between 10 % and 90 % (the soft edge band) and of pixels over 50 %.
    private static func softShare(_ data: Data) -> String {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil),
              let bytes = cg.dataProvider?.data as Data? else { return "?" }
        var soft = 0, on = 0
        for v in bytes { if v > 25 && v < 230 { soft += 1 }; if v >= 128 { on += 1 } }
        return String(format: "%.2f %% soft, %.1f %% inside", Double(soft) * 100 / Double(bytes.count),
                      Double(on) * 100 / Double(bytes.count))
    }

    /// A rough picture of a gray image in the log (64 × 24 characters).
    private static func ascii(_ data: Data) {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return }
        let w = 64, h = 24
        var px = [UInt8](repeating: 0, count: w * h)
        guard let c = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
        c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let ramp = Array(" .:-=+*#%@")
        for y in 0..<h {
            print("  |" + String((0..<w).map { ramp[Int(px[y * w + $0]) * (ramp.count - 1) / 255] }) + "|")
        }
    }

    private static func residentMB() -> Int {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? Int(info.resident_size / 1_048_576) : -1
    }

    /// The user's case: a folder of GFX files, Details tab open (Focus loupe decodes full
    /// resolution), the preview builder working, and the user pressing the arrow key every 1.5 s.
    private static func browsing(_ url: URL) {
        print("---- browsing with Focus + builder (LibRaw) ----")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("capbrowse-\(getpid())")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var copies: [URL] = []
        for i in 0..<12 {
            let c = dir.appendingPathComponent("b\(i).\(url.pathExtension)")
            try? FileManager.default.removeItem(at: c)
            try? FileManager.default.copyItem(at: url, to: c)
            copies.append(c)
        }
        let e: RawEngine = .libraw
        print("memory before: \(residentMB()) MB")
        let t = Date()
        let full = try? LibRawDecoder.decode(url: url, preview: false)
        print(String(format: "%8.0f ms  full-resolution decode alone (%@), memory %d MB",
                     Date().timeIntervalSince(t) * 1000, full.map { "\(Int($0.0.extent.width))x\(Int($0.0.extent.height))" } ?? "failed", residentMB()))

        let tp = Date()
        let fast = try? LibRawDecoder.cancellableFull { try LibRawDecoder.decode(url: url, preview: false) }
        print(String(format: "%8.0f ms  full-resolution decode for Focus/100 %% (PPG, %@), memory %d MB",
                     Date().timeIntervalSince(tp) * 1000, fast == nil ? "failed" : "ok", residentMB()))
        // Builder: from the far end of the folder, one by one.
        let builder = Thread {
            for c in copies.reversed() { autoreleasepool { _ = try? ImageLoader.load(url: c, preferred: e, storeNow: true) } }
        }
        builder.start()

        let detail = DispatchQueue(label: "bench.detail", qos: .userInitiated)
        var live = 0
        let liveLock = NSLock()
        for i in 0..<6 {
            liveLock.lock(); live = i; liveLock.unlock()
            LibRawDecoder.cancelFullDecodes()
            let t0 = Date()
            let token = i
            let img = try? ImageLoader.load(url: copies[i], preferred: e, user: true, cancel: {
                liveLock.lock(); defer { liveLock.unlock() }; return live != token
            })
            print(String(format: "%8.0f ms  open photo %d: %@", Date().timeIntervalSince(t0) * 1000, i, img?.timing ?? "failed"))
            fflush(stdout)
            // Focus loupe starts a full-resolution decode once the pointer rests.
            let c = copies[i]
            detail.async {
                let ft = Date()
                let ok = (try? LibRawDecoder.cancellableFull { try LibRawDecoder.decode(url: c, preview: false) }) != nil
                print(String(format: "          (full decode of photo %d %@ after %.1f s, memory %d MB)", i,
                             ok ? "finished" : "cancelled", Date().timeIntervalSince(ft), residentMB()))
                fflush(stdout)
            }
            Thread.sleep(forTimeInterval: 1.5)
        }
        LibRawDecoder.cancelFullDecodes()
        detail.sync {}
        print("memory after: \(residentMB()) MB")
        try? FileManager.default.removeItem(at: dir)
    }

    /// Like on a Mac where Apple RAW cannot read the camera (GFX 50R on Monterey):
    /// LibRaw only, with background prefetch and preview building running at the same time.
    private static func contention(_ url: URL) {
        print("---- contention (LibRaw, like Monterey) ----")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("capbench-\(getpid())")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var copies: [URL] = []
        for i in 0..<8 {
            let c = dir.appendingPathComponent("copy\(i).\(url.pathExtension)")
            try? FileManager.default.removeItem(at: c)
            try? FileManager.default.copyItem(at: url, to: c)
            copies.append(c)
        }
        let e: RawEngine = .libraw
        func timed(_ label: String, _ body: () -> Void) {
            let t = Date(); body()
            print(String(format: "%8.0f ms  %@", Date().timeIntervalSince(t) * 1000, label)); fflush(stdout)
        }
        timed("user open, nothing else running") { _ = try? ImageLoader.load(url: copies[0], preferred: e, user: true) }

        // Background work on two other photos, then the user opens a third.
        let bg = DispatchQueue(label: "bench.bg", qos: .utility, attributes: .concurrent)
        let group = DispatchGroup()
        for c in [copies[1], copies[2]] {
            bg.async(group: group) { _ = try? ImageLoader.load(url: c, preferred: e, storeNow: true) }
        }
        Thread.sleep(forTimeInterval: 0.3)
        timed("user open while 2 background decodes run") { _ = try? ImageLoader.load(url: copies[3], preferred: e, user: true) }
        group.wait()

        // The user opens the very photo the background is decoding.
        bg.async(group: group) { _ = try? ImageLoader.load(url: copies[4], preferred: e, storeNow: true) }
        Thread.sleep(forTimeInterval: 0.3)
        timed("user open of the photo being prepared in background") { _ = try? ImageLoader.load(url: copies[4], preferred: e, user: true) }
        group.wait()

        // Saved previews: right after the decodes above (one stored synchronously, one later).
        Thread.sleep(forTimeInterval: 2)
        timed("open from saved preview (LibRaw preference)") { _ = ProxyCache.load(url: copies[1], preferred: e) }
        timed("open from saved preview stored under the other preference") {
            _ = ProxyCache.load(url: copies[1], preferred: .apple)
        }
        timed("contains check x8") { for c in copies { _ = ProxyCache.contains(c, preferred: e) } }
        try? FileManager.default.removeItem(at: dir)
    }

    private static func MTLCreateSystemDefaultDeviceName() -> String {
        MTLCreateSystemDefaultDevice()?.name ?? "none"
    }
}
