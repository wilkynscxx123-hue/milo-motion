import Foundation

// Editing operations on the document. Pure functions, so every layout and every test shares them.

extension Project {
    mutating func split(_ id: UUID, at time: Double) -> UUID? {
        guard let i = layers.firstIndex(where: { $0.id == id }), layers[i].kind != .group else { return nil }
        let local = time - layers[i].start
        guard local > frame / 2, local < layers[i].duration - frame / 2 else { return nil }
        var right = layers[i]
        right.id = UUID()
        right.start = time
        right.duration -= local
        if right.hasSpeed { right.trim = layers[i].sourceTime(local) }
        right.shiftKeys(by: -local)   // keys keep their absolute time, so the motion is unchanged
        layers[i].duration = local
        layers.insert(right, at: i + 1)
        return right.id
    }

    mutating func splitAtBeats(_ id: UUID) -> Int {
        var current = id, count = 0
        for b in beats.sorted() {
            if let next = split(current, at: b) { current = next; count += 1 }
        }
        return count
    }

    /// Moves a layer. A group takes its members along.
    mutating func move(_ id: UUID, to start: Double) {
        guard let layer = self[id] else { return }
        let d = max(start, 0) - layer.start
        for i in layers.indices where isLinked(layers[i].id, to: id, by: \.group) { layers[i].start += d }
    }

    mutating func trimStart(_ id: UUID, to time: Double) {
        guard var l = self[id] else { return }
        var d = min(max(time, 0) - l.start, l.duration - frame)
        if l.hasSpeed {
            let earliest = -l.trim / max(l[.speed].at(0), 0.05)
            d = max(d, earliest)
            l.trim = max(l.sourceTime(d), 0)
        }
        l.start += d
        l.duration -= d
        l.shiftKeys(by: -d)
        self[id] = l
    }

    mutating func trimEnd(_ id: UUID, to time: Double) {
        guard var l = self[id] else { return }
        l.duration = max(time - l.start, frame)
        l.fitToMedia()
        self[id] = l
    }

    mutating func setSpeed(_ id: UUID, _ rate: Double) {
        guard var l = self[id], l.hasSpeed else { return }
        let used = l.sourceTime(l.duration) - l.trim
        l[.speed] = Animated(rate)
        l.duration = max(used / rate, frame)
        self[id] = l
    }

    mutating func remove(_ id: UUID) {
        let doomed = Set(layers.filter { isLinked($0.id, to: id, by: \.group) }.map(\.id))
        layers.removeAll { doomed.contains($0.id) }
        for i in layers.indices where layers[i].parent.map(doomed.contains) == true { layers[i].parent = nil }
    }

    /// Removes a layer and closes the gap for later layers in the same lane.
    mutating func rippleDelete(_ id: UUID) {
        guard let l = self[id], let lane = lanes().first(where: { $0.contains(id) }) else { return }
        for other in lane { if let o = self[other], o.start >= l.end - 1e-6 { move(other, to: o.start - l.duration) } }
        remove(id)
    }

    mutating func group(_ ids: [UUID]) -> UUID? {
        let members = layers.filter { ids.contains($0.id) }
        guard let top = layers.lastIndex(where: { ids.contains($0.id) }), !members.isEmpty else { return nil }
        var g = Layer(name: "Group", kind: .group)
        g.start = members.map(\.start).min()!
        g.duration = members.map(\.end).max()! - g.start
        g.group = members[0].group
        g.open = true
        for i in layers.indices where ids.contains(layers[i].id) { layers[i].group = g.id }
        layers.insert(g, at: top + 1)
        return g.id
    }

    mutating func ungroup(_ id: UUID) {
        let outer = self[id]?.group
        for i in layers.indices where layers[i].group == id { layers[i].group = outer }
        remove(id)
    }

    /// Copies for pasting, with members of a group included.
    func copy(_ id: UUID) -> [Layer] { layers.filter { isLinked($0.id, to: id, by: \.group) } }

    /// Adds effects to every video and picture, apart from locked ones and the one they came from.
    mutating func addEffects(_ look: Look, toClipsExcept source: UUID?) -> Int {
        let clips = layers.indices.filter { [.video, .image].contains(layers[$0].kind) && !layers[$0].locked && layers[$0].id != source }
        for i in clips { layers[i].apply(look) }
        return clips.count
    }

    mutating func paste(_ copied: [Layer], at time: Double) -> UUID? {
        guard let origin = copied.map(\.start).min() else { return nil }
        let ids = Dictionary(uniqueKeysWithValues: copied.map { ($0.id, UUID()) })
        for var l in copied {
            // A link survives when its target came along or already lives here.
            l.parent = l.parent.flatMap { ids[$0] ?? (self[$0] != nil ? $0 : nil) }
            l.group = l.group.flatMap { ids[$0] }
            l.id = ids[l.id]!
            l.start += time - origin
            layers.append(l)
        }
        // The group itself, wherever it lies among its members.
        return copied.last { $0.group.flatMap { ids[$0] } == nil }.flatMap { ids[$0.id] }
    }

    /// Puts copies of a layer, or of a group with its members, right above it in the same group and at the same time.
    mutating func duplicate(_ id: UUID, _ copies: [Layer]) -> UUID? {
        guard let l = self[id], let first = copies.map(\.start).min(), let new = paste(copies, at: first) else { return nil }
        let fresh = layers.suffix(copies.count)
        layers.removeLast(copies.count)
        let top = layers.lastIndex { isLinked($0.id, to: id, by: \.group) } ?? layers.count - 1
        layers.insert(contentsOf: fresh, at: top + 1)
        self[new]?.group = l.group
        return new
    }

    /// Packs layers into rows without overlaps, bottom row first.
    func lanes() -> [[UUID]] { Self.pack(layers) }
    /// Clips first, then writing, then everything else, and sound last, each in rows of its own.
    func families() -> [[UUID]] {
        let kinds: [[LayerKind]] = [[.video, .image], [.text], [.shape, .group, .null, .adjustment], [.audio]]
        return kinds.flatMap { k in Self.pack(layers.filter { k.contains($0.kind) }) }
    }
    private static func pack(_ layers: [Layer]) -> [[UUID]] {
        var lanes: [(ids: [UUID], layers: [Layer])] = []
        for l in layers {
            if let i = lanes.lastIndex(where: { $0.layers.contains { $0.start < l.end - 1e-6 && l.start < $0.end - 1e-6 } }) {
                // Must stay above everything it overlaps, or the drawing order would look wrong.
                if i + 1 < lanes.count { lanes[i + 1].ids.append(l.id); lanes[i + 1].layers.append(l) }
                else { lanes.append(([l.id], [l])) }
            } else if lanes.isEmpty { lanes.append(([l.id], [l])) }
            else { lanes[0].ids.append(l.id); lanes[0].layers.append(l) }
        }
        return lanes.map(\.ids)
    }

    func snap(_ time: Double, within d: Double, ignoring id: UUID?, playhead: Double? = nil) -> Double {
        var targets = beats + [0] + (playhead.map { [$0] } ?? [])
        for l in layers where l.id != id { targets += [l.start, l.end] }
        guard let best = targets.min(by: { abs($0 - time) < abs($1 - time) }), abs(best - time) <= d else {
            return (time * Double(fps)).rounded() / Double(fps)
        }
        return best
    }
}
