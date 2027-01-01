import CoreGraphics
import Foundation
import UIKit

/// Builds Milo layers from an After Effects project or preset.
struct AfterEffects {
    struct Comp {
        var id: Int, name: String, size: CGSize, fps: Double, length: Double, color: RGBA, blur: Bool
        var layers: [Chunk]
    }
    private struct Footage { var name: String; var size: CGSize; var length: Double; var fps: Double; var color: RGBA?; var sound: Bool }

    /// Compositions, the likeliest main one first.
    private(set) var comps: [Comp] = []
    private var footage: [Int: Footage] = [:]
    private let preset: [(path: [String], node: Chunk)]
    private var presetSize = CGSize(width: 1920, height: 1080)
    var isPreset: Bool { !preset.isEmpty }

    init(form: String, root: Chunk) throws {
        guard form != "FaFX" else {
            guard let list = root.first("besc") else { throw ImportProblem.damaged }
            let paths = list.all("tdsp").map { $0.all("tdsi").map { $0.first("tdmn")?.body.text() ?? "" } }
            let bodies = list.kids.filter { !["beso", "tdsp", "tdsn", "tdsb"].contains($0.name) }
            preset = Array(zip(paths.filter { $0.last != "ADBE End of path sentinel" }, bodies)).map { (path: $0.0, node: $0.1) }
            if let b = list.first("beso")?.body, b.u16(24) >= 16, b.u16(26) >= 16 { presetSize = CGSize(width: b.u16(24), height: b.u16(26)) }
            guard !preset.isEmpty else { throw ImportProblem.empty }
            return
        }
        guard form == "Egg!", let fold = root.first("Fold") else { throw ImportProblem.unknown }
        preset = []
        read(fold, 0)
        guard !comps.isEmpty else { throw ImportProblem.empty }
        let used = Set(comps.flatMap { c in c.layers.map { Item($0).source }.filter { $0 != c.id } })
        comps.sort { a, b in
            let x = used.contains(a.id), y = used.contains(b.id)
            return x != y ? !x : a.layers.count != b.layers.count ? a.layers.count > b.layers.count : a.id < b.id
        }
    }

    private mutating func read(_ folder: Chunk, _ depth: Int) {
        guard depth < 100 else { return }
        for c in folder.kids {
            if c.name == "Sfdr" { read(c, depth + 1) }
            guard c.name == "Item", let head = c.first("idta")?.body else { continue }
            let id = head.u32(16), name = c.first("Utf8").map { $0.body.text() } ?? ""
            switch head.u16(0) {
            case 1: read(c, depth + 1)
            case 4:
                guard let d = c.first("cdta")?.body else { continue }
                let base = Double(max(d.u32(8), 1)), long = d.u32(0x30) > 0 ? Double(d.u32(0x2C)) / Double(d.u32(0x30)) : Double(d.u32(0x2C)) / base
                comps.append(Comp(id: id, name: name.isEmpty ? "Composition" : name, size: CGSize(width: min(max(d.u16(0x8C), 4), 30_000), height: min(max(d.u16(0x8E), 4), 30_000)),
                                  fps: Double(d.u32(0x9C)) / 65_536, length: long.clamped(0.04, 21_600),
                                  color: RGBA(r: Double(d[0x34]) / 255, g: Double(d[0x35]) / 255, b: Double(d[0x36]) / 255, a: 1), blur: d.u32(0x88) & 8 != 0, layers: c.all("Layr")))
            case 7: footage[id] = clip(c, name)
            default: break
            }
        }
    }

    private func clip(_ item: Chunk, _ name: String) -> Footage? {
        guard let pin = item.first("Pin"), let d = pin.all("sspc").first(where: { $0.body.count > 0x40 })?.body else { return nil }
        var f = Footage(name: name, size: CGSize(width: d.u32(0x1E), height: d.u32(0x22)), length: d.u32(0x2A) > 0 ? Double(d.u32(0x26)) / Double(d.u32(0x2A)) : 0,
                        fps: Double(d.u32(0x3A)) / 65_536, color: nil, sound: d.u16(0x64) > 0)
        if f.size.width > 30_000 || f.size.height > 30_000 { f.size = .zero }
        let info = pin.first("opti")?.body
        if let info, info.text(0, 4) == "Soli" {
            f.color = RGBA(r: info.f32(0x0E).clamped(0, 1), g: info.f32(0x12).clamped(0, 1), b: info.f32(0x16).clamped(0, 1), a: 1)
            if name.isEmpty { f.name = info.text(0x1A, 256) }
        } else if name.isEmpty, let place = pin.first("Als2") {
            var path = place.first("path")?.body.text() ?? ""
            if let j = place.first("alas")?.body.raw, let o = try? JSONSerialization.jsonObject(with: j) as? [String: Any] { path = o["fullpath"] as? String ?? path }
            f.name = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        }
        return f
    }

    // MARK: Building

    func project(_ comp: Comp) throws -> Imported {
        let w = Double(comp.size.width).clamped(16, 8192), h = Double(comp.size.height).clamped(16, 8192)
        var p = Project()
        p.name = comp.name
        p.width = Int(w); p.height = Int(h)
        p.fps = Int(comp.fps.rounded().clamped(1, 240))
        p.background = comp.color
        let run = Run(ae: self, unit: 1080 / min(w, h), canvas: p.canvas)
        run.comp(comp, Scope(to: comp.length, unit: 1080 / min(w, h)))
        guard !run.b.layers.isEmpty else { throw ImportProblem.empty }
        return run.b.finish(p, looksNamed: comp.name)
    }

    func look(named name: String) throws -> Imported {
        let unit = 1080 / Double(min(presetSize.width, presetSize.height)), canvas = CGSize(width: presetSize.width * unit, height: presetSize.height * unit)
        let run = Run(ae: self, unit: unit, canvas: canvas)
        var l = Layer(name: name, kind: .shape)
        l.shape = .rectangle
        l.box = Box(width: canvas.width, height: canvas.height)
        l.size = max(canvas.width, canvas.height) / 2
        var place = Run.Place(unit: unit, clock: Clock(), own: CGPoint(x: -canvas.width / 2, y: -canvas.height / 2), from: CGPoint(x: -canvas.width / 2, y: -canvas.height / 2), box: canvas, outer: unit, flat: false)
        var moves: [String: Chunk] = [:]
        for item in preset {
            switch item.path.first ?? "" {
            case "ADBE Transform Group": if item.path.count == 2 { moves[item.path[1]] = item.node }
            case "ADBE Effect Parade": if let n = item.path.last { run.effect(n, item.node, &l, place) }
            case "ADBE Text Properties": run.b.notes.drop("Text animators")
            case "ADBE Mask Parade": run.b.notes.drop("Masks")
            default: run.b.notes.drop("“\((item.path.last ?? "").replacingOccurrences(of: "ADBE ", with: ""))”")
            }
        }
        place.flat = true
        run.transform(moves, &l, place)
        // Keys keep the time they had in the project the preset was saved from, so the first one moves to the start.
        let times = l.keyTimes
        if let first = times.first { l.shiftKeys(by: -first) }
        l.duration = ((times.last ?? 0) - (times.first ?? 0) + 1).clamped(3, 600)
        guard !l.effects.isEmpty || !times.isEmpty || !run.b.notes.left.isEmpty else { throw ImportProblem.empty }
        run.b.add(l, Scope(to: 21_600, unit: unit))
        var p = Project()
        p.name = name
        p.width = Int(presetSize.width); p.height = Int(presetSize.height)
        var out = run.b.finish(p, looksNamed: name)
        out.presetOnly = true
        return out
    }

    /// The fixed part of a layer.
    struct Item {
        let node: Chunk, d: Bytes
        init(_ c: Chunk) { node = c; d = c.first("ldta")?.body ?? Bytes(Data()) }
        private func part(_ a: Int, _ b: Int) -> Double { Double(d.s32(a)) / Double(max(d.u32(b), 1)) }
        var id: Int { d.u32(0) }
        var stretch: Double { let s = part(8, 0x6C); return abs(s) < 0.001 || d.u32(0x6C) == 0 ? 1 : s }
        var start: Double { part(0x0C, 0x10) }
        var begin: Double { part(0x14, 0x18) }
        var end: Double { part(0x1C, 0x20) }
        var source: Int { d.u32(0x28) }
        var parent: Int { d.u32(0x84) }
        var kind: Int { d[0x83] }
        var blend: Int { d[0x63] }
        var matte: Int { d[0x6B] }
        var matteLayer: Int { d.count >= 164 ? d.u32(0xA0) : 0 }
        var guide: Bool { d[0x25] & 2 != 0 }
        var adjusts: Bool { d[0x26] & 2 != 0 }
        var threeD: Bool { d[0x26] & 4 != 0 }
        var solo: Bool { d[0x26] & 8 != 0 }
        var null: Bool { d[0x26] & 0x80 != 0 && !adjusts }
        var visible: Bool { d[0x27] & 1 != 0 }
        var sound: Bool { d[0x27] & 2 != 0 }
        var blur: Bool { d[0x27] & 8 != 0 }
        var name: String { node.first("Utf8")?.body.text() ?? "" }
        var root: Chunk? { node.first("tdgp") }
    }

    final class Run {
        let ae: AfterEffects, b = Building(), unit: Double, canvas: CGSize
        private let comps: [Int: Comp]

        init(ae: AfterEffects, unit: Double, canvas: CGSize) {
            self.ae = ae; self.unit = unit; self.canvas = canvas
            comps = Dictionary(ae.comps.map { ($0.id, $0) }) { a, _ in a }
        }

        /// What is needed to turn a layer's numbers into Milo's.
        struct Place {
            var unit: Double
            var clock: Clock
            var own: CGPoint     // where the layer's 0,0 is, seen from the middle Milo draws around
            var from: CGPoint    // the same for whatever it is placed in: the canvas or its parent
            var box: CGSize      // the layer's size in units, for points given as a part of it
            var outer: Double    // units for one pixel of whatever it is placed in
            var middle = CGPoint.zero   // the middle of the composition from its corner, in units
            var flat: Bool       // leave out position and pivot unless they are stored
        }

        private struct Cast { var items: [Item]; var ids: [Int: UUID]; var own: [Int: CGPoint]; var soloed: Bool }

        func comp(_ c: Comp, _ s: Scope) {
            let items = c.layers.prefix(2000).map { Item($0) }
            var cast = Cast(items: items, ids: [:], own: [:], soloed: items.contains { $0.solo })
            for i in items {
                cast.ids[i.id] = UUID()
                cast.own[i.id] = origin(i, c, s.unit)
            }
            // After Effects lists the top layer first.
            for k in items.indices.reversed() {
                let i = items[k]
                if i.matte != 0, !i.adjusts, let m = i.matteLayer != 0 ? items.firstIndex(where: { $0.id == i.matteLayer }) : k > 0 ? k - 1 : nil, m != k {
                    var box = Layer(name: i.name.isEmpty ? "Matte" : i.name + " with matte", kind: .group)
                    var (from, to) = span(i, s)
                    // Without its matte the picture is not shown, unless the matte cuts a hole.
                    if i.matte % 2 == 1 { let other = span(items[m], s); from = max(from, other.0); to = min(to, other.1) }
                    guard to - from > 0.001 else { continue }
                    box.start = from; box.duration = to - from
                    box.blend = blend(i.blend)
                    box.hidden = !i.visible || i.guide || (cast.soloed && !i.solo)
                    b.add(box, s)
                    var inner = s
                    inner.group = box.id
                    layer(i, c, inner, cast, .normal)
                    layer(items[m], c, inner, cast, i.matte <= 2 ? (i.matte == 2 ? .maskOut : .mask) : .luma, flip: i.matte == 4)
                } else {
                    if i.matte != 0, i.adjusts { b.notes.drop("Track mattes on adjustment layers") }
                    layer(i, c, s, cast, nil)
                }
            }
        }

        private func span(_ i: Item, _ s: Scope) -> (Double, Double) {
            let a = i.start + i.begin * i.stretch, z = i.start + i.end * i.stretch
            return (s.zero + min(a, z) * s.pace, s.zero + max(a, z) * s.pace)
        }

        private func origin(_ i: Item, _ c: Comp, _ unit: Double) -> CGPoint {
            var size = CGSize.zero
            if i.kind == 0 { size = ae.footage[i.source]?.size ?? comps[i.source]?.size ?? c.size }
            if i.kind == 3, let t = title(i, unit) { return t.origin }
            return CGPoint(x: -size.width / 2 * unit, y: -size.height / 2 * unit)
        }

        /// `role` is set when the layer is drawn for a matte: as the picture (.normal) or as the mask itself.
        private func layer(_ i: Item, _ c: Comp, _ s: Scope, _ cast: Cast, _ role: Blend?, flip: Bool = false) {
            guard b.layers.count < Building.most else { b.notes.drop("Layers past the first \(Building.most)"); return }
            guard i.kind != 1, i.kind != 2 else { b.notes.drop(i.kind == 1 ? "Lights" : "Cameras"); return }
            let masking = role?.masks == true, unit = s.unit, file = ae.footage[i.source], inner = comps[i.source]
            let sound = i.kind == 0 && file?.size.width == 0 && file?.sound == true
            let (from, to) = span(i, s)
            var l = Layer(name: i.name, kind: .null)
            l.id = masking ? UUID() : cast.ids[i.id] ?? UUID()
            l.start = from
            l.duration = max(to - from, 0.001)
            if i.stretch < 0 { b.notes.near("Reversed layers play forwards") }
            l.parent = i.parent == i.id ? nil : cast.ids[i.parent]
            l.hidden = role == nil && !(sound ? i.sound : i.visible) || (role == nil && cast.soloed && !i.solo && !sound) || i.guide
            l.motionBlur = i.blur && c.blur
            l.blend = role ?? blend(i.blend)

            let own = cast.own[i.id] ?? .zero, size = file?.size ?? inner?.size ?? c.size
            var place = Place(unit: unit, clock: Clock(rate: i.stretch * s.pace, zero: s.zero + i.start * s.pace - from), own: own,
                              from: cast.own[i.parent].flatMap { l.parent == nil ? nil : $0 } ?? CGPoint(x: -c.size.width / 2 * unit, y: -c.size.height / 2 * unit),
                              box: i.kind == 0 ? CGSize(width: size.width * unit, height: size.height * unit) : CGSize(width: c.size.width * unit, height: c.size.height * unit), outer: unit, middle: CGPoint(x: c.size.width / 2 * unit, y: c.size.height / 2 * unit), flat: false)
            let props = i.root?.properties ?? []
            func group(_ n: String) -> Chunk? { props.first { $0.name == n }?.node }
            var pieces: [Layer] = [], shrink = 1.0, waits: String?

            if i.adjusts { l.kind = .adjustment; if l.name.isEmpty { l.name = "Adjustment" } }
            else if i.null { if l.name.isEmpty { l.name = "Null" } }
            else if i.kind == 3 {
                guard let t = title(i, unit) else { b.notes.drop("Text that could not be read"); return }
                l.kind = .text
                l.text = t.text; l.font = t.font; l.size = t.size; l.color = t.color
                if t.align != .center { l.lettering = Lettering(align: t.align) }
                if l.name.isEmpty { l.name = String(t.text.prefix(30)) }
                t.notes.forEach { b.notes.near($0) }
                if t.outlined { b.notes.drop("Outlines on text") }
                if group("ADBE Text Properties")?["ADBE Text Animators"]?.properties.isEmpty == false { b.notes.drop("Text animators") }
            } else if i.kind == 4 {
                pieces = shapes(group("ADBE Root Vectors Group"), unit, place.clock)
                if l.name.isEmpty { l.name = "Shape" }
                if pieces.count == 1 {
                    l.kind = .shape
                    l.shape = pieces[0].shape; l.box = pieces[0].box; l.size = pieces[0].size; l.color = pieces[0].color
                    for e in pieces[0].effects { l.addEffect(e) }
                    pieces = []
                } else if !pieces.isEmpty { l.kind = .group }
            } else if let inner {
                l.kind = .group
                if l.name.isEmpty { l.name = inner.name }
                let w = Double(inner.size.width) * unit, h = Double(inner.size.height) * unit
                shrink = min(1, Double(canvas.width) / w, Double(canvas.height) / h)
                if abs(w - canvas.width) > 1 || abs(h - canvas.height) > 1 { l.box = Box(width: w * shrink, height: h * shrink) }
                place.own = CGPoint(x: own.x * shrink, y: own.y * shrink)
                place.unit = unit * shrink
                place.box = CGSize(width: w * shrink, height: h * shrink)
            } else if let file, let color = file.color {
                l.kind = .shape
                l.shape = .rectangle
                l.color = color
                l.box = Box(width: max(size.width * unit, 0.5), height: max(size.height * unit, 0.5))
                l.size = max(size.width, size.height, 1) * unit / 2
                if l.name.isEmpty { l.name = file.name }
            } else if let file {
                l.kind = sound ? .audio : file.length > 0 ? .video : .image
                if l.name.isEmpty { l.name = file.name }
                if !sound, size.width > 0, size.height > 0 { l.box = Box(width: size.width * unit, height: size.height * unit) }
                waits = file.name.isEmpty ? l.name : file.name
                if l.hasSpeed { speed(i, group("ADBE Time Remapping"), &l, place.clock, s) }
                if l.kind == .video, !i.sound { l[.volume] = Animated(0) }
                if let a = Stream(group("ADBE Audio Group")?["ADBE Audio Levels"]), !a.points.isEmpty || a.value.contains(where: { abs($0) > 0.01 }) { b.notes.drop("Audio levels") }
            } else { b.notes.drop("Layers whose source is missing from the file"); if l.name.isEmpty { l.name = "Missing" } }

            transform(Dictionary((group("ADBE Transform Group")?.properties ?? []).map { ($0.name, $0.node) }) { a, _ in a }, &l, place)
            b.fit(&l, shrink, pivots: false)
            if i.threeD, l[.tiltX].still != 0 || l[.tiltY].still != 0 { b.notes.near("3D turns are drawn as a simple tilt") }
            if l.isVisual, let m = group("ADBE Mask Parade") { masks(m, &l) }
            if l.isVisual {
                for e in group("ADBE Effect Parade")?.properties ?? [] { effect(e.name, e.node, &l, place) }
                let styles = group("ADBE Layer Styles")?.properties.filter { $0.name.hasSuffix("/enabled") && ($0.node.first("tdsb")?.body.u32(0) ?? 0) & 1 != 0 } ?? []
                if !styles.isEmpty { b.notes.drop("Layer styles") }
            }
            if flip { l.addEffect(.made("Invert", [:])) }
            if l.kind == .text { b.settle(&l, canvas) }

            b.add(l, s)
            if let waits { b.wait(for: waits, l.id) }
            guard l.kind == .group else { return }
            var deeper = Scope(group: l.id, zero: s.zero + i.start * s.pace, pace: s.pace * abs(i.stretch), from: max(from, s.from), to: min(to, s.to), unit: unit * shrink, depth: s.depth + 1)
            guard deeper.to - deeper.from > 0.001, deeper.depth < 14 else { return }
            if let inner, i.kind == 0 {
                if group("ADBE Time Remapping").flatMap({ Stream($0) })?.points.isEmpty == false { b.notes.drop("Time remapping of compositions") }
                deeper.to = min(deeper.to, deeper.zero + inner.length * deeper.pace)
                comp(inner, deeper)
            } else {
                for var p in pieces {
                    p.start = from; p.duration = l.duration
                    b.add(p, deeper)
                }
            }
        }

        private func speed(_ i: Item, _ remap: Chunk?, _ l: inout Layer, _ clock: Clock, _ s: Scope) {
            let plain = 1 / (abs(i.stretch) * s.pace)
            l.trim = max(min(i.begin, i.end), 0)
            l[.speed] = Animated(plain.clamped(0.05, 20))
            guard let r = Stream(remap), r.points.count > 1 else { return }
            let source = r.tracks(clock, b)[0], length = l.duration, n = b.samples(Int((length / 0.1).clamped(2, 80)))
            l.trim = max(source.at(0), 0)
            var back = false
            let keys = (0..<n).map { k -> Key in
                let a = length * Double(k) / Double(n), z = length * Double(k + 1) / Double(n), rate = (source.at(z) - source.at(a)) / (z - a)
                if rate < 0.05 { back = true }
                return Key(time: a, value: rate.clamped(0.05, 20), ease: .step)
            }
            l[.speed] = Animated(keys[0].value, keys: keys)
            b.notes.near(back ? "Frozen or reversed video plays very slowly forwards instead" : "Time remapping became speed keys")
        }

        private func blend(_ n: Int) -> Blend {
            let known: [Int: Blend] = [2: .normal, 4: .add, 5: .multiply, 6: .screen, 7: .overlay, 8: .softLight, 9: .hardLight, 10: .darken, 11: .lighten, 12: .difference, 26: .difference,
                                       13: .hue, 14: .saturation, 15: .color, 16: .luminosity, 25: .exclusion, 23: .dodge, 27: .dodge, 24: .burn, 28: .burn, 29: .add, 17: .mask, 18: .luma, 19: .maskOut]
            if n == 0 || n == 1 { return .normal }
            if let m = known[n] { return m }
            b.notes.near("Some blend modes became Normal")
            return .normal
        }

        // MARK: Transform

        func transform(_ t: [String: Chunk], _ l: inout Layer, _ p: Place) {
            func read(_ n: String) -> [Animated]? { Stream(t[n]).map { expression($0, $0.tracks(p.clock, b), p, n, &l) } }
            let apart = (t["ADBE Position"].flatMap { ($0.name == "tdbs" ? $0 : $0.first("tdbs"))?.first("tdsb")?.body.u32(0) } ?? 0) & 0x800 != 0
            let k = p.unit, outer = p.outer
            if apart || (t["ADBE Position"] == nil && p.flat && t["ADBE Position_0"] != nil) {
                if let x = read("ADBE Position_0")?.first { l[.x] = x.scaled(outer, p.from.x) }
                if let y = read("ADBE Position_1")?.first { l[.y] = y.scaled(outer, p.from.y) }
            } else if let at = read("ADBE Position"), at.count >= 2 {
                l[.x] = at[0].scaled(outer, p.from.x)
                l[.y] = at[1].scaled(outer, p.from.y)
                if at.count > 2, at[2].still.map({ abs($0) > 0.5 }) ?? true { b.notes.near("Depth (Z position) was flattened") }
            } else if !p.flat, l.parent != nil {
                // Never moved: the middle of the composition, which its parent sees from its own corner.
                l[.x] = Animated(p.middle.x + p.from.x); l[.y] = Animated(p.middle.y + p.from.y)
            }
            if let a = read("ADBE Anchor Point"), a.count >= 2 {
                l[.anchorX] = a[0].scaled(k, p.own.x)
                l[.anchorY] = a[1].scaled(k, p.own.y)
            } else if !p.flat, l.kind == .text { l[.anchorX] = Animated(p.own.x); l[.anchorY] = Animated(p.own.y) }
            if let s = read("ADBE Scale"), s.count >= 2 {
                if s[0] == s[1], s[0].value >= 0, !s[0].keys.contains(where: { $0.value < 0 }) { l[.scale] = s[0].scaled(100) }
                else { l[.width] = s[0].scaled(100); l[.height] = s[1].scaled(100) }
            }
            if let r = read("ADBE Rotate Z")?.first { l[.rotation] = r }
            if let r = read("ADBE Rotate X")?.first, r.still != 0 { l[.tiltX] = r }
            if let r = read("ADBE Rotate Y")?.first, r.still != 0 { l[.tiltY] = r }
            if let o = read("ADBE Opacity")?.first { l[.opacity] = o.scaled(100) }
        }

        /// Two expressions have a match in Milo. The rest are named in the report.
        private func expression(_ s: Stream, _ t: [Animated], _ p: Place, _ name: String, _ l: inout Layer) -> [Animated] {
            guard !s.expression.isEmpty else { return t }
            let e = s.expression
            if let m = e.firstMatch(of: #/wiggle\s*\(\s*([0-9.]+)\s*,\s*([0-9.]+)/#), let f = Double(m.1), let a = Double(m.2) {
                if name.hasPrefix("ADBE Position") {
                    l.addEffect(.made("Shake", ["Strength": Animated(a * p.unit), "Speed": Animated(f), "Rotate": Animated(0), "Zoom": Animated(0)]))
                    b.notes.near("Wiggle became the Shake effect")
                    return t
                }
                if name == "ADBE Rotate Z" {
                    l.addEffect(.made("Shake", ["Strength": Animated(0), "Speed": Animated(f), "Rotate": Animated(a), "Zoom": Animated(0)]))
                    b.notes.near("Wiggle became the Shake effect")
                    return t
                }
            }
            if e.contains("loopOut"), !e.contains("pingpong"), !e.contains("continue"), t.contains(where: { $0.keys.count > 1 }) {
                let shift = e.contains("offset")
                return t.map { a in
                    guard let first = a.keys.first, let last = a.keys.last, last.time > first.time else { return a }
                    var keys = a.keys
                    let long = last.time - first.time, times = Int(((l.duration - last.time) / long).rounded(.up).clamped(0, 60))
                    for n in 0..<times {
                        let up = shift ? (last.value - first.value) * Double(n + 1) : 0
                        if !shift { keys[keys.count - 1].ease = .step }
                        keys += a.keys.enumerated().compactMap { i, k in
                            i == 0 && shift ? nil : Key(time: k.time + long * Double(n + 1) + (i == 0 ? 0.0005 : 0), value: k.value + up, ease: k.ease)
                        }
                    }
                    return Animated(a.value, keys: keys)
                }
            }
            b.notes.drop("Expressions (the value below each one is kept)")
            return t
        }

        // MARK: Masks

        /// Mask outlines are parts of the picture, the same way a box holds them.
        private func masks(_ parade: Chunk, _ l: inout Layer) {
            let list = parade.properties.filter { $0.name == "ADBE Mask Atom" && ($0.mask?.u32(4) ?? 1) != 0 }
            guard !list.isEmpty else { return }
            guard var box = l.box ?? (l.kind == .group ? Box(width: canvas.width, height: canvas.height) : nil), l.kind != .text, l.kind != .adjustment, box.lines == nil else { b.notes.drop("Masks on text, shape and adjustment layers"); return }
            var lines: [[Double]] = []
            for (n, m) in list.enumerated() {
                let cut = (m.mask?[0] == 1) != (m.mask?.u32(4) == 2)
                guard let shape = m.node["ADBE Mask Shape"] else { continue }
                if shape.first("omks")?.all("shap").count ?? 0 > 1 { b.notes.near("Moving masks keep their first shape") }
                guard var line = outline(shape)?.numbers, line.count >= 8 else { continue }
                if cut {
                    if n == 0 { lines.append([0, 0, 0, 0, 1, 0, 1, 0, 1, 0, 1, 1, 1, 1, 1, 1, 0, 1, 0, 1, 0, 1, 0, 0, 0, 0]) }
                    if Self.area(line) > 0 { line = Self.reversed(line) }
                } else if Self.area(line) < 0 { line = Self.reversed(line) }
                lines.append(line)
                if m.node["ADBE Mask Feather"] != nil { b.notes.near("Soft mask edges are sharp") }
                if (m.mask?.u32(4) ?? 1) > 2 { b.notes.near("Masks are added together") }
            }
            guard !lines.isEmpty else { return }
            box.lines = lines
            l.box = box
        }

        /// Twice the area inside a closed line; above zero when it runs clockwise on screen.
        static func area(_ n: [Double]) -> Double {
            let ends = [CGPoint(x: n[0], y: n[1])] + stride(from: 2, to: n.count - 5, by: 6).map { CGPoint(x: n[$0 + 4], y: n[$0 + 5]) }
            var sum: CGFloat = 0
            for (a, b) in zip(ends, ends.dropFirst() + ends.prefix(1)) { sum += a.x * b.y - b.x * a.y }
            return Double(sum)
        }
        static func reversed(_ n: [Double]) -> [Double] {
            let p = stride(from: 0, to: n.count - 1, by: 2).map { [n[$0], n[$0 + 1]] }
            return p.reversed().flatMap { $0 }
        }

        /// A stored path: x, y and then curves of six numbers.
        private func outline(_ c: Chunk) -> (numbers: [Double], open: Bool)? {
            guard let s = c.first("omks")?.first("shap"), let h = s.first("shph")?.body, let d = s.first("list")?.first("ldat")?.body else { return nil }
            let n = min(d.count / 24, 900), x0 = h.f32(4), y0 = h.f32(8), w = h.f32(12) - x0, t = h.f32(16) - y0, plain = h[3] & 1 == 0, open = h[3] & 8 != 0
            guard n > 1 else { return nil }
            func at(_ i: Int) -> [Double] { let x = d.f32(i * 8), y = d.f32(i * 8 + 4); return plain ? [x, y] : [x0 + x * w, y0 + y * t] }
            var out = at(0)
            for i in 0..<(open ? n - 1 : n) { out += at(i * 3 + 1) + at(i * 3 + 2) + at((i * 3 + 3) % (n * 3)) }
            return (out, open)
        }

        // MARK: Shapes

        /// What a shape layer draws, bottom first. Each filled or outlined path is a layer.
        private func shapes(_ root: Chunk?, _ unit: Double, _ clock: Clock) -> [Layer] {
            guard let root else { return [] }
            var out: [Layer] = [], moving = false
            func value(_ c: Chunk?, _ normal: [Double]) -> [Double] {
                guard let s = Stream(c) else { return normal }
                if s.points.count > 1 { moving = true }
                let v = s.points.first?.value ?? s.value
                return v.count >= normal.count ? v : normal
            }
            /// Percent settings are stored as parts of one or of a hundred, depending on the setting.
            func part(_ v: Double) -> Double { abs(v) > 10 ? v / 100 : v }
            func look(_ name: String, _ path: CGPath, _ c: Chunk?, _ key: String, _ clear: Double) {
                guard let made = Outline.box(path) else { return }
                var l = Layer(name: name, kind: .shape)
                l.shape = .rectangle
                l.box = made.box; l.size = made.size
                let s = Stream(c?[key]), v = s?.points.first?.value ?? s?.value ?? []
                let color = v.count == 4 ? v.map { ($0 / 255).clamped(0, 1) } : key.contains("Stroke") ? [1, 1, 1, 1] : [1, 1, 0, 0]
                l.color = RGBA(r: color[1], g: color[2], b: color[3], a: clear)
                if let s, s.points.count > 1 {
                    let t = s.tracks(clock, b)
                    if t.count == 4 { l.addEffect(.made("Fill", ["Red": t[1].scaled(1 / 2.55), "Green": t[2].scaled(1 / 2.55), "Blue": t[3].scaled(1 / 2.55)])) }
                }
                out.append(l)
            }
            func walk(_ g: Chunk, _ m: CGAffineTransform, _ clear: Double, _ depth: Int) -> CGPath {
                let paths = CGMutablePath()
                guard depth < 20, out.count < 60 else { return paths }
                for p in g.properties where (p.node.first("tdsb")?.body.u32(0) ?? 1) & 1 != 0 {
                    let n = p.node
                    func add(_ path: CGPath) { paths.addPath(path, transform: m) }
                    switch p.name {
                    case "ADBE Vector Group":
                        var inner = m, dim = clear
                        if let t = n["ADBE Vector Transform Group"] {
                            let a = value(t["ADBE Vector Anchor"], [0, 0]), at = value(t["ADBE Vector Position"], [0, 0]), s = value(t["ADBE Vector Scale"], [1, 1]), r = value(t["ADBE Vector Rotation"], [0])[0]
                            inner = m.translatedBy(x: at[0], y: at[1]).rotated(by: r * .pi / 180).scaledBy(x: part(s[0]), y: part(s[1])).translatedBy(x: -a[0], y: -a[1])
                            dim *= part(value(t["ADBE Vector Group Opacity"], [1])[0]).clamped(0, 1)
                        }
                        if let c = n["ADBE Vectors Group"] { paths.addPath(walk(c, inner, dim, depth + 1)) }
                    case "ADBE Vector Shape - Rect":
                        let s = value(n["ADBE Vector Rect Size"], [100, 100]), at = value(n["ADBE Vector Rect Position"], [0, 0]), r = value(n["ADBE Vector Rect Roundness"], [0])[0]
                        let w = abs(s[0]), h = abs(s[1]), c = min(r, w / 2, h / 2)
                        add(CGPath(roundedRect: CGRect(x: at[0] - w / 2, y: at[1] - h / 2, width: w, height: h), cornerWidth: max(c, 0), cornerHeight: max(c, 0), transform: nil))
                    case "ADBE Vector Shape - Ellipse":
                        let s = value(n["ADBE Vector Ellipse Size"], [100, 100]), at = value(n["ADBE Vector Ellipse Position"], [0, 0])
                        add(CGPath(ellipseIn: CGRect(x: at[0] - abs(s[0]) / 2, y: at[1] - abs(s[1]) / 2, width: abs(s[0]), height: abs(s[1])), transform: nil))
                    case "ADBE Vector Shape - Star":
                        let at = value(n["ADBE Vector Star Position"], [0, 0]), polygon = value(n["ADBE Vector Star Type"], [1])[0] == 2
                        let star = Outline.star(Int(value(n["ADBE Vector Star Points"], [5])[0].clamped(3, 100)), outer: value(n["ADBE Vector Star Outer Radius"], [100])[0],
                                                inner: polygon ? nil : value(n["ADBE Vector Star Inner Radius"], [50])[0], turn: value(n["ADBE Vector Star Rotation"], [0])[0])
                        paths.addPath(star, transform: m.translatedBy(x: at[0], y: at[1]))
                    case "ADBE Vector Shape - Group":
                        guard let c = n["ADBE Vector Shape"] else { continue }
                        if c.first("omks")?.all("shap").count ?? 0 > 1 { moving = true }
                        guard let o = outline(c) else { continue }
                        let path = CGMutablePath(), v = o.numbers
                        path.move(to: CGPoint(x: v[0], y: v[1]))
                        for i in stride(from: 2, to: v.count - 5, by: 6) { path.addCurve(to: CGPoint(x: v[i + 4], y: v[i + 5]), control1: CGPoint(x: v[i], y: v[i + 1]), control2: CGPoint(x: v[i + 2], y: v[i + 3])) }
                        if !o.open { path.closeSubpath() }
                        add(path)
                    case "ADBE Vector Graphic - Fill", "ADBE Vector Graphic - G-Fill":
                        let flat = p.name.hasSuffix("- Fill"), whole = CGAffineTransform(scaleX: unit, y: unit)
                        look("Fill", with(paths, whole), n, "ADBE Vector Fill Color", clear * part(value(n["ADBE Vector Fill Opacity"], [1])[0]).clamped(0, 1))
                        if !flat, !out.isEmpty, let c = Self.stops(n["ADBE Vector Grad Colors"]) { b.gradient(c.0, c.1, Animated(0), Animated(100), &out[out.count - 1]) }
                    case "ADBE Vector Graphic - Stroke", "ADBE Vector Graphic - G-Stroke":
                        // A line's width grows with the group it is in, so it is drawn before the group's own scale is applied.
                        let wide = value(n["ADBE Vector Stroke Width"], [2])[0] * sqrt(abs(m.a * m.d - m.b * m.c))
                        let line = Outline.line(with(paths, CGAffineTransform(scaleX: unit, y: unit)), width: wide * unit)
                        look("Outline", line, n, "ADBE Vector Stroke Color", clear * part(value(n["ADBE Vector Stroke Opacity"], [1])[0]).clamped(0, 1))
                        if p.name.hasSuffix("G-Stroke"), !out.isEmpty, let c = Self.stops(n["ADBE Vector Grad Colors"]) { b.gradient(c.0, c.1, Animated(0), Animated(100), &out[out.count - 1]) }
                        if n["ADBE Vector Stroke Dashes"]?.properties.isEmpty == false { b.notes.near("Dashed lines are solid") }
                    case "ADBE Vector Filter - Trim": b.notes.drop("Trim paths")
                    case "ADBE Vector Filter - Repeater": b.notes.drop("Shape repeaters")
                    case "ADBE Vector Transform Group", "ADBE Vector Materials Group", "ADBE Vector Blend Mode", "ADBE Vectors Group": break
                    default: if p.name.hasPrefix("ADBE Vector Filter") { b.notes.drop("Shape effects such as rounding and merging") }
                    }
                }
                return paths
            }
            _ = walk(root, .identity, 1, 0)
            if moving { b.notes.near("Shape settings that move keep their first value") }
            return out.reversed()
        }
        private func with(_ path: CGPath, _ m: CGAffineTransform) -> CGPath {
            let p = CGMutablePath()
            p.addPath(path, transform: m)
            return p
        }

        /// The first and last colour of a gradient.
        private static func stops(_ c: Chunk?) -> ([Double], [Double])? {
            guard let text = c?.first("GCky")?.first("Utf8")?.body.raw, let root = try? Node.read(text) else { return nil }
            var found: [[Double]] = []
            func look(_ n: Node) {
                let v = n.name == "array" ? n.all("float").compactMap { Node.real($0.text) } : []
                if v.count >= 5 { found.append(v) }
                n.children.forEach(look)
            }
            look(root)
            found.sort { $0[0] < $1[0] }
            guard let a = found.first, let z = found.last else { return nil }
            return ([a[2], a[3], a[4], 1], [z[2], z[3], z[4], 1])
        }

        // MARK: Text

        private struct Title { var text, font: String; var align: Lettering.Align; var size: Double; var color: RGBA; var origin: CGPoint; var outlined: Bool; var notes: [String] }

        private func title(_ i: Item, _ unit: Double) -> Title? {
            guard let source = i.root?["ADBE Text Properties"]?["ADBE Text Document"], let raw = source.first("btdk")?.body.raw else { return nil }
            let w = Words.read(raw)
            guard let doc = w["1", "1", "0", "0"], var text = doc["0"]?.string else { return nil }
            var notes: [String] = []
            if (w["1", "1"]?.items.count ?? 0) > 1 { notes.append("Text that changes keeps its first words") }
            let runs = doc["6", "0"]?.items ?? [], style = runs.first?["0", "0", "6"]
            if runs.count > 1 { notes.append("Text with several styles uses the first one") }
            while text.last == "\r" { text.removeLast() }
            text = text.replacingOccurrences(of: "\r", with: "\n").replacingOccurrences(of: "\u{3}", with: "\n")
            if style?["12"]?.number == 2 { text = text.uppercased() }
            let index = Int(style?["0"]?.number ?? 0), name = w["0", "1", "0", String(index), "0", "0", "0"]?.string ?? "", found = Typeface.match(name)
            if !found.exact, !name.isEmpty { notes.append("Font “\(name)” is not on this phone, so a similar one is used") }
            let c = (style?["53", "0", "1"]?.items ?? []).compactMap(\.number), size = (style?["1"]?.number ?? 36).clamped(0.5, 5000) * unit
            var l = Layer(name: "", kind: .text)
            l.text = text; l.font = found.font; l.size = size
            let box = Renderer.text(l, 1, room: 1e5).1, font = UIFont(name: found.font, size: size) ?? .systemFont(ofSize: size, weight: .bold)
            let side = Int(doc["5", "0", "0", "0", "0", "5", "0"]?.number ?? 0)
            return Title(text: text, font: found.font, align: side == 1 ? .right : side == 2 ? .center : .left, size: size, color: c.count == 4 ? RGBA(r: c[1], g: c[2], b: c[3], a: 1) : RGBA(r: 1, g: 1, b: 1, a: 1),
                         origin: CGPoint(x: side == 1 ? box.width / 2 : side == 2 ? 0 : -box.width / 2, y: font.ascender - box.height / 2),
                         outlined: style?["57"]?.string == "true" && (style?["63"]?.number ?? 0) > 0, notes: notes)
        }

        // MARK: Effects

        func effect(_ id: String, _ node: Chunk, _ l: inout Layer, _ p: Place) {
            guard let values = node.first("tdgp") else { b.notes.drop("Effect “\(id)”"); return }
            guard (values.first("tdsb")?.body.u32(0) ?? 1) & 1 != 0 else { return }
            let stored = Dictionary(values.properties.map { ($0.name, $0.node) }) { a, _ in a }
            var facts: [String: Bytes] = [:], named: [String: String] = [:], title = ""
            if let t = node.first("parT") {
                var key = ""
                for c in t.kids {
                    if c.name == "tdmn" { key = c.body.text() } else if c.name == "pard" { facts[key] = c.body; named[c.body.text(0x10, 32)] = key }
                }
            }
            title = node.first("fnam")?.text ?? ""
            if title.isEmpty { title = id.replacingOccurrences(of: "ADBE ", with: "") }

            /// A setting by its English name, or by number when the file was saved in another language.
            func raw(_ name: String, _ number: Int, _ normal: [Double]) -> [Animated] {
                let key = named[name] ?? id + String(format: "-%04d", number), fact = facts[key], kind = fact?[0x0F] ?? -1
                var scale = 1.0
                if kind == 2, let f = fact, f.u16(0x92) & 1 != 0, f.s32(0x80) != 0 { scale = 100 / (Double(f.s32(0x80)) / 65_536) }
                if let s = Stream(stored[key]) {
                    let t = expression(s, s.tracks(p.clock, b), p, key, &l)
                    if t.count >= normal.count { return scale == 1 ? t : t.map { $0.scaled(scale) } }
                }
                if let f = fact {
                    switch kind {
                    case 1: return [Animated(Double(f.s32(0x38)))]
                    case 2, 3: return [Animated(Double(f.s32(0x38)) / 65_536 * scale)]
                    case 4: return [Animated(Double(f.s32(0x38)))]
                    case 7: return [Animated(Double(f.s32(0x38)))]
                    case 10: return [Animated(f.f64(0x38))]
                    case 5 where normal.count == 4: return (0..<4).map { Animated(Double(f[0x38 + $0])) }
                    default: break
                    }
                }
                return normal.map { Animated($0) }
            }
            func v(_ name: String, _ number: Int, _ normal: Double) -> Animated { raw(name, number, [normal])[0] }
            /// Points are parts of the layer, measured here from its middle in units.
            func point(_ name: String, _ number: Int) -> (x: Animated, y: Animated) {
                let t = raw(name, number, [0.5, 0.5])
                return (t[0].scaled(p.box.width, -p.box.width / 2), t[1].scaled(p.box.height, -p.box.height / 2))
            }
            /// Red, green and blue in percent.
            func color(_ name: String, _ number: Int, _ normal: [Double]) -> [Animated] { raw(name, number, [255] + normal).suffix(3).map { $0.scaled(1 / 2.55) } }
            func add(_ type: String, _ values: [String: Animated] = [:]) { l.addEffect(.made(type, values)) }
            func near(_ type: String) { b.notes.near("\(type) stands in for “\(title)”") }
            let u = p.unit

            switch id {
            case "ADBE Geometry2", "ADBE Geometry":
                let a = point("Anchor Point", 1), at = point("Position", 2), even = v("", 11, 1).at(0) != 0
                let tall = v("Scale Height", 3, 100), wide = v("Scale Width", 4, 100)
                var t = ["X": at.x, "Y": at.y, "Pivot X": a.x, "Pivot Y": a.y, "Rotation": v("Rotation", 7, 0), "Opacity": v("Opacity", 8, 100)]
                if even { t["Scale"] = tall } else { t["Width"] = wide; t["Height"] = tall }
                add("Transform", t)
                if v("Skew", 5, 0).still != 0 { b.notes.drop("Skew") }
            case "ADBE Gaussian Blur 2", "ADBE Gaussian Blur", "ADBE Fast Blur": add("Gaussian Blur", ["Radius": v("Blurriness", 1, 0).scaled(u * 0.5)])
            case "ADBE Box Blur2", "ADBE Box Blur": add("Gaussian Blur", ["Radius": v("Blur Radius", 1, 0).scaled(u)]); near("Gaussian Blur")
            case "ADBE Camera Lens Blur": add("Gaussian Blur", ["Radius": v("Blur Radius", 1, 5).scaled(u)]); near("Gaussian Blur")
            case "ADBE Motion Blur": add("Directional Blur", ["Angle": v("Direction", 1, 0).scaled(-1, 90), "Length": v("Blur Length", 2, 0).scaled(u)])
            case "ADBE Radial Blur", "CC Radial Fast Blur", "CC Radial Blur":
                if id == "ADBE Radial Blur", v("Type", 3, 1).at(0) != 2 { b.notes.drop("Spin blur"); return }
                add("Zoom Blur", ["Amount": v("Amount", id == "CC Radial Fast Blur" ? 2 : 1, 10)]); near("Zoom Blur")
            case "ADBE Sharpen": add("Sharpen", ["Amount": v("Sharpen Amount", 1, 0)]); near("Sharpen")
            case "ADBE Unsharp Mask2", "ADBE Unsharp Mask": add("Sharpen", ["Amount": v("Amount", 1, 50), "Radius": v("Radius", 2, 1).scaled(u)]); near("Sharpen")
            case "ADBE Invert": add("Invert", ["Amount": v("Blend With Original", 2, 0).scaled(-1, 100)])
            case "ADBE Fill":
                let c = color("Color", 2, [255, 0, 0]), o = v("Opacity", 5, 100)
                add("Fill", ["Red": c[0], "Green": c[1], "Blue": c[2], "Amount": o.still.map { Animated($0 <= 1 ? $0 * 100 : $0) } ?? o])
            case "ADBE Tint":
                let dark = color("Map Black To", 1, [0, 0, 0]).map { $0.at(0) }, light = color("Map White To", 2, [255, 255, 255]).map { $0.at(0) }, amount = v("Amount to Tint", 3, 100)
                let a = Tint(dark), z = Tint(light)
                if a.strength < 0.15, z.strength < 0.15 { add("Color Adjust", ["Saturation": amount.scaled(-1, 100)]) }
                else { add("Duotone", ["Dark hue": Animated(a.strength < 0.15 ? z.hue : a.hue), "Light hue": Animated(z.strength < 0.15 ? a.hue : z.hue), "Amount": amount]) }
                near("Duotone or Color Adjust")
            case "ADBE Brightness & Contrast 2", "ADBE Brightness & Contrast": add("Color Adjust", ["Brightness": v("Brightness", 1, 0).scaled(0.3), "Contrast": v("Contrast", 2, 0).scaled(0.5, 100)]); near("Color Adjust")
            case "ADBE HUE SATURATION":
                let turn = v("Master Hue", 4, 0), s = v("Master Saturation", 5, 0), light = v("Master Lightness", 6, 0)
                if turn.still != 0 { add("Hue Shift", ["Degrees": turn]) }
                if s.still != 0 || light.still != 0 { add("Color Adjust", ["Saturation": s.scaled(1, 100), "Brightness": light.scaled(0.5)]) }
                near("Hue Shift and Color Adjust")
            case "ADBE Vibrance": add("Color Adjust", ["Saturation": Animated.join([v("Vibrance", 1, 0), v("Saturation", 2, 0)]) { 100 + $0[0] * 0.5 + $0[1] }]); near("Color Adjust")
            case "ADBE Exposure2", "ADBE Exposure": add("Color Adjust", ["Exposure": v("Exposure", 3, 0), "Brightness": v("Offset", 4, 0).scaled(100)])
            case "ADBE Black&White": add("Color Adjust", ["Saturation": Animated(0)]); near("Color Adjust")
            case "ADBE Drop Shadow":
                add("Drop Shadow", ["Opacity": v("Opacity", 2, 50), "Angle": v("Direction", 3, 135), "Distance": v("Distance", 4, 5).scaled(u), "Softness": v("Softness", 5, 0).scaled(u * 0.5)])
                if color("Shadow Color", 1, [0, 0, 0]).contains(where: { $0.at(0) > 15 }) { b.notes.near("Coloured shadows are black") }
            case "ADBE Glo2", "ADBE Glo": add("Deep Glow", ["Threshold": v("Glow Threshold", 2, 60), "Radius": v("Glow Radius", 3, 10).scaled(u * 1.5), "Amount": v("Glow Intensity", 4, 1).scaled(90)]); near("Deep Glow")
            case "ADBE Mosaic":
                add("Pixelate", ["Size": Animated((Double(p.box.width) / max(v("Horizontal Blocks", 1, 10).at(0), 1)).clamped(1, 1000))]); near("Pixelate")
            case "ADBE Twirl": add("Twirl", ["Angle": v("Angle", 1, 0), "Radius": v("Twirl Radius", 2, 30).scaled(max(p.box.width, p.box.height) / 100)]); near("Twirl")
            case "ADBE Wave Warp": add("Wave", ["Height": v("Wave Height", 2, 10).scaled(u), "Length": v("Wave Width", 3, 40).scaled(u), "Speed": v("Wave Speed", 5, 1).scaled(6.283)]); near("Wave")
            case "ADBE Optics Compensation": add("Lens", ["Curve": v("Field Of View (FOV)", 1, 0).scaled(v("", 2, 0).at(0) != 0 ? 0.6 : -0.6)]); near("Lens")
            case "ADBE Bulge": add("Lens", ["Curve": v("Bulge Height", 4, 1).scaled(25)]); near("Lens")
            case "ADBE Spherize", "CC Lens": add("Lens"); near("Lens")
            case "ADBE Tile":
                let at = raw("Tile Center", 1, [0.5, 0.5])
                add("Mirror Tile", ["Mirror": Animated(v("Mirror Edges", 6, 0).at(0) != 0 ? 1 : 0), "Scale": Animated(100), "Offset X": at[0].scaled(100, -50), "Offset Y": at[1].scaled(-100, 50)])
                if v("Tile Width", 2, 100).still != 100 || v("Tile Height", 3, 100).still != 100 { near("Mirror Tile") }
            case "ADBE Linear Wipe": add("Wipe", ["Start": v("Transition Completion", 1, 0), "End": Animated(100), "Angle": v("Wipe Angle", 2, 90).scaled(1, -90), "Softness": v("Feather", 3, 0).scaled(u * 100 / max(p.box.width, 1))])
            case "ADBE Ramp", "ADBE 4ColorGradient":
                let plain = id == "ADBE Ramp", a = color(plain ? "Start Color" : "Color 1", plain ? 2 : 4, [0, 0, 0]).map { $0.at(0) / 100 } + [1], z = color(plain ? "End Color" : "Color 4", plain ? 4 : 10, [255, 255, 255]).map { $0.at(0) / 100 } + [1]
                let from = point("Start of Ramp", 1), to = point("End of Ramp", 3), keep = l.color
                let angle = plain ? atan2(-(to.y.at(0) - from.y.at(0)), to.x.at(0) - from.x.at(0)) * 180 / .pi : 315
                b.gradient(a, z, Animated((angle + 360).truncatingRemainder(dividingBy: 360)), v("Blend With Original", 7, 0).scaled(-1, 100), &l)
                if l.effects.last?.type == "Gradient Fill" { l.color = keep }
            case "ADBE Find Edges": add("Edge Glow"); near("Edge Glow")
            case "CC Force Motion Blur", "ADBE OFMotionBlur", "RSMB", "RSMB Pro": l.motionBlur = true; b.notes.near("Motion blur stands in for “\(title)”")
            case "ADBE Slider Control", "ADBE Angle Control", "ADBE Checkbox Control", "ADBE Color Control", "ADBE Point Control", "ADBE Point3D Control", "ADBE Layer Control", "ADBE Dropdown Control":
                b.notes.drop("Expression controls")
            default: b.notes.drop("Effect “\(title)”")
            }
        }
    }
}
