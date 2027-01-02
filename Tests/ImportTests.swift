import AVFoundation
import CoreImage
import UIKit
import XCTest
@testable import MiloMotion

/// A font no phone has: the app's own one under another name.
func strangeFont(_ name: String) throws -> Data {
    func wide(_ s: String) -> Data { Data(s.utf8.flatMap { [0, $0] }) }
    var ttf = try Data(contentsOf: XCTUnwrap(Bundle.main.url(forResource: "Archivo", withExtension: "ttf")))
    while let r = ttf.range(of: wide("Archivo")) { ttf.replaceSubrange(r, with: wide(name)) }   // names of the same length only
    return ttf
}

/// The files are built here piece by piece, the way the other apps lay them out.
final class ImportTests: XCTestCase {

    // MARK: A small writer for After Effects files

    private indirect enum Piece {
        case data(String, Data), list(String, [Piece]), bare(String, Data)
        var bytes: Data {
            func wrap(_ n: String, _ d: Data) -> Data { Data(n.padding(toLength: 4, withPad: " ", startingAt: 0).utf8) + u32(d.count) + d + Data(count: d.count % 2) }
            switch self {
            case .data(let n, let d): return wrap(n, d)
            case .bare(let n, let d): return wrap("LIST", Data(n.utf8) + d)
            case .list(let n, let kids): return wrap("LIST", Data(n.padding(toLength: 4, withPad: " ", startingAt: 0).utf8) + kids.reduce(Data()) { $0 + $1.bytes })
            }
        }
        var xml: String {
            switch self {
            case .data("Utf8", let d): return "<string>\(String(decoding: d, as: UTF8.self))</string>"
            case .data(let n, let d), .bare(let n, let d): return "<\(n) bdata=\"\(d.map { String(format: "%02x", $0) }.joined())\"/>"
            case .list(let n, let kids): return "<\(n)>\(kids.map(\.xml).joined())</\(n)>"
            }
        }
    }
    private static func u32(_ v: Int) -> Data { Data((0..<4).map { UInt8(truncatingIfNeeded: v >> (24 - $0 * 8)) }) }
    private func u32(_ v: Int) -> Data { Self.u32(v) }
    private func f64(_ v: Double) -> Data { let b = v.bitPattern; return u32(Int(b >> 32)) + u32(Int(b & 0xFFFF_FFFF)) }
    private func f32(_ v: Double) -> Data { u32(Int(Float(v).bitPattern)) }
    private func blank(_ n: Int, _ at: [Int: Data]) -> Data {
        var d = Data(count: n)
        for (i, v) in at { d.replaceSubrange(i..<i + v.count, with: v) }
        return d
    }
    private func named(_ s: String, _ n: Int) -> Data { blank(n, [0: Data(s.utf8)]) }
    private func text(_ s: String) -> Piece { .data("Utf8", Data(s.utf8)) }

    private func group(_ items: [(String, Piece)]) -> Piece {
        .list("tdgp", [.data("tdsb", u32(1))] + items.flatMap { [.data("tdmn", named($0.0, 40)), $0.1] } + [.data("tdmn", named("ADBE Group End", 40))])
    }
    /// A property: one value, or keys as (seconds, values, hold).
    private func value(_ v: [Double], _ keys: [(Double, [Double], Bool)] = [], expression: String? = nil) -> Piece {
        let n = v.count
        var kids: [Piece] = [.data("tdsb", u32(1)), .data("tdb4", blank(124, [2: Data([0, UInt8(n)]), 12: u32(600)])), .data("cdat", v.reduce(Data()) { $0 + f64($1) })]
        if let expression { kids.append(text(expression)) }
        if !keys.isEmpty {
            let size = 8 + n * 40
            let body = keys.reduce(Data()) { d, k in
                let kind: UInt8 = k.2 ? 3 : 1
                return d + blank(size, [0: u32(Int(k.0 * 600)), 4: Data([kind, kind]), 8: k.1.reduce(Data()) { $0 + f64($1) }])
            }
            kids.append(.list("list", [.data("lhd3", blank(52, [8: u32(keys.count), 16: u32(size)])), .data("ldat", body)]))
        }
        return .list("tdbs", kids)
    }
    private func layer(_ id: Int, _ name: String, source: Int = 0, kind: UInt8 = 0, start: Double = 0, length: Double = 4, flags: [UInt8] = [0, 0, 1], parent: Int = 0, matte: (UInt8, Int) = (0, 0), _ props: [(String, Piece)]) -> Piece {
        let d = blank(164, [0: u32(id), 8: u32(1), 0x6C: u32(1), 0x0C: u32(Int(start * 600)), 0x10: u32(600), 0x14: u32(0), 0x18: u32(600), 0x1C: u32(Int(length * 600)), 0x20: u32(600), 0x25: Data(flags),
                            0x28: u32(source), 0x63: Data([2]), 0x6B: Data([matte.0]), 0x83: Data([kind]), 0x84: u32(parent), 0xA0: u32(matte.1)])
        return .list("Layr", [.data("ldta", d), text(name), group(props)])
    }
    private func comp(_ id: Int, _ name: String, _ w: Int, _ h: Int, _ layers: [Piece]) -> Piece {
        .list("Item", [.data("idta", blank(64, [0: Data([0, 4]), 16: u32(id)])), text(name),
                       .data("cdta", blank(204, [8: u32(600), 0x2C: u32(2400), 0x30: u32(600), 0x8C: Data([UInt8(w >> 8), UInt8(w & 255), UInt8(h >> 8), UInt8(h & 255)]), 0x9C: u32(30 << 16)]))] + layers)
    }
    private func footage(_ id: Int, _ name: String, _ w: Int, _ h: Int, seconds: Int = 0, color: [Double]? = nil) -> Piece {
        let d = blank(200, [0x1E: u32(w), 0x22: u32(h), 0x26: u32(seconds), 0x2A: u32(1), 0x3A: u32(30 << 16)])
        var pin: [Piece] = [.data("sspc", d)]
        if let c = color { pin.append(.data("opti", blank(300, [0: Data("Soli".utf8), 0x0E: f32(c[0]), 0x12: f32(c[1]), 0x16: f32(c[2]), 0x1A: Data(name.utf8)]))) }
        return .list("Item", [.data("idta", blank(64, [0: Data([0, 7]), 16: u32(id)])), text(color == nil ? name : ""), .list("Pin", pin)])
    }
    private func transform(_ items: [(String, Piece)]) -> (String, Piece) { ("ADBE Transform Group", group(items)) }
    private func effect(_ match: String, _ items: [(String, Piece)]) -> Piece { .list("sspc", [.data("fnam", Data()), group(items)]) }

    private func file(_ data: Data, _ name: String) throws -> ImportFile {
        let url = URL.temporaryDirectory.appending(path: name)
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try ImportFile(url)
    }
    private func project(_ items: [Piece]) -> Data {
        let body = Data("Egg!".utf8) + Piece.list("Fold", items).bytes
        return Data("RIFX".utf8) + u32(body.count) + body
    }

    /// Red, green and blue at a place on the canvas.
    private func color(_ p: Project, _ x: Int, _ y: Int, at t: Double = 1) -> [Int] {
        let size = CGSize(width: p.width, height: p.height), image = Renderer.shared.render(p, at: t, size: size, frames: Renderer.Frames(current: { _ in nil }), final: true)
        var b = [UInt8](repeating: 0, count: 4)
        Renderer.shared.context.render(image, toBitmap: &b, rowBytes: 4, bounds: CGRect(x: x, y: p.height - 1 - y, width: 1, height: 1), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return b.prefix(3).map(Int.init)
    }
    private func isRed(_ c: [Int]) -> Bool { c[0] > 200 && c[1] < 60 && c[2] < 60 }

    // MARK: After Effects

    private func scene() -> [Piece] {
        let words = "/0 << /1 << /0 [ << /0 << /0 << /0 (HelveticaNeue-Bold) >> >> >> ] >> >> /1 << /1 [ << /0 << /0 (HELLO\r) /5 << /0 [ << /0 << /0 << /5 << /0 2 >> >> >> >> ] >> /6 << /0 [ << /0 << /0 << /6 << /0 0 /1 120 /53 << /0 << /1 [ 1 0 1 0 ] >> >> >> >> >> >> ] >> >> >> ] >>"
        let document: Piece = .list("btds", [.list("tdbs", []), .bare("btdk", Data(words.utf8))])
        let inner = comp(2, "Inner", 1920, 1080, [layer(21, "Inside", source: 10, [transform([("ADBE Position", value([1440, 810, 0]))])])])
        let main = comp(1, "Main", 1920, 1080, [
            layer(1, "Title", kind: 3, [("ADBE Text Properties", group([("ADBE Text Document", document)])), transform([("ADBE Position", value([960, 540, 0]))])]),
            layer(2, "Cam", kind: 2, []),
            layer(3, "Square", source: 10, [
                transform([("ADBE Anchor Point", value([100, 100, 0])), ("ADBE Position", value([480, 270, 0])), ("ADBE Opacity", value([0], [(0, [0], false), (1, [1], false), (2, [1], true), (3, [0.25], false)]))]),
                ("ADBE Effect Parade", group([("ADBE Gaussian Blur 2", effect("ADBE Gaussian Blur 2", [("ADBE Gaussian Blur 2-0001", value([20]))])), ("ADBE Strange", effect("ADBE Strange", []))]))]),
            layer(4, "Nested", source: 2, [transform([("ADBE Position", value([960, 540, 0]))])]),
            layer(5, "Clip", source: 11, flags: [0, 0, 3], [transform([("ADBE Scale", value([0.5, 0.5, 1]))])]),
        ])
        return [footage(10, "Red", 200, 200, color: [1, 0, 0]), footage(11, "holiday.mp4", 1920, 1080, seconds: 8), inner, main]
    }

    func testAfterEffectsProjectLandsInTheRightPlace() throws {
        let f = try file(project(scene()), "fixture.aep")
        XCTAssertEqual(f.app, "After Effects")
        XCTAssertEqual(f.scenes.map(\.name), ["Main", "Inner"], "the composition nothing else uses comes first")
        let r = try f.build(0), p = r.project
        XCTAssertEqual([p.width, p.height, p.fps], [1920, 1080, 30])
        XCTAssertEqual(p.duration, 4, accuracy: 0.01)
        XCTAssertEqual(p.layers.map(\.name), ["Clip", "Nested", "Inside", "Square", "Title"], "bottom first")
        guard p.layers.count == 5 else { return }
        XCTAssertEqual(p.layers.map(\.kind), [.video, .group, .shape, .shape, .text])
        XCTAssertEqual(r.missing, ["holiday.mp4": [p.layers[0].id]])

        let square = p.layers[3]
        XCTAssertEqual(square[.x].value, -480, accuracy: 0.01)
        XCTAssertEqual(square[.y].value, -270, accuracy: 0.01)
        XCTAssertEqual(square[.opacity].at(0.5), 50, accuracy: 0.1)
        XCTAssertEqual(square[.opacity].at(2.9), 100, accuracy: 0.1, "a hold key does not move")
        XCTAssertEqual(square[.opacity].at(3), 25, accuracy: 0.1)
        XCTAssertEqual(square.effects.map(\.type), ["Gaussian Blur"])
        XCTAssertEqual(square.effects[0].params["Radius"]?.value ?? 0, 10, accuracy: 0.01)
        XCTAssertEqual(r.notes.left.map(\.text).sorted(), ["Cameras", "Effect “Strange”"])

        let title = p.layers[4]
        XCTAssertEqual(title.text, "HELLO")
        XCTAssertEqual(title.font, "HelveticaNeue-Bold")
        XCTAssertEqual(title.size, 120, accuracy: 0.01)
        XCTAssertEqual([title.color.r, title.color.g, title.color.b], [0, 1, 0])

        XCTAssertTrue(isRed(color(p, 480, 270)), "\(color(p, 480, 270))")
        XCTAssertTrue(isRed(color(p, 1440, 810)), "the inner composition's square: \(color(p, 1440, 810))")
        XCTAssertFalse(isRed(color(p, 1600, 300)))
    }

    func testAfterEffectsXMLGivesTheSameProject() throws {
        let xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><AfterEffectsProject><Fold>\(scene().map(\.xml).joined())</Fold></AfterEffectsProject>"
        let a = try file(project(scene()), "a.aep").build(0).project, b = try file(Data(xml.utf8), "b.aepx").build(0).project
        XCTAssertEqual(a.layers.map(\.name), b.layers.map(\.name))
        XCTAssertEqual(a.layers.map(\.props), b.layers.map(\.props))
    }

    /// A closed path through the points, without curves.
    private func outline(_ points: [[Double]]) -> Piece {
        let n = points.count
        let d = (0..<n).reduce(Data()) { d, i in
            let a = points[i], b = points[(i + 1) % n]
            return d + [a, a, b].reduce(Data()) { $0 + f32($1[0]) + f32($1[1]) }
        }
        let head = Data([0, 0, 0, 1]) + [0, 0, 1, 1].reduce(Data()) { $0 + f32($1) }
        return .list("om-s", [value([0]), .list("omks", [.list("shap", [.data("shph", head), .list("list", [.data("lhd3", blank(52, [8: u32(n * 3), 16: u32(8)])), .data("ldat", d)])])])])
    }

    func testTrackMattesAndMasksCut() throws {
        func comps(_ kind: UInt8) -> [Piece] {
            [footage(10, "Red", 1920, 1080, color: [1, 0, 0]), footage(11, "White", 400, 400, color: [1, 1, 1]),
             comp(1, "Main", 1920, 1080, [layer(2, "Window", source: 11, flags: [0, 0, 0], [transform([("ADBE Position", value([960, 540, 0]))])]),
                                          layer(1, "Wall", source: 10, matte: (kind, 2), [transform([("ADBE Position", value([960, 540, 0]))])])])]
        }
        let keep = try file(project(comps(1)), "m.aep").build(0).project
        XCTAssertTrue(isRed(color(keep, 960, 540))); XCTAssertFalse(isRed(color(keep, 300, 540)))
        let cut = try file(project(comps(2)), "m.aep").build(0).project
        XCTAssertFalse(isRed(color(cut, 960, 540))); XCTAssertTrue(isRed(color(cut, 300, 540)))
        let luma = try file(project(comps(3)), "m.aep").build(0).project
        XCTAssertTrue(isRed(color(luma, 960, 540))); XCTAssertFalse(isRed(color(luma, 300, 540)))

        // The left half only, then everything but the left half.
        for (mode, left) in [(1, true), (2, false)] {
            let atom = group([("ADBE Mask Shape", outline([[0, 0], [0.5, 0], [0.5, 1], [0, 1]]))])
            let parade: Piece = .list("tdgp", [.data("tdsb", u32(1)), .data("tdmn", named("ADBE Mask Atom", 40)), .data("mkif", blank(48, [4: u32(mode)])), atom])
            let p = try file(project([footage(10, "Red", 1920, 1080, color: [1, 0, 0]), comp(1, "Main", 1920, 1080, [layer(1, "Wall", source: 10, [("ADBE Mask Parade", parade), transform([("ADBE Position", value([960, 540, 0]))])])])]), "k.aep").build(0).project
            XCTAssertEqual(isRed(color(p, 400, 540)), left, "mode \(mode)")
            XCTAssertEqual(isRed(color(p, 1500, 540)), !left, "mode \(mode)")
        }
    }

    func testShapeLayersParentsAndExpressions() throws {
        let rect: Piece = group([("ADBE Vector Rect Size", value([300, 100])), ("ADBE Vector Rect Position", value([0, 0]))])
        let fill: Piece = group([("ADBE Vector Fill Color", value([255, 255, 0, 0]))])
        let shape: Piece = group([("ADBE Vector Group", group([("ADBE Vectors Group", group([("ADBE Vector Shape - Rect", rect), ("ADBE Vector Graphic - Fill", fill)])),
                                                              ("ADBE Vector Transform Group", group([("ADBE Vector Position", value([200, 0]))]))]))])
        let p = try file(project([comp(1, "Main", 1920, 1080, [
            layer(1, "Bar", kind: 4, parent: 2, [("ADBE Root Vectors Group", shape), transform([("ADBE Position", value([50, 50, 0]))])]),
            layer(2, "Guide", flags: [0, 0x80, 1], [transform([("ADBE Anchor Point", value([50, 50, 0])), ("ADBE Position", value([600, 400, 0], expression: "wiggle(3, 40)")), ("ADBE Rotate Z", value([0], [(0, [0], false), (1, [90], false)], expression: "loopOut(\"offset\")"))])]),
        ])]), "s.aep").build(0).project
        let bar = try XCTUnwrap(p.layers.first { $0.name == "Bar" }), guide = try XCTUnwrap(p.layers.first { $0.name == "Guide" })
        XCTAssertEqual(bar.parent, guide.id)
        XCTAssertEqual(guide.effects.first?.type, "Shake")
        XCTAssertEqual(guide[.rotation].at(3), 270, accuracy: 1)
        // At the start the bar sits 200 to the right of the null, whose middle is at 600, 400.
        var still = p
        for i in still.layers.indices { still.layers[i].effects = [] }
        XCTAssertTrue(isRed(color(still, 800, 400, at: 0)), "\(color(still, 800, 400, at: 0))")
        XCTAssertTrue(isRed(color(still, 920, 400, at: 0)))
        XCTAssertFalse(isRed(color(still, 620, 400, at: 0)))
    }

    func testAfterEffectsPresetBecomesALook() throws {
        func path(_ names: [String]) -> Piece { .list("tdsp", names.flatMap { [.list("tdsi", [.data("tdix", u32(-1)), .data("tdmn", named($0, 40))])] }) }
        let kids: [Piece] = [.data("beso", blank(56, [12: u32(600), 24: Data([7, 128, 4, 56]), 28: Data([7, 128, 4, 56])])),
                             path(["ADBE Effect Parade", "ADBE Gaussian Blur 2"]), path(["ADBE Transform Group", "ADBE Scale"]), path(["ADBE End of path sentinel"]),
                             effect("ADBE Gaussian Blur 2", [("ADBE Gaussian Blur 2-0001", value([0], [(5, [40], false), (6, [0], false)]))]), value([1, 1, 1], [(5, [0, 0, 1], false), (6, [1, 1, 1], false)])]
        let body = Data("FaFX".utf8) + Piece.data("head", Data(count: 16)).bytes + Piece.list("besc", kids).bytes
        let r = try file(Data("RIFX".utf8) + u32(body.count) + body, "Pop in.ffx").build(0)
        XCTAssertTrue(r.presetOnly)
        let look = try XCTUnwrap(r.looks.first)
        XCTAssertEqual(look.name, "Pop in")
        XCTAssertEqual(look.effects.map(\.type), ["Gaussian Blur"])
        let scale = try XCTUnwrap(look.props[Prop.scale.rawValue])
        XCTAssertEqual(scale.keys.map(\.time), [0, 1], "keys start with the clip they are put on")
        XCTAssertEqual(scale.keys.map(\.value), [0, 100])
        XCTAssertEqual(look.effects[0].params["Radius"]?.keys.map(\.value), [20, 0])
    }

    // MARK: Alight Motion

    func testAlightMotionSceneLandsInTheRightPlace() throws {
        let f = try file(Data(Demo.alight.utf8), "scene.xml"), r = try f.build(0), p = r.project
        XCTAssertEqual(f.app, "Alight Motion")
        XCTAssertEqual(p.name, "Neon intro")
        XCTAssertEqual([p.width, p.height, p.fps], [1080, 1920, 30])
        XCTAssertEqual(p.layers.map(\.name), ["Holiday", "Square", "Words"])
        let square = p.layers[1]
        XCTAssertEqual(square[.x].at(0), -270, accuracy: 0.01)
        XCTAssertEqual(square[.x].at(2), 270, accuracy: 0.01)
        XCTAssertEqual(square.effects.map(\.type), ["Oscillate"])
        XCTAssertEqual(r.missing.keys.sorted(), ["holiday.mp4"])
        XCTAssertEqual(r.notes.left.map(\.text), ["Effect “strangefilter”"])
        XCTAssertEqual(r.looks.map(\.name), ["Neon intro"], "only the square moves, so there is one preset")
        var still = p
        for i in still.layers.indices { still.layers[i].effects = [] }
        XCTAssertTrue(isRed(color(still, 270, 480, at: 0)), "\(color(still, 270, 480, at: 0))")
        XCTAssertFalse(isRed(color(still, 810, 480, at: 0)))
    }

    /// What a real Maki Motion project turned out to hold: boxes for text, layers attached to scaled text, brightness keys, clip volume.
    func testMakiMotionProject() throws {
        func scene(_ key: String) -> String { """
            <scene title="Maki" width="3840" height="2160" fps="60" totalTime="2000" bgcolor="#ff000000" am="app.makimotion">
              <audio id="9" startTime="0" endTime="2000" src="amproj:media/song.mp3"><gain value="0.5" /></audio>
              <embedScene id="1" label="Inner" startTime="0" endTime="2000" parent="2">
                <transform><location value="-100,0,0" /><scale value="0.125,0.125" /></transform>
                <scene width="2160" height="2160" totalTime="2000">
                  <shape id="4" label="Red" s=".rect" startTime="0" endTime="2000" fillType="color"><transform><location value="1480,1080,0" /></transform>
                    <fillColor value="#ffff0000" /><property name="size" type="vec2" value="200,200" /></shape>
                  <shape id="5" label="Matte" s=".rect" startTime="0" endTime="2000" fillType="color" blending="mask"><transform><location value="1480,1080,0" /></transform>
                    <fillColor value="\(key)" /><property name="size" type="vec2" value="100,100" />
                    <effect id="maki.lumakey"><property name="threshold" type="float" value="0.416667" /><property name="softness" type="float" value="0.166667" /></effect></shape>
                </scene>
              </embedScene>
              <text id="2" label="Title" startTime="0" endTime="2000" fillType="color" size="18" font="imported?name=Custom.ttf" wrapWidth="512" align="left" parent="3">
                <transform><location value="100,50,0" /><scale value="4,4" /></transform><fillColor value="#ffffffff" /><content>HHHH</content>
                <effect id="user.toji-motion.3d-tilt" name="3D Tilt"><property name="tiltX" type="float" value="0" /><property name="tiltY" type="float" value="0" /></effect>
                <effect id="user.someone.odd" name="Odd One" />
              </text>
              <nullobj id="3" label="Null" startTime="0" endTime="2000"><transform><location value="1920,1080,0" /><scale value="2,2" /></transform></nullobj>
            </scene>
            """ }
        let ttf = try Data(contentsOf: XCTUnwrap(Bundle.main.url(forResource: "Archivo", withExtension: "ttf")))
        let f = try file(zip([("project.xml", Data(scene("#ffffffff").utf8)), ("fonts/1_Custom.ttf", ttf)]), "real.makiproj")
        XCTAssertEqual(f.app, "Maki Motion")
        let r = try f.build(0), p = r.project, title = try XCTUnwrap(p.layers.first { $0.name == "Title" })
        XCTAssertTrue(title.font.contains("Archivo"), title.font)
        XCTAssertEqual(r.notes.left.map(\.text), ["Effect “Odd One”"])
        XCTAssertEqual(p.layers.first { $0.kind == .audio }?[.volume].value, 50)
        XCTAssertEqual(r.missing.keys.sorted(), ["media/song.mp3"])
        // The title starts at the left side of its box: 2120 - 256 * 8 = 72.
        func lit(_ xs: StrideTo<Int>) -> Bool { xs.contains { x in color(p, x, 1180)[1] > 120 } }
        XCTAssertFalse(lit(stride(from: 0, to: 60, by: 6)))
        XCTAssertTrue(lit(stride(from: 72, to: 260, by: 6)))
        XCTAssertFalse(lit(stride(from: 1900, to: 2400, by: 12)), "not in the middle of the box")
        // Attached to the title, which is attached to the null: 2120 - 100 * 8 + 400 = 1720.
        XCTAssertTrue(isRed(color(p, 1720, 1180)), "\(color(p, 1720, 1180))")
        XCTAssertFalse(isRed(color(p, 1860, 1180)), "outside the matte")
        let dark = try file(Data(scene("#ff202020").utf8), "dark.xml").build(0).project
        XCTAssertFalse(isRed(color(dark, 1720, 1180)), "a dark matte hides everything")
    }

    /// The numbers are a real project's: a clip that fills the screen, attached to a stretched and turned title.
    func testAFullScreenClipStaysFullScreenOnAStretchedParent() throws {
        let p = try file(Data("""
            <scene title="Maki" width="3840" height="2160" fps="60" totalTime="2000" am="app.makimotion">
              <shape id="1" label="copy_724692A4-F165-4E37-8088-B53A6B4AF117.mov" s=".rect" startTime="0" endTime="2000" fillType="color" parent="2"><transform><scale value="0.999999,1.000002" /></transform>
                <fillColor value="#ffff0000" /><property name="size" type="vec2" value="1080,605.5" /></shape>
              <nullobj id="2" label="Middle" startTime="0" endTime="2000" parent="3"><transform><location value="-78.650406,-15.722955,0" /><scale value="0.318817,0.196603" /><rotation value="3.627495" /></transform></nullobj>
              <nullobj id="3" label="Title" startTime="0" endTime="2000" parent="4"><transform><location value="251.260376,64.204468,0" /><scale value="3.136599,5.086381" /><rotation value="-3.627495" /></transform></nullobj>
              <nullobj id="4" label="Null" startTime="0" endTime="2000"><transform><location value="1920,1080,0" /><scale value="1.777776,1.777776" /></transform></nullobj>
            </scene>
            """.utf8), "full.xml").build(0).project
        let clip = try XCTUnwrap(p.layers.first { $0.kind == .shape }), m = Renderer.matrix(clip, 1, p)
        XCTAssertEqual(clip.name, "Shape")
        XCTAssertEqual(m.b, 0, accuracy: 0.001); XCTAssertEqual(m.c, 0, accuracy: 0.001)
        XCTAssertEqual(m.tx, 0, accuracy: 0.5); XCTAssertEqual(m.ty, 0, accuracy: 0.5)
        XCTAssertEqual(clip.outline.width * m.a, 1920, accuracy: 1)
        XCTAssertEqual(clip.outline.height * m.d, 1076.4, accuracy: 1)
        XCTAssertTrue(isRed(color(p, 20, 1080))); XCTAssertTrue(isRed(color(p, 3820, 40)))
    }

    func testAFontInsideAProjectIsInstalled() throws {
        let ttf = try strangeFont("Brchivo")
        let xml = """
            <scene title="Maki" width="1920" height="1080" fps="60" totalTime="2000" am="app.makimotion">
              <text id="2" label="Title" startTime="0" endTime="2000" fillType="color" size="18" font="imported?name=AmaticSC_Bold.ttf"><content>HELLO</content></text>
            </scene>
            """
        let title = try XCTUnwrap(file(zip([("project.xml", Data(xml.utf8)), ("fonts/1_AmaticSC_Bold.ttf", ttf)]), "font.makiproj").build(0).project.layers.first)
        XCTAssertTrue(title.font.hasPrefix("Brchivo"), title.font)
        XCTAssertEqual(UIFont(name: title.font, size: 20)?.fontName.hasPrefix("Brchivo"), true)
    }

    /// The colours in the four corners of a frame that is decoded and drawn the way the editor does it.
    private func corners(_ p: Project, at t: Double) async throws -> [[Int]] {
        let line = try await Timeline.build(p), g = AVAssetImageGenerator(asset: line.composition)
        g.videoComposition = line.video(p, height: 360, final: true)
        g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
        let frame = try await g.image(at: CMTime(seconds: t, preferredTimescale: 600)).image, image = CIImage(cgImage: frame), e = image.extent
        let shot = XCTAttachment(image: UIImage(cgImage: frame)); shot.name = "imported clip"; shot.lifetime = .keepAlways; add(shot)
        return [(6.0, 6.0), (e.width - 7, 6.0), (6.0, e.height - 7), (e.width - 7, e.height - 7)].map { x, y in
            var b = [UInt8](repeating: 0, count: 4)
            Renderer.shared.context.render(image, toBitmap: &b, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
            return b.prefix(3).map(Int.init)
        }
    }
    private func straightAndFull(_ clip: Layer, _ p: Project, file: StaticString = #filePath, line: UInt = #line) throws {
        let m = Renderer.matrix(clip, 0.1, p), box = try XCTUnwrap(clip.box)
        XCTAssertEqual(m.b, 0, accuracy: 0.002, file: file, line: line); XCTAssertEqual(m.c, 0, accuracy: 0.002, file: file, line: line)
        XCTAssertEqual(box.width * m.a, 1920, accuracy: 2, file: file, line: line); XCTAssertEqual(box.height * m.d, 1076.4, accuracy: 2, file: file, line: line)
        XCTAssertEqual(m.tx, 0, accuracy: 1, file: file, line: line); XCTAssertEqual(m.ty, 0, accuracy: 1, file: file, line: line)
    }

    /// A clip that follows a group, which follows a stretched and turned title, which follows a null that grows.
    func testARealVideoFollowingATitleFillsTheScreen() async throws {
        let name = "copy_11111111-2222-3333-4444-555555555555.mov", stored = try await Demo.clip(frames: 60)
        let media = "fillType=\"media\" mediaFillMode=\"fill\" fillVideo=\"amproj:media/1_\(name)\" s=\".rect\"", size = "<property name=\"size\" type=\"vec2\" value=\"1080,605.5\" />"
        let xml = """
            <scene title="Maki" width="3840" height="2160" fps="60" totalTime="2000" bgcolor="#ff000000" am="app.makimotion">
              <shape id="1" label="\(name)" startTime="0" endTime="1000" \(media) parent="2"><transform><scale value="0.999999,1.000002" /></transform>\(size)</shape>
              <embedScene id="2" label="Inner" startTime="0" endTime="1000" parent="3">
                <transform><location value="-78.650406,-15.722955,0" /><opacity value="0" /><scale value="0.318817,0.196603" /><rotation value="3.627495" /></transform>
                <scene width="2160" height="2160" totalTime="1000"><shape id="9" label="\(name)" startTime="0" endTime="1000" \(media)><transform><location value="1080,1080,0" /></transform>\(size)</shape></scene>
              </embedScene>
              <text id="3" startTime="0" endTime="1000" fillType="color" size="18" font="Helvetica" wrapWidth="512" align="left" parent="4">
                <transform><location value="251.260376,64.204468,0" /><opacity value="0" /><scale value="3.136599,5.086381" /><rotation value="-3.627495" /></transform><content>HELLO TO ALL OF YOU</content></text>
              <nullobj id="4" label="Null" startTime="500" endTime="1000"><transform><location value="1920,1080,0" /><scale><kf t="0" v="1.777776,1.777776" /><kf t="1" v="2.224951,2.224951" /></scale></transform></nullobj>
              <shape id="5" label="\(name)" startTime="1000" endTime="2000" \(media)><transform><location value="1920,1080,0" /><scale value="1.777776,1.777776" /></transform>\(size)</shape>
            </scene>
            """
        let inside = try file(zip([("project.xml", Data(xml.utf8)), ("media/1_\(name)", Data(contentsOf: Files.media(stored)))]), "real.makiproj")
        var r = try inside.build(0)
        await inside.unpack(&r)
        XCTAssertTrue(r.missing.isEmpty)
        let p = r.project, clips = p.layers.filter { $0.kind == .video && $0.group == nil }
        XCTAssertEqual(clips.count, 2)
        for c in clips { XCTAssertEqual(c.name, "Video") }
        try straightAndFull(XCTUnwrap(clips.first { $0.start == 0 }), p)
        for t in [0.1, 1.3] { for c in try await corners(p, at: t) { XCTAssertGreaterThan(c[2], 50, "the clip reaches every corner at \(t)") } }
        XCTAssertNil(p.repaired(), "a new import needs no repair")
    }

    /// What 1.5 saved: half the size, and the stretch of the title passed on to the clip.
    @MainActor func testAnOldImportIsPutRightWhenOpened() async throws {
        func rig(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ turn: Double) -> Layer {
            var l = Layer(name: "Rig", kind: .null); l.duration = 2
            l[.x] = Animated(x); l[.y] = Animated(y); l[.width] = Animated(w); l[.height] = Animated(h); l[.rotation] = Animated(turn)
            return l
        }
        var clip = try await Media.layer(for: Demo.clip(frames: 60), title: "copy_11111111-2222-3333-4444-555555555555.mov")
        var near = rig(-39.3252, -7.8615, 31.8817, 19.6603, 3.6275), title = rig(125.6302, 32.1022, 313.6599, 508.6381, -3.6275)
        let null = rig(0, 0, 177.7776, 177.7776, 0)
        clip.box = Box(width: 540, height: 302.75); clip.size = 270
        clip.parent = near.id; near.parent = title.id; title.parent = null.id
        var mine = clip; mine.id = UUID(); mine.box = nil; mine.parent = nil; mine.hidden = true   // added by hand later
        var p = Project(); p.width = 3840; p.height = 2160; p.background = RGBA(r: 0, g: 0, b: 0, a: 1); p.layers = [clip, near, title, null, mine]
        let before = try await corners(p, at: 0.1)
        for c in before { XCTAssertLessThan(c[2], 20, "it was too small") }

        let m = EditorModel(p, library: Library(folder: URL.temporaryDirectory.appending(path: UUID().uuidString), spare: URL.temporaryDirectory.appending(path: UUID().uuidString)))
        m.repairImport()
        try straightAndFull(XCTUnwrap(m.project[clip.id]), m.project)
        for c in try await corners(m.project, at: 0.1) { XCTAssertGreaterThan(c[2], 50, "the clip reaches every corner") }
        XCTAssertEqual(m.project[mine.id], mine)
        let once = m.project
        m.repairImport()
        XCTAssertEqual(m.project, once, "it is never done twice")
        m.undo()
        XCTAssertEqual(m.project.layers, p.layers)
        m.close()
    }

    @MainActor func testOwnFontsAreKeptAndCanBeDeleted() throws {
        let store = Presets.shared, was = (store.fonts, store.recentFonts, store.favoriteFonts)
        defer { (store.fonts, store.recentFonts, store.favoriteFonts) = was }
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString), library = Library(folder: dir, spare: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: dir) }
        let picked = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: picked, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: picked) }
        func pick(_ name: String, _ data: Data) throws -> URL { let u = picked.appending(path: name); try data.write(to: u); return u }
        let one = try pick("one.ttf", strangeFont("Drchivo"))
        let pack = try pick("pack.zip", zip([("__MACOSX/._b.ttf", Data([1])), ("Pack/readme.txt", Data("Hi".utf8)), ("Pack/B.TTF", strangeFont("Erchivo"))]))
        var p = Project(); let title = Layer(name: "Title", kind: .text); p.layers = [title]
        let model = EditorModel(p, library: library); model.selection = title.id
        let first = Set(Typeface.own.map(\.font))

        model.importFonts([try pick("no.ttf", Data("not a font".utf8))])
        XCTAssertEqual(model.layer?.font, title.font, "a broken file changes nothing"); XCTAssertEqual(Set(Typeface.own.map(\.font)), first)
        model.importFonts([one, pack])
        let new = Typeface.own.filter { !first.contains($0.font) }
        XCTAssertEqual(new.count, 2); let a = try XCTUnwrap(new.first { $0.name.contains("Drchivo") }), b = try XCTUnwrap(new.first { $0.name.contains("Erchivo") })
        XCTAssertEqual(model.layer?.font, a.font); XCTAssertTrue(Set(store.fonts).isSuperset(of: [a.font, b.font]))
        XCTAssertFalse(Typeface.phone.contains { $0.name.contains("rchivo") && $0.name != "Archivo" }, "own fonts are listed once")

        model.removeFont(a.font); XCTAssertTrue(Typeface.own.contains(a), "a title uses it")
        model.removeFont(b.font); XCTAssertFalse(Typeface.own.contains(b)); XCTAssertFalse(store.fonts.contains(b.font))
        model.use(font: title.font); model.saveNow()
        model.removeFont(a.font); XCTAssertFalse(Typeface.own.contains(a))
    }

    @MainActor func testFontListsFromOlderVersionsStayReadable() throws {
        let old = try JSONDecoder().decode(Presets.Kept.self, from: Data(#"{"looks":[],"curves":[],"workspaces":[],"recent":[],"favorites":["Shake"]}"#.utf8))
        let disk = try XCTUnwrap(UserDefaults(suiteName: "t.fonts")); disk.removePersistentDomain(forName: "t.fonts"); defer { disk.removePersistentDomain(forName: "t.fonts") }
        let p = Presets(disk); p.fonts = ["Mine"]
        p.take(old, "1"); XCTAssertEqual(p.fonts, ["Mine"]); XCTAssertEqual(p.favorites, ["Shake"]); XCTAssertEqual(Presets(disk).fonts, ["Mine"])
        for k in Typeface.kinds { XCTAssertTrue(Typeface.phone.contains { $0.kind == k }, k) }
    }

    /// Alight Motion shares a project as a zip with its clips inside.
    private func zip(_ files: [(String, Data)]) throws -> Data {
        func le(_ v: Int, _ n: Int) -> Data { Data((0..<n).map { UInt8(truncatingIfNeeded: v >> ($0 * 8)) }) }
        var out = Data(), list = Data()
        for (i, f) in files.enumerated() {
            let packed = i == 0 ? try (f.1 as NSData).compressed(using: .zlib) as Data : f.1, name = Data(f.0.utf8)
            let info = le(20, 2) + le(0, 2) + le(i == 0 ? 8 : 0, 2) + le(0, 8) + le(packed.count, 4) + le(f.1.count, 4) + le(name.count, 2)
            list += le(0x0201_4b50, 4) + le(20, 2) + info + le(0, 2) + le(0, 10) + le(out.count, 4) + name
            out += le(0x0403_4b50, 4) + info + le(0, 2) + name + packed
        }
        return out + list + le(0x0605_4b50, 4) + le(0, 4) + le(files.count, 2) + le(files.count, 2) + le(list.count, 4) + le(out.count, 4) + le(0, 2)
    }

    func testClipsInsideASharedProjectComeAlongAndOthersCanBeFound() async throws {
        let picture = CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64))
        let png = try XCTUnwrap(Renderer.shared.context.pngRepresentation(of: picture, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!))
        let xml = Demo.alight.replacingOccurrences(of: "amproj:holiday.mp4", with: "amproj:photo.png")
        let inside = try file(zip([("project.xml", Data(xml.utf8)), ("media/photo.png", png)]), "shared.amproj")
        var r = try inside.build(0)
        await inside.unpack(&r)
        XCTAssertTrue(r.missing.isEmpty)
        XCTAssertEqual(r.project.layers[0].kind, .image)
        let stored = try XCTUnwrap(r.project.layers[0].media)
        XCTAssertTrue(FileManager.default.fileExists(atPath: Files.media(stored).path))

        var other = try file(Data(xml.utf8), "scene.xml").build(0)
        let wrong = URL.temporaryDirectory.appending(path: "notes.txt"), right = URL.temporaryDirectory.appending(path: "Photo.PNG")
        try Data("no".utf8).write(to: wrong); try png.write(to: right)
        let none = await other.find([wrong, wrong])
        XCTAssertEqual(none, 0)
        let one = await other.find([right])
        XCTAssertEqual(one, 1)
        XCTAssertEqual(other.project.layers[0].media, stored)
        XCTAssertEqual(other.project.layers[0].duration, r.project.layers[0].duration, accuracy: 0.001)
    }

    // MARK: Strangers

    func testDamagedFilesNeverCrash() throws {
        let good = project(scene()), packed = try zip([("project.xml", Data(Demo.alight.utf8))])
        var random = SystemRandomNumberGenerator()
        for source in [good, packed, Data(Demo.alight.utf8)] {
            for round in 0..<60 {
                var d = source
                if round % 3 == 0 { d = d.prefix(Int.random(in: 0..<d.count, using: &random)) + Data() }
                else { for _ in 0..<(round % 3 * 12) { d[Int.random(in: 4..<d.count, using: &random)] = UInt8.random(in: 0...255, using: &random) } }
                guard let f = try? file(d, "broken") else { continue }
                for i in f.scenes.indices.prefix(2) {
                    guard let p = try? f.build(i).project else { continue }
                    XCTAssertNoThrow(try JSONEncoder().encode(p))
                    _ = Renderer.shared.render(p, at: 0.5, size: CGSize(width: 64, height: 36), frames: Renderer.Frames(current: { _ in nil }), final: false)
                }
            }
        }
        for junk in [Data(), Data("hello".utf8), Data("<html/>".utf8), Data("RIFX".utf8), Data("PK".utf8)] { XCTAssertThrowsError(try file(junk, "junk.aep")) }
    }

    func testImportedProjectsSurviveSaving() throws {
        let p = try file(project(scene()), "a.aep").build(0).project
        let again = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        XCTAssertEqual(again, p)
    }
}
