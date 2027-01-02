import CoreGraphics
import Foundation

/// Reads Alight Motion's scene XML. Layers are listed bottom first, times are milliseconds and sizes are pixels.
struct AlightMotion {
    private let b = Building()
    private let root: Node
    private let files: [String: Node]      // media, by the address layers use for it
    private let canvas: CGSize             // in units
    private let fonts: [String: String]    // fonts that came inside the file, by file name

    static func read(_ root: Node, name: String, fonts: [String: String] = [:]) throws -> Imported {
        guard root.name == "scene" else { throw ImportProblem.unknown }
        let reader = AlightMotion(root, fonts)
        var p = Project()
        let w = reader.width(root), h = reader.height(root)
        let title = root["title"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        p.name = title.isEmpty ? name : title
        p.width = Int(w); p.height = Int(h)
        p.fps = Int((root.number("fps") ?? 30).rounded().clamped(1, 240))
        if let c = root["bgcolor"].flatMap(Self.numbers), c.count == 4 { p.background = RGBA(r: c[0], g: c[1], b: c[2], a: 1) }
        p.beats = root.all("bookmark").compactMap { $0.number("t") }.map { $0 / 1000 }.sorted()
        let total = (root.number("totalTime") ?? 0) / 1000
        reader.scene(root, Scope(to: total > 0 ? min(total, 21_600) : 21_600, unit: 1080 / min(w, h)))
        guard !reader.b.layers.isEmpty else { throw ImportProblem.empty }
        return reader.b.finish(p, looksNamed: p.name, straight: true)
    }

    private init(_ root: Node, _ fonts: [String: String]) {
        self.root = root
        self.fonts = fonts
        var found: [String: Node] = [:]
        func look(_ n: Node, _ depth: Int) {
            for m in n.children {
                if m.name == "media", let uri = m["uri"] { found[uri] = m } else if depth < 30 { look(m, depth + 1) }
            }
        }
        look(root, 0)
        files = found
        let w = min(max(root.number("width") ?? 1920, 16), 8192), h = min(max(root.number("height") ?? 1080, 16), 8192)
        canvas = CGSize(width: w * 1080 / min(w, h), height: h * 1080 / min(w, h))
    }

    private func width(_ scene: Node) -> Double { min(max((scene.number("width") ?? 1920).rounded(), 16), 8192) }
    private func height(_ scene: Node) -> Double { min(max((scene.number("height") ?? 1080).rounded(), 16), 8192) }

    /// The name a picture, clip or song has inside the shared file or had on the other phone.
    static func file(_ uri: String, _ media: Node?) -> String {
        if let n = uri.split(separator: ":", maxSplits: 1).last, uri.hasPrefix("amproj:") { return String(n) }
        if let n = media?["filename"] ?? media?["title"], !n.isEmpty { return n }
        return uri.removingPercentEncoding?.split(whereSeparator: { $0 == "/" || $0 == ":" }).last.map(String.init) ?? "Clip"
    }

    // MARK: Values

    /// "1,2,3" or "#aarrggbb" (as r, g, b, a).
    private static func numbers(_ s: String) -> [Double]? {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("#") {
            guard let v = UInt64(t.dropFirst(), radix: 16), t.count == 9 || t.count == 7 else { return nil }
            let a = t.count == 9 ? Double(v >> 24 & 255) / 255 : 1
            return [Double(v >> 16 & 255) / 255, Double(v >> 8 & 255) / 255, Double(v & 255) / 255, a]
        }
        let parts = t.split(separator: ",").map { Node.real($0) }
        return parts.isEmpty || parts.contains { $0 == nil } ? nil : parts.compactMap { $0 }
    }

    /// A value that may move. In these files a curve belongs to the key it arrives at; in Milo to the key it leaves.
    private func track(_ node: Node?, _ normal: [Double], _ length: Double) -> [Animated] {
        func fill(_ v: [Double]) -> [Double] { normal.indices.map { v.count == 1 ? v[0] : $0 < v.count ? v[$0] : normal[$0] } }
        guard let node else { return normal.map { Animated($0) } }
        let keys = node.all("kf").compactMap { k -> (t: Double, v: [Double], e: String)? in
            guard let t = k.number("t"), abs(t) < 1e5, let v = k["v"].flatMap(Self.numbers) else { return nil }
            return (t, fill(v), k["e"] ?? "")
        }.sorted { $0.t < $1.t }
        guard !keys.isEmpty else { return (node["value"].flatMap(Self.numbers).map(fill) ?? normal).map { Animated($0) } }
        return Animated.tracks(keys.indices.map { i in
            (time: keys[i].t * length, values: keys[i].v, glide: i + 1 < keys.count ? Self.glide(keys[i + 1].e, b) : .ease(.linear))
        }, b)
    }

    static func glide(_ text: String, _ b: Building) -> Glide {
        var w = text.split(separator: " ").map(String.init)
        let back = w.first == "reverse"
        if back { w.removeFirst() }
        func n(_ i: Int, _ normal: Double) -> Double { i < w.count ? Node.real(w[i]) ?? normal : normal }
        switch w.first ?? "" {
        case "", "linear": return .ease(.linear)
        case "cubicBezier":
            return .ease(Ease(x1: n(1, 0).clamped(0, 0.95), y1: n(2, 0).clamped(-20, 20), x2: n(3, 1).clamped(0.05, 1), y2: n(4, 1).clamped(-20, 20)))
        case "step":
            let length = n(1, 1).clamped(0.01, 1), smooth = n(2, 0).clamped(0, 1)
            if length > 0.999, smooth < 0.01 { return .ease(.step) }
            let f = Curve.step(length, smooth)
            return smooth < 0.01 ? .steps(Int((1 / length).rounded(.up)), f) : .curve(points: 24, f)
        case "bounce":
            let f = Curve.bounce(n(1, 0).clamped(0, 10), n(2, 0).clamped(0, 0.95))
            return .curve(points: 32, back ? { 1 - f(1 - $0) } : f)
        case "cyclic": return .curve(points: 40, Curve.cyclic(n(1, 2 / 7).clamped(0.02, 4), n(2, 0).clamped(0, 1), n(3, 0.5).clamped(0.01, 0.99), n(4, 0).clamped(0, 1)))
        case "elastic": return .curve(points: 40, Curve.elastic(n(1, 0.25).clamped(0.02, 4), n(3, 0.5).clamped(0, 3), n(4, 1).clamped(0, 4)))
        default:
            b.notes.near("Speed curve “\(w[0])” became a smooth one")
            return .ease(.smooth)
        }
    }

    /// The app's springy curves. They go 0 to 1 over a time of 0 to 1.
    enum Curve {
        static func step(_ length: Double, _ smooth: Double) -> (Double) -> Double {
            { t in
                if t >= 1 { return 1 }
                let w = t.truncatingRemainder(dividingBy: length), edge = length * (1 - smooth)
                let s = length > edge ? ((w - edge) / (length - edge)).clamped(0, 1) : 0
                return min(t - w + s * s * (3 - 2 * s) * length, 1)
            }
        }
        static func bounce(_ first: Double, _ keep: Double) -> (Double) -> Double {
            { t in
                guard first > 0.001, t < 1 else { return 1 }
                let x = t + first / 2, last = first / 2 + 1
                var period = first, height = 1.0, start = 0.0
                for _ in 0..<60 {
                    if x <= start + period {
                        if period / 3 + start > last || (period < 0.1 && start + period > last) { return 1 }
                        let c = ((x - start) / period - 0.5) * 2
                        return c * c * height + 1 - height
                    }
                    start += period
                    period *= keep
                    height *= keep
                    if height < 0.005 || period < 1e-4 { return 1 }
                }
                return 1
            }
        }
        static func cyclic(_ length: Double, _ sharp: Double, _ skew: Double, _ decay: Double) -> (Double) -> Double {
            { t in
                let part = t.truncatingRemainder(dividingBy: length) / length, begun = t - part * length
                let bent = part < skew ? 0.5 * part / skew : 0.5 + (part - skew) / (1 - skew) / 2
                let round = 1 - (cos(2 * .pi * (begun + length * bent) / length) + 1) / 2, saw = 1 - abs(bent - 0.5) * 2
                var v = round * (1 - sharp) + saw * sharp
                if length / 4 + begun > 1 { v = 0 } else if length / 2 + begun < 1, begun + length * 3 / 4 > 1, part > skew { v = 1 }
                return v * (1 - t * decay) + t * decay
            }
        }
        static func elastic(_ length: Double, _ decay: Double, _ size: Double) -> (Double) -> Double {
            func swing(_ t: Double) -> Double { cos(.pi * t / length) * pow(abs(1 - max(t, 0.005)), decay * decay * 15 + 1) }
            let target = 1 - swing(length) * size
            return { t in
                if t >= 1 { return 1 }
                if t >= length { return 1 - swing(t) * size }
                let ramp = (1 - cos(.pi * t / length)) / 2
                return target * ramp
            }
        }
    }

    // MARK: Layers

    private static let kinds: Set<String> = ["shape", "text", "embedScene", "nullobj", "camera", "audio", "image", "video", "drawing"]

    private func scene(_ scene: Node, _ s: Scope) {
        let layers = scene.children.filter { Self.kinds.contains($0.name) }
        var ids: [String: UUID] = [:]
        for n in layers { if let id = n["id"] { ids[id] = UUID() } }
        for n in layers { layer(n, in: scene, s, ids) }
    }

    private func layer(_ n: Node, in scene: Node, _ s: Scope, _ ids: [String: UUID]) {
        if n.name == "camera" { b.notes.drop("Camera moves"); return }
        let from = (n.number("startTime") ?? 0) / 1000, until = (n.number("endTime") ?? 3000) / 1000
        let length = max(until - from, 0.001) * s.pace, unit = s.unit
        let label = n["label"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let uri = n["fillVideo"] ?? n["fillImage"] ?? n["source"] ?? n["src"]
        let fill = n["fillType"] ?? "", media = uri.flatMap { files[$0] }

        var l = Layer(name: label.isEmpty ? n.name.capitalized : label, kind: .null)
        if let id = n["id"].flatMap({ ids[$0] }) { l.id = id }
        l.start = s.zero + from * s.pace
        l.duration = length
        l.hidden = n["hidden"] == "true"
        l.parent = n["parent"].flatMap { ids[$0] }
        if l.parent == l.id { l.parent = nil }

        // Sizes are measured from the middle to the edge.
        let size = (property(n, "size").map { track($0, [100, 100], length) } ?? [Animated(100), Animated(100)]).map { $0.scaled(2) }
        var resized = false, pictured = false
        switch n.name {
        case "audio": l.kind = .audio
        case "text": text(n, &l, unit)
        case "embedScene": l.kind = .group
        case "nullobj": break
        case "drawing": b.notes.drop("Freehand drawings")
        default:
            pictured = n.name != "shape" || (fill == "media" && uri != nil)
            let isVideo = n.name == "video" || n["fillVideo"] != nil || media?["type"]?.hasPrefix("video") == true
            l.kind = pictured ? (isVideo ? .video : .image) : .shape
            resized = form(n, &l, size, unit, pictured, length)
        }
        if let uri, l.kind == .audio || pictured { b.wait(for: Self.file(uri, media), l.id) }
        if l.hasSpeed {
            l.trim = max((n.number("inTime") ?? 0) / 1000, 0)
            l[.speed] = Animated(((n.number("speed") ?? 1) / s.pace).clamped(0.05, 20))
            l[.volume] = (property(n, "volume") ?? n.first("gain")).map { track($0, [1], length)[0].scaled(100) } ?? Animated((n.number("volume") ?? 1) * 100)
        }
        if let mode = n["blending"], !mode.isEmpty, l.isVisual { l.blend = blend(mode) }

        place(n.first("transform"), &l, CGSize(width: width(scene), height: height(scene)), unit, length, resized ? size : nil)
        if l.kind != .group || fill == "color" { paint(n, fill, &l, length) }
        if l.kind == .text { lines(n, &l, unit) }
        if l.kind == .text || (l.kind == .shape && !resized && stroke(n, length) == nil) { b.sharpen(&l, canvas) }
        for e in n.all("effect") where e["hidden"] != "true" && e["enabled"] != "false" { effect(e, &l, length, unit, scene) }

        if let m = n.first("brushMask"), m["on"] != "false" { b.notes.drop("Brush masks") }

        guard l.kind == .group, let inner = n.first("scene"), s.depth < 12 else {
            b.add(l, s)
            if l.kind == .shape || pictured { border(n, l, s) }
            return
        }
        let w = width(inner) * unit, h = height(inner) * unit, shrink = min(1, canvas.width / w, canvas.height / h)
        if abs(w - canvas.width) > 1 || abs(h - canvas.height) > 1 { l.box = Box(width: w * shrink, height: h * shrink) }
        b.fit(&l, shrink)
        b.add(l, s)
        let pace = s.pace / (n.number("speed") ?? 1).clamped(0.05, 20)
        let window = (max(l.start, s.from), min(l.end, s.to))
        guard window.1 - window.0 > 0.001 else { return }
        self.scene(inner, Scope(group: l.id, zero: l.start - (n.number("inTime") ?? 0) / 1000 * pace, pace: pace, from: window.0, to: window.1, unit: unit * shrink, depth: s.depth + 1))
    }

    private func property(_ n: Node, _ name: String) -> Node? { n.children.first { $0.name == "property" && $0["name"] == name } }

    private func place(_ t: Node?, _ l: inout Layer, _ size: CGSize, _ unit: Double, _ length: Double, _ grown: [Animated]?) {
        let middle: [Double] = l.parent == nil ? [size.width / 2, size.height / 2, 0] : [0, 0, 0]
        let at = track(t?.first("location"), middle, length), pivot = track(t?.first("pivot"), [0, 0], length)
        l[.x] = at[0].scaled(unit, -middle[0] * unit)
        l[.y] = at[1].scaled(unit, -middle[1] * unit)
        if abs(at[2].at(0)) > 0.01 || at[2].keys.contains(where: { abs($0.value) > 0.01 }) { b.notes.near("Depth (Z position) was flattened") }
        l[.anchorX] = pivot[0].scaled(unit)
        l[.anchorY] = pivot[1].scaled(unit)
        l[.rotation] = track(t?.first("rotation"), [0], length)[0]
        l[.opacity] = track(t?.first("opacity"), [1], length)[0].scaled(100)
        let lean = track(t?.first("tilt"), [0, 0], length)
        l[.tiltX] = lean[0]; l[.tiltY] = lean[1]
        if track(t?.first("skew"), [0, 0], length).contains(where: { $0.still != 0 }) { b.notes.drop("Skew") }

        let scale = track(t?.first("scale"), [1, 1], length)
        let even = scale[0] == scale[1] && scale[0].value >= 0 && !scale[0].keys.contains { $0.value < 0 }
        if even { l[.scale] = scale[0].scaled(100) }
        if let grown, let box = l.box {
            func side(_ size: Animated, _ whole: Double, _ i: Int) -> Animated {
                even ? size.scaled(unit / whole * 100) : Animated.join([size, scale[i]]) { $0[0] * $0[1] * unit / whole * 100 }
            }
            l[.width] = side(grown[0], box.width, 0)
            l[.height] = side(grown[1], box.height, 1)
        } else if !even {
            l[.width] = scale[0].scaled(100)
            l[.height] = scale[1].scaled(100)
        }
    }

    private func text(_ n: Node, _ l: inout Layer, _ unit: Double) {
        l.kind = .text
        l.text = (n.first("content")?.text ?? n["text"] ?? "").trimmingCharacters(in: .newlines)
        l.size = (n.number("size") ?? 16) * 3 * unit
        let font = n["font"] ?? "", query = font.split(separator: "?").last.map(String.init) ?? font
        var parts: [String: String] = [:]
        for p in query.split(separator: "&") { let kv = p.split(separator: "=", maxSplits: 1).map(String.init); if kv.count == 2 { parts[kv[0]] = kv[1].replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? kv[1] } }
        let name = parts["name"] ?? font, brought = fonts[name.lowercased()]
        let found = brought.map { (font: $0, exact: true) } ?? Typeface.match(name, weight: parts["weight"].flatMap(Int.init))
        l.font = found.font
        if !found.exact, !name.isEmpty { b.notes.near("Font “\(name)” is not on this phone, so a similar one is used") }
        if let a = n["align"].flatMap({ Lettering.Align(rawValue: $0) }), a != .center { l.lettering = Lettering(align: a) }
    }

    /// Text sits in a box that is centred on the layer. Left and right mean the sides of that box.
    private func lines(_ n: Node, _ l: inout Layer, _ unit: Double) {
        let box = (n.number("wrapWidth") ?? 0) * unit
        if box > 1 {
            l.text = Building.wrap(l, box)
            let room = box - Double(Renderer.text(l, 1, room: 1e6).1.width)
            if room > 0, n["align"] == "left" || n["align"] == "right" { b.shift(&l, (n["align"] == "left" ? -0.5 : 0.5) * room) }
        }
        b.settle(&l, canvas)
    }

    /// The outline a shape is drawn with or a picture is cut to. True when the size itself moves.
    private func form(_ n: Node, _ l: inout Layer, _ size: [Animated], _ unit: Double, _ pictured: Bool, _ length: Double) -> Bool {
        func number(_ name: String, _ normal: Double) -> Double { track(property(n, name), [normal], length)[0].at(0) }
        func point(_ name: String, _ x: Double, _ y: Double) -> CGPoint {
            let v = track(property(n, name), [x, y], length)
            return CGPoint(x: v[0].at(0) * unit, y: v[1].at(0) * unit)
        }
        func use(_ path: CGPath) -> Bool {
            guard let made = Outline.box(path) else { l.hidden = true; return false }
            l.box = made.box
            l.size = made.size
            return false
        }
        let kind = n["s"] ?? (n.name == "shape" && !n.all("path").isEmpty ? "" : ".rect")
        switch kind {
        case ".poly", ".ngon": return use(Outline.star(Int(number("sideCount", 6)), outer: number("radius", 100) * unit, inner: nil, turn: number("offsetAngle", 0)))
        case ".star", ".multifoil":
            if kind == ".multifoil" { b.notes.near("Flower shapes became stars") }
            return use(Outline.star(Int(number("pointCount", 5)), outer: number("outerRadius", 100) * unit, inner: number("innerRadius", 50) * unit, turn: number("offsetAngle", 0)))
        case ".triangle": return use(Outline.polygon([point("p1", -100, 100), point("p2", 0, -100), point("p3", 100, 100)]))
        case ".quad": return use(Outline.polygon([point("p1", -100, -100), point("p2", 100, -100), point("p3", 100, 100), point("p4", -100, 100)]))
        case ".penta": return use(Outline.polygon([point("p1", -100, -100), point("p2", 0, -100), point("p3", 0, 0), point("p4", 100, 100), point("p5", -100, 100)]))
        case ".pie", ".arc":
            let a = number("startAngle", 0) * .pi / 180, z = number("endAngle", 90) * .pi / 180, path = CGMutablePath()
            if kind == ".pie" { path.move(to: .zero) }
            path.addArc(center: .zero, radius: max(number("radius", 100) * unit, 0.1), startAngle: a, endAngle: z, clockwise: false)
            path.closeSubpath()
            return use(path)
        case ".line":
            let path = CGMutablePath()
            path.move(to: point("p1", -100, 0))
            path.addLine(to: point("p2", 100, 0))
            return use(Outline.line(path, width: max(stroke(n, length)?.width ?? 4, 1) * unit))
        case ".arrow":
            let a = point("start", 0, 0), z = point("end", 100, 0), long = max(hypot(z.x - a.x, z.y - a.y), 0.1)
            let dx = (z.x - a.x) / long, dy = (z.y - a.y) / long, line = number("lineWidth", 20) * unit, head = number("headWidth", 40) * unit
            let neck = long - min(number("headLength", 30) * unit, long)
            func at(_ along: Double, _ off: Double) -> CGPoint { CGPoint(x: a.x + dx * along - dy * off, y: a.y + dy * along + dx * off) }
            return use(Outline.polygon([at(0, line), at(0, -line), at(neck, -line), at(neck, -head), at(long, 0), at(neck, head), at(neck, line)]))
        case "":
            let path = CGMutablePath()
            for p in n.all("path") { path.addPath(Outline.svg(p["d"] ?? p.text, unit: unit)) }
            return use(path)
        default: break
        }

        // The rest fill their size, which may move.
        func first(_ a: Animated) -> Double { a.keys.isEmpty ? abs(a.value) : a.keys.map { abs($0.value) }.max() ?? 1 }
        let w = max(first(size[0]), 0.5) * unit, h = max(first(size[1]), 0.5) * unit
        var box = Box(width: w, height: h)
        switch kind {
        case ".rect": l.shape = .rectangle
        case ".circle", ".ellipse": l.shape = .ellipse
        case ".roundrect":
            l.shape = .rounded
            box.corner = property(n, "cornerRadius") == nil ? number("roundness", 0.3).clamped(0, 1) / 2 : (number("cornerRadius", 25) * unit / min(w, h)).clamped(0, 0.5)
        case ".plus":
            let a = (number("stemSize", 50) * 2 * unit / max(w, h)).clamped(0.05, 1) / 2
            let lo = 0.5 - a, hi = 0.5 + a
            let p: [(Double, Double)] = [(lo, 0), (hi, 0), (hi, lo), (1, lo), (1, hi), (hi, hi), (hi, 1), (lo, 1), (lo, hi), (0, hi), (0, lo), (lo, lo)]
            if let made = Outline.box(Outline.polygon(p.map { CGPoint(x: ($0.0 - 0.5) * w, y: ($0.1 - 0.5) * h) })) { box.lines = made.box.lines }
        default:
            l.shape = .rectangle
            b.notes.near("Shape “\(kind.dropFirst())” became a rectangle")
        }
        box.shape = l.shape
        if pictured, n["mediaFillMode"] == "fit" { box.fill = false }
        l.box = box
        l.size = max(w, h) / 2
        return size.contains { !$0.keys.isEmpty || $0.value < 0 }
    }

    private func stroke(_ n: Node, _ length: Double) -> (width: Double, color: [Double])? {
        for s in n.all("path-stroke") + n.all("border") {
            let width = track(s.first("size"), [s.number("size") ?? 0], length)[0].at(0)
            if width > 0.01 { return (width, track(s.first("color"), s["color"].flatMap(Self.numbers) ?? [1, 1, 1, 1], length).map { $0.at(0) }) }
        }
        return nil
    }

    /// Lines around shapes are layers of their own in Milo, cut from the same outline.
    private func border(_ n: Node, _ l: Layer, _ s: Scope) {
        guard let edge = stroke(n, l.duration), n["s"] != ".line" else { return }
        var source = l
        source.kind = .shape
        source.shape = l.box?.shape == .rectangle ? l.shape : l.box?.shape ?? l.shape
        guard let made = Outline.box(Outline.line(Outline.path(of: source), width: edge.width * s.unit)) else { return }
        var line = l
        line.id = UUID()
        line.name = l.name + " outline"
        line.kind = .shape
        line.media = nil
        line.box = made.box
        line.size = made.size
        line.color = RGBA(r: edge.color[0], g: edge.color[1], b: edge.color[2], a: edge.color[3])
        line.effects = l.effects.filter { $0.type != "Fill" && $0.type != "Gradient Fill" }
        let path = [Wire.source] + line.effects.map(\.id) + [Wire.output]
        line.wires = zip(path, path.dropFirst()).map { Wire(from: $0, to: $1) }
        b.add(line, s)
    }

    private func paint(_ n: Node, _ fill: String, _ l: inout Layer, _ length: Double) {
        guard l.kind == .shape || l.kind == .text || l.kind == .group else { return }
        switch fill {
        case "none": l.color.a = 0
        case "gradient":
            guard let g = n.first("gradient"), let a = (g["startColor"] ?? g.first("startColor")?["value"]).flatMap(Self.numbers), let z = (g["endColor"] ?? g.first("endColor")?["value"]).flatMap(Self.numbers), a.count == 4, z.count == 4 else { return }
            b.gradient(a, z, Animated(90), Animated(100), &l)
        default:
            guard let node = n.first("fillColor") else { return }
            let c = track(node, [1, 1, 1, 1], length)
            if l.kind == .group || !c[0].keys.isEmpty {
                l.addEffect(.made("Fill", ["Red": c[0].scaled(100), "Green": c[1].scaled(100), "Blue": c[2].scaled(100)]))
            }
            l.color = RGBA(r: c[0].at(0), g: c[1].at(0), b: c[2].at(0), a: c[3].at(0))
        }
    }

    private func blend(_ mode: String) -> Blend {
        let known: [String: Blend] = [
            "normal": .normal, "multiply": .multiply, "screen": .screen, "overlay": .overlay, "soft-light": .softLight, "hard-light": .hardLight,
            "lighten": .lighten, "darken": .darken, "color-burn": .burn, "color-dodge": .dodge, "linear-dodge": .add, "add": .add, "plus": .add,
            "diff": .difference, "difference": .difference, "exclusion": .exclusion, "exclude": .maskOut, "mask": .mask,
            "hue": .hue, "saturation": .saturation, "color": .color, "luminance": .luminosity, "luminosity": .luminosity]
        if let m = known[mode] { return m }
        let close: [String: Blend] = ["linear-burn": .burn, "lighter-color": .lighten, "darker-color": .darken, "vivid-light": .hardLight, "linear-light": .hardLight, "pin-light": .hardLight, "hard-mix": .hardLight, "subtract": .difference]
        b.notes.near("Blend mode “\(mode)” became \((close[mode] ?? .normal).rawValue)")
        return close[mode] ?? .normal
    }

    // MARK: Effects

    private static let alias = ["blur": "gaussianblur", "directionalblur": "dblur", "rgbsplit": "rgbsep", "brightnesscontrast": "brightcont", "saturationvibrance": "satvib",
                                "solid": "solidcolor", "pulsesize": "pulsate", "randomjitter": "jitter", "twirl": "swirl", "bulge": "pinchbulge", "rastertransform": "transform"]

    private func effect(_ e: Node, _ l: inout Layer, _ length: Double, _ unit: Double, _ scene: Node) {
        guard let id = e["id"], !id.isEmpty else { return }
        let full = id.replacingOccurrences(of: "com.alightcreative.", with: "").replacingOccurrences(of: "effects.", with: "")
        var name = full
        while let c = name.last, c.isNumber { name.removeLast() }
        // Maki Motion names its own effects differently, and add-ons by who made them.
        let maki = name.hasPrefix("maki."), title = e["name"] ?? full
        if maki { name.removeFirst(5); name = Self.alias[name] ?? name }
        if name.hasPrefix("user.") { name = name.split(separator: ".").last.map(String.init) ?? name }

        func v(_ key: String, _ normal: Double) -> Animated { track(property(e, key), [normal], length)[0] }
        func pair(_ key: String, _ x: Double, _ y: Double) -> [Animated] { track(property(e, key), [x, y], length) }
        func color(_ key: String, _ normal: [Double]) -> [Animated] { track(property(e, key), normal, length) }
        func on(_ key: String, _ normal: Bool) -> Bool { property(e, key)?["value"].map { $0 == "true" || $0 == "1" } ?? normal }
        func add(_ type: String, _ values: [String: Animated] = [:]) { l.addEffect(.made(type, values)) }
        func near(_ type: String) { b.notes.near("\(type) stands in for “\(title)”") }

        // Movement effects push the layer across the scene. Milo moves the picture inside the layer, so size and turn are taken out.
        let middle = length / 2, size = max(abs(l[.scale].at(middle) * l[.width].at(middle)) / 1e4, 0.05)
        func far(_ a: Animated) -> Animated { a.scaled(unit / size) }
        func way(_ a: Animated) -> Animated { a.scaled(1, -l[.rotation].at(middle)) }
        let wide = width(scene) * unit
        /// A color as the three values an effect keeps it in.
        func tone(_ name: String, _ key: String, _ normal: [Double]) -> [String: Animated] {
            Dictionary(uniqueKeysWithValues: zip(["R", "G", "B"], color(key, normal)).map { ("\(name) \($0)", $1.scaled(100)) })
        }
        /// A point counted from the middle, in percent of the canvas.
        func spot(_ key: String, _ x: String = "Center X", _ y: String = "Center Y", _ at: (Double, Double) = (0, 0)) -> [String: Animated] {
            let p = pair(key, at.0, at.1)
            return [x: p[0].scaled(100 / width(scene), 50), y: p[1].scaled(100 / height(scene), 50)]
        }
        func like(_ type: String, _ parts: [String: Animated]...) { add(type, parts.reduce(into: [:]) { $0.merge($1) { $1 } }); near(type) }
        func flag(_ key: String, _ normal: Bool = false) -> Animated { Animated(on(key, normal) ? 1 : 0) }

        switch name {
        case "lumakey": add("Luma Key", ["Level": v("threshold", 0.4).scaled(100), "Softness": v("softness", 0.15).scaled(100)])
        case "mirror" where maki:
            // The bigger side is the one that can fill the picture.
            let at = pair("center", 0.5, 0.5), a = v("angle", 90), turn = a.at(0) * .pi / 180
            let side = (at[0].at(0) - 0.5) * sin(turn) + (at[1].at(0) - 0.5) * cos(turn) < 0
            add("Mirror", ["Angle": a, "Center X": at[0].scaled(100), "Center Y": at[1].scaled(100), "Side": Animated(side ? 1 : 0)]); near("Mirror")
        case "textprogress": add("Text Progress", ["Start": v("start", 0).scaled(100), "End": v(maki ? "progress" : "end", 1).scaled(100), "Cursor": v("cursor", 0)])
        case "dissolve-digital-damage":
            add("Digital Dissolve", ["Amount": v("completion", 0.5).scaled(100), "Block": v("blockSize", 48), "Strength": v("glitchStrength", 0.72).scaled(130),
                                     "Split": v("chromaSplit", 0.7).scaled(30), "Rate": v("speed", 1).scaled(12), "Seed": v("seed", 19)]); near("Digital Dissolve")
        case "3d-tilt":
            l[.tiltX] = Animated.join([l[.tiltX], v("tiltX", 20)]) { $0[0] + $0[1] }
            l[.tiltY] = Animated.join([l[.tiltY], v("tiltY", 25)]) { $0[0] - $0[1] }
            if v("zoom", 1).still != 1 { add("Transform", ["Scale": v("zoom", 1).scaled(100)]) }
            near("Tilt")
        case "edge-rays-ultra-motion": add("Deep Glow", ["Amount": v("intensity", 1).scaled(40), "Radius": v("reach", 0.2).scaled(300), "Threshold": v("threshold", 0.6).scaled(100)]); near("Deep Glow")
        case "gaussianblur", "maskblur":
            add("Gaussian Blur", ["Radius": v("strength", 0.15).scaled(80 * unit)])
            if name == "maskblur" { near("Gaussian Blur") }
        case "boxblur", "fastboxblur": like("Box Blur", ["Radius": v("strength", 0.15).scaled(80 * unit)])
        case "innerblur": like("Inner Blur", ["Radius": v("strength", 0.15).scaled(80 * unit)])
        case "lensblur": like("Lens Blur", ["Radius": v("strength", 0.15).scaled(80 * unit)])
        case "dblur": add("Directional Blur", ["Length": v("strength", 0.15).scaled(162), "Angle": v("angle", 0)])
        case "zoomblur": add("Zoom Blur", ["Amount": v("strength", 0.15).scaled(100)])
        case "chromaticzoomblur": like("Chromatic Zoom Blur", ["Amount": v("strength", 0.15).scaled(200)], spot("centerPoint"))
        case "spinblur": like("Spin Blur", ["Angle": v("angle", 5).scaled(2)], spot("centerPoint"))
        case "vortexblur", "chromaticvortexblur": like("Vortex Blur", ["Angle": v("strength", 0.1).scaled(300), "Zoom": Animated(0)], spot("centerPoint"))
        case "warpblur": like("Warp Blur", ["Length": v("intensity", 0.25).scaled(360), "Scale": v("scale", 1).scaled(260), "Speed": Animated(0)])
        case "streakstrips": like("Streak Strips", ["Strip size": v("amount", 10).scaled(2.6)])
        case "streaks": like("Linear Streaks", ["Length": v("strength", 0.15).scaled(wide), "Angle": v("angle", 0)])
        case "streaks-zoom": like("Zoom Streaks", ["Length": v("strength", 0.15).scaled(300)], spot("centerPoint"))
        case "streaks-spin": like("Spin Streaks", ["Turn": v("angle", 5).scaled(2)], spot("centerPoint"))
        case "rays": like("Rays", ["Length": v("strength", 0.15).scaled(300), "Strength": v("intensity", 1).scaled(400), "Threshold": v("threshold", 0.6).scaled(70)], spot("centerPoint"))
 add("RGB Split", ["Distance": v("strength", 0.15).scaled(wide / 8), "Angle": v("angle", 0)])
        case "exposure": add("Exposure / Gamma", ["Exposure": v("exposure", 0), "Offset": v("offset", 0).scaled(100), "Gamma": v("gamma", 1).scaled(100)])
        case "brightcont": like("Brightness / Contrast", ["Brightness": v("brightness", 0).scaled(100), "Contrast": v("contrast", 0).scaled(100)])
        case "satvib": like("Saturation / Vibrance", ["Saturation": v("saturation", 0).scaled(100), "Vibrance": Animated(0)])
        case "coloradj": like("Color Adjust", ["Brightness": v("brightness", 0).scaled(50), "Contrast": v("contrast", 0).scaled(100, 100), "Saturation": v("saturation", 0).scaled(100, 100)])
        case "colorbalance":
            func part(_ name: String, _ end: String) -> [String: Animated] { ["\(name) red": v("cr" + end, 0).scaled(100), "\(name) green": v("mg" + end, 0).scaled(100), "\(name) blue": v("yb" + end, 0).scaled(100)] }
            like("Color Balance", part("Shadows", "Low"), part("Midtones", "Mid"), part("Highlights", "High"))
        case "colortemperature": like("Color Temperature", ["Temperature": v("temperature", 6.5).scaled(-25, 162.5)])
        case "colorize", "colortint":
            let t = color("tint", [210, 0.6, 0])
            like("Colorize", ["Hue": t[0], "Saturation": t[1].scaled(100), "Lightness": t[2].scaled(100), "Amount": Animated(name == "colorize" ? 100 : 50)])
        case "colorhot": like("Hot Color")
        case "highlightshadow": like("Highlights and Shadows", ["Highlights": v("highlights", 1).scaled(-100, 100), "Shadows": v("shadows", 1).scaled(100, -100)])
        case "gradientmap":
            let a = color("color1", [0.93, 0.33, 0.2, 1]), z = color("color2", [1, 0.93, 0.53, 1])
            let mid = Dictionary(uniqueKeysWithValues: ["R", "G", "B"].enumerated().map { i, n in ("Middle \(n)", Animated.join([a[i], z[i]]) { ($0[0] + $0[1]) * 50 }) })
            add("Gradient Map", tone("Dark", "color1", [0.93, 0.33, 0.2, 1]).merging(mid) { $1 }.merging(tone("Light", "color2", [1, 0.93, 0.53, 1])) { $1 })
        case "palettemap":
            like("Palette Map", tone("Color 1", "color1", [0, 0, 0, 1]), tone("Color 2", "color2", [0.33, 0.33, 1, 1]), tone("Color 3", "color3", [0.33, 1, 0.33, 1]), tone("Color 4", "color5", [1, 0.33, 0.33, 1]), tone("Color 5", "color8", [1, 1, 1, 1]))
        case "posterize": like("Posterize", ["Levels": v("stepCount", 10)])
        case "threshold":
            let flipped = on("invert", false), black = Animated(0), white = Animated(100)
            func grey(_ n: String, _ a: Animated) -> [String: Animated] { ["\(n) R": a, "\(n) G": a, "\(n) B": a] }
            like("Threshold", ["Level": v("threshold", 0.4).scaled(100), "Softness": v("feather", 0).scaled(100)], grey("Dark", flipped ? white : black), grey("Light", flipped ? black : white))
        case "spotcolor": like("Spot Color", ["Tolerance": v("threshold", 0.25).scaled(60), "Softness": v("feather", 0.25).scaled(60), "Rest": v("saturation", 0).scaled(100)], tone("Keep", "color", [1, 0, 0, 1]))
        case "replacecolor": like("Replace Color", ["Tolerance": v("threshold", 0.25).scaled(60), "Softness": v("feather", 0.25).scaled(60)], tone("From", "oldcolor", [1, 0, 0, 1]), tone("To", "newcolor", [0, 0, 1, 1]))
        case "channelmap": add("Channel Remap (RGB)", ["Red from": v("red", 0), "Green from": v("green", 1), "Blue from": v("blue", 2)])
        case "channelmaphsv": add("Channel Remap (HSV)", ["Hue from": v("hue", 0), "Saturation from": v("sat", 1), "Value from": v("val", 2)])
        case "rgb-mixer":
            func row(_ n: String, _ key: String, _ normal: [Double]) -> [String: Animated] { Dictionary(uniqueKeysWithValues: zip(["red", "green", "blue"], color(key, normal)).map { ("\(n) \($0)", $1.scaled(100)) }) }
            like("Channel Mixer", row("Red out", "rmix", [1, 0, 0, 1]), row("Green out", "gmix", [0, 1, 0, 1]), row("Blue out", "bmix", [0, 0, 1, 1]))
        case "spectralmap": like("Spectral Map", ["Shift": v("phase", 0).scaled(360), "Spread": v("repeat", 1).scaled(100)])
        case "irridescence": like("Iridescence")
        case "fourcolorgradient":
            like("Four-color Gradient", tone("Top left", "color1", [1, 0, 0, 1]), tone("Top right", "color2", [0, 1, 0, 1]), tone("Bottom right", "color3", [0, 0, 1, 1]), tone("Bottom left", "color4", [1, 0, 1, 1]), ["Opacity": v("alpha", 1).scaled(100)])
 add("Hue Shift", ["Degrees": v("hue", 0)])
        case "invert": add("Invert")
        case "solidcolor":
            let c = color("color", [1, 1, 1, 1])
            add("Fill", ["Red": c[0].scaled(100), "Green": c[1].scaled(100), "Blue": c[2].scaled(100), "Amount": v("alpha", 1).scaled(100)])
        case "gradientoverlay":
            add("Gradient Overlay", tone("Color A", "color1", [0.93, 0.33, 0.2, 1]).merging(tone("Color B", "color2", [1, 0.93, 0.53, 1])) { $1 }.merging([
                "Angle": v("angle", 0), "Size": v("scale", 1).scaled(100), "Shape": v("gradType", 0), "Opacity": v("alpha", 0.75).scaled(100)]) { $1 }); near("Gradient Overlay")
        case "chromakey-adv":
            like("Advanced Chroma Key", ["Key hue": Animated(Tint(color("c1color", [0, 1, 0, 1]).map { $0.at(0) }).hue), "Tolerance": v("c1threshold", 0.1).scaled(150, 20), "Softness": v("c1feather", 0.05).scaled(100, 5)])
        case "spill-cleanup": like("Key Spill Cleaner")
        case "lumastamper":
            like("Luma Stamper", ["Level": v("clipLow", 0).scaled(100), "Softness": Animated.join([v("clipLow", 0), v("clipHigh", 0)]) { max(1 - $0[0] - $0[1], 0.01) * 100 }, "Keep": flag("invert"), "Paint with": Animated(1)], tone("Color", "color", [1, 0.33, 0.4, 1]))
        case "feather": like("Feather", ["Radius": v("strength", 0.15).scaled(160 * unit)])
        case "mattechoke": like("Matte Choker", ["Choke": v("choke", 5).scaled(unit), "Softness": v("feather", 0).scaled(unit)])
        case "mattefringe": like("Matte Fringe", ["Width": v("thickness", 5).scaled(unit)])
        case "solidmatte": like("Solid Matte", tone("Color", "color", [0.18, 0.12, 0.96, 1]), ["Opacity": v("alpha", 1).scaled(100), "Space around": Animated(0)])
        case "fillbehind":
            like("Fill Behind", ["Blur": v("strength", 0.3).scaled(160), "Zoom": v("bgScale", 1).scaled(100), "Picture size": v("fgScale", 1).scaled(100), "Brightness": v("brightness", 0).scaled(100), "Saturation": v("saturation", 0).scaled(100, 100), "Tint amount": v("tintStrength", 0).scaled(100)], tone("Tint", "tintColor", [1, 0.33, 0.4, 1]))
        case "radialwipe":
            like("Radial Wipe", ["Start": v("progress", 45), "End": Animated(100), "Turn": v("offset", 0), "Softness": v("feather", 0).scaled(100)], spot("centerPoint"))
        case "dissolve", "checkerdissolve":
            // These say how much is left, Milo says how far along it is.
            like(name == "dissolve" ? "Dissolve" : "Block Dissolve", ["Progress": v("amount", 0.75).scaled(-100, 100), "Seed": v("seed", 0)], name == "dissolve" ? ["Size": Animated(20)] : ["Block": v("size", 10).scaled(unit)])
        case "chromakey":
            add("Green Screen", ["Key hue": Animated(Tint(color("keyColor", [0, 1, 0, 1]).map { $0.at(0) }).hue), "Tolerance": v("threshold", 0.1).scaled(150, 20), "Softness": v("feather", 0.05).scaled(100, 5)])
            near("Green Screen")
        case "edgeglow", "findedges-edgeglow": like("Edge Glow")
        case "findedges": like("Find Edges")
        case "cartoon": like("Cartoon")
        case "glow", "outerglow": like("Glow", ["Strength": v("alpha", 0.75).scaled(130), "Radius": v("radius", 100).scaled(0.45 * unit)], tone("Color", "color", [1, 1, 0.67, 1]))
        case "inner-glow": like("Inner Glow", ["Strength": v("alpha", 0.9).scaled(100), "Radius": v("radius", 50).scaled(0.5 * unit)], tone("Color", "color", [1, 1, 0.67, 1]))
        case "lightglow": like("Light Glow", ["Strength": v("intensity", 1).scaled(140), "Radius": v("strength", 0.25).scaled(240), "Threshold": v("threshold", 0.7).scaled(60)])
        case "darkglow": like("Dark Glow", ["Radius": v("strength", 0.25).scaled(200)])
        case "softglow": like("Soft Glow", ["Radius": v("strength", 0.1).scaled(350), "Strength": v("brightness", 1).scaled(65)])
        case "deepglow": like("Deep Glow", ["Amount": v("intensity", 1).scaled(80), "Radius": v("strength", 0.25).scaled(240), "Threshold": v("threshold", 0.5).scaled(100)])
        case "glowscan": like("Glow Scan", tone("Color", "fillColor", [0, 0.53, 1, 1]))
        case "electricedges": like("Electric Edges", ["Spread": v("disort", 0.5).scaled(52), "Line": v("thickness", 0.8).scaled(4), "Speed": Animated(3)], tone("Color", "color1", [1, 0.47, 1, 1]))
        case "energybeam", "lightning":
            let bolt = name == "lightning", near = bolt ? 400.0 : 200.0
            like(bolt ? "Lightning" : "Energy Beam", spot("start", "Start X", "Start Y", (-near, -near)), spot("end", "End X", "End Y", (near, near)), tone("Color", "color1", bolt ? [0, 0, 1, 1] : [1, 0.47, 1, 1]), ["Evolution": v("evolution", 0), "Speed": Animated(bolt ? 0 : 4)])
        case "lensflare": like("Lens Flare", spot("position", "Center X", "Center Y", (250, -250)), ["Size": v("radius", 1).scaled(100), "Strength": v("brightness", 3).scaled(100 / 3)], tone("Color", "color", [0.18, 0.12, 0.96, 1]))
        case "radialrays":
            like("Radial Rays", spot("position"), ["Count": v("pointCount", 5), "Width": v("rayWidth", 0.5).scaled(100), "Spin": Animated(0), "Inner radius": v("innerRadius", 0).scaled(wide / 2), "Opacity": v("alpha", 1).scaled(100)], tone("Color", "color", [0.18, 0.12, 0.96, 1]))
        case "longshadow": like("Long Shadow", ["Length": v("size", 0.15).scaled(wide), "Angle": v("angle", 45), "Fade": v("fade", 0).scaled(100), "Opacity": v("alpha", 1).scaled(100)], tone("Color", "color", [0, 0, 0, 1]))
        case "radialshadow": like("Radial Shadow", spot("light", "Center X", "Center Y", (0, -100)), ["Length": v("size", 0.25).scaled(300), "Fade": v("fade", 0).scaled(100), "Opacity": v("alpha", 1).scaled(100)], tone("Color", "color", [0, 0, 0, 1]))
        case "bumpmap": like("Bump Map", ["Strength": v("height", 0.1).scaled(1200), "Shine": v("shine", 0.8).scaled(70)])
        case "glass": like("Smooth Bevel", ["Width": v("radius", 50).scaled(0.6 * unit), "Shine": v("shine", 0.8).scaled(70)])
        case "ominoglass": like("Glass", ["Pattern": Animated(2), "Amount": v("refraction", 5).scaled(26), "Size": v("featureSize", 100).scaled(unit)])
        case "ominodiff": like("Retro Dither", ["Colors": Animated(1)])
        case "bendwarp": like("Bend", ["Angle": v("amount", 0)])
        case "circularripple": like("Circular Ripple", ["Length": Animated(wide / max(v("frequency", 20).at(0), 1)), "Height": v("strength", 0.025).scaled(wide), "Speed": Animated(0), "Reach": v("radius", 0.3).scaled(wide)], spot("centerPoint"))
        case "fractalwarp": like("Fractal Warp", ["Amount": v("mag", 0.2).scaled(150), "Scale": v("scale", 1).scaled(320), "Speed": Animated(0)])
        case "turbulentdisplace", "gradientdisplace":
            like("Turbulent Displace", ["Amount": v("intensity", 0.25).scaled(520), "Size": v("scale", 1).scaled(240), "Speed": Animated(0), "Evolution": v("evolution", 0), "Way": Animated(0)])
        case "pinchbulge": like("Pinch/Bulge", ["Strength": v("strength", -0.9).scaled(-66), "Radius": v("radius", 0.3).scaled(wide)], spot("centerPoint"))
        case "pinchbulgeinside": like("Inner Pinch/Bulge", ["Strength": v("strength", 0.5).scaled(-66), "Radius": v("radius", 0.3).scaled(wide)], spot("centerPoint"))
        case "fisheye": like("Lens", ["Curve": v("strength", -0.9).scaled(-60)])
        case "mirror": like("Mirror")
        case "polar": like("Polar Coordinates")
        case "squeeze": like("Squeeze", ["Amount": v("strength", 0).scaled(100)])
        case "stretch": add("Stretch Axis", ["Stretch": v("scale", 1).scaled(100), "Angle": v("angle", 0)])
        case "stretchsegment":
            let at = v("offset", 0).scaled(unit / max(wide, 1) * 100, 50)
            like("Stretch Segment", ["Start": at, "End": at, "Stretch": v("stretch", 10).scaled(unit), "Angle": v("angle", 0)])
        case "offset":
            let at = pair("offset", 0, 0)
            like("Offset", ["X": at[0].scaled(100 / width(scene)), "Y": at[1].scaled(100 / height(scene))])
        case "checker": like("Checker", ["Size": v("amount", 10).scaled(4), "Angle": v("angle", 0), "Background": Animated(0)], tone("Color", "color", [0.18, 0.12, 0.96, 1]))
        case "stripes": like("Stripes", ["Size": v("amount", 10).scaled(4), "Width": v("width", 0.5).scaled(100), "Angle": v("angle", 45).scaled(1, 90), "Speed": Animated(0), "Background": Animated(0)], tone("Color", "color", [0.18, 0.12, 0.96, 1]))
        case "grid": like("Grid", ["Size": v("spacing", 0.1).scaled(wide), "Width": Animated.join([v("width", 0.005), v("spacing", 0.1)]) { $0[0] / max($0[1], 0.001) * 100 }, "Background": Animated(0)], tone("Color", "color", [0.18, 0.12, 0.96, 1]))
        case "dots": like("Dots", ["Width": v("radius", 0.2).scaled(200)], tone("Color", "color", [1, 1, 1, 1]), tone("Background color", "color2", [0, 0, 0, 1]))
        case "ribbon": like("Ribbon", ["Width": v("width", 0.2).scaled(200), "Angle": v("angle", 0), "Speed": Animated(0), "Background": Animated(0)], tone("Color", "color", [0.18, 0.12, 0.96, 1]))
        case "blocknoise": like("Block Noise", ["Size": v("size", 20).scaled(unit), "Opacity": v("amount", 0.25).scaled(100)])
        case "noise": like("Film Grain", ["Amount": v("amount", 0.25).scaled(100), "Color": Animated(on("mono", true) ? 0 : 1)])
        case "clouds", "turbulence", "ridges":
            like(name == "ridges" ? "Fractal Ridges" : name == "clouds" ? "Clouds" : "Turbulence", ["Size": v("scale", 1).scaled(300), "Speed": Animated(0), "Evolution": v("evolution", 0), "Opacity": v("alpha", 1).scaled(100)],
                 tone("Background color", "color1", [0, 0, 0, 1]), tone("Color", "color2", [1, 1, 1, 1]))
        case "voronoi": like("Voronoi Cells", ["Evolution": v("phase", 0), "Speed": Animated(0)], tone("Color", "color", [1, 1, 1, 1]), tone("Background color", "color2", [0, 0, 0, 1]))
        case "volumetricclouds": like("Volumetric Clouds", tone("Light", "lightColor", [1, 1, 1, 1]), tone("Shadow", "shadowColor", [0, 0, 0, 1]))
        case "starfield": like("Starfield")
        case "simplestars": like("Simple Starfield", tone("Color", "color", [1, 1, 1, 1]))
        case "grunge": like("Grunge")
        case "contour": like("Contour Lines", ["Line width": v("width", 5).scaled(unit), "Keep image": Animated(0)], tone("Color A", "color", [0.18, 0.12, 0.96, 1]))
        case "contourgrad": like("Contour Gradient", tone("Color A", "color1", [0.98, 0.91, 0.4, 1]), tone("Color B", "color2", [0.95, 0.4, 0.32, 1]))
        case "contourstrips": like("Contour Strips", ["Count": v("amount", 10)], tone("Color A", "color1", [1, 0.6, 0.2, 1]), tone("Color B", "color2", [0.67, 0.2, 0.6, 1]))
        case "halftonedots", "halftonelines":
            like(name == "halftonedots" ? "Halftone Dots" : "Halftone Lines", ["Size": Animated(wide / max(v("amount", 100).at(0), 4)), "Angle": v("angle", 45)], tone("Ink", "color1", [0.07, 0.2, 0.33, 1]), tone("Paper", "color2", [1, 0.93, 0.87, 1]))
        case "halftonedotscmyk": like("CMYK Halftone Dots", ["Size": Animated(wide / max(v("amount", 100).at(0), 4)), "Angle": v("angle", 45)])
        case "roughenedges": like("Roughen Edges", ["Amount": v("strength", 0.2).scaled(300), "Evolution": v("evolution", 0)])
        case "smoothedges": like("Smooth Edges", ["Radius": v("strength", 0.02).scaled(wide / 2)])
        case "kaleidoscope": like("Kaleidoscope", ["Slices": v("rcount", 6), "Turn": v("offsetAngle", 0)], spot("centerPoint"))
        case "hextile", "hexarray": like("Hexagon Tiling", ["Size": v("size", 30).scaled(8)])
        case "hexrotate": like("Hexagon Tile Rotate", ["Turn": v("rotate", 45), "Size": v("size", 10).scaled(20)])
        case "hexshift": like("Hexagon Tile Shift", ["Distance": v("strength", 0.1).scaled(wide), "Size": v("size", 10).scaled(20)])
        case "tilerotate": like("Tile Rotate", ["Turn": v("rotation", 45), "Size": v("amount", 10).scaled(20)])
        case "tileshift": like("Tile Shift", ["Distance": v("strength", 0.1).scaled(wide), "Size": v("amount", 10).scaled(20), "Angle": v("angle", 0)])
        case "repeat", "repeat.line":
            let at = pair(name == "repeat" ? "offset" : "position", name == "repeat" ? 0 : 500, 0), n = name == "repeat" ? v("count", 10).at(0) : max(v("count", 5).at(0) - 1, 1)
            if name == "repeat" { like("Repeat", ["Count": v("count", 10), "X": at[0].scaled(unit), "Y": at[1].scaled(unit), "Turn": v("angle", 0), "Scale": v("scale", 1).scaled(100), "Fade": Animated(0)]) }
            else {
                // The last copy lies at the position, so each step is its share of the way.
                let step = Animated.join(at) { hypot($0[0], $0[1]) * unit / n }
                like("Linear Repeat", ["Count": v("count", 5), "From": Animated(1), "Distance": step, "Angle": Animated.join(at) { atan2($0[1], $0[0]) * 180 / .pi }])
            }
        case "repeat.radial": like("Radial Repeat", ["Count": v("count", 8), "Radius": v("radius", 300).scaled(unit), "Start angle": v("startAngle", 0), "Scale": v("baseScale", 1).scaled(100)])
        case "repeat.grid":
            let at = pair("position", 500, 500), n = max(v("count", 5).at(0), 1)
            like("Grid Repeat", ["Columns": v("count", 5), "Rows": v("count", 5), "Gap X": at[0].scaled(unit / max(n - 1, 1)), "Gap Y": at[1].scaled(unit / max(n - 1, 1)), "Scale": Animated(100)])
        case "repeat.scatter": like("Scatter Repeat", ["Count": v("count", 20), "Width": v("radius", 300).scaled(2 * unit), "Height": v("radius", 300).scaled(2 * unit), "Scale": Animated(100), "Scale variation": Animated(0), "Turn variation": Animated(0), "Seed": v("scatterSeed", 0)])
        case "repeat.path": like("Repeat Along Path", ["Count": v("count", 25), "Shift": v("pathPhase", 0), "Scale": Animated(100)])
        case "cube", "box", "cylinder", "ellipsoid", "heart", "hexprism", "hollowbox", "octahedron", "plus", "pyramid", "ring", "starpoly", "starprism", "torus", "triprism", "spherize":
            let solid = ["cube": "Cube", "box": "3D Box", "cylinder": "Cylinder", "ellipsoid": "Ellipsoid", "heart": "Heart Prism", "hexprism": "Hexagonal Prism", "hollowbox": "Hollow Box", "octahedron": "Octahedron", "plus": "Three-axis Cross",
                         "pyramid": "Pyramid", "ring": "Ring", "starpoly": "Star Polyhedron", "starprism": "Star Prism", "torus": "Torus", "triprism": "Pyramid", "spherize": "Spherize"][name] ?? "Cube"
            let turn = color("rotate", [0, 0, 0]), lean = color("orient", [0, 0, 0, 1]).map { $0.at(0) }, more = Self.angles(lean)
            like(solid, ["Turn X": turn[0].scaled(1, more.0), "Turn Y": turn[1].scaled(1, more.1), "Turn Z": turn[2].scaled(1, more.2)])
        case "extrude": like("Raster Extrude", ["Depth": v("depth", 0.1).scaled(wide / 2)], tone("Side color", "interiorColor", [0.2, 0.4, 0.67, 1]))
        case "curl", "pagecurl":
            like(name == "curl" ? "Curl" : "Page Curl", ["Progress": name == "curl" ? v("offset", 0.5).scaled(100) : v("progress", 0.4).scaled(100), "Angle": v("angle", name == "curl" ? 0 : 38)], name == "curl" ? [:] : tone("Paper", "backColor", [0.53, 0.53, 0.53, 1]))
        case "tunnel": like("Tunnel", ["Speed": Animated(0), "Twist": v("twirl", 0).scaled(10), "Darkness": v("fog", 1).scaled(80)])
        case "360-reorient-sphere": like("360 Reorient Sphere")
        case "vrplayer", "vrcombined": like("360 Viewer")
        case "blink": add("Blink", ["Speed": v("freq", 2), "Hidden opacity": Animated(0)])
        case "pulseopacity": add("Pulse Opacity", ["Lowest": v("strength", 1).scaled(-100, 100), "Speed": v("freq", 2), "Phase": v("phase", 0)])
        case "perlindisplace": like("Auto-Shake", ["Strength": far(v("mag", 25)), "Speed": v("freq", 2), "Roughness": Animated(0)])
        case "randomdisplace": like("Random Displacement", ["Distance": far(v("mag", 50)), "Seed": v("seed", 0)])
        case "magnifybg": like("Copy Background", ["Zoom": v("scale", 1).scaled(100)])
        case "drawing.progress": add("Drawing Progress", ["Start": v("start", 0), "End": v("end", 100)])
        case "drawing.stroketaper": like("Stroke Taper")
        case "repeat.echokf": like("Echo Keyframes", ["Count": v("count", 1), "Delay": v("seconds", 0.5), "Fade": Animated(0)])
        case "timequant": add("Time Quantization", ["Steps a second": v("stepsPerSecond", 5)])
        case "counter": like("Count Up/Down", ["From": v("offset", 0), "A second": v("scale", 1)])
        case "timecode": like("Timecode", ["Frames": flag("frames", true)])
        case "textspacing": add("Text Spacing", ["Letters": v("letterspacing", 0).scaled(100), "Lines": v("linespacing", 1).scaled(100)])
        case "textrand": like("Text Randomizer", ["Amount": v("amount", 0).scaled(100), "Rate": Animated(12), "Seed": v("seed", 0)])
        case "vignette": add("Vignette", ["Amount": v("strength", 0.8).scaled(100), "Size": v("scale", 0.95).scaled(85)]); near("Vignette")
        case "pixelate", "mosaic":
            add("Pixelate", ["Size": v("size", 20).scaled(unit)])
            if name == "mosaic" { near("Pixelate") }
        case "sharpen", "unsharpmask": add("Sharpen", name == "sharpen" ? ["Amount": v("strength", 1).scaled(80)] : ["Amount": v("amount", 0.5).scaled(150)]); near("Sharpen")
        case "jitter": like("Random Jitter", ["Distance": far(v("mag", 25)), "Rate": v("freq", 30)])
        case "shake": add("Shake", ["Strength": far(v("mag", 50)), "Speed": property(e, "freq") == nil ? v("speed", 1).scaled(2) : v("freq", 2), "Rotate": Animated(0), "Zoom": Animated(0)]); near("Shake")
        case "oscillate":
            add("Oscillate", ["Distance": far(v("mag", 25)), "Angle": way(v("angle", 45)), "Speed": v("freq", 2), "Phase": v("phase", 0)])
            if v("type", 0).at(0) != 0 || v("direction", 0).at(0) != 0 { near("Oscillate") }
        case "swing": add("Swing", ["From": v("a1", -30), "To": v("a2", 30), "Speed": v("freq", 2), "Phase": v("phase", 0)])
        case "spin": add("Spin", ["Turns a minute": v("rpm", 60)])
        case "pulsate": add("Pulse", ["Smallest": v("minsize", 0.9).scaled(100), "Largest": v("maxsize", 1.1).scaled(100), "Speed": v("freq", 2), "Phase": v("phase", 0)])
        case "flicker": add("Flicker", ["Amount": v("mag", 0.75).scaled(100), "Speed": v("freq", 7)]); near("Flicker")
        case "fade":
            let a = v("inTime", 0.5).at(0).clamped(0, length), z = v("outTime", 0.5).at(0).clamped(0, length - a)
            var keys: [Key] = []
            if a > 0.001 { keys += [Key(time: 0, value: 0, ease: .linear), Key(time: a, value: 1, ease: .linear)] }
            if z > 0.001 { keys += [Key(time: max(length - z, a + 0.0001), value: 1, ease: .linear), Key(time: length + 0.0002, value: 0, ease: .linear)] }
            if !keys.isEmpty { l[.opacity] = Animated.join([l[.opacity], Animated(1, keys: keys)]) { $0[0] * $0[1] } }
        case "motionblur": l.motionBlur = true
        case "tile": add("Mirror Tile", ["Mirror": Animated(on("mirror", false) ? 1 : 0), "Scale": v("scale", 1).scaled(100), "Offset X": v("phase", 0).scaled(100)]); near("Mirror Tile")
        case "transform":
            let at = pair(property(e, "pos") == nil ? "offset" : "pos", 0, 0)
            add("Transform", ["X": at[0].scaled(unit), "Y": at[1].scaled(unit), "Scale": v("scale", 1).scaled(100), "Rotation": v("angle", 0), "Opacity": v("alpha", 1).scaled(100)])
        case "swirl": add("Twirl", ["Angle": v("strength", 0.1).scaled(360), "Radius": v("radius", 0.3).scaled(wide)]); near("Twirl")
        case "wavewarp": add("Wave", ["Height": v("m1", 20).scaled(unit)]); near("Wave")
        case "wipe":
            let k = full == "wipe" ? 1.0 : 100
            add("Wipe", ["Start": v("start", 0).scaled(k), "End": v("end", k == 1 ? 100 : 1).scaled(k), "Angle": v("angle", 0), "Softness": v("feather", 0).scaled(k)])
        case "flip":
            let axis = abs(sin(v("axis", 0).at(0) * .pi / 180)) > 0.707
            l[axis ? .tiltX : .tiltY] = v("angle", 0)
            b.notes.near("Tilt stands in for “\(full)”")
        case "shadow", "dropshadow", "internal.shadow":
            let x = v("sdx", 5).at(0), y = v("sdy", 5).at(0)
            add("Drop Shadow", ["Distance": Animated(hypot(x, y) * unit), "Angle": Animated((atan2(x, -y) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)), "Softness": v("radius", 5).scaled(unit)]); near("Drop Shadow")
        case "lift":
            l.kind = .adjustment
            b.notes.near("“Copy background” layers change everything below them")
        default: b.notes.drop("Effect “\(title)”"); return
        }
        if maki, !["lumakey", "mirror", "textprogress"].contains(name) { b.notes.near("“\(title)” is set up from the settings both apps share") }
    }
}

extension AlightMotion {
    /// A turn kept as four numbers, as degrees around x, y and z.
    fileprivate static func angles(_ q: [Double]) -> (Double, Double, Double) {
        guard q.count == 4, hypot(hypot(q[0], q[1]), hypot(q[2], q[3])) > 0.5 else { return (0, 0, 0) }
        let (x, y, z, w) = (q[0], q[1], q[2], q[3]), k = 180 / Double.pi
        return (atan2(2 * (w * x + y * z), 1 - 2 * (x * x + y * y)) * k, asin(min(max(2 * (w * y - z * x), -1), 1)) * k, atan2(2 * (w * z + x * y), 1 - 2 * (y * y + z * z)) * k)
    }
}

/// A colour's hue in degrees and how strong it is.
struct Tint {
    var hue = 0.0, strength = 0.0
    init(_ c: [Double]) {
        let r = c[0], g = c[1], b = c[2], top = max(r, g, b), d = top - min(r, g, b)
        guard d > 0.0001 else { return }
        strength = d / top
        let h = top == r ? (g - b) / d : top == g ? 2 + (b - r) / d : 4 + (r - g) / d
        hue = (h * 60 + 360).truncatingRemainder(dividingBy: 360)
    }
}

extension Double {
    func clamped(_ lo: Double, _ hi: Double) -> Double { min(max(self, lo), max(lo, hi)) }
}
