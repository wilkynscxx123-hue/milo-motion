import CoreGraphics
import Foundation

/// An After Effects file is a tree of named pieces. `.aep` and `.ffx` store it as bytes, `.aepx` as XML.
final class Chunk {
    let name: String
    let body: Bytes
    fileprivate(set) var kids: [Chunk]

    init(_ name: String, _ body: Bytes = Bytes(Data()), kids: [Chunk] = []) { self.name = name; self.body = body; self.kids = kids }

    func first(_ name: String) -> Chunk? { kids.first { $0.name == name } }
    func all(_ name: String) -> [Chunk] { kids.filter { $0.name == name } }
    /// The text inside this piece or right below it. "-_0_/-" means the app's own name for the thing.
    var text: String {
        let s = first("Utf8")?.body.text() ?? body.text()
        return s == "-_0_/-" ? "" : s
    }

    /// The form says what the file is: "Egg!" is a project, "FaFX" a preset.
    static func read(_ data: Data) throws -> (form: String, root: Chunk) {
        let file = Bytes(data)
        guard file.text(0, 4) == "RIFX" else { throw ImportProblem.unknown }
        var left = 4_000_000
        let inside = file.slice(12, file.u32(4) - 4)
        return (file.text(8, 4), Chunk("", kids: try list(inside, 0, &left)))
    }

    private static func list(_ b: Bytes, _ depth: Int, _ left: inout Int) throws -> [Chunk] {
        var out: [Chunk] = [], i = 0
        while i + 8 <= b.count {
            left -= 1
            guard left > 0 else { throw ImportProblem.tooBig }
            let name = b.text(i, 4), size = b.u32(i + 4), body = b.slice(i + 8, size)
            if name == "LIST" {
                let kind = body.text(0, 4), inner = body.slice(4, size - 4)
                out.append(Chunk(trimmed(kind), inner, kids: kind == "btdk" || depth > 120 ? [] : try list(inner, depth + 1, &left)))
            } else { out.append(Chunk(trimmed(name), body)) }
            i += 8 + size + size % 2
        }
        return out
    }
    private static func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespaces) }

    static func read(_ root: Node) -> Chunk {
        func turn(_ n: Node) -> Chunk {
            switch n.name {
            case "string": return Chunk("Utf8", Bytes(Data(n.text.utf8)))
            case "fileReference": return Chunk("path", Bytes(Data((n["fullpath"] ?? "").utf8)))
            default: return Chunk(n.name, Bytes(hex(n["bdata"] ?? "")), kids: n.children.map(turn))
            }
        }
        return turn(root)
    }
    private static func hex(_ s: String) -> Data {
        var out = Data(capacity: s.utf8.count / 2), high: UInt8?
        for c in s.utf8 {
            let v: UInt8
            switch c { case 48...57: v = c - 48; case 65...70: v = c - 55; case 97...102: v = c - 87; default: continue }
            if let h = high { out.append(h << 4 | v); high = nil } else { high = v }
        }
        return out
    }

    /// The named things in a property group, in order.
    var properties: [Property] {
        var out: [Property] = [], name: String?, mask: Bytes?
        for c in kids {
            if c.name == "tdmn" { name = c.body.text(); mask = nil }
            else if c.name == "mkif" { mask = c.body }
            else if let n = name, c.name != "tdsb", c.name != "tdsn" { out.append(Property(name: n, node: c, mask: mask)); name = nil }
        }
        return out
    }
    subscript(_ property: String) -> Chunk? { properties.first { $0.name == property }?.node }

    struct Property { var name: String; var node: Chunk; var mask: Bytes? }
}

/// One After Effects property as it is stored.
struct Stream {
    struct Point { var time: Double; var value: [Double]; var into, out: Int; var auto: Bool; var inSpeed, inReach, outSpeed, outReach: [Double]; var inTangent, outTangent: [Double] }
    var value: [Double] = []
    var points: [Point] = []
    var expression = ""
    var flags = 0
    var spatial = false

    init?(_ c: Chunk?) {
        guard let c else { return nil }
        let tdbs = c.name == "tdbs" ? c : c.first("tdbs")
        guard let tdbs, let d = tdbs.first("tdb4")?.body else { return nil }
        let dims = min(max(d.u16(2), 1), 8), kind = d.u16(4), single = kind & 2 != 0, base = Double(max(d.u32(12), 1))
        flags = tdbs.first("tdsb")?.body.u32(0) ?? 1
        spatial = kind & 8 != 0
        expression = (tdbs.first("Utf8") ?? tdbs.first("expr"))?.body.text() ?? ""
        func numbers(_ b: Bytes, _ at: Int) -> [Double] { (0..<dims).map { b.f64(at + $0 * 8) } }
        if let v = tdbs.first("cdat")?.body, v.count >= 8 { value = numbers(v, 0) }
        guard let list = tdbs.first("list"), let head = list.first("lhd3")?.body, let items = list.first("ldat")?.body else { return }
        let size = head.u32(16), count = min(head.u32(8), 20_000)
        guard size >= 8, count > 0, count * size <= items.count else { return }
        points = (0..<count).map { i in
            let b = items.slice(i * size, size)
            var p = Point(time: Double(b.s32(0)) / base, value: [], into: b[4], out: b[5], auto: b.u16(6) & 0x10 != 0, inSpeed: [], inReach: [], outSpeed: [], outReach: [], inTangent: [], outTangent: [])
            if single {
                p.value = numbers(b, 0x38)
                p.inSpeed = [b.f64(0x18)]; p.inReach = [b.f64(0x20)]; p.outSpeed = [b.f64(0x28)]; p.outReach = [b.f64(0x30)]
                if spatial, size >= 0x38 + dims * 24 {
                    p.inTangent = numbers(b, 0x38 + dims * 8)
                    p.outTangent = numbers(b, 0x38 + dims * 16)
                }
            } else {
                p.value = numbers(b, 8)
                p.inSpeed = numbers(b, 8 + dims * 8); p.inReach = numbers(b, 8 + dims * 16); p.outSpeed = numbers(b, 8 + dims * 24); p.outReach = numbers(b, 8 + dims * 32)
            }
            return p
        }.sorted { $0.time < $1.time }
        if value.isEmpty { value = points[0].value }
    }

    var single: Bool { points.first?.inSpeed.count == 1 }

    /// The value and its keys, with key times turned into the layer's own by `clock`.
    func tracks(_ clock: Clock, _ b: Building) -> [Animated] {
        guard points.count > 1 else { return (points.first?.value ?? value).map { Animated($0) } }
        let n = points[0].value.count
        if single { return path(clock, b) }
        return (0..<n).map { c in
            let list = points.indices.map { i -> (time: Double, values: [Double], glide: Glide) in
                let p = points[i]
                guard i + 1 < points.count else { return (clock.local(p.time), [p.value[c]], .ease(.linear)) }
                let q = points[i + 1]
                return (clock.local(p.time), [p.value[c]], .ease(ease(i, q.value[c] - p.value[c], c) { self.points[$0].value[c] }))
            }
            return Animated.tracks(list, b)[0]
        }
    }

    /// From key `i` to the next. `change` is how far the value goes, `at` reads it for automatic keys.
    private func ease(_ i: Int, _ change: Double, _ c: Int, _ at: ((Int) -> Double)?) -> Ease {
        let p = points[i], q = points[i + 1], time = q.time - p.time
        if p.out == 3 { return .step }
        guard time > 1e-9, abs(change) > 1e-9, p.out == 2 || q.into == 2 else { return .linear }
        let even = change / time
        func automatic(_ k: Int) -> Double {
            guard let at, k > 0, k + 1 < points.count, points[k + 1].time > points[k - 1].time else { return 0 }
            return (at(k + 1) - at(k - 1)) / (points[k + 1].time - points[k - 1].time)
        }
        func side(_ on: Bool, _ k: Int, _ speed: [Double], _ reach: [Double]) -> (Double, Double) {
            guard on else { return (1 / 6, even) }
            if points[k].auto, at != nil { return (1 / 6, automatic(k)) }
            return (reach[c].clamped(0.001, 1), speed[c])
        }
        let (ro, so) = side(p.out == 2, i, p.outSpeed, p.outReach), (ri, si) = side(q.into == 2, i + 1, q.inSpeed, q.inReach)
        return Ease(x1: ro, y1: (ro * so / even).clamped(-50, 50), x2: 1 - ri, y2: (1 - ri * si / even).clamped(-50, 50))
    }

    /// Positions and colours: one speed for all numbers, and positions may travel along a curve.
    private func path(_ clock: Clock, _ b: Building) -> [Animated] {
        let n = points[0].value.count
        var list: [(time: Double, values: [Double], glide: Glide)] = []
        for (i, p) in points.enumerated() {
            guard i + 1 < points.count else { list.append((clock.local(p.time), p.value, .ease(.linear))); break }
            let q = points[i + 1], chord = (0..<n).map { q.value[$0] - p.value[$0] }, straight = size(chord)
            let bend = p.outTangent.count == n && q.inTangent.count == n && p.out != 3 && (off(p.outTangent, chord) || off(q.inTangent, chord))
            guard bend else { list.append((clock.local(p.time), p.value, .ease(ease(i, straight, 0, nil)))); continue }
            func at(_ s: Double) -> [Double] {
                let r = 1 - s, a = r * r * r + 3 * r * r * s, d = 3 * r * s * s + s * s * s, u = 3 * r * r * s, w = 3 * r * s * s
                return (0..<n).map { p.value[$0] * a + q.value[$0] * d + p.outTangent[$0] * u + q.inTangent[$0] * w }
            }
            let fine = (0...48).map { at(Double($0) / 48) }
            var far = [0.0]
            for (a, z) in zip(fine, fine.dropFirst()) { far.append(far.last! + size((0..<n).map { z[$0] - a[$0] })) }
            let whole = far.last!, curve = ease(i, whole, 0, nil), steps = b.samples(12)
            for s in 0..<steps {
                let want = curve(Double(s) / Double(steps)) * whole
                let k = min(max((far.firstIndex { $0 >= want } ?? 48), 1), 48), gap = far[k] - far[k - 1]
                let part = gap > 0 ? (want - far[k - 1]) / gap : 0
                list.append((clock.local(p.time + (q.time - p.time) * Double(s) / Double(steps)), (0..<n).map { fine[k - 1][$0] + (fine[k][$0] - fine[k - 1][$0]) * part }, .ease(.linear)))
            }
        }
        return Animated.tracks(list, b)
    }
    private func size(_ v: [Double]) -> Double { v.reduce(0) { $0 + $1 * $1 }.squareRoot() }
    /// True when a handle points away from the straight line between two keys.
    private func off(_ t: [Double], _ line: [Double]) -> Bool {
        let a = size(t), b = size(line)
        guard a > 0.05 else { return false }
        guard b > 0.05 else { return true }
        return zip(t, line).reduce(0) { $0 + $1.0 * $1.1 } / (a * b) < 0.9995
    }
}

/// Turns a property's own time into seconds since the layer appeared in Milo.
struct Clock {
    var rate = 1.0, zero = 0.0
    func local(_ t: Double) -> Double { t * rate + zero }
}

/// The text inside a title, in the notation of PDF files.
indirect enum Words {
    case word(String), list([Words]), map([String: Words])

    subscript(_ path: String...) -> Words? {
        var at: Words? = self
        for p in path {
            switch at {
            case .map(let m): at = m["/" + p]
            case .list(let l): at = Int(p).flatMap { l.indices.contains($0) ? l[$0] : nil }
            default: return nil
            }
        }
        return at
    }
    var string: String? { if case .word(let s) = self { return s }; return nil }
    var number: Double? { string.flatMap { Node.real($0) } }
    var items: [Words] { if case .list(let l) = self { return l }; return [] }

    static func read(_ data: Data) -> Words {
        let b = [UInt8](data)
        var i = 0
        func space() { while i < b.count, b[i] <= 32 { i += 1 } }
        func pairs(_ end: Bool, _ depth: Int) -> Words {
            var out: [String: Words] = [:]
            while true {
                space()
                if i >= b.count { break }
                if end, b[i] == 62 { i += 2; break }
                let begun = i
                guard let key = value(depth)?.string, let v = value(depth) else { if i == begun { i += 1 }; continue }
                out[key] = v
            }
            return .map(out)
        }
        func value(_ depth: Int) -> Words? {
            space()
            guard i < b.count, depth < 100 else { i = b.count; return nil }
            switch b[i] {
            case 60: i += 2; return pairs(true, depth + 1)
            case 91:
                i += 1
                var out: [Words] = []
                while true {
                    space()
                    if i >= b.count { break }
                    if b[i] == 93 { i += 1; break }
                    let begun = i
                    if let v = value(depth + 1) { out.append(v) } else if i == begun { i += 1 }
                }
                return .list(out)
            case 40:
                i += 1
                var raw: [UInt8] = []
                while i < b.count, b[i] != 41 {
                    if b[i] == 92 { i += 1 }
                    if i < b.count { raw.append(b[i]) }
                    i += 1
                }
                i += 1
                if raw.starts(with: [0xFE, 0xFF]) { return .word(String(decoding: stride(from: 2, to: raw.count - 1, by: 2).map { UInt16(raw[$0]) << 8 | UInt16(raw[$0 + 1]) }, as: UTF16.self)) }
                return .word(String(decoding: raw, as: UTF8.self))
            case 41, 62, 93: return nil
            default:
                let from = i
                i += 1
                while i < b.count, b[i] > 32, ![40, 41, 47, 60, 62, 91, 93].contains(b[i]) { i += 1 }
                return .word(String(decoding: b[from..<i], as: UTF8.self))
            }
        }
        return pairs(false, 0)
    }
}
