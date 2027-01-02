import SwiftUI

/// Changes to single letters, made by text effects.
struct TextLook: Equatable {
    var weight = 0.0             // percent of the letter size added around every letter
    var rise: [Double] = []      // for each letter, in letter sizes
    var alpha: [Double] = []     // for each letter
    var loose: [Loose] = []      // for each letter that left its line
    /// In letter sizes, up is positive. The turn is in radians.
    struct Loose: Equatable { var x = 0.0, y = 0.0, turn = 0.0 }
}

extension EffectSpec {
    /// Effects the renderer carries out itself, because they change more than a finished picture.
    static func handled() -> [EffectSpec] {
        func one(_ id: String, _ category: String, _ params: [ParamSpec]) -> EffectSpec { EffectSpec(id: id, category: category, params: params) { i, _, _ in i[0] } }
        return [
            one("Motion Blur", "Blur", [p("Strength", 0, 400, 100)]),
            one("Echo Keyframes", "Repeat", [p("Count", 1, 16, 4), p("Delay", 0.01, 2, 0.1), p("Fade", 0, 100, 80)]),
            one("Time Quantization", "Motion", [p("Steps a second", 1, 30, 8)]),
            one("Drawing Progress", "Edge", [p("Start", 0, 100, 0), p("End", 0, 100, 70), p("Line width", 1, 100, 12)]),
            one("Stroke Taper", "Edge", [p("Line width", 1, 100, 26), p("Thin start", 0, 100, 100), p("Thin end", 0, 100, 100)]),
            one("Copy Background", "Matte", [p("Zoom", 10, 800, 130), p("X", -1500, 1500, 0), p("Y", -1500, 1500, 0), p("Strength", 0, 100, 100)]),
            one("Text Along Path", "Text", [p("Radius", 40, 2000, 330), p("Angle", -360, 360, 0), pick("Side", ["Outside", "Inside"])]),
            one("Count Up/Down", "Text", [p("From", -10000, 10000, 0), p("A second", -1000, 1000, 10), p("Decimals", 0, 4, 0), pick("Separators", ["Off", "On"], 1)]),
            one("Timecode", "Text", [pick("Frames", ["Off", "On"], 1), p("Start at", 0, 3600, 0)]),
            one("Text Progress", "Text", [p("Start", 0, 100, 0), p("End", 0, 100, 60), pick("Cursor", ["Off", "|", "_", "█"], 1)]),
            one("Text Randomizer", "Text", [p("Amount", 0, 100, 60), p("Rate", 0, 30, 12), p("Seed", 0, 100, 1), pick("Letters", ["Same kind", "Letters", "Numbers", "Signs"])]),
            one("Text Blips", "Text", [p("Amount", 0, 100, 35), p("Rate", 0, 30, 10), p("Seed", 0, 100, 1)]),
            one("Text Transform", "Text", [p("Progress", 0, 100, 55), p("Rise", -300, 300, -80), p("Overlap", 0, 100, 50), pick("From", ["Left", "Right", "Middle"])]),
            one("Text Shake", "Text", [p("Distance", 0, 200, 16), p("Rate", 1, 60, 14)]),
            one("Text Wave", "Text", [p("Height", 0, 200, 18), p("Length", 1, 60, 8), p("Speed", -10, 10, 1)]),
            one("Text Spacing", "Text", [p("Letters", -50, 300, 30), p("Lines", 20, 400, 100)]),
            one("Font Weight", "Text", [p("Weight", 0, 30, 6)]),
            one("Text Physics", "Text", [pick("Move", ["Fall into place", "Fall away"]), p("Height", 0, 2000, 450), p("Gravity", 100, 8000, 2400), p("Bounce", 0, 90, 45), p("One after another", 0, 1, 0.06), p("Tumble", 0, 720, 70), p("Start at", 0, 60, 0), p("Seed", 0, 100, 1)]),
            one("Time Slice", "Motion", [p("Slices", 2, 6, 5), p("Delay", 0, 1, 0.12), pick("Direction", ["Left to right", "Right to left", "Top to bottom", "Bottom to top"])]),
            one("2D Collider", "Motion", [p("Speed X", -4000, 4000, 700), p("Speed Y", -4000, 4000, 0), p("Gravity", -8000, 8000, 2000), p("Bounce", 0, 100, 78), pick("Roll", ["Off", "On"])]),
            one("Stabilizer", "Motion", [p("Smoothness", 0.1, 6, 1.5), p("Strength", 0, 100, 100), p("Zoom", 100, 200, 110), pick("Turn", ["Off", "On"], 1)]),
            one("Object Tracking", "Motion", [p("X", 0, 100, 50), p("Y", 0, 100, 50), p("Box", 3, 60, 14)]),
            one("Face Tracking", "Motion", [p("Steadiness", 0, 100, 30)]),
            one("Parenting Helper", "Motion", [p("Position", 0, 200, 100), p("Turn", 0, 200, 100), p("Size", 0, 200, 100), p("Delay", 0, 5, 0.15)]),
        ]
    }
}

extension Renderer {
    /// What one of a layer's effects is set to now, if the layer has it and it is on.
    static func setting(_ type: String, _ layer: Layer, _ t: Double) -> ((String) -> Double)? {
        guard !layer.effects.isEmpty, let e = layer.effects.first(where: { $0.type == type && $0.enabled }), let spec = EffectSpec.named(type) else { return nil }
        return { key in e.params[key]?.at(t) ?? spec.params.first { $0.key == key }?.normal ?? 0 }
    }

    /// The time a layer shows. Time Quantization holds it still between steps.
    static func held(_ layer: Layer, _ t: Double) -> Double {
        guard let v = setting("Time Quantization", layer, t) else { return t }
        let steps = min(max(v("Steps a second"), 0.1), 240)
        return max((t * steps + 1e-6).rounded(.down) / steps, 0)
    }

    /// A text as its effects make it read at this moment. `frame` is how long one frame lasts.
    static func written(_ layer: Layer, _ t: Double, frame: Double) -> (Layer, TextLook) {
        var l = layer, look = TextLook()
        for e in layer.effects where e.enabled {
            guard let spec = EffectSpec.named(e.type), spec.category == "Text" else { continue }
            func v(_ key: String) -> Double { min(max(e.params[key]?.at(t) ?? spec.params.first { $0.key == key }?.normal ?? 0, -1e9), 1e9) }
            func tick() -> Double { (t * v("Rate")).rounded(.down) + v("Seed").rounded() * 57 }
            func dice(_ n: Int, _ seed: Double) -> Double { (EffectSpec.noise(Double(n), seed) + 1) / 2 }
            let letters = Array(l.text), n = letters.count
            func raise(_ f: (Int) -> Double) { look.rise = (0..<n).map { ($0 < look.rise.count ? look.rise[$0] : 0) + f($0) } }
            func dim(_ f: (Int) -> Double) { look.alpha = (0..<n).map { ($0 < look.alpha.count ? look.alpha[$0] : 1) * f($0) } }

            switch e.type {
            case "Count Up/Down":
                let now = v("From") + v("A second") * t, digits = Int(min(max(v("Decimals"), 0), 4).rounded())
                let said = now.formatted(.number.precision(.fractionLength(digits)).grouping(v("Separators") > 0.5 ? .automatic : .never).locale(Locale(identifier: "en_US")))
                // A number in the text is the one that counts, and the words around it stay.
                if let at = l.text.range(of: "-?[0-9][0-9.,]*", options: .regularExpression) { l.text.replaceSubrange(at, with: said) } else { l.text = said }
            case "Timecode":
                let now = max(t + v("Start at"), 0), whole = Int(now), part = Int((now - Double(whole)) / max(frame, 0.001) + 1e-4)
                l.text = String(format: "%02d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60) + (v("Frames") > 0.5 ? String(format: ":%02d", part) : "")
            case "Text Progress":
                let a = Int((min(max(v("Start"), 0), 100) / 100 * Double(n)).rounded()), b = Int((min(max(v("End"), 0), 100) / 100 * Double(n)).rounded())
                let cursor: [Character] = [" ", "|", "_", "█"], sign = Int(min(max(v("Cursor"), 0), 3).rounded())
                // Letters still to come keep their room, so the text does not wander while it is written.
                dim { $0 >= a && $0 < b ? 1 : 0 }
                guard sign > 0 else { continue }
                var all = letters
                if b < n, !all[b].isNewline { all[b] = cursor[sign]; look.alpha[b] = 1 } else if b == n { all.append(cursor[sign]); look.alpha.append(1) }
                l.text = String(all)
            case "Text Randomizer":
                let now = tick(), sets: [[Character]] = [Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ"), Array("abcdefghijklmnopqrstuvwxyz"), Array("0123456789"), Array("#$%&*+=?@!<>/")]
                l.text = String(letters.enumerated().map { i, c -> Character in
                    guard !c.isWhitespace, dice(i, now + 3) < v("Amount") / 100 else { return c }
                    let from: [Character]
                    switch Int(v("Letters").rounded()) {
                    case 1: from = sets[0]
                    case 2: from = sets[2]
                    case 3: from = sets[3]
                    default: from = c.isNumber ? sets[2] : c.isUppercase ? sets[0] : c.isLetter ? sets[1] : sets[3]
                    }
                    return from[min(Int(dice(i, now + 9) * Double(from.count)), from.count - 1)]
                })
            case "Text Blips":
                let now = tick()
                dim { dice($0, now + 5) < v("Amount") / 100 ? 0 : 1 }
            case "Text Transform":
                let share = 1 + v("Overlap") / 100 * Double(max(n - 1, 0)), room = Double(max(n - 1, 0)) + share, way = Int(v("From").rounded())
                func come(_ i: Int) -> Double {
                    let place = way == 1 ? Double(n - 1 - i) : way == 2 ? abs(Double(i) - Double(n - 1) / 2) * 2 : Double(i)
                    let x = min(max((v("Progress") / 100 * room - place) / share, 0), 1)
                    return x * x * (3 - 2 * x)
                }
                raise { (1 - come($0)) * v("Rise") / 100 }
                dim(come)
            case "Text Shake":
                let now = tick()
                raise { (dice($0, now + 2) * 2 - 1) * v("Distance") / 100 }
            case "Text Wave": raise { sin((Double($0) / max(v("Length"), 1) - t * v("Speed")) * 2 * .pi) * v("Height") / 100 }
            case "Text Spacing":
                var how = l.lettering ?? Lettering()
                how.spacing += v("Letters")
                how.leading = how.leading * max(v("Lines"), 10) / 100
                l.lettering = how
            case "Text Physics":
                let g = max(v("Gravity"), 1), high = min(max(v("Height"), 0), 2000), away = v("Move") > 0.5, big = max(l.size, 1), seed = v("Seed").rounded()
                var faint = [Double](repeating: 1, count: n)
                look.loose = (0..<n).map { i in
                    let since = t - v("Start at") - Double(i) * max(v("One after another"), 0), way = dice(i, seed + 21) * 2 - 1, turn = v("Tumble") * .pi / 180 * way
                    if away {
                        guard since > 0 else { return TextLook.Loose() }
                        let fallen = g * since * since / 2
                        if fallen > 2400 { faint[i] = 0 }   // long out of the picture
                        return TextLook.Loose(x: way * min(since, 3) * 90 / big, y: -min(fallen, 2400) / big, turn: turn * min(since, 3))
                    }
                    guard since > 0 else { faint[i] = 0; return TextLook.Loose() }
                    let y = Self.drop(high, since, gravity: g, bounce: v("Bounce") / 100)
                    return TextLook.Loose(y: y / big, turn: high > 0 ? turn * y / high : 0)
                }
                dim { faint[$0] }
            case "Font Weight": look.weight += min(max(v("Weight"), 0), 40)
            default: break
            }
        }
        return (l, look)
    }

    /// How high a ball is that was let go at this height, and bounces.
    static func drop(_ high: Double, _ time: Double, gravity g: Double, bounce: Double) -> Double {
        var left = time - (2 * high / g).squareRoot(), speed = (2 * high * g).squareRoot()
        if left < 0 { return high - g * time * time / 2 }
        for _ in 0..<40 {
            speed *= min(max(bounce, 0), 0.95)
            let air = 2 * speed / g
            if speed < 12 { return 0 }
            if left < air { return speed * left - g * left * left / 2 }
            left -= air
        }
        return 0
    }

    /// How far a box has come that flies about inside the canvas and bounces off its edges. Everything in units, y down.
    static func flown(from c: CGPoint, half: CGSize, in canvas: CGSize, _ time: Double, speed: CGPoint, gravity: Double, bounce: Double) -> CGPoint {
        let room = CGPoint(x: max(canvas.width / 2 - half.width, 0), y: max(canvas.height / 2 - half.height, 0)), step = 1.0 / 240
        var x = Double(c.x), y = Double(c.y), vx = Double(speed.x), vy = Double(speed.y), left = min(max(time, 0), 120)
        while left > 0 {   // from the start every time, so a jump to any moment shows the same as playing
            let d = min(step, left)
            left -= d
            x += vx * d; y += vy * d + gravity * d * d / 2; vy += gravity * d
            if abs(x) > room.x { x = x < 0 ? -room.x : room.x; if x * vx > 0 || room.x == 0 { vx *= -bounce } }
            if abs(y) > room.y { y = y < 0 ? -room.y : room.y; if y * vy > 0 || room.y == 0 { vy *= -bounce; if abs(vy) < abs(gravity) * step * 2 { vy = 0 } } }
        }
        return CGPoint(x: x - c.x, y: y - c.y)
    }

    /// The share of a parent's move, turn and size that a layer takes over.
    static func taken(_ m: CGAffineTransform, move: Double, turn: Double, size: Double) -> CGAffineTransform {
        if move == 1, turn == 1, size == 1 { return m }
        let wide = hypot(m.a, m.b), high = wide > 1e-9 ? (m.a * m.d - m.b * m.c) / wide : 1
        func part(_ s: Double) -> Double { let x = 1 + (s - 1) * size; return abs(x) < 1e-4 ? 1e-4 : x }
        return CGAffineTransform(translationX: m.tx * move, y: m.ty * move).rotated(by: atan2(m.b, m.a) * turn).scaledBy(x: part(wide), y: part(high))
    }

    /// How a clip is cut into slices of time, if it is.
    static func slices(_ layer: Layer, _ t: Double) -> (count: Int, delay: Double, way: Int)? {
        setting("Time Slice", layer, t).map { (min(max(Int(min(max($0("Slices"), 2), 6).rounded()), 2), 6), min(max($0("Delay"), 0), 2), Int(min(max($0("Direction"), 0), 3).rounded())) }
    }

    /// Letters that left their lines, each in its own place.
    static func scatter(_ s: NSAttributedString, in box: CGRect, _ loose: [TextLook.Loose], unit: Double) {
        guard let c = UIGraphicsGetCurrentContext() else { return }
        let store = NSTextStorage(attributedString: s), plan = NSLayoutManager(), room = NSTextContainer(size: CGSize(width: box.width + 1, height: 1e6))
        room.lineFragmentPadding = 0
        plan.addTextContainer(room)
        store.addLayoutManager(plan)
        for (n, i) in s.string.indices.enumerated() where n < loose.count {
            let glyphs = plan.glyphRange(forCharacterRange: NSRange(i..<s.string.index(after: i), in: s.string), actualCharacterRange: nil), r = plan.boundingRect(forGlyphRange: glyphs, in: room)
            guard glyphs.length > 0, r.width > 0 else { continue }
            c.saveGState()
            c.translateBy(x: box.minX + r.midX + loose[n].x * unit, y: box.minY + r.midY - loose[n].y * unit)
            c.rotate(by: loose[n].turn)
            plan.drawGlyphs(forGlyphRange: glyphs, at: CGPoint(x: -r.midX, y: -r.midY))
            c.restoreGState()
        }
    }

    /// How an outline is drawn when a layer has one of the line effects.
    struct Pen: Equatable { var from = 0.0, to = 1.0, width = 12.0, thin: [Double] = [0, 0] }
    static func pen(_ layer: Layer, _ t: Double) -> Pen? {
        let part = setting("Drawing Progress", layer, t), taper = setting("Stroke Taper", layer, t)
        guard part != nil || taper != nil else { return nil }
        var pen = Pen()
        if let part { pen.from = part("Start") / 100; pen.to = part("End") / 100; pen.width = max(part("Line width"), 0.5) }
        if let taper { pen.width = max(taper("Line width"), 0.5); pen.thin = [taper("Thin start") / 100, taper("Thin end") / 100] }
        return pen
    }

    /// Text set around a circle, centred on the origin of a square picture with this side.
    static func ring(_ s: NSAttributedString, radius: Double, turn: Double, inside: Bool) -> (Double, () -> Void) {
        let letters = s.string.indices.map { i in s.attributedSubstring(from: NSRange(i..<s.string.index(after: i), in: s.string)) }.filter { $0.string != "\n" }
        let sizes: [CGSize] = letters.map { $0.size() }, high = Double(sizes.map(\.height).max() ?? 0), all = Double(sizes.map(\.width).reduce(0, +))
        let side: Double = (radius + high * 1.3) * 2, way: Double = inside ? -1 : 1
        return (side, {
            guard let c = UIGraphicsGetCurrentContext() else { return }
            var at: Double = -all / 2
            for (one, size) in zip(letters, sizes) {
                let wide = Double(size.width), a: Double = (at + wide / 2) / max(radius, 1) * way + turn
                c.saveGState()
                c.translateBy(x: side / 2, y: side / 2)
                c.rotate(by: a)
                one.draw(at: CGPoint(x: -size.width / 2, y: inside ? radius - size.height : -radius - size.height))
                c.restoreGState()
                at += wide
            }
        })
    }

    /// The part of an outline between two points along it, as a line.
    static func line(_ path: UIBezierPath, from: Double, to: Double, width: Double) -> UIBezierPath {
        let a = min(max(min(from, to), 0), 1), b = min(max(max(from, to), 0), 1)
        let out = UIBezierPath(cgPath: Path(path.cgPath).trimmedPath(from: a, to: b).cgPath)
        out.lineWidth = width
        out.lineCapStyle = .round
        out.lineJoinStyle = .round
        return out
    }
}
