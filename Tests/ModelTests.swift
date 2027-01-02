import XCTest
@testable import MiloMotion

final class ModelTests: XCTestCase {
    private func video(_ start: Double = 0, _ duration: Double = 4) -> Layer {
        var l = Layer(name: "v", kind: .video)
        l.start = start; l.duration = duration; l.mediaDuration = 10; l.media = "x.mov"
        return l
    }

    func testEasing() {
        for (_, e) in Ease.presets { XCTAssertEqual(e(0), 0, accuracy: 1e-6); XCTAssertEqual(e(1), 1, accuracy: 1e-6) }
        for t in stride(from: 0.0, through: 1, by: 0.1) { XCTAssertEqual(Ease.linear(t), t, accuracy: 1e-6) }
        XCTAssertEqual(Ease.smooth(0.5), 0.5, accuracy: 1e-6)
        XCTAssertGreaterThan((1..<20).map { Ease.overshoot(Double($0) / 20) }.max()!, 1)
        XCTAssertEqual(Ease.step(0.99), 0)
    }

    func testKeys() {
        var a = Animated(5)
        a.set(7, at: 1, tolerance: 0.01); XCTAssertEqual(a.value, 7); XCTAssertTrue(a.keys.isEmpty)
        a.toggleKey(at: 0, tolerance: 0.01)
        a.set(17, at: 2, tolerance: 0.01)
        XCTAssertEqual(a.keys.count, 2)
        XCTAssertEqual(a.at(1), 12, accuracy: 1e-6)
        a.toggleKey(at: 2, tolerance: 0.01); a.toggleKey(at: 0, tolerance: 0.01)
        XCTAssertEqual(a.at(9), 7)
    }

    func testSplitKeepsMotionAndMedia() {
        var p = Project(), l = video()
        l[.x] = Animated(0, keys: [Key(time: 0, value: 0), Key(time: 4, value: 100, ease: .velocity)])
        l[.speed] = Animated(1, keys: [Key(time: 0, value: 0.5), Key(time: 4, value: 2)])
        p.layers = [l]
        let r = p.split(l.id, at: 1.5)!
        let left = p[l.id]!, right = p[r]!
        XCTAssertEqual(left.end, right.start, accuracy: 1e-9)
        XCTAssertEqual(right.end, 4, accuracy: 1e-9)
        for t in [1.6, 2.4, 3.9] {
            XCTAssertEqual(right[.x].at(t - right.start), l[.x].at(t), accuracy: 1e-9)
            XCTAssertEqual(right.sourceTime(t - right.start), l.sourceTime(t), accuracy: 0.01)
        }
        XCTAssertNil(p.split(l.id, at: 9))
    }

    func testSpeedNeverRunsPastTheMedia() {
        var p = Project()
        let l = video(0, 4)
        p.layers = [l]
        p.setSpeed(l.id, 0.5); XCTAssertEqual(p[l.id]!.duration, 8, accuracy: 1e-9)
        p.setSpeed(l.id, 2); XCTAssertEqual(p[l.id]!.duration, 2, accuracy: 1e-9)
        p.trimEnd(l.id, to: 100); XCTAssertEqual(p[l.id]!.duration, 5, accuracy: 1e-6)
        p.trimStart(l.id, to: -5); XCTAssertGreaterThanOrEqual(p[l.id]!.trim, 0); XCTAssertGreaterThanOrEqual(p[l.id]!.start, 0)
    }

    func testGroupsMoveAndCopyTogether() {
        var p = Project()
        let a = video(0), b = video(2)
        p.layers = [a, b]
        let g = p.group([a.id, b.id])!
        p.move(g, to: 3)
        XCTAssertEqual(p[a.id]!.start, 3); XCTAssertEqual(p[b.id]!.start, 5)
        let n = p.paste(p.copy(g), at: 10)!
        XCTAssertEqual(p.layers.count, 6); XCTAssertEqual(p.layers.filter { $0.group == n }.count, 2)
        p.remove(g); XCTAssertEqual(p.layers.count, 3)
        p.ungroup(n); XCTAssertEqual(p.layers.count, 2); XCTAssertTrue(p.layers.allSatisfy { $0.group == nil })
    }

    func testACopyThatWasCutShortIsReplaced() throws {
        let clip = URL.temporaryDirectory.appending(path: "whole.mov"); try Data((0..<5000).map { UInt8($0 % 251) }).write(to: clip)
        let name = try Files.importMedia(clip); defer { try? FileManager.default.removeItem(at: Files.media(name)) }
        try Data([1, 2, 3]).write(to: Files.media(name))
        XCTAssertEqual(try Files.importMedia(clip), name)
        XCTAssertEqual(try Data(contentsOf: Files.media(name)), try Data(contentsOf: clip))
        let folder = Files.media(name).deletingLastPathComponent()
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: folder.path).contains { $0.hasSuffix(".part") })
    }

    func testEffectsGoToEveryOtherUnlockedClip() {
        var p = Project(), from = video(), own = video(1), kept = video(2)
        from.addEffect(EffectSpec.named("Lens")!.make()); own.addEffect(EffectSpec.named("Shake")!.make()); kept.locked = true
        p.layers = [from, own, kept, Layer(name: "Title", kind: .text)]
        XCTAssertEqual(p.addEffects(Look(name: "", effects: from.effects, wires: from.wires), toClipsExcept: from.id), 1)
        XCTAssertEqual(p.layers.map(\.effects.count), [1, 2, 0, 0], "its own effect stays, and the new one comes after it")
        XCTAssertEqual(p[own.id]!.chain?.count, 2); XCTAssertNotEqual(p[own.id]!.effects.last!.id, from.effects[0].id)
    }

    func testDuplicatesLandRightAboveInTheSameGroup() {
        var p = Project()
        let low = video(0), mid = video(2), high = video(1)
        p.layers = [low, mid, high]
        let one = p.duplicate(low.id, p.copy(low.id))!
        XCTAssertEqual(p.layers.map(\.id), [low.id, one, mid.id, high.id]); XCTAssertEqual(p[one]!.start, 0)
        let g = p.group([mid.id])!
        let inner = p.duplicate(mid.id, p.copy(mid.id))!
        XCTAssertEqual(p[inner]!.group, g, "a copy of a member stays a member")
        // Moved into the group from above, so the group is not the last of its own layers.
        p[high.id]?.group = g
        let both = p.duplicate(g, p.copy(g))!
        XCTAssertEqual(p[both]!.kind, .group); XCTAssertNil(p[both]!.group)
        XCTAssertEqual(p.layers.filter { $0.group == both }.map(\.start), [2, 2, 1]); XCTAssertEqual(p.layers.filter { $0.group == g }.count, 3)
        XCTAssertEqual(p.layers.first { $0.group == both }.map { l in p.layers.firstIndex { $0.id == l.id }! }, 6)
    }

    func testLanesNeverOverlapAndKeepDrawingOrder() {
        var p = Project()
        p.layers = [video(0, 4), video(4, 4), video(2, 4), video(9, 1), video(0, 10)]
        let lanes = p.lanes()
        XCTAssertEqual(lanes.flatMap { $0 }.count, 5)
        for lane in lanes {
            let s = lane.map { p[$0]! }.sorted { $0.start < $1.start }
            for (a, b) in zip(s, s.dropFirst()) { XCTAssertLessThanOrEqual(a.end, b.start + 1e-6) }
        }
        let row = Dictionary(uniqueKeysWithValues: lanes.enumerated().flatMap { i, l in l.map { ($0, i) } })
        for i in p.layers.indices { for j in p.layers.indices where j > i {
            let a = p.layers[i], b = p.layers[j]
            if a.start < b.end - 1e-6, b.start < a.end - 1e-6 { XCTAssertLessThan(row[a.id]!, row[b.id]!) }
        } }
    }

    func testGraphAndListStayInStep() {
        var l = Layer(name: "l", kind: .shape)
        let a = Effect(type: "Lens"), b = Effect(type: "Wave"), c = Effect(type: "Mix")
        l.addEffect(a); l.addEffect(b)
        XCTAssertEqual(l.chain, [a.id, b.id])
        l.moveEffect(b.id, by: -1); XCTAssertEqual(l.chain, [b.id, a.id])
        l.addEffect(c)
        XCTAssertTrue(l.connect(Wire.source, to: c.id, port: 1))
        XCTAssertNil(l.chain)
        XCTAssertFalse(l.connect(c.id, to: b.id, port: 0), "loops are refused")
        l.removeEffect(c.id); XCTAssertEqual(l.chain, [b.id, a.id])
        l.removeEffect(b.id); l.removeEffect(a.id)
        XCTAssertEqual(l.chain, []); XCTAssertEqual(l.wires, [Wire(from: Wire.source, to: Wire.output)])
    }

    @MainActor func testSwitchingWorkspacesChangesNothingElse() throws {
        var p = Project(), l = video()
        l[.x] = Animated(0, keys: [Key(time: 0, value: 1), Key(time: 1, value: 2, ease: .velocity)])
        l.addEffect(EffectSpec.named("Lens")!.make()); l.addEffect(EffectSpec.named("Mix")!.make())
        l.connect(Wire.source, to: l.effects[1].id, port: 1)
        p.layers = [l]
        let m = EditorModel(p, library: Library(folder: try temp(), spare: try temp()))
        for mode in Workspace.Mode.allCases + Workspace.Mode.allCases.reversed() {
            m.setLayout(.preset(mode))
            let saved = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(m.project))
            XCTAssertEqual(saved.layers, p.layers); XCTAssertEqual(saved.layout.mode, mode)
        }
        XCTAssertTrue(m.undoStack.isEmpty)
        m.close()
    }

    @MainActor func testOneDragIsOneUndoStepHoweverLongTheFingerRests() async throws {
        var p = Project(); let l = video(); p.layers = [l]
        let m = EditorModel(p, library: Library(folder: try temp(), spare: try temp()))
        func move(_ to: Double) { m.edit("drag") { $0.move(l.id, to: to) } }
        move(1); Finger.down = true; move(2)   // the first change can come before the drag is known
        try await Task.sleep(for: .seconds(1.1)); move(3); Finger.down = false
        XCTAssertEqual(m.undoStack.count, 1)
        try await Task.sleep(for: .seconds(1.1)); Finger.down = true; move(4); Finger.down = false
        XCTAssertEqual(m.undoStack.count, 2, "the next drag is a step of its own")
        m.undo(); XCTAssertEqual(m.project[l.id]?.start, 3); m.undo(); XCTAssertEqual(m.project[l.id]?.start, 0)
        m.close()
    }

    /// What the buttons of Layer Stack do.
    @MainActor func testLayerStackButtons() throws {
        var p = Project()
        let layers = ["A", "B", "C"].map { n in var l = Layer(name: n, kind: .shape); l.start = 1; l.duration = 2; return l }
        var inner = Layer(name: "In A", kind: .shape); inner.group = layers[0].id
        var song = Layer(name: "Song", kind: .audio); song.duration = 4; song[.volume] = Animated(60)
        p.layers = [layers[0], inner, layers[1], layers[2], song]
        let m = EditorModel(p, library: Library(folder: try temp(), spare: try temp()))
        func order() -> [String] { m.project.layers.map(\.name) }
        XCTAssertEqual(m.restack(layers[0].id, by: 2), 2); XCTAssertEqual(order().filter { $0 != "In A" }, ["B", "C", "A", "Song"], "passes its neighbours, not what lies in its own group")
        XCTAssertEqual(m.restack(layers[0].id, by: 5), 1, "says how far it got"); XCTAssertEqual(order().last, "A")
        m.selection = layers[1].id
        m.scrub(2); m.trim(start: true); XCTAssertEqual(m.layer?.start, 2); XCTAssertEqual(m.layer?.end, 3)
        m.trim(start: false); XCTAssertEqual(m.layer?.end, 3, "nothing is cut at the very edge"); XCTAssertNotNil(m.message)
        m.scrub(2.5); m.trim(start: false); XCTAssertEqual(try XCTUnwrap(m.layer).end, 2.5, accuracy: 1e-9)
        m.goToEdge(start: true); XCTAssertEqual(m.time, 2); m.goToEdge(start: true); XCTAssertEqual(m.time, 0, "the second tap goes on to the start of the project")
        m.goToEdge(start: false); XCTAssertEqual(m.time, 2.5 - m.project.frame, accuracy: 1e-9); m.goToEdge(start: false); XCTAssertEqual(m.time, 4 - m.project.frame, accuracy: 1e-9)
        m.selection = song.id; XCTAssertFalse(m.muted); m.toggleMute(); XCTAssertTrue(m.muted); m.toggleMute(); XCTAssertEqual(m.layer?[.volume].value, 60, "as loud as before")
        m.close()
    }

    func testEveryShapeFillsItsBox() {
        let box = CGRect(x: 0, y: 0, width: 100, height: 100)
        for s in ShapeKind.allCases {
            let b = s.path(in: box).bounds
            XCTAssertTrue(box.insetBy(dx: -1, dy: -1).contains(b), "\(s) reaches beyond \(b)"); XCTAssertGreaterThan(min(b.width, b.height), 60, "\(s)")
        }
    }

    /// A clip that is still being added when the project closes finishes later, in an editor nobody sees.
    @MainActor func testClosedEditorNeverUndoesNewerWork() throws {
        let lib = Library(folder: try temp(), spare: try temp())
        var p = Project(); p.layers = [video()]
        try lib.create(p)
        func open() -> EditorModel { EditorModel(lib.projects.first { $0.id == p.id }!, library: lib) }
        func names() -> [String]? { lib.projects.first { $0.id == p.id }?.layers.map(\.name) }

        let first = open()
        first.close()
        first.edit { $0.layers[0].name = "late" }; first.saveNow()
        XCTAssertEqual(names(), ["late"], "nothing else changed, so the work is kept")

        let second = open()
        second.edit { $0.layers[0].name = "newer" }; second.close()
        first.edit { $0.layers[0].name = "stale" }; first.saveNow()
        XCTAssertEqual(names(), ["newer"])

        lib.delete(p.id)
        second.edit { $0.layers[0].name = "ghost" }; second.saveNow()
        XCTAssertNil(names(), "a deleted project stays deleted")
    }

    @MainActor func testStorageLimitHoldsAndNothingIsLost() throws {
        let lib = Library(folder: try temp(), spare: try temp())
        func project(_ bytes: Int) -> Project { var p = Project(), l = Layer(name: "t", kind: .text); l.text = String(repeating: "a", count: bytes); p.layers = [l]; return p }
        var a = project(300_000)
        let b = project(150_000)
        try lib.create(a); try lib.create(b)
        XCTAssertThrowsError(try lib.create(project(100_000)))
        XCTAssertLessThanOrEqual(lib.used, Library.limit)
        a.layers[0].text += String(repeating: "b", count: 150_000)
        XCTAssertThrowsError(try lib.save(a))
        XCTAssertLessThanOrEqual(lib.used, Library.limit)
        XCTAssertEqual(lib.projects.first { $0.id == a.id }?.layers, a.layers, "the edit survives over the limit")
        XCTAssertTrue(lib.unsaved.contains(a.id))
        lib.delete(b.id)
        XCTAssertTrue(lib.unsaved.isEmpty, "it is stored properly once there is room")
        lib.inDrive = [a.id]
        XCTAssertEqual(lib.used, 0)
    }

    func testSoundProjectsAreReadUnchangedAndDamagedOnesAreMended() throws {
        var a = Layer(name: "Clip", kind: .video), b = Layer(name: "Title", kind: .text), g = Layer(name: "Group", kind: .group)
        a.media = "x.mov"; a.mediaDuration = 9; a.trim = 0.5
        a[.speed] = Animated(1, keys: [Key(time: 0, value: 0.5), Key(time: 2, value: 3, ease: .overshoot)])
        for n in ["Mirror Tile", "Color Adjust"] { a.addEffect(EffectSpec.named(n)!.make()) }
        a.cutout = Cutout(marks: [.init(frame: 3, strokes: [.init(keep: true, radius: 0.02, points: [.init(x: 0.5, y: 0.5)])])])
        b.parent = a.id; b.group = g.id; g.duration = 4
        var p = Project(); p.layers = [a, b, g]; p.beats = [0.5, 1]
        let data = try JSONEncoder().encode(p)
        XCTAssertEqual(try Project.read(data), try JSONDecoder().decode(Project.self, from: data))

        // Every number in the file, one at a time, set to something the editor could never write.
        func exercise(_ p: Project) {
            XCTAssertTrue(p.duration.isFinite && p.frame.isFinite && p.canvas.width.isFinite && p.canvas.width > 0)
            _ = p.lanes(); _ = p.snap(1, within: 0.1, ignoring: nil)
            for l in p.layers { _ = l.sourceFrame(2); _ = l.segments(until: 5); _ = l.chain; _ = Renderer.matrix(l, 1, p) }
        }
        var tried = 0
        func broken(_ node: Any, _ put: (Any) -> Any) {
            if let d = node as? [String: Any] { for (k, v) in d { broken(v) { var c = d; c[k] = $0; return put(c) } } }
            else if let list = node as? [Any] { for (i, v) in list.enumerated() { broken(v) { var c = list; c[i] = $0; return put(c) } } }
            else if node is NSNumber {
                for bad in [0, -1, 1e18, -1e18, 1e300] {
                    guard let d = try? JSONSerialization.data(withJSONObject: put(bad)), let p = try? Project.read(d) else { continue }
                    exercise(p); tried += 1
                }
            }
        }
        broken(try JSONSerialization.jsonObject(with: data)) { $0 }
        XCTAssertGreaterThan(tried, 200)

        // Loops and copies of the same id.
        var q = p
        q.layers[0].parent = b.id; q.layers[2].group = g.id
        q.layers[0].wires.append(Wire(from: a.effects[1].id, to: a.effects[0].id, port: 1))
        q.layers.append(q.layers[1])
        q.layers[0].cutout!.marks[0].strokes[0].points = []
        q.mend(); exercise(q)
        XCTAssertEqual(q.layers.count, 3)
        XCTAssertNil(q[g.id]!.group)
        XCTAssertFalse(q.layers[0].parent != nil && q.layers[1].parent != nil, "one of the two lets go")
        XCTAssertEqual(q.layers[0].chain, a.effects.map(\.id))
        XCTAssertEqual(q.layers[0].cutout?.marks.count, 0)
    }

    func testFileNamesFromProjectNames() {
        XCTAssertEqual(Files.title("My edit"), "My edit")
        XCTAssertEqual(Files.title("a/b:c"), "a-b-c")
        XCTAssertEqual(Files.title("..."), "Milo Motion")
        XCTAssertEqual(Files.title(""), "Milo Motion")
        let long = Files.title(String(repeating: "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}", count: 90))
        XCTAssertFalse(long.isEmpty); XCTAssertLessThanOrEqual(long.utf8.count, 120)
    }

    func testBeatsAndCaptions() {
        var m = Beats.Meter()
        for i in 0..<Int(22050 * 4) {
            let t = Double(i) / 22050, since = t.truncatingRemainder(dividingBy: 0.5)
            m.add(Float(sin(t * 2 * .pi * 70) * exp(-since * 18)))
        }
        let beats = m.beats(rate: 22050)
        XCTAssertGreaterThanOrEqual(beats.count, 6)
        for b in beats { XCTAssertEqual((b / 0.5).rounded() * 0.5, b, accuracy: 0.06) }
        let words = (0..<8).map { Captions.Line(text: "w\($0)", start: Double($0) * 0.3, end: Double($0) * 0.3 + 0.25) }
        XCTAssertEqual(Captions.group(words).map(\.text), ["w0 w1 w2 w3 w4", "w5 w6 w7"])
        // A clip cut in the middle of a line keeps the words it still plays.
        var l = video(); l.start = 10; l.trim = 0.55; l.duration = 1
        let lines = Captions.lines(words, in: l)
        let used = Captions.used(by: l)!
        XCTAssertEqual(used.lowerBound, 0.05, accuracy: 0.001); XCTAssertEqual(used.upperBound, 2.05, accuracy: 0.001)
        XCTAssertEqual(lines.map(\.text), ["w2 w3 w4"]); XCTAssertEqual(lines[0].start, 10.05, accuracy: 0.001)
    }
}

func temp() throws -> URL {
    let u = URL.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}
