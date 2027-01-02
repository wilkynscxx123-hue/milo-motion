import XCTest
@testable import MiloMotion

final class CutoutTests: XCTestCase {
    private let n = SubjectTracker.side
    /// Paints rectangles (in grid cells) with a subject number and color.
    private func grid(_ boxes: [(UInt8, Range<Int>, Range<Int>, SIMD3<Float>)]) -> SubjectTracker.Grid {
        var g = SubjectTracker.Grid(labels: .init(repeating: 0, count: n * n), colors: .init(repeating: SIMD3(0.1, 0.2, 0.3), count: n * n))
        for (id, xs, ys, c) in boxes { for y in ys { for x in xs { g.labels[y * n + x] = id; g.colors[y * n + x] = c } } }
        return g
    }
    private let red = SIMD3<Float>(0.9, 0.2, 0.2), blue = SIMD3<Float>(0.2, 0.2, 0.9)
    private func tap(_ x: Int, _ y: Int, keep: Bool = true) -> Cutout.Stroke { .init(keep: keep, radius: 0.03, points: [.init(x: (Double(x) + 0.5) / Double(n), y: (Double(y) + 0.5) / Double(n))]) }

    func testCroppedSubjectGrowsLeavesAndComesBack() {
        var t = SubjectTracker()
        // Only a head at the edge, next to someone else.
        XCTAssertEqual(t.choose(grid([(1, 0..<8, 10..<20, red), (2, 60..<80, 10..<80, blue)]), strokes: [tap(4, 15)]), [1])
        // The whole body appears and the detector numbers subjects the other way round.
        XCTAssertEqual(t.choose(grid([(2, 2..<24, 10..<90, red), (1, 58..<78, 10..<80, blue)]), strokes: []), [2])
        // Gone, then back on the other side.
        XCTAssertEqual(t.choose(grid([(1, 58..<78, 10..<80, blue)]), strokes: []), [])
        XCTAssertEqual(t.choose(grid([(1, 20..<40, 10..<80, blue), (2, 70..<94, 5..<90, red)]), strokes: []), [2])
    }

    func testKeepsEveryoneUntilOneIsPickedAndCanDrop() {
        var t = SubjectTracker()
        let two = grid([(1, 5..<20, 10..<80, red), (2, 60..<80, 10..<80, blue)])
        XCTAssertEqual(t.choose(two, strokes: []), [1, 2])
        XCTAssertEqual(t.choose(two, strokes: [tap(70, 40, keep: false)]), [1])
        XCTAssertEqual(t.choose(two, strokes: []), [1])
    }

    /// Stands in for Apple's model: finds the demo subject by color.
    private func detect(_ b: CVPixelBuffer) throws -> Detection? {
        CVPixelBufferLockBaseAddress(b, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        let w = CVPixelBufferGetWidth(b), h = CVPixelBufferGetHeight(b), row = CVPixelBufferGetBytesPerRow(b)
        let p = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt8.self)
        var out: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_OneComponent8, nil, &out)
        CVPixelBufferLockBaseAddress(out!, [])
        defer { CVPixelBufferUnlockBaseAddress(out!, []) }
        let q = CVPixelBufferGetBaseAddress(out!)!.assumingMemoryBound(to: UInt8.self), r = CVPixelBufferGetBytesPerRow(out!)
        for y in 0..<h { for x in 0..<w { q[y * r + x] = p[y * row + x * 4 + 2] > 160 ? 255 : 0 } }
        let mask = CIImage(cvPixelBuffer: out!, options: [.colorSpace: NSNull()])
        return Detection(labels: out!) { _ in mask }
    }

    func testShortStrokesPaintWhenSeenUpClose() {
        let s = Cutout.Stroke(keep: true, radius: 0.01, points: [.init(x: 0.5, y: 0.5), .init(x: 0.51, y: 0.5)])
        XCTAssertTrue(s.settled(zoom: 1).isTap, "a wobble is still a tap")
        XCTAssertFalse(s.settled(zoom: 4).isTap, "four times closer it is a stroke"); XCTAssertEqual(s.settled(zoom: 4).points.count, 2)
    }

    @MainActor func testStopKeepsFramesAndResumeFinishes() async throws {
        let name = try await Demo.clip(frames: 60)
        var l = try await Media.layer(for: name, title: "c")
        l.cutout = Cutout()
        let store = MatteStore(l.cutout!.id), job = CutoutJob()
        var seen = 0
        job.render(l, from: 0, .forward) { [self] b in
            seen += 1
            if seen == 15 { Task { @MainActor in job.pause() } }
            Thread.sleep(forTimeInterval: 0.01)
            return try detect(b)
        }
        await job.finish()
        guard case .paused(let at) = job.state else { return XCTFail("\(job.state)") }
        let kept = store.frames
        XCTAssertGreaterThan(kept.count, 5); XCTAssertLessThan(kept.count, 60)
        XCTAssertEqual(kept, Set(0..<kept.count), "no holes")

        // Correct the frame it stopped on, then carry on from there. Earlier frames must not be touched.
        let first = try Data(contentsOf: store.folder.appending(path: "0.png"))
        l.cutout!.marks = [.init(frame: at, strokes: [.init(keep: false, radius: 0.05, points: [.init(x: 0.05, y: 0.5), .init(x: 0.95, y: 0.5)])])]
        job.render(l, from: at, .forward, detect: detect)
        await job.finish()
        XCTAssertEqual(job.state, .done)
        XCTAssertEqual(store.frames, Set(0..<60))
        XCTAssertEqual(first, try Data(contentsOf: store.folder.appending(path: "0.png")))

        // Backwards over a part.
        for f in 20..<40 { try FileManager.default.removeItem(at: store.folder.appending(path: "\(f).png")) }
        job.render(l, from: 39, .backward, detect: detect)
        await job.finish()
        XCTAssertEqual(store.frames, Set(0..<60))

        // The finished cutout keeps the subject and clears the background.
        l.cutout!.marks = []; l.cutout!.feather = 0
        var p = Project(); p.width = 640; p.height = 360; p.background = RGBA(r: 0, g: 1, b: 0, a: 1); p.layers = [l]
        let size = CGSize(width: 640, height: 360)
        let image = Renderer.shared.render(p, at: 1.9, size: size, frames: .init(current: { _ in Demo.frame(57, size) }), final: true)
        func color(_ x: Int, _ y: Int) -> [UInt8] { var b = [UInt8](repeating: 0, count: 4); Renderer.shared.context.render(image, toBitmap: &b, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)); return b }
        XCTAssertGreaterThan(color(620, 300)[1], 240); XCTAssertLessThan(color(620, 300)[0], 20)
        XCTAssertGreaterThan(color(290, 80)[0], 180)
        store.clear()
    }

    func testAppleModelRunsHere() throws {
        let i = Demo.frame(60, CGSize(width: 640, height: 360))
        let b = try XCTUnwrap(FlowInterpolator.buffer(i, 640, Renderer.shared.context))
        do { print("DETECTOR found: \(try Detector.detect(b) != nil)") } catch { throw XCTSkip("Apple's segmentation needs a real device: \(error.localizedDescription)") }
    }
}
