import AVFoundation
import CoreImage
import Observation
import UIKit
import Vision

/// Rendered mattes, one small grayscale file per source frame. What is on disk is the progress, so stopping never loses frames.
struct MatteStore {
    let folder: URL
    init(_ id: UUID) { folder = Files.mattes.appending(path: id.uuidString) }

    private func file(_ frame: Int) -> URL { folder.appending(path: "\(frame).png") }

    func load(_ frame: Int) -> CIImage? { CIImage(contentsOf: file(frame)) }
    func save(_ mask: CIImage, _ frame: Int, _ context: CIContext) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try context.writePNGRepresentation(of: mask, to: file(frame), format: .L8, colorSpace: CGColorSpace(name: CGColorSpace.linearGray)!)
    }
    func copy(_ from: Int, to: Int) throws {
        try? FileManager.default.removeItem(at: file(to))
        try FileManager.default.copyItem(at: file(from), to: file(to))
    }
    var frames: Set<Int> {
        Set(((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).compactMap { Int($0.dropLast(4)) })
    }
    func clear() { try? FileManager.default.removeItem(at: folder) }

    /// The cutout of one frame, for a still picture made from it. Nil when that frame is not rendered.
    static func still(_ cut: Cutout, _ frame: Int) throws -> Cutout? {
        let from = MatteStore(cut.id).file(frame)
        guard FileManager.default.fileExists(atPath: from.path) else { return nil }
        var one = cut
        one.id = UUID(); one.marks = []
        let store = MatteStore(one.id)
        try FileManager.default.createDirectory(at: store.folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: from, to: store.file(0))
        return one
    }

    static func duplicate(_ cut: Cutout) throws -> Cutout {
        var copy = cut
        copy.id = UUID()
        let from = MatteStore(cut.id).folder
        if FileManager.default.fileExists(atPath: from.path) { try FileManager.default.copyItem(at: from, to: MatteStore(copy.id).folder) }
        return copy
    }
}

/// Decides which detected subjects belong to the cutout, frame after frame. Works on a small grid, so it costs almost nothing.
///
/// Subjects are detected fresh in every frame. That is what lets a character who starts as a cropped face
/// come back as a whole body: the new outline is used in full, only the *identity* is carried over.
struct SubjectTracker {
    static let side = 96
    struct Grid {
        var labels: [UInt8]              // 0 is background
        var colors: [SIMD3<Float>]
        var ids: Set<UInt8> { Set(labels).subtracting([0]) }
    }

    private(set) var following = false   // false keeps every subject until the user picks one
    private var last: [Bool]?
    private var look: [Float]?

    mutating func choose(_ grid: Grid, strokes: [Cutout.Stroke]) -> Set<UInt8> {
        let marked = select(grid, strokes)
        var chosen: Set<UInt8>
        if let marked {
            chosen = marked
            following = true
            look = nil
        } else if following {
            chosen = grid.ids.filter { matches($0, grid) }
        } else {
            chosen = grid.ids
        }
        remember(chosen, grid)
        return chosen
    }

    /// Taps keep or drop a whole subject. A dragged keep stroke also picks the subject it mostly covers.
    private func select(_ grid: Grid, _ strokes: [Cutout.Stroke]) -> Set<UInt8>? {
        var keep = Set<UInt8>(), drop = Set<UInt8>()
        for s in strokes {
            var hits: [UInt8: Int] = [:]
            for p in s.points { hits[grid.labels[Self.cell(p)], default: 0] += 1 }
            guard let (id, n) = hits.max(by: { $0.value < $1.value }), id != 0, n * 2 >= s.points.count else { continue }
            if s.keep { keep.insert(id) } else if s.isTap { drop.insert(id) }
        }
        if !keep.isEmpty { return keep.subtracting(drop) }
        return drop.isEmpty ? nil : grid.ids.filter { !following || matches($0, grid) }.subtracting(drop)
    }

    static func cell(_ p: Cutout.Point) -> Int {
        func i(_ v: Double) -> Int { min(max(Int(v * Double(side)), 0), side - 1) }
        return i(p.y) * side + i(p.x)
    }

    private func matches(_ id: UInt8, _ grid: Grid) -> Bool {
        let similar = look.map { Self.similarity($0, Self.histogram(id, grid)) } ?? 1
        if let last {
            var both = 0, mine = 0, before = 0
            for i in last.indices {
                let m = grid.labels[i] == id
                if m { mine += 1 }
                if last[i] { before += 1 }
                if m && last[i] { both += 1 }
            }
            if both > 0, Double(both) > 0.35 * Double(min(mine, before)), similar > 0.25 { return true }
        }
        return look != nil && similar > 0.7   // re-entry, or a jump across a cut
    }

    private mutating func remember(_ chosen: Set<UInt8>, _ grid: Grid) {
        guard !chosen.isEmpty else { last = nil; return }   // gone for now; keep the look so it can be found again
        last = grid.labels.map(chosen.contains)
        let now = Self.histogram(chosen, grid)
        look = look.map { old in zip(old, now).map { $0 * 0.9 + $1 * 0.1 } } ?? now
    }

    private static func histogram(_ id: UInt8, _ grid: Grid) -> [Float] { histogram([id], grid) }
    private static func histogram(_ ids: Set<UInt8>, _ grid: Grid) -> [Float] {
        var h = [Float](repeating: 0, count: 64), n: Float = 0
        for i in grid.labels.indices where ids.contains(grid.labels[i]) {
            let c = grid.colors[i]
            func q(_ v: Float) -> Int { min(Int(v * 4), 3) }
            h[q(c.x) * 16 + q(c.y) * 4 + q(c.z)] += 1
            n += 1
        }
        return n > 0 ? h.map { $0 / n } : h
    }
    private static func similarity(_ a: [Float], _ b: [Float]) -> Float { zip(a, b).reduce(0) { $0 + min($1.0, $1.1) } }
}

extension Cutout.Stroke {
    var bounds: CGRect {
        let xs = points.map(\.x), ys = points.map(\.y)
        guard let x = xs.min(), let y = ys.min() else { return .zero }
        return CGRect(x: x, y: y, width: xs.max()! - x, height: ys.max()! - y)
    }
    /// A tap picks a whole subject, everything else paints. Only taps have a single point.
    var isTap: Bool { points.count == 1 }
    /// A tap wobbles by a few points. Seen up close the same wobble covers less of the picture, and short strokes there are meant.
    func settled(zoom: Double) -> Self {
        var s = self
        if let p = points.first, max(bounds.width, bounds.height) < 0.02 / zoom { s.points = [p] }
        return s
    }
}

/// What a detector found in one frame.
struct Detection {
    var labels: CVPixelBuffer                     // 8-bit subject numbers
    var mask: (Set<UInt8>) throws -> CIImage      // soft edge matte for some subjects
}

enum Detector {
    /// Apple's on-device models, run on the Neural Engine when there is one. Nothing leaves the phone.
    static func detect(_ buffer: CVPixelBuffer) throws -> Detection? {
        let handler = VNImageRequestHandler(cvPixelBuffer: buffer)
        let subjects = VNGenerateForegroundInstanceMaskRequest()
        do {
            try handler.perform([subjects])
            guard let found = subjects.results?.first else { return nil }
            return Detection(labels: found.instanceMask) { ids in
                CIImage(cvPixelBuffer: try found.generateScaledMaskForImage(forInstances: IndexSet(ids.map(Int.init)), from: handler), options: [.colorSpace: NSNull()])
            }
        } catch {
            // Devices without the general model still have the people-only one.
            let people = VNGeneratePersonSegmentationRequest()
            people.qualityLevel = .accurate
            people.outputPixelFormat = kCVPixelFormatType_OneComponent8
            try handler.perform([people])
            guard let mask = people.results?.first?.pixelBuffer else { return nil }
            return Detection(labels: mask) { _ in CIImage(cvPixelBuffer: mask, options: [.colorSpace: NSNull()]) }
        }
    }
}

@MainActor @Observable
final class CutoutJob {
    enum State: Equatable { case idle, running, paused(Int), done, failed(String) }
    enum Direction { case forward, backward }

    private(set) var state = State.idle
    private(set) var frame = 0
    private(set) var ready: Set<Int> = []
    private(set) var missed: Set<Int> = []   // frames of this render where no subject was found
    private(set) var perFrame: Double?
    private(set) var layer: UUID?
    private var task: Task<Void, Never>?

    func show(_ layer: Layer) {
        guard state != .running else { return }
        self.layer = layer.id
        ready = layer.cutout.map { MatteStore($0.id).frames } ?? []
        state = .idle
    }

    /// Renders from one frame to the end (or start) of the clip. Frames outside that span are untouched.
    func render(_ layer: Layer, from start: Int, _ direction: Direction, detect: @escaping (CVPixelBuffer) throws -> Detection? = Detector.detect) {
        guard state != .running, let cut = layer.cutout, let name = layer.media else { return }
        self.layer = layer.id
        ready = MatteStore(cut.id).frames
        state = .running
        missed = []
        frame = start
        let first = layer.kind == .image ? 0 : layer.sourceFrame(0)
        let last = layer.kind == .image ? 0 : max(first, layer.sourceFrame(max(layer.duration - 0.001, 0)))
        let began = Date()
        task = Task {
            UIApplication.shared.isIdleTimerDisabled = true   // a phone that locks itself stops the render
            defer { UIApplication.shared.isIdleTimerDisabled = false }
            do {
                let work = CutoutWork(url: Files.media(name), isImage: layer.kind == .image, fps: layer.mediaFPS, turns: layer.mediaTurns, cut: cut, detect: detect)
                var count = 0
                for try await (done, found) in work.run(from: min(max(start, first), last), to: direction == .forward ? last : first) {
                    frame = done
                    ready.insert(done)
                    if !found { missed.insert(done) }
                    count += 1
                    perFrame = Date().timeIntervalSince(began) / Double(count)
                }
                state = Task.isCancelled ? .paused(frame) : .done
            } catch is CancellationError {
                state = .paused(frame)
            } catch {
                state = .failed(error.localizedDescription)
            }
        }
    }

    func pause() { task?.cancel() }
    func finish() async { await task?.value }
}

/// The background part of a render: decode, detect, choose, paint, save.
struct CutoutWork: @unchecked Sendable {
    var url: URL
    var isImage: Bool
    var fps: Double
    var turns: Int
    var cut: Cutout
    var detect: (CVPixelBuffer) throws -> Detection?
    static let width = 1280.0

    func run(from: Int, to: Int) -> AsyncThrowingStream<(Int, Bool), Error> {
        AsyncThrowingStream { out in
            let task = Task.detached(priority: .userInitiated) {
                do { try await work(from, to) { out.yield(($0, $1)) }; out.finish() } catch { out.finish(throwing: error) }
            }
            out.onTermination = { _ in task.cancel() }
        }
    }

    private func work(_ from: Int, _ to: Int, _ done: (Int, Bool) -> Void) async throws {
        let context = Renderer.shared.context, store = MatteStore(cut.id), forward = to >= from
        var tracker = SubjectTracker(), paint: Paint?, before: (frame: Int, colors: [SIMD3<Float>])?, seen = false

        // Start from the nearest correction behind us, so a resumed render still knows who to follow.
        let behind = cut.marks.filter { forward ? $0.frame <= from : $0.frame >= from }
        let anchor = (forward ? behind.max { $0.frame < $1.frame } : behind.min { $0.frame < $1.frame })?.frame ?? from

        func step(_ index: Int, _ image: CIImage) throws {
            try Task.checkCancellation()
            guard let buffer = FlowInterpolator.buffer(image, Self.width, context) else { throw CocoaError(.fileReadCorruptFile) }
            let mark = cut.marks.first { $0.frame == index }
            if let mark { paint = Paint(mark.strokes.filter { !$0.isTap }, buffer) } else { paint?.follow(buffer) }
            let wanted = forward ? index >= from : index <= from
            guard wanted || mark != nil else { return }   // on the way from the correction only the paint is tracked

            let colors = Self.colors(CIImage(cvPixelBuffer: buffer), context)
            // Held frames in animation are common; reuse the matte instead of running the model again.
            if wanted, mark == nil, paint == nil, let before, Self.difference(before.colors, colors) < 0.0015 {
                try store.copy(before.frame, to: index)
            } else {
                let size = CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
                var mask = CIImage(color: .black).cropped(to: size)
                seen = paint != nil
                if let found = try detect(buffer) {
                    let chosen = tracker.choose(.init(labels: Self.labels(found.labels), colors: colors), strokes: mark?.strokes ?? [])
                    if !chosen.isEmpty {
                        seen = true
                        let m = try found.mask(chosen)
                        mask = m.transformed(by: CGAffineTransform(scaleX: size.width / m.extent.width, y: size.height / m.extent.height))
                            .applyingFilter("CIColorMatrix", parameters: ["inputGVector": CIVector(x: 1, y: 0, z: 0, w: 0), "inputBVector": CIVector(x: 1, y: 0, z: 0, w: 0),
                                                                        "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)]).cropped(to: size)
                    }
                }
                if let paint { mask = paint.apply(to: mask) }
                guard wanted else { return }
                try store.save(mask, index, context)
            }
            before = (index, colors)
            done(index, seen)
        }

        if isImage {
            guard let image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else { throw CocoaError(.fileReadCorruptFile) }
            return try step(0, image)
        }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw CocoaError(.fileReadCorruptFile) }
        if forward {
            try read(asset, track, anchor...to, step)
        } else {
            // Video only decodes forwards, so walk back in short runs of small frames.
            var top = anchor
            while top >= to {
                let low = max(top - 11, to)
                var held: [(Int, CIImage)] = []
                try read(asset, track, low...top) { i, image in
                    if let small = FlowInterpolator.buffer(image, Self.width, context) { held.append((i, CIImage(cvPixelBuffer: small))) }
                }
                for (i, image) in held.reversed() { try autoreleasepool { try step(i, image) } }
                top = low - 1
            }
        }
    }

    private func read(_ asset: AVAsset, _ track: AVAssetTrack, _ range: ClosedRange<Int>, _ body: (Int, CIImage) throws -> Void) throws {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        reader.timeRange = CMTimeRange(start: cm(max((Double(range.lowerBound) - 0.5) / fps, 0)), end: cm((Double(range.upperBound) + 0.6) / fps))
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        defer { reader.cancelReading() }
        var last = -1
        while true {
            let more: Bool = try autoreleasepool {
                guard let sample = output.copyNextSampleBuffer() else { return false }
                let i = Int((CMSampleBufferGetPresentationTimeStamp(sample).seconds * fps).rounded())
                if let buffer = CMSampleBufferGetImageBuffer(sample), range.contains(i), i != last {
                    last = i
                    try body(i, CIImage(cvPixelBuffer: buffer).upright(turns))
                }
                return true
            }
            if !more { break }
        }
        if reader.status == .failed { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
    }

    // MARK: Small grids

    static func colors(_ image: CIImage, _ context: CIContext) -> [SIMD3<Float>] {
        let n = SubjectTracker.side, e = image.extent
        var bytes = [UInt8](repeating: 0, count: n * n * 4)
        let small = image.transformed(by: CGAffineTransform(scaleX: Double(n) / e.width, y: Double(n) / e.height), highQualityDownsample: true)
        context.render(small, toBitmap: &bytes, rowBytes: n * 4, bounds: CGRect(x: 0, y: 0, width: n, height: n), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return (0..<n * n).map { (i: Int) -> SIMD3<Float> in
            let r = Float(bytes[i * 4]), g = Float(bytes[i * 4 + 1]), b = Float(bytes[i * 4 + 2])
            return SIMD3<Float>(r, g, b) / 255
        }
    }
    static func difference(_ a: [SIMD3<Float>], _ b: [SIMD3<Float>]) -> Float {
        var sum: Float = 0
        for (x, y) in zip(a, b) {
            let d = x - y
            sum += abs(d.x) + abs(d.y) + abs(d.z)
        }
        return sum / Float(max(a.count, 1) * 3)
    }
    /// Samples subject numbers without smoothing. A soft people mask counts as subject 1.
    static func labels(_ buffer: CVPixelBuffer) -> [UInt8] {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let n = SubjectTracker.side, w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer), row = CVPixelBufferGetBytesPerRow(buffer)
        guard let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) else { return [UInt8](repeating: 0, count: n * n) }
        var out = [UInt8](), soft = false
        out.reserveCapacity(n * n)
        for y in 0..<n { for x in 0..<n {
            let v = base[(y * 2 + 1) * h / (n * 2) * row + (x * 2 + 1) * w / (n * 2)]
            if v > 64 { soft = true }
            out.append(v)
        } }
        return soft ? out.map { $0 > 127 ? 1 : 0 } : out
    }
}

/// Hand-painted corrections that travel with whatever they were painted on.
private final class Paint {
    private struct Patch { var strokes: [Cutout.Stroke]; var home: CGRect; var now: CGRect; var request: VNTrackObjectRequest? }
    private var patches: [Patch]
    private let handler = VNSequenceRequestHandler()

    init?(_ strokes: [Cutout.Stroke], _ buffer: CVPixelBuffer) {
        guard !strokes.isEmpty else { return nil }
        // shortcut: one tracked area for keep and one for remove; track each stroke when paint far apart must move separately
        patches = [true, false].compactMap { keep in
            let group = strokes.filter { $0.keep == keep }
            guard let first = group.first else { return nil }
            let pad = group.map(\.radius).max()!
            let box = group.dropFirst().reduce(first.bounds) { $0.union($1.bounds) }.insetBy(dx: -pad, dy: -pad)
                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard box.width > 0.01, box.height > 0.01 else { return nil }
            return Patch(strokes: group, home: box, now: box, request: VNTrackObjectRequest(detectedObjectObservation: VNDetectedObjectObservation(boundingBox: Self.flip(box))))
        }
        follow(buffer)
        for i in patches.indices { patches[i].now = patches[i].home }
    }

    private static func flip(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: 1 - r.maxY, width: r.width, height: r.height) }

    func follow(_ buffer: CVPixelBuffer) {
        for i in patches.indices {
            guard let request = patches[i].request else { continue }
            try? handler.perform([request], on: buffer)
            guard let seen = request.results?.first as? VNDetectedObjectObservation, seen.confidence > 0.25 else {
                patches[i].request = nil   // lost: stop painting rather than smear it over the wrong place
                continue
            }
            patches[i].now = Self.flip(seen.boundingBox)
            request.inputObservation = seen
        }
    }

    func apply(to mask: CIImage) -> CIImage {
        let size = mask.extent.size, format = UIGraphicsImageRendererFormat()
        format.scale = 1
        var out = mask
        for p in patches where p.request != nil {
            let picture = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
                (p.strokes[0].keep ? UIColor.black : .white).setFill()
                ctx.fill(CGRect(origin: .zero, size: size))
                (p.strokes[0].keep ? UIColor.white : .black).setStroke()
                for s in p.strokes {
                    let line = UIBezierPath()
                    line.lineCapStyle = .round
                    line.lineJoinStyle = .round
                    line.lineWidth = s.radius * 2 * size.width * p.now.width / p.home.width
                    for (i, q) in s.points.enumerated() {
                        let at = CGPoint(x: (p.now.minX + (q.x - p.home.minX) / p.home.width * p.now.width) * size.width,
                                         y: (p.now.minY + (q.y - p.home.minY) / p.home.height * p.now.height) * size.height)
                        i == 0 ? line.move(to: at) : line.addLine(to: at)
                    }
                    line.stroke()
                }
            }
            guard let cg = picture.cgImage else { continue }
            out = CIImage(cgImage: cg).applyingFilter(p.strokes[0].keep ? "CILightenBlendMode" : "CIDarkenBlendMode", parameters: [kCIInputBackgroundImageKey: out])
        }
        return out.cropped(to: mask.extent)
    }
}
