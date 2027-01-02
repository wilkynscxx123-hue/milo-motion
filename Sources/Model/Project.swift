import Foundation
import CoreGraphics

// One document drives every workspace layout. Units: the short side of the canvas is 1080 units,
// so layers and effects look the same at any resolution and survive being pasted into another project.

struct Project: Codable, Equatable, Identifiable {
    var schema = 1
    var id = UUID()
    var name = "Untitled"
    var width = 1920
    var height = 1080
    var fps = 30
    var background = RGBA(r: 0, g: 0, b: 0, a: 1)
    var layers: [Layer] = []          // index 0 is drawn first (bottom)
    var beats: [Double] = []
    var layout = Workspace.preset(.layers)
    var updated = Date()
    var folder: String?

    var duration: Double { max(layers.map(\.end).max() ?? 0, 1) }
    var frame: Double { 1 / Double(fps) }
    var unitScale: Double { Double(min(width, height)) / 1080 }
    var canvas: CGSize { CGSize(width: Double(width) / unitScale, height: Double(height) / unitScale) }

    subscript(id: UUID) -> Layer? {
        get { layers.first { $0.id == id } }
        set {
            guard let i = layers.firstIndex(where: { $0.id == id }) else { return }
            if let newValue { layers[i] = newValue } else { layers.remove(at: i) }
        }
    }

    /// True when `ancestor` is reachable from `id` through the given link, or is `id` itself.
    func isLinked(_ id: UUID, to ancestor: UUID, by link: KeyPath<Layer, UUID?>) -> Bool {
        var seen = Set<UUID>(), cursor: UUID? = id
        while let c = cursor, seen.insert(c).inserted {
            if c == ancestor { return true }
            cursor = self[c]?[keyPath: link]
        }
        return false
    }
}

struct RGBA: Codable, Equatable, Hashable { var r, g, b, a: Double }

enum LayerKind: String, Codable { case video, image, audio, text, shape, null, adjustment, group }
enum ShapeKind: String, Codable, CaseIterable {
    case rectangle, rounded, ellipse, triangle, star, hexagon, ring, arrow
    case pentagon, octagon, diamond, burst, plus, heart, flower, bubble, pie, trapezoid
}
enum SlowMotion: String, Codable, CaseIterable { case off = "Off", blend = "Blend", flow = "Optical flow" }

enum Blend: String, Codable, CaseIterable {
    case normal = "Normal", add = "Add", screen = "Screen", multiply = "Multiply", overlay = "Overlay"
    case softLight = "Soft light", hardLight = "Hard light", lighten = "Lighten", darken = "Darken"
    case difference = "Difference", exclusion = "Exclusion", dodge = "Dodge", burn = "Burn"
    case hue = "Hue", saturation = "Saturation", color = "Color", luminosity = "Luminosity"
    /// These draw nothing themselves. They decide where the layers below them, in the same group, stay visible.
    case mask = "Mask", maskOut = "Cut out", luma = "Brightness mask"

    var masks: Bool { self == .mask || self == .maskOut || self == .luma }
}

/// The space a picture or shape fills when it is not simply fitted to the canvas, in canvas units.
/// On a shape it only sets the proportions; the size stays `Layer.size`.
struct Box: Codable, Equatable {
    var width, height: Double
    var fill = true                   // cover the box and trim what sticks out, or stay whole inside it
    var shape = ShapeKind.rectangle   // the outline a picture is cut to
    var corner = 0.0                  // corner radius as a part of the shorter side, for rounded outlines
    /// A drawn outline that replaces `shape`. Each closed line is x, y and then curves of six numbers, 0...1 inside the box.
    var lines: [[Double]]?
}

/// How the lines of a text sit together.
struct Lettering: Codable, Equatable {
    enum Align: String, Codable, CaseIterable { case left, center, right }
    var align = Align.center
    var spacing = 0.0                 // room between letters, in percent of the text size
    var leading = 100.0               // height of a line, in percent of what the font asks for
}

enum Prop: String, CaseIterable {
    case x = "Position X", y = "Position Y", scale = "Scale", width = "Width", height = "Height", rotation = "Rotation"
    case tiltX = "Tilt X", tiltY = "Tilt Y", anchorX = "Pivot X", anchorY = "Pivot Y"
    case opacity = "Opacity", volume = "Volume", speed = "Speed"

    static let transform: [Prop] = [.x, .y, .scale, .width, .height, .rotation, .tiltX, .tiltY, .anchorX, .anchorY]

    var fallback: Double {
        switch self { case .scale, .width, .height, .opacity, .volume: 100; case .speed: 1; default: 0 }
    }
    var range: ClosedRange<Double> {
        switch self {
        case .x, .y, .anchorX, .anchorY: -1500...1500
        case .scale, .width, .height: 0...400
        case .rotation: -360...360
        case .tiltX, .tiltY: -80...80
        case .opacity: 0...100
        case .volume: 0...200
        case .speed: 0.1...8
        }
    }
}

struct Layer: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var kind: LayerKind
    var start = 0.0
    var duration = 3.0

    var media: String?                // file name inside the media folder
    var mediaDuration = 0.0
    var mediaFPS = 30.0
    var mediaTurns = 0                // quarter turns clockwise needed to show the video upright
    var trim = 0.0                    // seconds into the media where the layer begins
    var slowMotion = SlowMotion.off

    var parent: UUID?
    var group: UUID?
    var hidden = false
    var locked = false
    var motionBlur = false
    var blend = Blend.normal
    var props: [String: Animated] = [:]

    var text = ""
    var font = "AvenirNext-Bold"
    var size = 140.0
    var color = RGBA(r: 1, g: 1, b: 1, a: 1)
    var lettering: Lettering?         // missing in older projects, and while nothing differs from the usual
    var shape = ShapeKind.rounded
    var box: Box?
    var open: Bool?                   // a group that keeps what lies beside the canvas. Older groups and scenes from other apps cut it off.

    var effects: [Effect] = []        // effects are the nodes...
    var wires: [Wire] = []            // ...and these connect them. Empty effects means source -> output.
    var cutout: Cutout?

    var end: Double { start + duration }
    /// The width and height of a shape before it is scaled.
    var outline: CGSize {
        guard let box, max(box.width, box.height) > 0 else { return CGSize(width: size * 2, height: size * 2) }
        let k = size * 2 / max(box.width, box.height)
        return CGSize(width: box.width * k, height: box.height * k)
    }
    var isVisual: Bool { kind != .audio && kind != .null }
    var hasSpeed: Bool { kind == .video || kind == .audio }

    init(name: String, kind: LayerKind) {
        self.name = name
        self.kind = kind
        wires = [Wire(from: Wire.source, to: Wire.output)]
    }

    subscript(p: Prop) -> Animated {
        get { props[p.rawValue] ?? Animated(p.fallback) }
        set { props[p.rawValue] = newValue }
    }

    subscript(ref: ParamRef) -> Animated? {
        get {
            switch ref {
            case .prop(let p): self[p]
            case .effect(let id, let key): effects.first { $0.id == id }?.params[key]
            }
        }
        set {
            guard let newValue else { return }
            switch ref {
            case .prop(let p): self[p] = newValue
            case .effect(let id, let key):
                if let i = effects.firstIndex(where: { $0.id == id }) { effects[i].params[key] = newValue }
            }
        }
    }

    // MARK: Time

    struct Segment { var local, length, source, rate: Double }

    /// Playback is a run of constant-speed pieces. The composition and the cutout both use this one mapping.
    func segments(until limit: Double? = nil) -> [Segment] {
        let total = limit ?? duration, speed = self[.speed]
        guard total > 0 else { return [] }
        if speed.keys.isEmpty { return [Segment(local: 0, length: total, source: trim, rate: max(speed.value, 0.05))] }
        var out: [Segment] = [], t = 0.0, source = trim
        while t < total - 1e-9 {
            let length = min(0.1, total - t), rate = max(speed.at(t + length / 2), 0.05)
            out.append(Segment(local: t, length: length, source: source, rate: rate))
            source += length * rate
            t += length
        }
        return out
    }

    func sourceTime(_ local: Double) -> Double {
        guard local > 0 else { return trim + local * max(self[.speed].at(0), 0.05) }
        guard let last = segments(until: local).last else { return trim }
        return last.source + last.length * last.rate
    }

    func sourceFrame(_ local: Double) -> Int { max(0, Int((sourceTime(local) * mediaFPS + 0.01).rounded(.down))) }

    /// Shortens the layer so it never asks for media past the end of the file.
    mutating func fitToMedia() {
        guard hasSpeed, mediaDuration > 0 else { return }
        for s in segments() where s.source + s.length * s.rate > mediaDuration + 1e-6 {
            duration = max(s.local + max(mediaDuration - s.source, 0) / s.rate, 0.05)
            return
        }
    }

    mutating func shiftKeys(by d: Double) {
        for k in props.keys { props[k]!.shift(by: d) }
        for i in effects.indices { for k in effects[i].params.keys { effects[i].params[k]!.shift(by: d) } }
    }

    var keyTimes: [Double] {
        let all = props.values.flatMap(\.keys) + effects.flatMap { $0.params.values.flatMap(\.keys) }
        return Array(Set(all.map(\.time))).sorted()
    }
}

enum ParamRef: Hashable { case prop(Prop), effect(UUID, String) }

struct Effect: Codable, Equatable, Identifiable {
    var id = UUID()
    var type: String
    var enabled = true
    var params: [String: Animated] = [:]
    var nodeX = 0.0
    var nodeY = 0.0
}

struct Wire: Codable, Equatable, Hashable {
    static let source = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    static let output = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
    var from: UUID
    var to: UUID
    var port = 0
}

// MARK: Effect list and node graph are two views of the same wires.

extension Layer {
    /// The effects from source to output when the graph is one straight chain, otherwise nil.
    var chain: [UUID]? {
        var out: [UUID] = [], cursor = Wire.source
        while cursor != Wire.output {
            let next = wires.filter { $0.from == cursor }
            guard next.count == 1, next[0].port == 0, out.count <= effects.count else { return nil }
            cursor = next[0].to
            if cursor != Wire.output { out.append(cursor) }
        }
        return out.count == effects.count ? out : nil
    }

    mutating func addEffect(_ effect: Effect) {
        var e = effect
        e.nodeX = Double(effects.count + 1) * 150
        effects.append(e)
        // Splice in front of the output so a new effect is visible straight away, whatever the wiring.
        if let i = wires.firstIndex(where: { $0.to == Wire.output }) {
            wires[i].to = e.id
        } else {
            wires.append(Wire(from: Wire.source, to: e.id))
        }
        wires.append(Wire(from: e.id, to: Wire.output))
    }

    mutating func removeEffect(_ id: UUID) {
        let input = wires.first { $0.to == id && $0.port == 0 }?.from
        effects.removeAll { $0.id == id }
        wires.removeAll { $0.to == id }
        if let input {
            for i in wires.indices where wires[i].from == id { wires[i].from = input }
        } else {
            wires.removeAll { $0.from == id }
        }
        if !wires.contains(where: { $0.to == Wire.output }) { wires.append(Wire(from: Wire.source, to: Wire.output)) }
    }

    mutating func moveEffect(_ id: UUID, by step: Int) {
        guard var order = chain, let i = order.firstIndex(of: id), order.indices.contains(i + step) else { return }
        order.swapAt(i, i + step)
        let path = [Wire.source] + order + [Wire.output]
        wires = zip(path, path.dropFirst()).map { Wire(from: $0, to: $1) }
    }

    /// Connects two nodes, replacing whatever fed that input. Refuses loops.
    @discardableResult
    mutating func connect(_ from: UUID, to: UUID, port: Int) -> Bool {
        guard from != Wire.output, to != Wire.source, !reaches(from: to, target: from) else { return false }
        wires.removeAll { $0.to == to && $0.port == port }
        wires.append(Wire(from: from, to: to, port: port))
        return true
    }

    func reaches(from: UUID, target: UUID) -> Bool {
        var stack = [from], seen = Set<UUID>()
        while let n = stack.popLast() {
            if n == target { return true }
            if seen.insert(n).inserted { stack += wires.filter { $0.from == n }.map(\.to) }
        }
        return false
    }
}

// MARK: Cutout

struct Cutout: Codable, Equatable {
    var id = UUID()                   // folder that holds the rendered mattes
    var enabled = true
    var feather = 1.5
    var grow = 0.0
    var marks: [Mark] = []            // corrections, each pinned to one source frame

    struct Mark: Codable, Equatable { var frame: Int; var strokes: [Stroke] }
    struct Stroke: Codable, Equatable {
        var keep: Bool
        var radius: Double            // fraction of the frame width
        var points: [Point]           // 0...1, top-left origin
    }
    struct Point: Codable, Equatable { var x, y: Double }
}

// MARK: Workspace layout. Only decides which panels show; it holds no editing data.

struct Workspace: Codable, Equatable {
    enum Mode: String, Codable, CaseIterable { case quick, layers, beat, nodes, hybrid }
    enum Timeline: String, Codable, CaseIterable { case tracks = "Tracks", layers = "Layer list", compact = "Compact" }

    var mode: Mode
    var name: String
    var timeline: Timeline
    var tools: Bool
    var inspector: Bool
    var graph: Bool
    var nodes: Bool
    var quickBar: Bool

    static func preset(_ m: Mode) -> Workspace {
        switch m {
        case .quick: .init(mode: m, name: "Quick Cut", timeline: .tracks, tools: true, inspector: false, graph: false, nodes: false, quickBar: false)
        case .layers: .init(mode: m, name: "Layer Stack", timeline: .layers, tools: false, inspector: true, graph: false, nodes: false, quickBar: false)
        case .beat: .init(mode: m, name: "Beat Edit", timeline: .compact, tools: false, inspector: false, graph: true, nodes: false, quickBar: true)
        case .nodes: .init(mode: m, name: "Node Lab", timeline: .compact, tools: false, inspector: false, graph: false, nodes: true, quickBar: false)
        case .hybrid: .init(mode: m, name: "Hybrid", timeline: .tracks, tools: true, inspector: false, graph: true, nodes: true, quickBar: false)
        }
    }

    static func hint(_ m: Mode) -> String {
        switch m {
        case .quick: "Tracks and one-tap tools. Familiar if you use CapCut."
        case .layers: "Layer list with an inspector. Familiar if you use Alight Motion."
        case .beat: "Graphs, presets and null rigs. Familiar if you use Blurrr."
        case .nodes: "Wire effects on a canvas. Familiar if you use Node Video."
        case .hybrid: "Mix the panels you like and save the result."
        }
    }
}
