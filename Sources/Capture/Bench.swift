import Foundation
import CoreImage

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

        // LibRaw
        LibRawDecoder.trace = { lap("  " + $0) }
        do {
            let (img, native) = try LibRawDecoder.decode(url: url, preview: true)
            lap("LibRaw preview decode total (native \(Int(native.width))x\(Int(native.height)), out \(Int(img.extent.width))x\(Int(img.extent.height)))")
            let proxy = Renderer.shared.makeProxy(from: img, maxSide: 2400)
            lap("makeProxy (downscale to 2400, half float)")
            _ = Renderer.shared.estimateHaze(proxy)
            lap("estimateHaze")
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
            if let cg = cg {
                _ = Renderer.shared.histogram(of: cg)
                lap("histogram")
                RenderedCache.save(cg, for: url)
                lap("save rendered JPEG")
            }
        } catch {
            lap("ImageLoader failed: \(error.localizedDescription)")
        }
        print("done")
    }

    private static func MTLCreateSystemDefaultDeviceName() -> String {
        MTLCreateSystemDefaultDevice()?.name ?? "none"
    }
}
