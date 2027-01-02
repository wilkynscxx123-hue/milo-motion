import CoreText
import UIKit
import os

/// What came over, what is only close, and what had to stay behind.
struct ImportNotes: Equatable {
    struct Line: Equatable, Identifiable { var text: String; var count = 1; var id: String { text } }
    var layers = 0, effects = 0, keys = 0
    private(set) var close: [Line] = []
    private(set) var left: [Line] = []

    mutating func near(_ s: String) { Self.add(s, &close) }
    mutating func drop(_ s: String) { Self.add(s, &left) }
    private static func add(_ s: String, _ list: inout [Line]) {
        if let i = list.firstIndex(where: { $0.text == s }) { list[i].count += 1 } else { list.append(Line(text: s)) }
    }
}

struct Imported {
    var project = Project()
    var looks: [Look] = []
    var notes = ImportNotes()
    var presetOnly = false
    /// Clips the file names but does not hold, and the layers waiting for them.
    var missing: [String: [UUID]] = [:]
}

/// Where a scene inside the file sits on the project's clock and canvas.
struct Scope {
    var group: UUID?
    var zero = 0.0                    // project time at which the scene's clock shows 0
    var pace = 1.0                    // project seconds for one second of the scene
    var from = 0.0, to: Double        // the part of the project the scene is shown in
    var unit: Double                  // canvas units for one of the file's pixels
    var depth = 0
}

/// Collects layers while a file is read, bottom layer first.
final class Building {
    static let most = 500             // layers in one project
    private(set) var layers: [Layer] = []
    var notes = ImportNotes()
    var missing: [String: [UUID]] = [:]
    private var ghosts = Set<UUID>()  // never seen themselves, but something may still follow them
    private var moved: [UUID: (k: Double, x: Double, y: Double)] = [:]   // how the inside of a layer differs from the file's
    private var drawn = 0             // keys made by sampling a curve

    func add(_ layer: Layer, _ s: Scope) {
        guard layers.count < Self.most else { notes.drop("Layers past the first \(Self.most)"); return }
        var l = layer
        if Self.serial(l.name) { l.name = l.kind.rawValue.capitalized }
        l.group = s.group
        let from = max(l.start, s.from), to = min(l.end, s.to)
        if to - from < 0.001 {
            ghosts.insert(l.id)
            let start = max(min(l.start, s.to - 0.04), s.from)
            l.shiftKeys(by: l.start - start)
            l.start = start; l.duration = 0.04; l.kind = .null; l.media = nil; l.effects = []; l.wires = [Wire(from: Wire.source, to: Wire.output)]
        } else {
            if from > l.start {
                let cut = from - l.start
                if l.hasSpeed { l.trim = l.sourceTime(cut) }
                l.shiftKeys(by: -cut)
                l.start = from
            }
            l.duration = to - from
        }
        layers.append(l)
    }

    /// Clips out of a phone's gallery are often named by a serial number.
    static func serial(_ name: String) -> Bool { name.contains(#/[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-/#) }

    func wait(for file: String, _ id: UUID) { missing[file, default: []].append(id) }

    /// Keys made by sampling are limited, so one odd curve cannot fill the storage.
    func samples(_ wanted: Int) -> Int {
        let n = drawn > 2500 ? 2 : wanted
        drawn += n
        return n
    }

    /// Milo mixes two hues, so greys become one flat colour.
    func gradient(_ a: [Double], _ z: [Double], _ angle: Animated, _ amount: Animated, _ l: inout Layer) {
        let one = Tint(a), two = Tint(z)
        l.color = RGBA(r: (a[0] + z[0]) / 2, g: (a[1] + z[1]) / 2, b: (a[2] + z[2]) / 2, a: max(a[3], z[3]))
        if one.strength > 0.2, two.strength > 0.2 {
            l.addEffect(.made("Gradient Fill", ["Hue A": Animated(one.hue), "Hue B": Animated(two.hue), "Angle": angle, "Amount": amount]))
            notes.near("Gradients keep their hues, not their exact shades")
        } else {
            if l.kind != .shape && l.kind != .text {
                l.addEffect(.made("Fill", ["Red": Animated(l.color.r * 100), "Green": Animated(l.color.g * 100), "Blue": Animated(l.color.b * 100), "Amount": amount]))
            }
            notes.near("Grey gradients became one flat colour")
        }
    }

    /// Milo wraps text near the canvas edge and other apps do not, so long lines are set smaller and scaled back up.
    func settle(_ l: inout Layer, _ canvas: CGSize) {
        let wide = Double(Renderer.text(l, 1, room: 1e6).1.width), room = Double(canvas.width) * 0.93
        guard wide > room, wide.isFinite else { return }
        l.size *= room / wide
        fit(&l, room / wide)
    }

    /// Small things scaled up a lot are made big instead, so they are drawn sharp.
    func sharpen(_ l: inout Layer, _ canvas: CGSize) {
        func most(_ p: Prop) -> Double { (l[p].keys.map(\.value) + [l[p].keys.isEmpty ? l[p].value : 0]).map(abs).max() ?? 100 }
        var k = most(.scale) * max(most(.width), most(.height)) / 1e4
        if l.kind == .text { k = min(k, Double(canvas.width) * 0.93 / max(Double(Renderer.text(l, 1, room: 1e6).1.width), 1)) }
        k = min(k, 3800 / max(l.size, 1))
        guard k > 1.2, k.isFinite else { return }
        l.size *= k
        if let b = l.box { l.box?.width = b.width * k; l.box?.height = b.height * k }
        fit(&l, k)
    }

    /// Call when what a layer draws was made `k` times as big: it looks the same again, and so does everything attached to it.
    func fit(_ l: inout Layer, _ k: Double, pivots: Bool = true) {
        guard k > 0, k != 1 else { return }
        if l[.scale].still == 100, l[.width].still != 100 || l[.height].still != 100 {
            l[.width] = l[.width].scaled(1 / k); l[.height] = l[.height].scaled(1 / k)
        } else { l[.scale] = l[.scale].scaled(1 / k) }
        if pivots { l[.anchorX] = l[.anchorX].scaled(k); l[.anchorY] = l[.anchorY].scaled(k) }
        let m = moved[l.id] ?? (1, 0, 0)
        moved[l.id] = (m.k * k, m.x * k, m.y * k)
    }

    /// Moves what a layer draws, but not what is attached to it.
    func shift(_ l: inout Layer, _ x: Double) {
        l[.anchorX] = l[.anchorX].scaled(1, -x)
        let m = moved[l.id] ?? (1, 0, 0)
        moved[l.id] = (m.k, m.x - x, m.y)
    }

    /// Breaks lines where the other app did.
    static func wrap(_ l: Layer, _ width: Double) -> String {
        func long(_ s: String) -> Double { var t = l; t.text = s; return Double(Renderer.text(t, 1, room: 1e6).1.width) }
        return l.text.prefix(5000).split(separator: "\n", omittingEmptySubsequences: false).map { line in
            var out: [String] = [], now = ""
            for w in line.split(separator: " ", omittingEmptySubsequences: false) {
                let next = now.isEmpty ? String(w) : now + " " + String(w)
                if !now.isEmpty, long(next) > width { out.append(now); now = String(w) } else { now = next }
            }
            return (out + [now]).joined(separator: "\n")
        }.joined(separator: "\n")
    }

    func finish(_ project: Project, looksNamed name: String, straight: Bool = false) -> Imported {
        var p = project
        let parents = Set(layers.compactMap(\.parent))
        for i in layers.indices {
            guard let m = layers[i].parent.flatMap({ moved[$0] }) else { continue }
            layers[i][.x] = layers[i][.x].scaled(m.k, m.x)
            layers[i][.y] = layers[i][.y].scaled(m.k, m.y)
            layers[i][.scale] = layers[i][.scale].scaled(m.k)
        }
        if straight { Self.straighten(&layers) }
        p.layers = layers.filter { !ghosts.contains($0.id) || parents.contains($0.id) }.map(Self.tidy)
        p.mend()
        var out = Imported(project: p, notes: notes, missing: missing)
        out.notes.layers = p.layers.filter { !ghosts.contains($0.id) }.count
        out.notes.effects = p.layers.reduce(0) { $0 + $1.effects.count }
        out.notes.keys = p.layers.reduce(0) { n, l in n + l.props.values.reduce(0) { $0 + $1.keys.count } + l.effects.reduce(0) { $0 + $1.params.values.reduce(0) { $0 + $1.keys.count } } }
        let styled = p.layers.filter { l in l.isVisual && (!l.effects.isEmpty || l.props.values.contains { !$0.keys.isEmpty }) }
        out.looks = styled.prefix(20).map { l in
            Look(name: styled.count == 1 ? name : "\(name): \(l.name)", props: l.props.filter { !$0.value.keys.isEmpty }, effects: l.effects, wires: l.wires)
        }
        return out
    }

    /// Alight Motion and Maki Motion add up turns and multiply sizes from parent to child. Milo multiplies matrices, which would skew
    /// a turned layer on a parent that is stretched. Such a layer gets the parent's place, turn and size for its own.
    static func straighten(_ layers: inout [Layer]) {
        let at = Dictionary(layers.indices.map { (layers[$0].id, $0) }) { a, _ in a }
        var seen = Set<UUID>()
        func visit(_ i: Int) {
            guard seen.insert(layers[i].id).inserted, let j = layers[i].parent.flatMap({ at[$0] }) else { return }
            visit(j)
            let p = layers[j], child = layers[i]
            guard child[.rotation].still != 0, let x = p[.x].still, let y = p[.y].still, let turn = p[.rotation].still, let scale = p[.scale].still,
                  let wide = p[.width].still, let tall = p[.height].still, let ax = p[.anchorX].still, let ay = p[.anchorY].still else { return }
            let w = scale * wide / 1e4, h = scale * tall / 1e4, c = cos(turn * .pi / 180), s = sin(turn * .pi / 180)
            guard abs(w - h) > 1e-3 else { return }
            layers[i][.x] = Animated.join([child[.x], child[.y]]) { x + c * w * ($0[0] - ax) - s * h * ($0[1] - ay) }
            layers[i][.y] = Animated.join([child[.x], child[.y]]) { y + s * w * ($0[0] - ax) + c * h * ($0[1] - ay) }
            layers[i][.rotation] = child[.rotation].scaled(1, turn)
            layers[i][.width] = child[.width].scaled(w)
            layers[i][.height] = child[.height].scaled(h)
            layers[i].parent = p.parent
        }
        for i in layers.indices { visit(i) }
    }

    /// Drops keys that change nothing and digits nobody can see, which keeps the project file small.
    private static func tidy(_ layer: Layer) -> Layer {
        func round(_ v: Double) -> Double { (v * 1e4).rounded() / 1e4 }
        func small(_ a: Animated) -> Animated {
            guard let first = a.keys.first else { return Animated(round(a.value)) }
            if a.keys.allSatisfy({ abs($0.value - first.value) < 1e-4 }) { return Animated(round(first.value)) }
            return Animated(round(first.value), keys: a.keys.map {
                Key(time: round($0.time), value: round($0.value), ease: Ease(x1: round($0.ease.x1), y1: round($0.ease.y1), x2: round($0.ease.x2), y2: round($0.ease.y2), hold: $0.ease.hold))
            })
        }
        var l = layer
        l.start = round(l.start)
        l.duration = max(round(l.duration), 0.001)
        for (k, v) in l.props {
            let s = small(v)
            l.props[k] = s.keys.isEmpty && Prop(rawValue: k).map { abs($0.fallback - s.value) < 1e-4 } == true ? nil : s
        }
        for i in l.effects.indices { l.effects[i].params = l.effects[i].params.mapValues(small) }
        return l
    }
}

extension Project {
    /// Before 1.6, clips and shapes from Alight Motion and Maki Motion came in at half their size, and some were skewed.
    /// Those imports still carry the clips' serial numbers as names, which later ones never do. Nil when there is nothing to put right.
    func repaired() -> Project? {
        func old(_ l: Layer) -> Bool { l.box != nil && Building.serial(l.name) }
        guard layers.contains(where: { ($0.kind == .video || $0.kind == .image) && old($0) }) else { return nil }
        var p = self
        for i in p.layers.indices {
            let l = p.layers[i]
            if old(l) { p.layers[i].name = l.kind.rawValue.capitalized }
            // shortcut: plus shapes and outlines keep their old size, told apart from drawn paths only by a new import
            guard [.video, .image, .shape].contains(l.kind), var box = l.box, box.lines == nil else { continue }
            box.width *= 2; box.height *= 2; box.corner /= 2
            p.layers[i].box = box
            p.layers[i].size *= 2
        }
        Building.straighten(&p.layers)
        return p
    }
}

/// How a value gets from one key to the next.
enum Glide {
    case ease(Ease)
    case curve(points: Int, (Double) -> Double)     // has no bezier form, so it becomes several keys
    case steps(Int, (Double) -> Double)             // jumps
}

extension Animated {
    func scaled(_ k: Double, _ plus: Double = 0) -> Animated {
        var a = self
        a.value = value * k + plus
        for i in a.keys.indices { a.keys[i].value = a.keys[i].value * k + plus }
        return a
    }
    /// The value when it never changes.
    var still: Double? { keys.isEmpty ? value : keys.allSatisfy { $0.value == keys[0].value } ? keys[0].value : nil }

    /// One value out of several that may each move. `f` must be linear in each of them.
    static func join(_ parts: [Animated], _ f: ([Double]) -> Double) -> Animated {
        let moving = parts.indices.filter { !parts[$0].keys.isEmpty }
        guard let i = moving.first else { return Animated(f(parts.map(\.value))) }
        if moving.count == 1 {
            var all = parts.map(\.value)
            let keys = parts[i].keys.map { k in all[i] = k.value; return Key(time: k.time, value: f(all), ease: k.ease) }
            return Animated(keys[0].value, keys: keys)
        }
        let times = Set(moving.flatMap { parts[$0].keys.map(\.time) }).sorted()
        var fine: [Double] = []
        for (a, b) in zip(times, times.dropFirst()) { for s in 0..<8 { fine.append(a + (b - a) * Double(s) / 8) } }
        let keys = (fine + times.suffix(1)).map { t in Key(time: t, value: f(parts.map { $0.at(t) }), ease: .linear) }
        return Animated(keys[0].value, keys: keys)
    }

    /// Several values that share their key times, such as x and y.
    static func tracks(_ points: [(time: Double, values: [Double], glide: Glide)], _ b: Building) -> [Animated] {
        guard let first = points.first else { return [] }
        return first.values.indices.map { c in
            var keys: [Key] = []
            for (i, p) in points.enumerated() {
                guard i + 1 < points.count else { keys.append(Key(time: p.time, value: p.values[c], ease: .linear)); break }
                let q = points[i + 1], v = p.values[c], d = q.values[c] - v
                switch p.glide {
                case .ease(let e): keys.append(Key(time: p.time, value: v, ease: e))
                case .curve(let n, let f), .steps(let n, let f):
                    var hold = false
                    if case .steps = p.glide { hold = true }
                    guard d != 0 else { keys.append(Key(time: p.time, value: v, ease: .linear)); continue }
                    let count = b.samples(n)
                    for s in 0..<count {
                        let x = Double(s) / Double(count)
                        keys.append(Key(time: p.time + (q.time - p.time) * x, value: v + d * f(x), ease: hold ? .step : .linear))
                    }
                }
            }
            return Animated(first.values[c], keys: keys)
        }
    }
}

extension Effect {
    static func made(_ type: String, _ values: [String: Animated]) -> Effect {
        guard let spec = EffectSpec.named(type) else { return Effect(type: type, params: values) }
        var e = spec.make()
        e.params.merge(values) { $1 }
        return e
    }
}

/// The closest font on this phone.
enum Typeface {
    static var folder: URL { Files.root.appending(path: "Fonts") }
    /// The families that come with the phone and the app. Has to be read before other fonts are announced.
    static let families = UIFont.familyNames
    /// Fonts announced since the app started. iOS goes on using one whose file is gone, so "it is there" does not mean it is kept.
    private static let ours = OSAllocatedUnfairLock(initialState: Set<String>())

    /// Fonts that came with imported projects have to be announced each time the app starts.
    static func announce() {
        _ = families
        for f in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] { announce(f) }
    }

    private static func announce(_ f: URL) {
        CTFontManagerRegisterFontsForURL(f as CFURL, .process, nil)
        ours.withLock { _ = $0.insert(f.lastPathComponent) }
    }

    /// Where a font is kept. Names come from project files, so anything but a plain font name has no place.
    static func file(_ name: String) -> URL? {
        guard !name.isEmpty, name.count < 100, name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) }) else { return nil }
        return folder.appending(path: name + ".ttf")
    }

    /// Keeps a font that travelled with a project. Returns the name layers use for it.
    static func install(_ data: Data) -> String? {
        guard let font = CGDataProvider(data: data as CFData).flatMap({ CGFont($0) }), let name = font.postScriptName as String?, let url = file(name) else { return nil }
        if UIFont(name: name, size: 12) != nil, !ours.withLock({ $0.contains(url.lastPathComponent) }) { return name }   // every phone has it
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard (try? data.write(to: url, options: .atomic)) != nil else { return nil }
        announce(url)
        return UIFont(name: name, size: 12) != nil ? name : nil
    }

    /// Keeps the fonts in a file somebody picked: one font, or a zip the way font sites hand them out.
    static func bring(_ url: URL) -> [String] {
        let limit = 40 << 20
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return [] }
        guard data.starts(with: [0x50, 0x4B]) else { return data.count < limit ? [install(data)].compactMap { $0 } : [] }
        guard let z = try? Zip(data) else { return [] }
        let fonts = z.entries.filter { e in !e.name.contains("__MACOSX") && [".ttf", ".otf"].contains { e.name.lowercased().hasSuffix($0) } }
        return fonts.prefix(40).compactMap { e in (try? z.data(e, limit: limit)).flatMap { install($0) } }
    }

    private static func plain(_ s: some StringProtocol) -> String { String(s.lowercased().filter { $0.isLetter || $0.isNumber }) }

    static func match(_ name: String, weight: Int? = nil) -> (font: String, exact: Bool) {
        if !name.isEmpty, UIFont(name: name, size: 12) != nil { return (name, true) }
        let parts = name.split(separator: "-", maxSplits: 1), family = plain(parts.first ?? ""), style = parts.count > 1 ? plain(parts[1]) : ""
        let heavy = weight.map { $0 >= 800 } ?? ["black", "heavy", "extrabold"].contains { style.contains($0) }
        let bold = weight.map { $0 >= 600 } ?? style.contains("bold")
        if let found = UIFont.familyNames.first(where: { plain($0) == family }) {
            let faces = UIFont.fontNames(forFamilyName: found).filter { !$0.contains("Italic") && !$0.contains("Oblique") }
            let face = heavy || bold ? faces.first { $0.hasSuffix("-Bold") } ?? faces.first { $0.contains("Bold") } : faces.first { $0.hasSuffix("-Regular") || !$0.contains("-") }
            if let face = face ?? faces.first { return (face, true) }
        }
        if ["condensed", "compressed", "narrow", "bebas", "oswald", "anton", "league", "fjalla"].contains(where: { plain(name).contains($0) }) { return ("AvenirNextCondensed-" + (heavy ? "Heavy" : "Bold"), false) }
        return (heavy ? "AvenirNext-Heavy" : bold ? "AvenirNext-Bold" : "AvenirNext-DemiBold", false)
    }
}

/// Drawn outlines, in canvas units around the layer's own centre with y down.
enum Outline {
    /// The outline as a box that is centred on the layer, and the shape size that goes with it.
    static func box(_ path: CGPath) -> (box: Box, size: Double)? {
        let r = path.boundingBoxOfPath
        guard !r.isNull, r.width.isFinite, r.height.isFinite else { return nil }
        let w = max(abs(r.minX), abs(r.maxX)) * 2, h = max(abs(r.minY), abs(r.maxY)) * 2
        guard max(w, h) > 0.1, max(w, h) < 20_000 else { return nil }
        let width = max(w, 0.1), height = max(h, 0.1)
        func n(_ p: CGPoint) -> [Double] { [((p.x / width + 0.5) * 1e4).rounded() / 1e4, ((p.y / height + 0.5) * 1e4).rounded() / 1e4] }
        var lines: [[Double]] = [], at = CGPoint.zero
        func curve(_ a: CGPoint, _ b: CGPoint, _ to: CGPoint) {
            if lines.isEmpty { lines.append(n(at)) }
            lines[lines.count - 1] += n(a) + n(b) + n(to)
            at = to
        }
        path.applyWithBlock { e in
            let p = e.pointee.points
            switch e.pointee.type {
            case .moveToPoint: lines.append(n(p[0])); at = p[0]
            case .addLineToPoint: curve(at, p[0], p[0])
            case .addQuadCurveToPoint:
                let a = at, c = p[0], b = p[1]
                curve(CGPoint(x: a.x + (c.x - a.x) * 2 / 3, y: a.y + (c.y - a.y) * 2 / 3), CGPoint(x: b.x + (c.x - b.x) * 2 / 3, y: b.y + (c.y - b.y) * 2 / 3), b)
            case .addCurveToPoint: curve(p[0], p[1], p[2])
            default: break
            }
        }
        lines = lines.filter { $0.count >= 8 }
        guard !lines.isEmpty, lines.reduce(0, { $0 + $1.count }) < 6000 else { return nil }
        return (Box(width: width, height: height, lines: lines), max(width, height) / 2)
    }

    /// The path of a shape layer before it is scaled.
    static func path(of l: Layer) -> CGPath {
        let s = l.outline
        return l.shape.path(in: CGRect(x: -s.width / 2, y: -s.height / 2, width: s.width, height: s.height), l.box).cgPath
    }

    static func polygon(_ points: [CGPoint]) -> CGPath {
        let p = CGMutablePath()
        if points.count > 1 { p.addLines(between: points); p.closeSubpath() }
        return p
    }

    static func star(_ count: Int, outer: Double, inner: Double?, turn: Double = 0) -> CGPath {
        let n = min(max(count, 3), 100) * (inner == nil ? 1 : 2)
        return polygon((0..<n).map { i in
            let a = Double(i) / Double(n) * 2 * .pi - .pi / 2 + turn * .pi / 180, r = i % 2 == 1 ? inner ?? outer : outer
            return CGPoint(x: cos(a) * r, y: sin(a) * r)
        })
    }

    /// The line drawn along a path, as a shape of its own.
    static func line(_ path: CGPath, width: Double) -> CGPath {
        path.copy(strokingWithWidth: max(width, 0.1), lineCap: .round, lineJoin: .miter, miterLimit: 4)
    }

    /// SVG path data: M L H V C S Q Z, upper and lower case.
    static func svg(_ text: String, unit: Double) -> CGPath {
        let path = CGMutablePath(), letters = Set("MmLlHhVvCcSsQqZz")
        var tokens: [String] = [], word = ""
        func flush() { if !word.isEmpty { tokens.append(word); word = "" } }
        for c in text.prefix(200_000) {
            if letters.contains(c) { flush(); tokens.append(String(c)) }
            else if c == "," || c.isWhitespace { flush() }
            else if c == "-" && !word.isEmpty && word.last != "e" && word.last != "E" { flush(); word = "-" }
            else { word.append(c) }
        }
        flush()
        var i = 0, command: Character = "M", now = CGPoint.zero, begun = CGPoint.zero, last: CGPoint?
        func take() -> Double? { guard i < tokens.count, let v = Node.real(tokens[i]) else { return nil }; i += 1; return v * unit }
        while i < tokens.count {
            if let c = tokens[i].first, tokens[i].count == 1, letters.contains(c) {
                command = c
                i += 1
                if c == "Z" || c == "z" { if !path.isEmpty { path.closeSubpath() }; now = begun; continue }
            }
            let off = command.isLowercase ? now : .zero, kind = command.uppercased()
            func point() -> CGPoint? { guard let x = take(), let y = take() else { return nil }; return CGPoint(x: off.x + x, y: off.y + y) }
            if path.isEmpty, kind != "M" { path.move(to: now) }
            switch kind {
            case "M": guard let p = point() else { return path }; path.move(to: p); now = p; begun = p; last = nil; command = command == "m" ? "l" : "L"
            case "L": guard let p = point() else { return path }; path.addLine(to: p); now = p; last = nil
            case "H": guard let x = take() else { return path }; now.x = off.x + x; path.addLine(to: now); last = nil
            case "V": guard let y = take() else { return path }; now.y = off.y + y; path.addLine(to: now); last = nil
            case "C": guard let a = point(), let b = point(), let p = point() else { return path }; path.addCurve(to: p, control1: a, control2: b); now = p; last = b
            case "S":
                guard let b = point(), let p = point() else { return path }
                path.addCurve(to: p, control1: last.map { CGPoint(x: 2 * now.x - $0.x, y: 2 * now.y - $0.y) } ?? now, control2: b); now = p; last = b
            case "Q": guard let c = point(), let p = point() else { return path }; path.addQuadCurve(to: p, control: c); now = p; last = nil
            default: return path
            }
        }
        return path
    }
}
