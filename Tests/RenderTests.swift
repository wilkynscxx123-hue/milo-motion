import AVFoundation
import XCTest
@testable import MiloMotion

final class RenderTests: XCTestCase {
    private let none = Renderer.Frames(current: { _ in nil })

    private func pixels(_ i: CIImage, _ w: Int, _ h: Int) -> [Float] {
        var b = [UInt8](repeating: 0, count: w * h * 4)
        let s = i.transformed(by: CGAffineTransform(scaleX: Double(w) / i.extent.width, y: Double(h) / i.extent.height), highQualityDownsample: true)
        Renderer.shared.context.render(s, toBitmap: &b, rowBytes: w * 4, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return b.map { Float($0) / 255 }
    }
    private func gap(_ a: [Float], _ b: [Float]) -> Float { zip(a, b).reduce(0) { $0 + abs($1.0 - $1.1) } / Float(a.count) }
    private func draw(_ p: Project, _ t: Double, _ h: Double, _ f: Renderer.Frames? = nil, final: Bool = true) -> CIImage {
        Renderer.shared.render(p, at: t, size: CGSize(width: h * Double(p.width) / Double(p.height), height: h), frames: f ?? none, final: final)
    }
    private func star() -> Layer { var l = Layer(name: "s", kind: .shape); l.shape = .star; l.size = 260; l.color = RGBA(r: 1, g: 0.5, b: 0.2, a: 1); return l }

    func testKernelsLoad() {
        for k in [Kernels.tile, Kernels.lens, Kernels.wave, Kernels.glitch, Kernels.particles, Kernels.flow, Kernels.key, Kernels.luma, Kernels.dissolve] { XCTAssertNotNil(k) }
    }

    func testLettersAndLinesCanBeSpacedAndAligned() throws {
        var l = Layer(name: "t", kind: .text); l.text = "I\nWWWW"; l.size = 200
        let usual = Renderer.text(l, 1, room: 4000).1
        l.lettering = Lettering(spacing: 50); XCTAssertGreaterThan(Renderer.text(l, 1, room: 4000).1.width, usual.width + 250)
        l.lettering = Lettering(leading: 180); XCTAssertGreaterThan(Renderer.text(l, 1, room: 4000).1.height, usual.height * 1.5)
        /// Where the ink of the upper line, the single I, has its middle.
        func middle(_ a: Lettering.Align) -> Float {
            l.lettering = Lettering(align: a)
            var p = Project(); p.width = 1920; p.height = 1080; p.layers = [l]
            let px = pixels(Renderer.shared.render(p, at: 0, size: CGSize(width: 480, height: 270), frames: none, final: true), 480, 270)
            let rows = (0..<270).filter { y in (0..<480).contains { px[(y * 480 + $0) * 4] > 0.5 } }
            let y = rows[rows.count / 8], xs = (0..<480).filter { px[(y * 480 + $0) * 4] > 0.5 }
            return Float(xs.reduce(0, +)) / Float(max(xs.count, 1))
        }
        let left = middle(.left), center = middle(.center), right = middle(.right)
        XCTAssertEqual(center, 240, accuracy: 4); XCTAssertLessThan(left, center - 40); XCTAssertGreaterThan(right, center + 40)
        // Projects from before this keep opening, and an untouched text writes nothing new.
        l.lettering = nil
        let data = try JSONEncoder().encode(l)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("lettering")); XCTAssertEqual(try JSONDecoder().decode(Layer.self, from: data), l)
    }

    /// Drawn in one piece it would be wider, or taller, than a phone can hold.
    func testEnlargedTextDoesNotVanishAt4K() {
        for words in [String(repeating: "W", count: 12), Array(repeating: "W", count: 9).joined(separator: "\n")] {
            var p = Project(), l = Layer(name: "t", kind: .text); l.text = words; l.size = 140; l[.scale] = Animated(400)
            p.layers = [l]
            let small = pixels(draw(p, 0, 360), 160, 90), large = pixels(draw(p, 0, 2160), 160, 90)
            XCTAssertGreaterThan(small.reduce(0, +), 14400 + 50)
            XCTAssertLessThan(gap(small, large), 0.05, "the video must look like the preview")
        }
    }

    /// Home shows the picture it has, draws it again once the project changed, and throws it away with the project.
    @MainActor func testProjectPicturesFollowTheProject() async throws {
        var p = Project(), l = star(); l.start = 0; l.duration = 2; p.width = 640; p.height = 360; p.layers = [l]
        p.updated = Date(timeIntervalSince1970: 1_000_000)
        let old = UIGraphicsImageRenderer(size: CGSize(width: 9, height: 9)).image { $0.fill(CGRect(x: 0, y: 0, width: 9, height: 9)) }, file = Thumbs.file(p.id), side = old.size.width * old.scale
        try old.jpegData(compressionQuality: 1)!.write(to: file)
        try FileManager.default.setAttributes([.modificationDate: p.updated], ofItemAtPath: file.path)
        await Thumbs.shared.load(p)
        XCTAssertEqual(Thumbs.shared.image(p.id)?.size.width, side, "nothing changed, so nothing is drawn")
        p.updated = Date(timeIntervalSince1970: 1_000_060)
        await Thumbs.shared.load(p)
        XCTAssertEqual(Thumbs.shared.image(p.id)?.size.width, 640, "the change is in the picture")
        Thumbs.shared.tidy(keep: [p.id]); XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        Thumbs.shared.tidy(keep: []); XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    /// A layer waiting beside the canvas comes into view when its group slides over.
    func testGroupsBringInWhatLiesBesideTheCanvas() {
        var p = Project(), l = star(); p.width = 1920; p.height = 1080; p.layers = [l]
        let plain = pixels(draw(p, 0, 360), 160, 90)
        l[.x] = Animated(1900); p.layers = [l]
        let g = p.group([l.id])!
        XCTAssertGreaterThan(gap(plain, pixels(draw(p, 0, 360), 160, 90)), 0.001, "out of view for now")
        p[g]?[.x] = Animated(-1900)
        XCTAssertLessThan(gap(plain, pixels(draw(p, 0, 360), 160, 90)), 0.001)
        p[g]?.open = nil
        XCTAssertGreaterThan(gap(plain, pixels(draw(p, 0, 360), 160, 90)), 0.001, "older projects and imported scenes look as they did")
    }

    func testEveryEffectDrawsAndMatchesAcrossResolutions() {
        for spec in EffectSpec.all {
            var p = Project(), l = star()
            let e = spec.make()
            l.addEffect(e)
            if spec.inputs > 1 { l.connect(Wire.source, to: e.id, port: 1) }
            p.layers = [l]
            let small = pixels(draw(p, 0.4, 360), 160, 90), large = pixels(draw(p, 0.4, 1080), 160, 90)
            if !["Contour Lines", "Copy Background"].contains(spec.id) { XCTAssertGreaterThan(small.reduce(0, +), 14400 + 30, "\(spec.id) drew nothing") }   // one flat color has no lines, and below the star there is nothing to copy
            XCTAssertLessThan(gap(small, large), 0.03, "\(spec.id) changes with resolution")
        }
    }

    func testEffectsKeepMovingInsideGroups() {
        var p = Project(), l = star()
        l.addEffect(EffectSpec.named("Wave")!.make())
        p.layers = [l]
        let alone = pixels(draw(p, 0.7, 360), 160, 90)
        _ = p.group([l.id])
        XCTAssertLessThan(gap(alone, pixels(draw(p, 0.7, 360), 160, 90)), 0.004)
        XCTAssertGreaterThan(gap(pixels(draw(p, 0.2, 360), 160, 90), pixels(draw(p, 0.7, 360), 160, 90)), 0.0005)
    }

    func testShortNullStillCarriesItsChildren() {
        var p = Project(), l = star(), rig = Layer(name: "n", kind: .null)
        rig.duration = 0.2; rig[.x] = Animated(300)
        l.parent = rig.id
        p.layers = [l, rig]
        XCTAssertEqual(Renderer.matrix(l, 0.1, p).tx, 300); XCTAssertEqual(Renderer.matrix(l, 2.5, p).tx, 300)
        rig.parent = l.id; p[rig.id] = rig   // a damaged file with a loop must not hang
        _ = Renderer.matrix(l, 1, p)
    }

    func testMotionBlurIsInPreviewAndExport() {
        var p = Project(), l = star()
        l[.x] = Animated(0, keys: [Key(time: 0, value: -900, ease: .linear), Key(time: 0.2, value: 900)])
        p.layers = [l]
        let sharp = pixels(draw(p, 0.1, 360), 320, 180)
        p.layers[0].motionBlur = true
        XCTAssertGreaterThan(gap(sharp, pixels(draw(p, 0.1, 360, final: false), 320, 180)), 0.003)
        XCTAssertGreaterThan(gap(sharp, pixels(draw(p, 0.1, 360, final: true), 320, 180)), 0.003)
    }

    func testExportWithSpeedRampSlowMotionAndGap() async throws {
        let name = try await Demo.clip(frames: 60)
        var a = try await Media.layer(for: name, title: "a")
        XCTAssertEqual(a.kind, .video); XCTAssertEqual(a.mediaDuration, 2, accuracy: 0.05)
        a[.speed] = Animated(1, keys: [Key(time: 0, value: 0.4), Key(time: 1, value: 1.5)])
        a.duration = 1.2
        a.slowMotion = .blend
        var b = a; b.id = UUID(); b.start = 1.7; b.duration = 0.8; b[.speed] = Animated(1); b.slowMotion = .off
        var p = Project(); p.width = 640; p.height = 360; p.layers = [a, b, star()]
        let t = try await Timeline.build(p), url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".mp4")
        let s = try XCTUnwrap(AVAssetExportSession(asset: t.composition, presetName: AVAssetExportPresetHighestQuality))
        s.outputURL = url; s.outputFileType = .mp4; s.videoComposition = t.video(p, height: 360, final: true)
        await s.export()
        XCTAssertEqual(s.status, .completed, "\(String(describing: s.error))")
        let out = AVURLAsset(url: url)
        let seconds = try await out.load(.duration).seconds, track = try await out.loadTracks(withMediaType: .video).first
        XCTAssertEqual(seconds, p.duration, accuracy: 0.1)
        let size = try await XCTUnwrap(track).load(.naturalSize)
        XCTAssertEqual(size, CGSize(width: 640, height: 360))
    }

    func testTimelineShowsWhatIsInAClip() async throws {
        let name = try await Demo.clip(frames: 60), film = await Reel.film(Files.media(name), 2, most: 40), strip = try XCTUnwrap(film)
        XCTAssertEqual(strip.frames.count, 4); XCTAssertEqual(strip.aspect, 16.0 / 9, accuracy: 0.05); XCTAssertEqual(strip.step, 0.5)
        XCTAssertGreaterThan(gap(pixels(CIImage(cgImage: strip.frames[0]), 160, 90), pixels(CIImage(cgImage: strip.frames[3]), 160, 90)), 0.01, "frames come from different moments")
        let silent = try await Reel.wave(Files.media(name))
        XCTAssertTrue(silent.isEmpty)

        let url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".caf"), format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
        defer { try? FileManager.default.removeItem(at: url) }
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 88200)); buffer.frameLength = 88200
        for i in 0..<88200 { buffer.floatChannelData![0][i] = i < 44100 ? 0 : 0.5 * sin(Float(i) * 0.06) }   // quiet, then a tone
        do { let file = try AVAudioFile(forWriting: url, settings: format.settings); try file.write(from: buffer) }
        let wave = try await Reel.wave(url)
        XCTAssertEqual(Double(wave.count), 100, accuracy: 2); XCTAssertLessThan(wave[10], 0.05); XCTAssertEqual(wave[80], 0.5, accuracy: 0.05)
    }

    @MainActor func testACallOrUnpluggedHeadphonesStopPlayback() throws {
        var p = Project(); p.layers = [star()]
        let m = EditorModel(p, library: Library(folder: try temp(), spare: try temp())), center = NotificationCenter.default
        func call(_ t: AVAudioSession.InterruptionType) { center.post(name: AVAudioSession.interruptionNotification, object: nil, userInfo: [AVAudioSessionInterruptionTypeKey: t.rawValue]) }
        m.play(); call(.ended); XCTAssertTrue(m.playing)
        call(.began); XCTAssertFalse(m.playing)
        m.play(); center.post(name: AVAudioSession.routeChangeNotification, object: nil, userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue])
        XCTAssertFalse(m.playing)
        m.close()
    }

    @MainActor func testCancellingAnExportStaysCancelled() async throws {
        var p = Project(); p.width = 640; p.height = 360; p.layers = [star()]
        let e = Exporter()
        for wait in [0, 30, 300] {   // while preparing, while starting, while running
            e.start(p, height: 360, fps: 30, hevc: false)
            try await Task.sleep(for: .milliseconds(wait))
            if case .done = e.state { continue }
            e.cancel()
            try await Task.sleep(for: .milliseconds(700))
            XCTAssertEqual(e.state, .idle, "after \(wait) ms")
        }
    }

    @MainActor func testLockedLayersRefuseEveryCut() throws {
        var l = star(); l.locked = true
        var p = Project(); p.layers = [l]; p.beats = [1, 2]
        let m = EditorModel(p, library: Library(folder: try temp(), spare: try temp()))
        m.selection = l.id; m.scrub(1.5)
        m.split(); m.cutToBeats(); m.delete()
        XCTAssertEqual(m.project.layers, [l]); XCTAssertNotNil(m.message)
        m.close()
    }

    /// Volume keyframes on clips that touch, at times that do not fall on round numbers. Overlapping pieces would stop the app.
    func testVolumeKeyframesNeverOverlap() async throws {
        let name = try await Demo.clip(frames: 60)
        let sound = Files.media(name).deletingLastPathComponent().appending(path: UUID().uuidString + ".caf")
        defer { try? FileManager.default.removeItem(at: sound) }
        try Self.tone(sound)
        var p = Project(), at = 1.0 / 3
        for length in [0.7000001, 0.9, 1.1 / 3, 0.8] {
            var l = try await Media.layer(for: sound.lastPathComponent, title: "s")
            l.start = at; l.duration = length; at += length
            l[.volume] = Animated(100, keys: [Key(time: 0, value: 0), Key(time: length, value: 100)])
            p.layers.append(l)
        }
        let t = try await Timeline.build(p)
        XCTAssertFalse(t.audioMix.inputParameters.isEmpty)
    }
    private static func tone(_ url: URL) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings), b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 88200)!
        b.frameLength = 88200
        for i in 0..<88200 { b.floatChannelData![0][i] = Float(sin(Double(i) * 0.06)) * 0.3 }
        try file.write(from: b)
    }

    @MainActor func testALockedLayerKeepsItsSpeed() async throws {
        var l = try await Media.layer(for: Demo.clip(frames: 30), title: "a"); l.locked = true
        var p = Project(); p.layers = [l]
        let m = EditorModel(p, library: Library(folder: try temp(), spare: try temp()))
        m.selection = l.id; m.set(.prop(.speed), 2)
        XCTAssertEqual(m.project.layers, [l]); XCTAssertNotNil(m.message)
        m.close()
    }

    /// A held frame looks exactly like the clip did at that moment, and the clip goes on after it.
    @MainActor func testFreezingAFrameKeepsItsLook() async throws {
        var l = try await Media.layer(for: Demo.clip(frames: 60), title: "a")
        l.box = Box(width: 900, height: 500); l.blend = .screen
        l[.rotation] = Animated(0, keys: [Key(time: 0, value: 0), Key(time: 2, value: 20)])
        l.addEffect(EffectSpec.named("Color Adjust")!.make())
        var cut = Cutout(); cut.enabled = true; l.cutout = cut
        let store = MatteStore(cut.id), frame = l.sourceFrame(1)
        defer { store.clear() }
        try store.save(CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8)), frame, Renderer.shared.context)
        var p = Project(); p.layers = [l]
        let m = EditorModel(p, library: Library(folder: try temp(), spare: try temp()))
        m.selection = l.id; m.scrub(1)
        await m.freeze()
        let f = try XCTUnwrap(m.layer), rest = try XCTUnwrap(m.project.layers.first { $0.kind == .video && $0.id != l.id })
        XCTAssertEqual(f.kind, .image); XCTAssertEqual(f.start, 1, accuracy: 0.001); XCTAssertEqual(f.duration, 1)
        XCTAssertEqual(f.box, l.box); XCTAssertEqual(f.blend, .screen); XCTAssertEqual(f.effects.map(\.type), ["Color Adjust"])
        XCTAssertEqual(f[.rotation].at(0), l[.rotation].at(1), accuracy: 0.01)
        let own = try XCTUnwrap(f.cutout); XCTAssertNotEqual(own.id, cut.id); XCTAssertEqual(MatteStore(own.id).frames, [0]); MatteStore(own.id).clear()
        XCTAssertEqual(rest.start, 2, accuracy: 0.001)
        m.close()
    }

    /// The picture on screen must be the source frame the model says it is, also inside a ramp.
    func testDecodedFramesMatchTheTimeMap() async throws {
        let name = try await Demo.clip(frames: 90)
        var l = try await Media.layer(for: name, title: "a")
        l[.speed] = Animated(1, keys: [Key(time: 0, value: 0.5), Key(time: 1.5, value: 2)])
        l.duration = 1.6
        var p = Project(); p.width = 640; p.height = 360; p.layers = [l]
        let t = try await Timeline.build(p), g = AVAssetImageGenerator(asset: t.composition)
        g.videoComposition = t.video(p, height: 360, final: true)
        g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
        for time in [0.2, 0.7, 1.1, 1.5] {
            let shown = pixels(CIImage(cgImage: try await g.image(at: cm(time)).image), 160, 90)
            let f = l.sourceFrame(time)
            let best = (f - 6...f + 6).min { gap(shown, pixels(Demo.frame($0, CGSize(width: 640, height: 360)), 160, 90)) < gap(shown, pixels(Demo.frame($1, CGSize(width: 640, height: 360)), 160, 90)) }!
            XCTAssertLessThanOrEqual(abs(best - f), 1, "at \(time)")
        }
    }

    func testOpticalFlowBeatsBlending() throws {
        let size = CGRect(x: 0, y: 0, width: 512, height: 288)
        func scene(_ x: Double) -> CIImage {
            let noise = CIFilter(name: "CIRandomGenerator")!.outputImage!.transformed(by: .init(scaleX: 6, y: 6)).applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
                .cropped(to: CGRect(x: 0, y: 0, width: 160, height: 160)).transformed(by: .init(translationX: 120 + x, y: 60))
            return noise.composited(over: CIImage(color: CIColor(red: 0.2, green: 0.3, blue: 0.4)).cropped(to: size)).cropped(to: size)
        }
        guard let made = FlowInterpolator().between(scene(0), scene(20), 0.5, Renderer.shared.context) else { throw XCTSkip("Vision optical flow is not available here") }
        let truth = pixels(scene(10), 256, 144), flow = gap(truth, pixels(made.cropped(to: size), 256, 144)), blend = gap(truth, pixels(EffectSpec.mix(scene(0), scene(20), 0.5), 256, 144))
        print("FLOW error \(flow) blend error \(blend)")
        XCTAssertLessThan(flow, blend)
    }

    func testRepeated4KFramesDoNotPileUpMemory() {
        var p = Project(); p.width = 3840; p.height = 2160
        p.layers = (0..<6).map { i in var l = star(); l.id = UUID(); l[.x] = Animated(Double(i) * 100 - 300); l.addEffect(EffectSpec.named("Deep Glow")!.make()); return l }
        func used() -> Double {
            var info = task_vm_info_data_t(), n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
            _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
            return Double(info.phys_footprint) / 1e6
        }
        var out: CVPixelBuffer?
        CVPixelBufferCreate(nil, 3840, 2160, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &out)
        func run(_ n: Int) { for i in 0..<n { autoreleasepool { Renderer.shared.context.render(draw(p, Double(i) / 30, 2160), to: out!) } } }
        run(3); let before = used(); run(12); let after = used()
        print("MEMORY \(before) -> \(after) MB")
        XCTAssertLessThan(after - before, 150)
    }

    func testEffectThumbnailsChangeThePhoto() throws {
        let photo = try XCTUnwrap(EffectSamples.photo("EffectSample")), green = try XCTUnwrap(EffectSamples.photo("EffectSampleGreen"))
        func bytes(_ c: CGImage) -> Data { c.dataProvider!.data! as Data }
        let plain = bytes(try XCTUnwrap(Renderer.shared.context.createCGImage(photo, from: photo.extent)))
        // One picture of them all, to look through after a run.
        let across = 10, cell = CGSize(width: 168, height: 122), rows = (EffectSpec.all.count + across - 1) / across, format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let sheet = UIGraphicsImageRenderer(size: CGSize(width: cell.width * CGFloat(across), height: cell.height * CGFloat(rows)), format: format).pngData { _ in
            for (n, spec) in EffectSpec.all.enumerated() {
                let at = CGPoint(x: CGFloat(n % across) * cell.width, y: CGFloat(n / across) * cell.height)
                if let cg = EffectSamples.draw(spec, EffectSamples.onGreen.contains(spec.id) ? green : photo) { UIImage(cgImage: cg).draw(in: CGRect(x: at.x + 4, y: at.y, width: 160, height: 100)) }
                (spec.title as NSString).draw(at: CGPoint(x: at.x + 4, y: at.y + 102), withAttributes: [.font: UIFont.systemFont(ofSize: 11), .foregroundColor: UIColor.white])
            }
        }
        let kept = XCTAttachment(data: sheet, uniformTypeIdentifier: "public.png"); kept.name = "every effect"; kept.lifetime = .keepAlways; add(kept)
        for spec in EffectSpec.all {
            let image = try XCTUnwrap(EffectSamples.draw(spec, EffectSamples.onGreen.contains(spec.id) ? green : photo), spec.id)
            XCTAssertEqual(CGSize(width: image.width, height: image.height), EffectSamples.size, spec.id)
            let b = bytes(image), n = min(b.count, plain.count)
            let change = stride(from: 0, to: n, by: 7).reduce(0) { $0 + abs(Int(b[$1]) - Int(plain[$1])) } * 7 / n
            XCTAssertGreaterThan(change, 1, "\(spec.id) looks the same as the plain photo")
        }
    }

    /// Every kernel an effect asks for is in the app, and takes as many values as it is given. A wrong call draws nothing new or crashes, so this names it.
    func testEveryNewEffectHasItsKernel() {
        XCTAssertGreaterThan(EffectSpec.all.count, 250)
        XCTAssertEqual(Set(EffectSpec.all.map(\.id)).count, EffectSpec.all.count)
        XCTAssertTrue(EffectSpec.all.allSatisfy { EffectSpec.categories.contains($0.category) })
        for spec in EffectSpec.all { XCTAssertEqual(Set(spec.params.map(\.key)).count, spec.params.count, spec.id) }
        for words in ["Swirl", "Chroma Key", "Omino Glass", "Tiles", "Bump Map 2", "Spikes Lines", "Puppet Pin", "2D Bones", "2D Collider"] { XCTAssertTrue(EffectSpec.all.contains { $0.found(by: words) }, words) }
    }

    func testBeatEffectsFollowTheMarkers() throws {
        let zoom = try XCTUnwrap(EffectSpec.named("Beat Zoom")), area = CGRect(x: -50, y: -50, width: 100, height: 100), picture = CIImage(color: .red).cropped(to: area)
        func width(_ t: Double, _ beats: [Double]) -> Double {
            zoom.apply([picture], { k in zoom.params.first { $0.key == k }?.normal ?? 0 }, .init(time: t, u: 0.1, frame: area, beats: beats)).extent.width
        }
        XCTAssertEqual(width(0.5, [1, 2]), 100, accuracy: 0.01)                 // nothing before the first one. Later widths may be a pixel more: a picture ends on whole pixels.
        XCTAssertEqual(width(1, [1, 2]), 125, accuracy: 2)
        XCTAssertLessThan(width(1.9, [1, 2]), 104)
        XCTAssertEqual(width(0.5, []), 125, accuracy: 2)                      // 120 beats a minute without markers
    }

    /// Past its last pixel a picture is clear. Reading the last pixel again would pull its colors out into long streaks.
    func testWhatIsDrawnBesideAPictureIsNotPulledOutOfIt() throws {
        let box = CIImage(color: .red).cropped(to: CGRect(x: -20, y: -20, width: 40, height: 40)), area = CGRect(x: -80, y: -45, width: 160, height: 90)
        func at(_ x: Double, _ y: Double, _ id: String, full: Bool) throws -> [UInt8] {
            let spec = try XCTUnwrap(EffectSpec.named(id)), out = spec.apply([box], { k in spec.params.first { $0.key == k }?.normal ?? 0 }, .init(time: 0, u: 0.1, frame: area, full: full))
            var px = [UInt8](repeating: 0, count: 4)
            Renderer.shared.context.render(out, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            return px
        }
        for full in [true, false] {
            let shadow = try at(25, -25, "Long Shadow", full: full)   // to the right and below
            XCTAssertLessThan(shadow[0], 30, "\(full) \(shadow)"); XCTAssertGreaterThan(shadow[3], 40, "\(full) \(shadow)")
            XCTAssertEqual(try at(-30, 0, "Long Shadow", full: full)[3], 0, "nothing on the other side"); XCTAssertEqual(try at(0, 30, "Long Shadow", full: full)[3], 0)
            XCTAssertEqual(try at(0, 0, "Long Shadow", full: full), [255, 0, 0, 255])
        }
    }

    func testTextEffectsChangeTheWords() {
        func said(_ text: String, _ type: String, _ set: [String: Double], _ t: Double) -> (Layer, TextLook) {
            var l = Layer(name: "t", kind: .text); l.text = text
            var e = EffectSpec.named(type)!.make()
            for (k, v) in set { e.params[k] = Animated(v) }
            l.addEffect(e)
            return Renderer.written(l, t, frame: 1 / 30)
        }
        XCTAssertEqual(said("$0 sold", "Count Up/Down", ["From": 1000, "A second": 500], 2).0.text, "$2,000 sold")
        XCTAssertEqual(said("Hi", "Count Up/Down", ["From": 10, "A second": -4, "Decimals": 1], 2.5).0.text, "0.0")
        XCTAssertEqual(said("x", "Timecode", ["Start at": 3600], 61.5).0.text, "01:01:01:15")
        let half = said("ABCD", "Text Progress", ["End": 50, "Cursor": 1], 0)
        XCTAssertEqual(half.0.text, "AB|D"); XCTAssertEqual(half.1.alpha, [1, 1, 1, 0])
        XCTAssertEqual(said("ABCD", "Text Progress", ["End": 100, "Cursor": 1], 0).0.text, "ABCD|")
        let mixed = said("Ab 1", "Text Randomizer", ["Amount": 100], 0.3).0.text
        XCTAssertEqual(mixed.count, 4); XCTAssertEqual(Array(mixed)[2], " "); XCTAssertTrue(Array(mixed)[3].isNumber)
        XCTAssertEqual(said("ABC", "Text Transform", ["Progress": 100], 0).1.alpha, [1, 1, 1])
        XCTAssertEqual(said("ABC", "Text Transform", ["Progress": 0], 0).1.alpha, [0, 0, 0])
        XCTAssertEqual(said("", "Text Wave", [:], 1).1.rise, [])
    }

    func testTimeStandsStillBetweenSteps() {
        var l = Layer(name: "s", kind: .shape); l.addEffect(EffectSpec.named("Time Quantization")!.make())
        XCTAssertEqual(Renderer.held(l, 0.3), 0.25, accuracy: 1e-9); XCTAssertEqual(Renderer.held(l, 0.5), 0.5, accuracy: 1e-9)
        l.effects[0].enabled = false; XCTAssertEqual(Renderer.held(l, 0.3), 0.3)
    }

    func testNeighbouringHexagonsDoNotMoveAlike() {
        func tiled(_ mirror: Double) -> [Float] {
            var p = Project(), l = star(); l.size = 900; l.addEffect(EffectSpec.named("Hexagon Tiling")!.make()); l.effects[0].params["Mirror"] = Animated(mirror); p.layers = [l]
            return pixels(draw(p, 0, 360), 160, 90)
        }
        XCTAssertGreaterThan(gap(tiled(0), tiled(1)), 0.002, "every other hexagon is mirrored")
    }

    func testSoundMovesThePicture() async throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".caf"), format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
        defer { try? FileManager.default.removeItem(at: url) }
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 88200)); buffer.frameLength = 88200
        for i in 0..<88200 { buffer.floatChannelData![0][i] = i < 44100 ? 0 : 0.5 * sin(Float(i) * 2 * .pi * 1000 / 44100) }   // quiet, then 1000 Hz
        do { let file = try AVAudioFile(forWriting: url, settings: format.settings); try file.write(from: buffer) }
        let heard = try await Hearing.listen(url), n = Hearing.bands
        XCTAssertEqual(Double(heard.count / n), 97, accuracy: 4)
        XCTAssertEqual(heard[20 * n..<21 * n].max(), 0)
        let loud = Array(heard[75 * n..<76 * n]); XCTAssertEqual(loud.firstIndex(of: loud.max()!), 18); XCTAssertLessThan(loud[2], 0.4)

        var p = Project(), song = Layer(name: "song", kind: .audio), l = star()
        song.media = "test-\(UUID())"; song.duration = 2; song.mediaDuration = 2; Hearing.shared.keep(heard, song.media!)
        l.duration = 2; l.addEffect(EffectSpec.named("Audio React")!.make()); l.effects[0].params["Listen to"] = Animated(2)
        p.layers = [l, song]; XCTAssertTrue(Hearing.wanted(p))
        let quiet = pixels(draw(p, 0.5, 360), 160, 90).reduce(0, +), now = pixels(draw(p, 1.6, 360), 160, 90).reduce(0, +)
        XCTAssertGreaterThan(now, quiet + 60, "the star grows with the sound")
        p.layers[1][.volume] = Animated(0); XCTAssertEqual(pixels(draw(p, 1.6, 360), 160, 90).reduce(0, +), quiet, accuracy: 1)
        p.layers[1][.volume] = Animated(100); p.layers[0].effects = []; p.layers[0].wires = [Wire(from: Wire.source, to: Wire.output)]; XCTAssertFalse(Hearing.wanted(p))
        p.layers[0].addEffect(EffectSpec.named("Audio Spectrum")!.make())
        XCTAssertGreaterThan(gap(pixels(draw(p, 0.5, 360), 160, 90), pixels(draw(p, 1.6, 360), 160, 90)), 0.001, "a bar stands up")
    }

    func testThingsFallAndBounce() {
        XCTAssertEqual(Renderer.drop(500, 0, gravity: 1000, bounce: 0.5), 500); XCTAssertEqual(Renderer.drop(500, 1, gravity: 1000, bounce: 0.5), 0, accuracy: 0.001)
        XCTAssertEqual(Renderer.drop(500, 1.5, gravity: 1000, bounce: 0.5), 125, accuracy: 0.001); XCTAssertEqual(Renderer.drop(500, 60, gravity: 1000, bounce: 0.5), 0)
        func at(_ t: Double) -> CGPoint { Renderer.flown(from: .zero, half: CGSize(width: 100, height: 100), in: CGSize(width: 1920, height: 1080), t, speed: CGPoint(x: 700, y: 0), gravity: 2000, bounce: 0.7) }
        for t in stride(from: 0.0, to: 12, by: 0.13) { let p = at(t); XCTAssertLessThanOrEqual(abs(p.x), 860.01); XCTAssertLessThanOrEqual(abs(p.y), 440.01) }
        XCTAssertEqual(at(0), .zero); XCTAssertEqual(at(0.5).x, 350, accuracy: 1); XCTAssertEqual(at(0.5).y, 250, accuracy: 1); XCTAssertEqual(at(30).y, 440, accuracy: 1)

        var p = Project(), t = Layer(name: "t", kind: .text); t.text = "Fall"; t.size = 200; t.duration = 20; p.layers = [t]
        let still = pixels(draw(p, 0, 360), 160, 90)
        t.addEffect(EffectSpec.named("Text Physics")!.make()); p.layers = [t]
        XCTAssertGreaterThan(gap(still, pixels(draw(p, 0.3, 360), 160, 90)), 0.005); XCTAssertLessThan(gap(still, pixels(draw(p, 15, 360), 160, 90)), 0.003, "they come to rest as the text was")
    }

    func testAChildTakesPartOfItsParentsMove() {
        var p = Project(), up = Layer(name: "up", kind: .null), child = star()
        up.duration = 4; child.duration = 4
        up[.x] = Animated(0, keys: [Key(time: 0, value: 0, ease: .linear), Key(time: 2, value: 200)]); up[.rotation] = Animated(90); up[.scale] = Animated(300)
        child.parent = up.id; child.addEffect(EffectSpec.named("Parenting Helper")!.make())
        for (k, v) in ["Position": 50.0, "Turn": 0, "Size": 0, "Delay": 1] { child.effects[0].params[k] = Animated(v) }
        p.layers = [child, up]
        let m = Renderer.matrix(child, 2, p); XCTAssertEqual(m.tx, 50, accuracy: 0.01); XCTAssertEqual(m.a, 1, accuracy: 0.001); XCTAssertEqual(m.b, 0, accuracy: 0.001)
        child.effects[0].enabled = false; p.layers = [child, up]; XCTAssertEqual(Renderer.matrix(child, 2, p).tx, 200, accuracy: 0.01)
        child.effects[0].enabled = true; up.parent = child.id; up.addEffect(child.effects[0]); p.layers = [child, up]
        XCTAssertFalse(Renderer.matrix(child, 2, p).tx.isNaN, "a damaged project with a ring of parents does not hang")
    }

    /// Slices show earlier frames of the clip, and a held clip stands still between its steps.
    func testClipsAreSlicedAndHeldInTime() async throws {
        let name = try await Demo.clip(frames: 90), size = CGSize(width: 640, height: 360)
        var l = try await Media.layer(for: name, title: "a"), p = Project(); p.width = 640; p.height = 360
        func shown(_ times: [Double]) async throws -> [[Float]] {
            p.layers = [l]
            let t = try await Timeline.build(p), g = AVAssetImageGenerator(asset: t.composition)
            g.videoComposition = t.video(p, height: 360, final: true); g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
            var out: [[Float]] = []
            for time in times { out.append(pixels(CIImage(cgImage: try await g.image(at: cm(time)).image), 160, 90)) }
            return out
        }
        func strip(_ a: [Float], _ k: Int) -> [Float] { Array(a[k * 30 * 160 * 4..<(k + 1) * 30 * 160 * 4]) }   // from the top
        l.addEffect(EffectSpec.named("Time Slice")!.make()); l.effects[0].params["Slices"] = Animated(3); l.effects[0].params["Delay"] = Animated(0.3); l.effects[0].params["Direction"] = Animated(2)
        let cut = try await shown([0.1, 1.5])
        for k in 0..<3 {
            let want = 45 - k * 9, near = (0..<90).min { gap(strip(cut[1], k), strip(pixels(Demo.frame($0, size), 160, 90), k)) < gap(strip(cut[1], k), strip(pixels(Demo.frame($1, size), 160, 90), k)) }!
            XCTAssertLessThanOrEqual(abs(near - want), 2, "slice \(k) shows frame \(near) and not \(want)")
        }
        l.effects = []; l.wires = [Wire(from: Wire.source, to: Wire.output)]
        l.addEffect(EffectSpec.named("Time Quantization")!.make()); l.effects[0].params["Steps a second"] = Animated(2)
        let held = try await shown([1.05, 1.4, 1.6])
        XCTAssertLessThan(gap(held[0], held[1]), 0.003); XCTAssertGreaterThan(gap(held[1], held[2]), 0.005)
    }

    func testFollowingFindsShiftsTurnsAndSizes() throws {
        func look(_ x: Double, _ y: Double) -> Float { Float(0.5 + 0.17 * sin(x * 0.13 + 1) * cos(y * 0.11) + 0.15 * sin(x * 0.037 + y * 0.051) + 0.12 * cos(y * 0.19 - x * 0.07)) }
        func picture(_ m: Follow.Move) -> Follow.Gray {   // every point of the first one, moved
            let w = 160, h = 112, d = (1 + m.a) * (1 + m.a) + m.b * m.b
            var v: [Float] = []
            for y in 0..<h { for x in 0..<w {
                let u = Double(x) + 0.5 - 80 - m.x, n = Double(y) + 0.5 - 56 - m.y
                v.append(look(((1 + m.a) * u + m.b * n) / d, ((1 + m.a) * n - m.b * u) / d))
            } }
            return Follow.Gray(w: w, h: h, v: v)
        }
        let first = picture(.init()).levels(3), box = CGRect(x: 30, y: 20, width: 100, height: 72)
        for m in [Follow.Move(x: 3.4, y: -2.2), Follow.Move(a: 0.03, b: 0.05, x: -5, y: 4), Follow.Move(a: -0.04, b: -0.03, x: 9, y: 1)] {
            let got = try XCTUnwrap(Follow.match(first, picture(m).levels(3), box))
            XCTAssertEqual(got.move.x, m.x, accuracy: 0.15); XCTAssertEqual(got.move.y, m.y, accuracy: 0.15); XCTAssertEqual(got.move.a, m.a, accuracy: 0.004); XCTAssertEqual(got.move.b, m.b, accuracy: 0.004); XCTAssertLessThan(got.off, 0.1)
        }
        // A walk with a shake on top becomes a walk. The ends do not sag.
        let path = (0..<90).map { i in Follow.Step(time: Double(i) / 30, x: Double(i) * 0.004 + (i % 2 == 0 ? 0.01 : -0.01), y: 0, size: 0) }
        for i in [0, 1, 20, 45, 88, 89] { XCTAssertEqual(path[i].x + Follow.correction(path, path[i].time, over: 1).x, Double(i) * 0.004, accuracy: 0.004, "\(i)") }
        XCTAssertEqual(Follow.keys((0...100).map { (Double($0) / 10, $0 < 50 ? Double($0) : 50) }, close: 0.1).map(\.time), [0, 5, 10])
        XCTAssertEqual(Follow.keys((0...100).map { (Double($0) / 10, 7) }, close: 0.1).count, 1)
    }

    func testAnObjectIsFollowedAndAShakeIsTakenOut() async throws {
        let name = try await Demo.clip(frames: 60)
        var l = try await Media.layer(for: name, title: "walk"); l.start = 2
        // The neck of the figure, one second in. It walks one width in 120 frames.
        let found = try await Follow.object(name, turns: 0, 1...2, at: CGPoint(x: 0.23, y: 0.39), side: 0.14) { _ in }
        XCTAssertFalse(found.lost); XCTAssertEqual(found.aspect, 16.0 / 9, accuracy: 0.02)
        let first = try XCTUnwrap(found.steps.first), last = try XCTUnwrap(found.steps.last)
        XCTAssertEqual((last.x - first.x) / (last.time - first.time), 0.25, accuracy: 0.02); XCTAssertEqual(last.y, first.y, accuracy: 0.02); XCTAssertEqual(last.size, 1, accuracy: 0.08)
        let null = Follow.follower(found, of: l, canvas: CGSize(width: 1920, height: 1080))
        XCTAssertEqual(null.parent, l.id); XCTAssertEqual(null.start, 2); XCTAssertEqual(null[.x].at(1), (0.23 - 0.5) * 1920, accuracy: 25); XCTAssertEqual(null[.x].at(1.9) - null[.x].at(1), 432, accuracy: 40)
        XCTAssertLessThan(null[.x].keys.count, 12, "a straight walk needs few keyframes")
        do { _ = try await Follow.face(name, turns: 0, 0...1) { _ in } } catch { print("FACE \(error)") }   // no person in it. It only must not crash.

        let photo = try XCTUnwrap(EffectSamples.photo("EffectSample")), shaky = "test-\(UUID()).mov", size = CGSize(width: 320, height: 192)
        func off(_ i: Int) -> CGPoint { CGPoint(x: [0, 9, -6, 4, -10, 7, 2, -8][i % 8], y: [3, -5, 6, -2, 4, -7, 1, 5][i % 8]) }
        func frame(_ i: Int) -> CIImage { photo.transformed(by: CGAffineTransform(scaleX: 1.3, y: 1.3)).transformed(by: CGAffineTransform(translationX: 160 + off(i).x, y: 96 + off(i).y)).cropped(to: CGRect(origin: .zero, size: size)) }
        defer { try? FileManager.default.removeItem(at: Files.media(shaky)); try? FileManager.default.removeItem(at: Follow.Shelf.file(shaky)) }
        try await Synthetic.write(to: Files.media(shaky), size: size, frames: 24, fps: 24, draw: frame)
        let path = try await Follow.wander(shaky, turns: 0, 0...1) { _ in }
        XCTAssertEqual(path.count, 24)
        XCTAssertEqual((path[1].x - path[0].x) * 320, 9, accuracy: 0.8); XCTAssertEqual((path[4].x - path[0].x) * 320, -10, accuracy: 1.2); XCTAssertEqual((path[1].y - path[0].y) * 320, 8, accuracy: 0.8)   // up in Core Image is less from the top
        try Follow.Shelf.shared.keep(path, shaky)
        var clip = try await Media.layer(for: shaky, title: "shaky"), p = Project(); p.width = 320; p.height = 192
        func wobble() -> Float { p.layers = [clip]; let a = [8, 9, 10, 11].map { i in pixels(draw(p, (Double(i) + 0.5) / 24, 192, .init(current: { _ in frame(i) })), 160, 96) }; return gap(a[0], a[1]) + gap(a[1], a[2]) + gap(a[2], a[3]) }
        let before = wobble()
        clip.addEffect(EffectSpec.named("Stabilizer")!.make())
        XCTAssertLessThan(wobble(), before * 0.45)
    }

    /// A curve may swing past the range of a setting. That must never stop the app.
    func testEffectsSurviveWildValues() {
        let area = CGRect(x: -80, y: -45, width: 160, height: 90), photo = CIImage(color: .red).cropped(to: CGRect(x: -40, y: -30, width: 80, height: 60))
        for spec in EffectSpec.all {
            for wild in [-1e5, 0, 1e5] {
                let out = spec.apply(Array(repeating: photo, count: spec.inputs), { _ in wild }, .init(time: 1, u: 0.1, frame: area))
                XCTAssertFalse(out.extent.width.isNaN, spec.id)
            }
        }
    }

    func testGlowOnlyAddsLightAndContrastKeepsShadows() throws {
        let area = CGRect(x: -80, y: -45, width: 160, height: 90), env = EffectSpec.Env(time: 0, u: 0.1, frame: area)
        func run(_ id: String, _ set: [String: Double], _ i: CIImage) throws -> [Int] {
            let s = try XCTUnwrap(EffectSpec.named(id)), v = Dictionary(uniqueKeysWithValues: s.params.map { ($0.key, $0.normal) }).merging(set) { $1 }
            var b = [UInt8](repeating: 0, count: 160 * 90 * 4)
            Renderer.shared.context.render(s.apply(Array(repeating: i, count: s.inputs), { v[$0] ?? 0 }, env), toBitmap: &b, rowBytes: 640, bounds: area, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            return b.map(Int.init)
        }
        let photo = try XCTUnwrap(EffectSamples.photo("EffectSample")).transformed(by: CGAffineTransform(scaleX: 0.6, y: 0.6)).cropped(to: area)
        let plain = try run("Deep Glow", ["Amount": 0], photo)
        for id in ["Deep Glow", "Add Light"] {
            let lit = try run(id, [:], photo)
            XCTAssertTrue(zip(lit, plain).allSatisfy { $0 >= $1 - 2 }, "\(id) made something darker")
            XCTAssertGreaterThan(lit.reduce(0, +), plain.reduce(0, +) + 14400, "\(id) added no light")
        }
        let shade = CIImage(color: CIColor(red: 0.12, green: 0.12, blue: 0.12, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!).cropped(to: area)
        XCTAssertGreaterThan(try run("Color Adjust", ["Contrast": 115], shade)[0], 8, "shadows were crushed")
    }
}
