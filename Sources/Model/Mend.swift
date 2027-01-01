import Foundation

// Project files can be damaged, or edited by hand in Drive. Numbers outside what the editor can make are pulled
// back in and loops are cut, so no file can freeze or crash the app. A sound project comes through unchanged.

private let day = 86_400.0
private func held(_ v: Double, _ lo: Double, _ hi: Double) -> Double { v.isFinite ? min(max(v, lo), hi) : lo }

extension Project {
    static func read(_ data: Data) throws -> Project {
        var p = try JSONDecoder().decode(Project.self, from: data)
        p.mend()
        return p
    }

    mutating func mend() {
        width = min(max(width, 16), 8192)
        height = min(max(height, 16), 8192)
        fps = min(max(fps, 1), 240)
        background.mend()
        beats = beats.filter { $0 >= 0 && $0 <= day }
        var seen = Set<UUID>()
        layers = layers.filter { seen.insert($0.id).inserted }
        for i in layers.indices { layers[i].mend() }
        for i in layers.indices {
            if let g = layers[i].group, self[g] == nil { layers[i].group = nil }
            if loops(layers[i].id, \.group) { layers[i].group = nil }
            if loops(layers[i].id, \.parent) { layers[i].parent = nil }
        }
    }

    private func loops(_ id: UUID, _ link: KeyPath<Layer, UUID?>) -> Bool {
        guard let next = self[id]?[keyPath: link] else { return false }
        return isLinked(next, to: id, by: link)
    }
}

private extension RGBA {
    mutating func mend() { r = held(r, 0, 1); g = held(g, 0, 1); b = held(b, 0, 1); a = held(a, 0, 1) }
}

private extension Animated {
    mutating func mend() {
        value = held(value, -1e6, 1e6)
        for i in keys.indices {
            keys[i].time = held(keys[i].time, -day, day)
            keys[i].value = held(keys[i].value, -1e6, 1e6)
            keys[i].ease.y1 = held(keys[i].ease.y1, -100, 100)
            keys[i].ease.y2 = held(keys[i].ease.y2, -100, 100)
        }
        if zip(keys, keys.dropFirst()).contains(where: { $0.time > $1.time }) { keys.sort { $0.time < $1.time } }
    }
}

private extension Layer {
    mutating func mend() {
        start = held(start, -day, day)
        duration = held(duration, 0.001, day)
        mediaDuration = held(mediaDuration, 0, day)
        mediaFPS = held(mediaFPS, 1, 1000)
        mediaTurns = ((mediaTurns % 4) + 4) % 4
        trim = held(trim, -day, day)
        size = held(size, 1, 8000)
        color.mend()
        if var b = box {
            b.width = held(b.width, 0.1, 20_000)
            b.height = held(b.height, 0.1, 20_000)
            b.corner = held(b.corner, 0, 0.5)
            b.lines = b.lines.map { $0.prefix(200).filter { $0.count >= 8 && $0.count <= 6000 }.map { $0.map { held($0, -10, 10) } } }
            if b.lines?.isEmpty == true { b.lines = nil }
            box = b
        }
        for k in props.keys { props[k]!.mend() }

        var seen: Set<UUID> = [Wire.source, Wire.output]
        effects = effects.filter { seen.insert($0.id).inserted }
        for i in effects.indices {
            effects[i].nodeX = held(effects[i].nodeX, -1e5, 1e5)
            effects[i].nodeY = held(effects[i].nodeY, -1e5, 1e5)
            for k in effects[i].params.keys { effects[i].params[k]!.mend() }
        }
        wires = wires.filter { seen.contains($0.from) && seen.contains($0.to) }
        if wires.contains(where: { reaches(from: $0.to, target: $0.from) }) {   // a loop: back to one straight chain
            let path = [Wire.source] + effects.map(\.id) + [Wire.output]
            wires = zip(path, path.dropFirst()).map { Wire(from: $0, to: $1) }
        }

        if var c = cutout {
            c.feather = held(c.feather, 0, 1000)
            c.grow = held(c.grow, -1000, 1000)
            c.marks = c.marks.compactMap { m in
                var m = m
                m.strokes = m.strokes.filter { !$0.points.isEmpty }.map { s in
                    var s = s
                    s.radius = held(s.radius, 0, 1)
                    s.points = s.points.map { .init(x: held($0.x, 0, 1), y: held($0.y, 0, 1)) }
                    return s
                }
                return m.strokes.isEmpty || m.frame < 0 ? nil : m
            }
            cutout = c
        }
    }
}
