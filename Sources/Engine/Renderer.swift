import CoreImage
import UIKit

/// Draws one frame of a project. Preview and export both go through here, so they cannot disagree.
final class Renderer {
    struct Frames {
        var current: (UUID) -> CIImage?          // decoded, upright video frame
        var next: (UUID) -> CIImage? = { _ in nil }   // the following source frame, for slow motion
        var past: (UUID, Int) -> CIImage? = { _, _ in nil }   // earlier moments of a clip, for Time Slice
    }

    static let shared = Renderer()
    let context: CIContext
    private let cache = NSCache<NSString, CIImage>()
    private let flow = FlowInterpolator()

    init() {
        let options: [CIContextOption: Any] = [.cacheIntermediates: false, .workingFormat: CIFormat.RGBAh]
        context = MTLCreateSystemDefaultDevice().map { CIContext(mtlDevice: $0, options: options) } ?? CIContext(options: options)
        cache.countLimit = 60
        cache.totalCostLimit = 320_000_000   // bytes. Letters that fly apart make a large picture for every frame.
    }

    func render(_ project: Project, at time: Double, size: CGSize, frames: Frames, final: Bool) -> CIImage {
        let pass = Pass(project: project, u: size.height / project.canvas.height, size: size, frames: frames, final: final)
        let bg = project.background
        let base = CIImage(color: CIColor(red: bg.r, green: bg.g, blue: bg.b, alpha: bg.a)).cropped(to: pass.frame)
        return compose(nil, over: base, time, pass, in: pass.frame)
            .transformed(by: CGAffineTransform(translationX: size.width / 2, y: size.height / 2))
    }

    private struct Pass {
        var project: Project
        var u: Double
        var size: CGSize
        var frames: Frames
        var final: Bool
        var frame: CGRect { CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height) }
    }

    private func compose(_ group: UUID?, over base: CIImage, _ time: Double, _ pass: Pass, in area: CGRect) -> CIImage {
        var out = base
        for layer in pass.project.layers where layer.group == group && layer.isVisual && !layer.hidden {
            let real = time - layer.start
            guard real >= -1e-6, real < layer.duration - 1e-6 else { continue }
            let local = Self.held(layer, real), now = layer.start + local
            if layer.kind == .adjustment {
                let changed = effects(layer, on: out, local, pass).cropped(to: area)
                out = EffectSpec.mix(out, changed, layer[.opacity].at(local) / 100)
                continue
            }
            let still = layer.kind == .text || layer.kind == .shape || Timeline.holds(layer)
            guard var image = content(layer, still ? local : real, time, pass) else { continue }
            if let cut = Self.slices(layer, local) { image = sliced(image, layer, still ? local : real, time, pass, cut) }
            if let v = Self.setting("Copy Background", layer, local) {   // what lies below shows through the layer, and the effects change that
                let here = place(image, layer, now, pass), zoom = max(v("Zoom") / 100, 0.01), r = here.extent.isInfinite ? area : here.extent
                let moved = CGAffineTransform(translationX: r.midX + v("X") * pass.u, y: r.midY - v("Y") * pass.u).scaledBy(x: zoom, y: zoom).translatedBy(x: -r.midX, y: -r.midY)
                let seen = out.transformed(by: moved).applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: here])
                out = EffectSpec.fade(effects(layer, on: seen, local, pass), v("Strength") / 100 * layer[.opacity].at(local) / 100).composited(over: out).cropped(to: area)
                continue
            }
            image = effects(layer, on: image, local, pass)
            let flat = image
            image = place(flat, layer, now, pass)
            if let v = Self.setting("Echo Keyframes", layer, local) {   // where it was a moment ago, behind it
                let n = Int(min(max(v("Count"), 1), 16).rounded())
                for k in 1...n { image = image.composited(over: EffectSpec.fade(place(flat, layer, max(now - Double(k) * max(v("Delay"), 0.001), layer.start), pass), 1 - v("Fade") / 100 * Double(k) / Double(n))) }
            }
            if let v = Self.setting("2D Collider", layer, local), !image.extent.isInfinite, !image.extent.isEmpty {
                let r = image.extent, c = CGPoint(x: r.midX / pass.u, y: -r.midY / pass.u)
                // Whole steps, so a small preview and a large export bounce at the same moment.
                let half = CGSize(width: (r.width / pass.u / 8).rounded() * 4, height: (r.height / pass.u / 8).rounded() * 4)
                let d = Self.flown(from: c, half: half, in: pass.project.canvas, local, speed: CGPoint(x: v("Speed X"), y: v("Speed Y")), gravity: v("Gravity"), bounce: min(max(v("Bounce") / 100, 0), 1))
                let turn = v("Roll") > 0.5 ? -d.x / max(half.height, 1) : 0
                image = image.transformed(by: CGAffineTransform(translationX: r.midX + d.x * pass.u, y: r.midY - d.y * pass.u).rotated(by: turn).translatedBy(x: -r.midX, y: -r.midY))
            }
            image = EffectSpec.fade(image, layer[.opacity].at(local) / 100)
            out = (layer.blend.masks ? keep(out, by: image, layer.blend).composited(over: base) : blend(image, over: out, layer.blend)).cropped(to: area)
        }
        return out
    }

    // MARK: Content, centred on the origin

    private func content(_ layer: Layer, _ local: Double, _ time: Double, _ pass: Pass) -> CIImage? {
        switch layer.kind {
        case .video:
            guard layer.media != nil else { return waiting(layer, pass) }
            guard var image = pass.frames.current(layer.id) else { return nil }
            if layer.slowMotion != .off, let next = pass.frames.next(layer.id) {
                let position = layer.sourceTime(local) * layer.mediaFPS
                let phase = position - position.rounded(.down)
                // Near a frame boundary the decoder may already be on either side, so show it untouched.
                if phase > 0.03, phase < 0.97 {
                    // shortcut: optical flow only on paused frames and export, blending while playing; raise when phones can flow in real time
                    image = (layer.slowMotion == .flow && pass.final ? flow.between(image, next, phase, context) : nil) ?? EffectSpec.mix(image, next, phase)
                }
            }
            image = steadied(matte(image, layer, layer.sourceFrame(local), pass.u), layer, local)
            return fit(image, layer, pass)
        case .image:
            guard let name = layer.media else { return waiting(layer, pass) }
            guard let image = photo(name) else { return nil }
            return fit(matte(image, layer, 0, pass.u), layer, pass)
        case .text, .shape:
            return drawn(layer, local, pass)
        case .group:
            // A group can be moved, so what lies beside the canvas may still come into view. Effects measure the picture they get, so theirs stays the canvas.
            let area = layer.open == true && layer.effects.isEmpty ? pass.frame.insetBy(dx: -2 * pass.size.width, dy: -2 * pass.size.height) : pass.frame
            return trim(compose(layer.id, over: CIImage.empty(), time, pass, in: area), layer, pass)
        case .audio, .null, .adjustment:
            return nil
        }
    }

    /// Takes the shakes out of a clip that was studied before.
    private func steadied(_ image: CIImage, _ layer: Layer, _ local: Double) -> CIImage {
        guard let v = Self.setting("Stabilizer", layer, local), let path = layer.media.flatMap({ Follow.Shelf.shared.path($0) }) else { return image }
        let c = Follow.correction(path, layer.sourceTime(local), over: min(max(v("Smoothness"), 0.05), 20)), k = min(max(v("Strength") / 100, 0), 1), e = image.extent
        let size = min(max(v("Zoom") / 100, 0.1), 10) * exp(c.size * k)
        let m = CGAffineTransform(translationX: e.midX + c.x * k * e.width, y: e.midY - c.y * k * e.width).rotated(by: v("Turn") > 0.5 ? -c.turn * k : 0).scaledBy(x: size, y: size).translatedBy(x: -e.midX, y: -e.midY)
        return image.transformed(by: m).cropped(to: e)
    }

    /// Strips of a picture, each a little further back in time.
    private func sliced(_ now: CIImage, _ layer: Layer, _ local: Double, _ time: Double, _ pass: Pass, _ cut: (count: Int, delay: Double, way: Int)) -> CIImage {
        let r = now.extent.isInfinite ? pass.frame : now.extent, n = Double(cut.count)
        guard !r.isEmpty else { return now }
        return (0..<cut.count).reduce(CIImage.empty()) { out, k in
            let back = Double(k) * cut.delay, then = max(local - back, 0)
            var image = now
            if k > 0, layer.kind == .video {
                image = pass.frames.past(layer.id, k - 1).flatMap { fit(steadied(matte($0, layer, layer.sourceFrame(then), pass.u), layer, then), layer, pass) } ?? now
            } else if k > 0 { image = content(layer, then, max(time - back, layer.start), pass) ?? now }
            let at = Double(cut.way % 2 == 0 ? k : cut.count - 1 - k), side = cut.way < 2
            let from = ((side ? r.width : r.height) * at / n).rounded(), to = ((side ? r.width : r.height) * (at + 1) / n).rounded()
            let part = side ? CGRect(x: r.minX + from, y: r.minY, width: to - from, height: r.height) : CGRect(x: r.minX, y: r.maxY - to, width: r.width, height: to - from)
            return image.cropped(to: part).composited(over: out)
        }
    }

    private func fit(_ image: CIImage, _ layer: Layer, _ pass: Pass) -> CIImage? {
        let e = image.extent
        guard e.width > 0, e.height > 0 else { return nil }
        let room = layer.box.map { CGSize(width: $0.width * pass.u, height: $0.height * pass.u) } ?? pass.size
        let w = room.width / e.width, h = room.height / e.height, s = layer.box?.fill == true ? max(w, h) : min(w, h)
        return trim(image.transformed(by: CGAffineTransform(scaleX: s, y: s).translatedBy(x: -e.midX, y: -e.midY), highQualityDownsample: pass.final), layer, pass)
    }

    /// Cuts a picture to its box.
    private func trim(_ image: CIImage, _ layer: Layer, _ pass: Pass) -> CIImage {
        guard let b = layer.box else { return image }
        let size = CGSize(width: b.width * pass.u, height: b.height * pass.u)
        let whole = image.cropped(to: CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height))
        guard b.shape != .rectangle || b.lines != nil, let outline = picture("box|\(b)|\(pass.u)", size, { UIColor.white.setFill(); b.shape.path(in: CGRect(origin: .zero, size: size), b).fill() }) else { return whole }
        return whole.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: outline])
    }

    /// Stands in for a clip that an imported project names but did not bring along.
    private func waiting(_ layer: Layer, _ pass: Pass) -> CIImage {
        trim(CIImage(color: CIColor(red: 0.2, green: 0.22, blue: 0.27)).cropped(to: layer.box == nil ? pass.frame : CGRect(x: -2e4, y: -2e4, width: 4e4, height: 4e4)), layer, pass)
    }

    private func photo(_ name: String) -> CIImage? {
        if let hit = cache.object(forKey: name as NSString) { return hit }
        guard let image = CIImage(contentsOf: Files.media(name), options: [.applyOrientationProperty: true]) else { return nil }
        cache.setObject(image, forKey: name as NSString)
        return image
    }

    private func matte(_ image: CIImage, _ layer: Layer, _ frame: Int, _ u: Double) -> CIImage {
        guard let cut = layer.cutout, cut.enabled, let mask = MatteStore(cut.id).load(frame) else { return image }
        let e = image.extent
        var m = mask.transformed(by: CGAffineTransform(scaleX: e.width / mask.extent.width, y: e.height / mask.extent.height))
            .transformed(by: CGAffineTransform(translationX: e.minX, y: e.minY)).clampedToExtent()
        let unit = min(e.width, e.height) / 1080
        if abs(cut.grow) > 0.1 {
            m = m.applyingFilter(cut.grow > 0 ? "CIMorphologyMaximum" : "CIMorphologyMinimum", parameters: ["inputRadius": abs(cut.grow) * unit])
        }
        m = EffectSpec.blur(m, cut.feather * unit).cropped(to: e)
        return image.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: CIImage.empty(), kCIInputMaskImageKey: m])
    }

    /// The words as they are drawn, and the space they take. The editor's selection box uses the same measure.
    static func text(_ layer: Layer, _ k: Double, room: Double, look change: TextLook = TextLook()) -> (NSAttributedString, CGSize) {
        let style = NSMutableParagraphStyle(), c = layer.color, how = layer.lettering ?? Lettering()
        style.alignment = switch how.align { case .left: .left; case .center: .center; case .right: .right }
        if how.leading != 100 { style.lineHeightMultiple = max(how.leading, 10) / 100 }
        let font = UIFont(name: layer.font, size: layer.size * k) ?? .systemFont(ofSize: layer.size * k, weight: .bold)
        var look: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor(red: c.r, green: c.g, blue: c.b, alpha: c.a), .paragraphStyle: style]
        if how.spacing != 0 { look[.kern] = how.spacing / 100 * layer.size * k }   // even a zero would switch off the font's own kerning
        if change.weight > 0 { look[.strokeWidth] = -change.weight; look[.strokeColor] = look[.foregroundColor] }   // below zero fills the letter as well
        let s = NSMutableAttributedString(string: layer.text.isEmpty ? " " : layer.text, attributes: look)
        if !layer.text.isEmpty, !change.rise.isEmpty || !change.alpha.isEmpty {
            for (n, i) in layer.text.indices.enumerated() {
                let at = NSRange(i..<layer.text.index(after: i), in: layer.text)
                if n < change.rise.count { s.addAttribute(.baselineOffset, value: change.rise[n] * layer.size * k, range: at) }
                if n < change.alpha.count, change.alpha[n] < 1 {
                    let faint = UIColor(red: c.r, green: c.g, blue: c.b, alpha: c.a * max(change.alpha[n], 0))
                    s.addAttributes([.foregroundColor: faint, .strokeColor: faint], range: at)
                }
            }
        }
        return (s, s.boundingRect(with: CGSize(width: room * 0.94, height: 1e5), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).size)
    }

    /// Text and shapes are redrawn at the size they appear, so they stay sharp when scaled up or exported at 4K.
    private func drawn(_ given: Layer, _ local: Double, _ pass: Pass) -> CIImage? {
        let (layer, look) = given.kind == .text && !given.effects.isEmpty ? Self.written(given, local, frame: pass.project.frame) : (given, TextLook())
        let pen = given.kind == .shape ? Self.pen(given, local) : nil
        let round = given.kind == .text ? Self.setting("Text Along Path", given, local).map { [max($0("Radius"), 1), $0("Angle"), $0("Side")] } : nil
        let grown = layer[.scale].at(local) / 100 * max(abs(layer[.width].at(local)), abs(layer[.height].at(local))) / 100
        var zoom = min(max(grown, 1).rounded(.up), 4)
        if layer.kind == .shape { zoom = min(zoom, 7900 / max(layer.outline.width, layer.outline.height, 1) / pass.u) }   // big shapes stay drawable
        var k = pass.u * zoom
        let c = layer.color
        let key = "\(layer.kind)|\(layer.text)|\(layer.font)|\(layer.kind == .text && UIFont(name: layer.font, size: 12) == nil)|\(layer.size)|\(layer.lettering.map { "\($0)" } ?? "")|\(layer.shape)|\(layer.box.map { "\($0)" } ?? "")|\(c)|\(k)|\(zoom)|\(pass.size.width)|\(look)|\(pen.map { "\($0)" } ?? "")|\(round ?? [])"
        if let hit = cache.object(forKey: key as NSString) { return hit }

        let color = UIColor(red: c.r, green: c.g, blue: c.b, alpha: c.a)
        var size: CGSize, draw: () -> Void
        if layer.kind == .text {
            var (s, box) = Self.text(layer, k, room: pass.size.width * zoom, look: look)
            // Long or tall text enlarged for a 4K video would pass the limit and vanish. A little softer is better.
            let far = look.loose.reduce(0) { max($0, abs($1.x), abs($1.y)) }   // letters that flew off need room around the text
            let most = max(box.width, box.height) + layer.size * k * (0.5 + 2 * far) + 2
            if most > 7900 {
                zoom *= 7900 / most
                k = pass.u * zoom
                (s, box) = Self.text(layer, k, room: pass.size.width * zoom, look: look)
            }
            if let round {
                let (side, curve) = Self.ring(s, radius: round[0] * k, turn: round[1] * .pi / 180, inside: round[2] > 0.5)
                return picture(key, CGSize(width: min(side, 7900), height: min(side, 7900)), scale: 1 / zoom, curve)
            }
            let pad = layer.size * k * (0.25 + far)
            size = CGSize(width: box.width.rounded(.up) + pad * 2, height: box.height.rounded(.up) + pad * 2)
            draw = { s.draw(with: CGRect(x: pad, y: pad, width: box.width.rounded(.up), height: box.height.rounded(.up)), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil) }
            if !look.loose.isEmpty { draw = { Self.scatter(s, in: CGRect(x: pad, y: pad, width: box.width.rounded(.up), height: box.height.rounded(.up)), look.loose, unit: layer.size * k) } }
        } else {
            size = CGSize(width: layer.outline.width * k, height: layer.outline.height * k)
            let path = layer.shape.path(in: CGRect(origin: .zero, size: size), layer.box)
            draw = { color.setFill(); path.fill() }
            if let pen {
                let width = pen.width * k, steps = pen.thin == [0, 0] ? 1 : 90, span = pen.to - pen.from
                size = CGSize(width: size.width + width, height: size.height + width)
                path.apply(CGAffineTransform(translationX: width / 2, y: width / 2))
                let lines = (0..<steps).map { n -> UIBezierPath in
                    let a = Double(n) / Double(steps), b = Double(n + 1) / Double(steps), m = (a + b) / 2
                    let thick = min(1 - pen.thin[0] * max(1 - m * 2, 0), 1 - pen.thin[1] * max(m * 2 - 1, 0))
                    return Self.line(path, from: pen.from + span * a, to: pen.from + span * b, width: max(width * thick, 0.3))
                }
                draw = { color.setStroke(); lines.forEach { $0.stroke() } }
            }
        }
        return picture(key, size, scale: 1 / zoom, draw)
    }

    /// Draws once, centred on the origin, and remembers it.
    private func picture(_ name: String, _ size: CGSize, scale: Double = 1, _ draw: () -> Void) -> CIImage? {
        let key = name as NSString
        if let hit = cache.object(forKey: key) { return hit }
        // Phones cap textures at 8192 or more; staying under it avoids a blank layer.
        guard size.width <= 8000, size.height <= 8000, size.width > 0, size.height > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let drawing = UIGraphicsImageRenderer(size: size, format: format).image { _ in draw() }
        guard let cg = drawing.cgImage else { return nil }
        let image = CIImage(cgImage: cg).transformed(by: CGAffineTransform(scaleX: scale, y: scale).translatedBy(x: -size.width / 2, y: -size.height / 2))
        cache.setObject(image, forKey: key, cost: Int(size.width * size.height * 4))
        return image
    }

    // MARK: Effect graph

    private func effects(_ layer: Layer, on source: CIImage, _ local: Double, _ pass: Pass) -> CIImage {
        guard !layer.effects.isEmpty else { return source }
        let env = EffectSpec.Env(time: local, u: pass.u, frame: pass.frame, length: layer.duration, beats: pass.project.beats.sorted().map { $0 - layer.start }, full: layer.cutout == nil && (layer.kind == .video || layer.kind == .image),
                                 heard: { Hearing.shared.levels(pass.project, layer.start + local - $0) })
        var done: [UUID: CIImage] = [Wire.source: source], open = Set<UUID>()

        func input(_ node: UUID, _ port: Int) -> CIImage? { layer.wires.first { $0.to == node && $0.port == port }.flatMap { result($0.from) } }
        func result(_ node: UUID) -> CIImage? {
            if let hit = done[node] { return hit }
            guard open.insert(node).inserted, let e = layer.effects.first(where: { $0.id == node }), let first = input(node, 0) else { return nil }
            guard e.enabled, let spec = EffectSpec.named(e.type) else { return first }
            let values: EffectSpec.Values = { key in
                e.params[key]?.at(local) ?? spec.params.first { $0.key == key }?.normal ?? 0
            }
            let inputs = [first] + (1..<spec.inputs).compactMap { input(node, $0) }
            let image = inputs.count < spec.inputs ? first : spec.apply(inputs, values, env)
            done[node] = image
            return image
        }
        return input(Wire.output, 0) ?? CIImage.empty()
    }

    // MARK: Placement

    /// Percent to factor. Below zero mirrors, and never quite zero, so the matrix can always be undone.
    private static func side(_ percent: Double) -> Double { abs(percent) < 0.01 ? 0.0001 : percent / 100 }

    /// Layer to canvas, in units with y down. Parents apply at every time, even outside their own span.
    static func matrix(_ layer: Layer, _ time: Double, _ project: Project, _ depth: Int = 0) -> CGAffineTransform {
        var m = CGAffineTransform.identity, seen = Set<UUID>(), cursor: Layer? = layer
        while let l = cursor, seen.insert(l.id).inserted {
            let t = time - l.start, s = max(l[.scale].at(t) / 100, 0.0001)
            let own = CGAffineTransform(translationX: l[.x].at(t), y: l[.y].at(t))
                .rotated(by: l[.rotation].at(t) * .pi / 180).scaledBy(x: s * side(l[.width].at(t)), y: s * side(l[.height].at(t)))
                .translatedBy(x: -l[.anchorX].at(t), y: -l[.anchorY].at(t))
            m = m.concatenating(own)
            cursor = l.parent.flatMap { project[$0] }
            if depth < 16, let up = cursor, let v = setting("Parenting Helper", l, t) {
                return m.concatenating(taken(matrix(up, time - min(max(v("Delay"), 0), 60), project, depth + 1), move: v("Position") / 100, turn: v("Turn") / 100, size: v("Size") / 100))
            }
        }
        return m
    }

    private func place(_ image: CIImage, _ layer: Layer, _ time: Double, _ pass: Pass) -> CIImage {
        let local = time - layer.start
        func pixels(_ m: CGAffineTransform) -> CGAffineTransform {   // units, y down -> pixels, y up
            CGAffineTransform(a: m.a, b: -m.b, c: -m.c, d: m.d, tx: m.tx * pass.u, ty: -m.ty * pass.u)
        }
        let flat = tilt(image, layer[.tiltX].at(local), layer[.tiltY].at(local), pass)
        let centre = Self.matrix(layer, time, pass.project)
        let strength = Self.setting("Motion Blur", layer, local).map { min(max($0("Strength"), 0), 1000) / 100 } ?? (layer.motionBlur ? 1 : 0)
        guard strength > 0.01 else { return flat.transformed(by: pixels(centre)) }

        let count = pass.final ? 16 : 8, shutter = pass.project.frame * 0.5 * strength
        let steps = (0..<count).map { Self.matrix(layer, time + (Double($0) / Double(count - 1) - 0.5) * shutter, pass.project) }
        guard steps.contains(where: { $0 != steps[0] }) else { return flat.transformed(by: pixels(centre)) }
        let part = EffectSpec.fade(flat, 1 / Double(count))
        return steps.dropFirst().reduce(part.transformed(by: pixels(steps[0]))) {
            part.transformed(by: pixels($1)).applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: $0])
        }
    }

    private func tilt(_ image: CIImage, _ ax: Double, _ ay: Double, _ pass: Pass) -> CIImage {
        guard abs(ax) > 0.01 || abs(ay) > 0.01 else { return image }
        let r = image.extent.isInfinite ? pass.frame : image.extent
        guard !r.isEmpty else { return image }
        let x = ax * .pi / 180, y = ay * .pi / 180, camera = 1600 * pass.u
        func project(_ p: CGPoint) -> CIVector {
            let py = p.y * cos(x), z1 = p.y * sin(x), px = p.x * cos(y) + z1 * sin(y), z = -p.x * sin(y) + z1 * cos(y)
            let k = camera / max(camera + z, camera * 0.1)
            return CIVector(x: px * k, y: py * k)
        }
        return image.cropped(to: r).applyingFilter("CIPerspectiveTransform", parameters: [
            "inputTopLeft": project(CGPoint(x: r.minX, y: r.maxY)), "inputTopRight": project(CGPoint(x: r.maxX, y: r.maxY)),
            "inputBottomLeft": project(CGPoint(x: r.minX, y: r.minY)), "inputBottomRight": project(CGPoint(x: r.maxX, y: r.minY))])
    }

    /// What lies below, kept only where the mask is (or is not).
    private func keep(_ below: CIImage, by mask: CIImage, _ mode: Blend) -> CIImage {
        let shape = mode == .luma ? mask.applyingFilter("CIMaskToAlpha") : mask
        return below.applyingFilter(mode == .maskOut ? "CISourceOutCompositing" : "CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: shape])
    }

    private func blend(_ top: CIImage, over bottom: CIImage, _ mode: Blend) -> CIImage {
        let name: String
        switch mode {
        case .normal, .mask, .maskOut, .luma: return top.composited(over: bottom)
        case .add: name = "CILinearDodgeBlendMode"
        case .screen: name = "CIScreenBlendMode"
        case .multiply: name = "CIMultiplyBlendMode"
        case .overlay: name = "CIOverlayBlendMode"
        case .softLight: name = "CISoftLightBlendMode"
        case .hardLight: name = "CIHardLightBlendMode"
        case .lighten: name = "CILightenBlendMode"
        case .darken: name = "CIDarkenBlendMode"
        case .difference: name = "CIDifferenceBlendMode"
        case .exclusion: name = "CIExclusionBlendMode"
        case .dodge: name = "CIColorDodgeBlendMode"
        case .burn: name = "CIColorBurnBlendMode"
        case .hue: name = "CIHueBlendMode"
        case .saturation: name = "CISaturationBlendMode"
        case .color: name = "CIColorBlendMode"
        case .luminosity: name = "CILuminosityBlendMode"
        }
        return top.applyingFilter(name, parameters: [kCIInputBackgroundImageKey: bottom])
    }
}

extension ShapeKind {
    func path(in r: CGRect, _ box: Box? = nil) -> UIBezierPath {
        if let lines = box?.lines {
            let path = UIBezierPath()
            for n in lines where n.count >= 2 {
                func at(_ i: Int) -> CGPoint { CGPoint(x: r.minX + n[i] * r.width, y: r.minY + n[i + 1] * r.height) }
                path.move(to: at(0))
                for i in stride(from: 2, to: n.count - 5, by: 6) { path.addCurve(to: at(i + 4), controlPoint1: at(i), controlPoint2: at(i + 2)) }
                path.close()
            }
            return path
        }
        func polygon(_ n: Int, inner: Double? = nil) -> UIBezierPath {
            let path = UIBezierPath(), count = inner == nil ? n : n * 2
            for i in 0..<count {
                let a = Double(i) / Double(count) * 2 * .pi - .pi / 2
                let reach = (inner != nil && i % 2 == 1 ? inner! : 1) / 2
                let p = CGPoint(x: r.midX + cos(a) * reach * r.width, y: r.midY + sin(a) * reach * r.height)
                i == 0 ? path.move(to: p) : path.addLine(to: p)
            }
            path.close()
            return path
        }
        /// Straight lines through points that are given as parts of the box.
        func through(_ points: [(Double, Double)]) -> UIBezierPath {
            let path = UIBezierPath()
            for (i, p) in points.enumerated() {
                let q = CGPoint(x: r.minX + p.0 * r.width, y: r.minY + p.1 * r.height)
                i == 0 ? path.move(to: q) : path.addLine(to: q)
            }
            path.close()
            return path
        }
        func spot(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: r.minX + x * r.width, y: r.minY + y * r.height) }
        switch self {
        case .rectangle: return UIBezierPath(rect: r)
        case .pentagon: return polygon(5)
        case .octagon: return polygon(8)
        case .diamond: return polygon(4)
        case .burst: return polygon(12, inner: 0.74)
        case .plus: return through([(0.34, 0), (0.66, 0), (0.66, 0.34), (1, 0.34), (1, 0.66), (0.66, 0.66), (0.66, 1), (0.34, 1), (0.34, 0.66), (0, 0.66), (0, 0.34), (0.34, 0.34)])
        case .trapezoid: return through([(0.22, 0.1), (0.78, 0.1), (1, 0.9), (0, 0.9)])
        case .pie:
            return through([(0.5, 0.5)] + (0...60).map { i in let a = (Double(i) / 60 * 300 - 30) * .pi / 180; return (0.5 + cos(a) / 2, 0.5 + sin(a) / 2) })
        case .flower:
            return through((0..<120).map { i in let a = Double(i) / 120 * 2 * .pi, d = 0.39 + 0.11 * cos(a * 6); return (0.5 + sin(a) * d, 0.5 - cos(a) * d) })
        case .heart:
            let path = UIBezierPath()
            path.move(to: spot(0.5, 0.94))
            path.addCurve(to: spot(0, 0.32), controlPoint1: spot(0.28, 0.76), controlPoint2: spot(0, 0.56))
            path.addCurve(to: spot(0.5, 0.24), controlPoint1: spot(0, 0), controlPoint2: spot(0.4, -0.02))
            path.addCurve(to: spot(1, 0.32), controlPoint1: spot(0.6, -0.02), controlPoint2: spot(1, 0))
            path.addCurve(to: spot(0.5, 0.94), controlPoint1: spot(1, 0.56), controlPoint2: spot(0.72, 0.76))
            path.close()
            return path
        case .bubble:
            let path = UIBezierPath(), c = 0.14, low = 0.78
            path.move(to: spot(c, 0))
            path.addLine(to: spot(1 - c, 0)); path.addQuadCurve(to: spot(1, c), controlPoint: spot(1, 0))
            path.addLine(to: spot(1, low - c)); path.addQuadCurve(to: spot(1 - c, low), controlPoint: spot(1, low))
            path.addLine(to: spot(0.46, low)); path.addLine(to: spot(0.24, 1)); path.addLine(to: spot(0.24, low)); path.addLine(to: spot(c, low))
            path.addQuadCurve(to: spot(0, low - c), controlPoint: spot(0, low))
            path.addLine(to: spot(0, c)); path.addQuadCurve(to: spot(c, 0), controlPoint: spot(0, 0))
            path.close()
            return path
        case .rounded: return UIBezierPath(roundedRect: r, cornerRadius: min(r.width, r.height) * (box?.corner ?? 0.18))
        case .ellipse: return UIBezierPath(ovalIn: r)
        case .triangle: return polygon(3)
        case .star: return polygon(5, inner: 0.45)
        case .hexagon: return polygon(6)
        case .ring:
            let path = UIBezierPath(ovalIn: r)
            path.append(UIBezierPath(ovalIn: r.insetBy(dx: r.width * 0.14, dy: r.height * 0.14)).reversing())
            return path
        case .arrow:
            return through([(0.0, 0.36), (0.55, 0.36), (0.55, 0.12), (1.0, 0.5), (0.55, 0.88), (0.55, 0.64), (0.0, 0.64)])
        }
    }
}
