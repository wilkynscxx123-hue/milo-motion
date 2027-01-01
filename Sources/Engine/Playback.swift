import AVFoundation
import CoreImage

func cm(_ t: Double) -> CMTime { CMTime(seconds: t, preferredTimescale: 60000) }

/// AVFoundation decodes, keeps time and mixes sound; `Compositor` draws every frame.
struct Timeline {
    struct Slot { var current: CMPersistentTrackID; var next: CMPersistentTrackID? }
    struct Use { var layer: UUID; var start, end: Double; var slot: Slot }

    let composition: AVMutableComposition
    let audioMix: AVAudioMix
    let uses: [Use]
    let duration: Double

    static func build(_ project: Project) async throws -> Timeline {
        let comp = AVMutableComposition(), duration = project.duration
        var pools: [AVMediaType: [(track: AVMutableCompositionTrack, end: Double)]] = [:]

        // Clips that do not overlap share a track, which keeps the number of live decoders low.
        func track(_ type: AVMediaType, _ start: Double, _ end: Double) -> AVMutableCompositionTrack? {
            if let i = pools[type]?.firstIndex(where: { $0.end <= start + 1e-6 }) {
                pools[type]![i].end = end
                return pools[type]![i].track
            }
            guard let t = comp.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
            pools[type, default: []].append((t, end))
            return t
        }

        // A tiny black clip under everything, so projects without video still have a clock.
        let filler = AVURLAsset(url: try await Synthetic.filler())
        if let source = try await filler.loadTracks(withMediaType: .video).first,
           let base = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let range = try await source.load(.timeRange)
            try base.insertTimeRange(range, of: source, at: .zero)
            base.scaleTimeRange(CMTimeRange(start: .zero, duration: range.duration), toDuration: cm(duration))
        }

        var uses: [Use] = [], volumes: [CMPersistentTrackID: AVMutableAudioMixInputParameters] = [:], ramped: [CMPersistentTrackID: CMTime] = [:]
        for layer in project.layers.sorted(by: { $0.start < $1.start }) where layer.hasSpeed && !layer.hidden {
            guard let name = layer.media, FileManager.default.fileExists(atPath: Files.media(name).path) else { continue }
            let asset = AVURLAsset(url: Files.media(name), options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])

            func insert(_ source: AVAssetTrack, into target: AVMutableCompositionTrack, shift: Double) async throws {
                let available = try await source.load(.timeRange)
                for s in layer.segments() {
                    let at = cm(layer.start + s.local), length = cm(layer.start + s.local + s.length) - at
                    let from = CMTimeMaximum(cm(s.source + shift), available.start)
                    let take = CMTimeMinimum(cm(s.length * s.rate), available.end - from)
                    guard take > .zero, length > .zero else { continue }
                    try target.insertTimeRange(CMTimeRange(start: from, duration: take), of: source, at: at)
                    let shown = CMTimeMinimum(length, cm(take.seconds / s.rate))
                    if shown != take { target.scaleTimeRange(CMTimeRange(start: at, duration: take), toDuration: shown) }
                }
            }

            if layer.kind == .video, let source = try await asset.loadTracks(withMediaType: .video).first, let t = track(.video, layer.start, layer.end) {
                try await insert(source, into: t, shift: 0)
                var slot = Slot(current: t.trackID)
                if layer.slowMotion != .off, layer.segments().contains(where: { $0.rate < 0.99 }), let n = track(.video, layer.start, layer.end) {
                    try await insert(source, into: n, shift: 1 / max(layer.mediaFPS, 1))
                    slot.next = n.trackID
                }
                uses.append(Use(layer: layer.id, start: layer.start, end: layer.end, slot: slot))
            }
            if let source = try await asset.loadTracks(withMediaType: .audio).first, let t = track(.audio, layer.start, layer.end) {
                try await insert(source, into: t, shift: 0)
                let mix = volumes[t.trackID] ?? AVMutableAudioMixInputParameters(track: t)
                mix.audioTimePitchAlgorithm = .spectral
                let level = layer[.volume]
                if level.keys.isEmpty {
                    mix.setVolume(Float(level.value / 100), at: cm(layer.start))
                } else {
                    // Each piece begins exactly where the last one ended. AVFoundation stops the app if two overlap, even by a rounding error.
                    var from = CMTimeMaximum(cm(layer.start), ramped[t.trackID] ?? .zero)
                    for i in 0..<Int((layer.duration * 10).rounded(.up)) {
                        let s = Double(i) / 10, e = min(s + 0.1, layer.duration), to = cm(layer.start + e)
                        guard to > from else { continue }
                        mix.setVolumeRamp(fromStartVolume: Float(level.at(s) / 100), toEndVolume: Float(level.at(e) / 100), timeRange: CMTimeRange(start: from, end: to))
                        from = to
                    }
                    ramped[t.trackID] = from
                }
                volumes[t.trackID] = mix
            }
        }
        let mix = AVMutableAudioMix()
        mix.inputParameters = Array(volumes.values)
        return Timeline(composition: comp, audioMix: mix, uses: uses, duration: duration)
    }

    /// Cheap to rebuild, so look-only edits never touch the decoders.
    func video(_ project: Project, height: Int, fps: Int? = nil, final: Bool) -> AVVideoComposition {
        let out = AVMutableVideoComposition()
        out.customVideoCompositorClass = Compositor.self
        out.frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps ?? project.fps))
        // Encoders need even sizes.
        out.renderSize = CGSize(width: (Double(height * project.width) / Double(project.height) / 2).rounded() * 2, height: Double(height / 2 * 2))
        out.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        out.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        out.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        let cuts = Set([0, duration] + uses.flatMap { [min($0.start, duration), min($0.end, duration)] }).sorted()
        out.instructions = zip(cuts, cuts.dropFirst()).filter { cm($0) < cm($1) }.map { a, b in
            let active = uses.filter { $0.start < b - 1e-6 && $0.end > a + 1e-6 }
            return Instruction(CMTimeRange(start: cm(a), end: cm(b)), project, Dictionary(uniqueKeysWithValues: active.map { ($0.layer, $0.slot) }), final)
        }
        return out
    }
}

final class Instruction: NSObject, AVVideoCompositionInstructionProtocol {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let project: Project
    let slots: [UUID: Timeline.Slot]
    let final: Bool

    init(_ range: CMTimeRange, _ project: Project, _ slots: [UUID: Timeline.Slot], _ final: Bool) {
        timeRange = range
        self.project = project
        self.slots = slots
        self.final = final
        requiredSourceTrackIDs = slots.values.flatMap { [$0.current] + ($0.next.map { [$0] } ?? []) }.map { NSNumber(value: $0) }
    }
}

final class Compositor: NSObject, AVVideoCompositing {
    private let queue = DispatchQueue(label: "milo.render", qos: .userInteractive)
    private let lock = NSLock()
    private var generation = 0

    var sourcePixelBufferAttributes: [String: any Sendable]? {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferMetalCompatibilityKey as String: true]
    }
    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferMetalCompatibilityKey as String: true]
    }
    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}
    func cancelAllPendingVideoCompositionRequests() { lock.withLock { generation += 1 } }

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        let mine = lock.withLock { generation }
        queue.async { [self] in
            guard lock.withLock({ generation }) == mine else { return request.finishCancelledRequest() }
            // One frame's buffers are released before the next begins; long exports otherwise run out of memory.
            autoreleasepool {
                guard let step = request.videoCompositionInstruction as? Instruction, let out = request.renderContext.newPixelBuffer() else {
                    return request.finish(with: CocoaError(.featureUnsupported))
                }
                func frame(_ id: UUID, _ track: CMPersistentTrackID?) -> CIImage? {
                    guard let track, let buffer = request.sourceFrame(byTrackID: track) else { return nil }
                    return CIImage(cvPixelBuffer: buffer).upright(step.project[id]?.mediaTurns ?? 0)
                }
                let frames = Renderer.Frames(current: { frame($0, step.slots[$0]?.current) }, next: { frame($0, step.slots[$0]?.next) })
                let size = request.renderContext.size
                let image = Renderer.shared.render(step.project, at: request.compositionTime.seconds, size: size, frames: frames, final: step.final)
                Renderer.shared.context.render(image, to: out, bounds: CGRect(origin: .zero, size: size), colorSpace: CGColorSpace(name: CGColorSpace.itur_709))
                request.finish(withComposedVideoFrame: out)
            }
        }
    }
}

extension CIImage {
    func upright(_ turns: Int) -> CIImage {
        switch turns { case 1: oriented(.right); case 2: oriented(.down); case 3: oriented(.left); default: self }
    }
}

enum Media {
    /// Reads what the editor needs to know about a file and makes a layer for it.
    static func layer(for name: String, title: String) async throws -> Layer {
        let url = Files.media(name), asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        if CIImage(contentsOf: url) != nil {
            var l = Layer(name: title, kind: .image)
            l.media = name
            return l
        }
        let seconds = try await asset.load(.duration).seconds
        let video = try await asset.loadTracks(withMediaType: .video).first
        let audio = try await asset.loadTracks(withMediaType: .audio).first
        guard seconds > 0, seconds.isFinite, video != nil || audio != nil else { throw CocoaError(.fileReadCorruptFile) }
        var l = Layer(name: title, kind: video == nil ? .audio : .video)
        l.media = name
        l.mediaDuration = seconds
        l.duration = seconds
        if let video {
            let (rate, t) = try await video.load(.nominalFrameRate, .preferredTransform)
            l.mediaFPS = rate > 0 ? Double(rate) : 30
            l.mediaTurns = (Int((atan2(t.b, t.a) / (.pi / 2)).rounded()) + 4) % 4
        }
        return l
    }
}

/// Writes small generated clips: the black filler, plus footage for tests.
enum Synthetic {
    static func filler() async throws -> URL {
        let url = URL.cachesDirectory.appending(path: "milo-filler.mov")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let temp = URL.temporaryDirectory.appending(path: UUID().uuidString + ".mov")
        let black = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64))
        try await write(to: temp, size: CGSize(width: 64, height: 64), frames: 30, fps: 30) { _ in black }
        try? FileManager.default.moveItem(at: temp, to: url)
        return url
    }

    static func write(to url: URL, size: CGSize, frames: Int, fps: Int, draw: (Int) -> CIImage) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: size.width, kCVPixelBufferHeightKey as String: size.height])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        for i in 0..<frames {
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                try await Task.sleep(for: .milliseconds(3))
            }
            var buffer: CVPixelBuffer?
            if let pool = adaptor.pixelBufferPool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) }
            guard let buffer else { throw CocoaError(.fileWriteUnknown) }
            Renderer.shared.context.render(draw(i), to: buffer)
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: CMTimeScale(fps))) else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frames), timescale: CMTimeScale(fps)))
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }
}
