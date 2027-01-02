import CoreImage
import CoreImage.CIFilterBuiltins

/// The effects drawn by Shaders.metal, a list for each category.
extension EffectSpec {
    private typealias Draw = (CIImage, Values, Env) -> CIImage

    /// Puts a category together. The settings come in groups, because a color is three of them.
    private struct Shelf {
        var category: String, list: [EffectSpec] = []
        init(_ category: String) { self.category = category }
        mutating func add(_ id: String, _ params: [ParamSpec]..., draw: @escaping Draw) {
            list.append(EffectSpec(id: id, category: category, params: params.flatMap { $0 }) { draw($0[0], $1, $2) })
        }
    }

    static let more: [EffectSpec] = motion() + solids() + lights() + colors() + blurs() + bends() + glitches() + mattes() + edges() + patterns() + repeats() + beats() + sounds() + rigs() + handled()

    // MARK: Shared parts

    /// The room a picture takes, or the canvas when it has no end.
    private static func room(_ i: CIImage, _ e: Env) -> CGRect { i.extent.isInfinite ? e.frame : i.extent }
    private static func rad(_ degrees: Double) -> Double { degrees * .pi / 180 }
    /// Turns clockwise on the screen, as every angle in the app does.
    private static func way(_ degrees: Double, _ k: Double = 1) -> CIVector { CIVector(x: cos(rad(degrees)) * k, y: -sin(rad(degrees)) * k) }
    private static let spot = [p("Center X", 0, 100, 50), p("Center Y", 0, 100, 50)]
    private static func spot(_ x: Double, _ y: Double) -> [ParamSpec] { [p("Center X", 0, 100, x), p("Center Y", 0, 100, y)] }
    /// The place the two center settings name, in percent of the canvas from its top left.
    private static func centre(_ v: Values, _ e: Env, _ x: String = "Center X", _ y: String = "Center Y") -> CIVector {
        CIVector(x: (v(x) / 100 - 0.5) * e.frame.width, y: (0.5 - v(y) / 100) * e.frame.height)
    }
    /// A color as light adds up, and one as people see it. Kernels say which of the two they work with.
    private static func lit(_ v: Values, _ name: String, _ alpha: Double = 1) -> CIVector {
        CIVector(x: linear(v(name + " R") / 100), y: linear(v(name + " G") / 100), z: linear(v(name + " B") / 100), w: alpha)
    }
    private static func seen(_ v: Values, _ name: String) -> CIVector { CIVector(x: v(name + " R") / 100, y: v(name + " G") / 100, z: v(name + " B") / 100, w: 1) }
    private static func three(_ v: Values, _ name: String, _ k: Double) -> CIVector { CIVector(x: v(name + " red") * k, y: v(name + " green") * k, z: v(name + " blue") * k, w: 0) }
    private static func sliders(_ name: String, _ lo: Double, _ hi: Double, _ r: Double, _ g: Double, _ b: Double) -> [ParamSpec] {
        [p(name + " red", lo, hi, r), p(name + " green", lo, hi, g), p(name + " blue", lo, hi, b)]
    }

    /// A kernel that changes each pixel by itself.
    private static func shade(_ i: CIImage, _ name: String, _ rest: [Any]) -> CIImage {
        (Kernels.named(name, color: true) as? CIColorKernel)?.apply(extent: i.extent, arguments: [i as Any] + rest) ?? i
    }
    /// A kernel that looks around in the picture. `out` is where it may draw, `near` how far it looks when that is not everywhere.
    private static func bend(_ i: CIImage, _ name: String, _ e: Env, out: CGRect? = nil, grow: Double = 0, near: Double? = nil, and other: CIImage? = nil, _ rest: [Any]) -> CIImage {
        let r = room(i, e)
        guard !r.isEmpty, let k = Kernels.named(name) else { return i }
        // Past the last pixel a kernel reads that pixel again. Only a clip that fills its box may use that, and only inside the box.
        // Letters, shapes and whatever is drawn beyond the edge get a clear rim to read instead.
        let held = i.extent.isInfinite || e.full && out == nil && grow == 0
        func rim(_ i: CIImage, _ r: CGRect) -> CIImage { held ? i : i.composited(over: CIImage(color: .clear).cropped(to: r.insetBy(dx: -2, dy: -2))) }
        let seen = i.extent.isInfinite ? r.insetBy(dx: -r.width / 2, dy: -r.height / 2) : held ? r : r.insetBy(dx: -2, dy: -2)
        let partner = other.map { $0.extent.isInfinite ? $0.cropped(to: seen) : rim($0, $0.extent) }, second = partner?.extent ?? r
        let images: [Any] = [rim(i.cropped(to: seen), r)] + (partner.map { [$0] } ?? [])
        return k.apply(extent: (out ?? r).insetBy(dx: -grow, dy: -grow), roiCallback: { n, q in
            if let near { return q.insetBy(dx: -near - 2, dy: -near - 2) }
            return n == 1 ? second : seen
        }, arguments: images + rest) ?? i
    }
    /// A kernel that draws out of nothing.
    private static func made(_ name: String, _ area: CGRect, _ rest: [Any]) -> CIImage {
        guard !area.isEmpty else { return .empty() }
        return Kernels.named(name)?.apply(extent: area, roiCallback: { _, _ in .null }, arguments: rest) ?? .empty()
    }
    private static func inside(_ top: CIImage, _ i: CIImage) -> CIImage { top.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: i]) }
    private static func atop(_ top: CIImage, _ i: CIImage, _ k: Double = 1) -> CIImage { fade(top, k).applyingFilter("CISourceAtopCompositing", parameters: [kCIInputBackgroundImageKey: i]) }
    private static func screen(_ top: CIImage, _ i: CIImage) -> CIImage { top.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: i]) }
    private static func plain(_ color: CIVector, _ area: CGRect) -> CIImage {
        CIImage(color: CIColor(red: color.x, green: color.y, blue: color.z, colorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)!) ?? .black).cropped(to: area)
    }
    /// Filters that should work on colors as people see them.
    private static func eyes(_ i: CIImage, _ f: (CIImage) -> CIImage) -> CIImage { f(i.applyingFilter("CILinearToSRGBToneCurve")).applyingFilter("CISRGBToneCurveToLinear") }
    private static func box(_ r: CGRect) -> CIVector { CIVector(cgRect: r) }
    private static func short(_ e: Env) -> Double { min(e.frame.width, e.frame.height) }
    /// The canvas and as much again around it, which is as far as anything can be seen.
    private static func wide(_ e: Env) -> CGRect { e.frame.insetBy(dx: -e.frame.width / 2, dy: -e.frame.height / 2) }
    private static func step(_ v: Values, _ e: Env) -> Double { (e.time * v("Rate")).rounded(.down) }

    /// A whole number from a setting, also when a curve swings past its range.
    private static func count(_ v: Values, _ name: String, _ most: Int = 80) -> Int { min(max(Int(min(max(v(name), 0), 1e4).rounded()), 1), most) }

    /// Copies of the picture, the first on top.
    private static func copies(_ i: CIImage, _ count: Int, _ e: Env, _ place: (Int) -> (CGAffineTransform, Double)) -> CIImage {
        guard !i.extent.isInfinite, !i.extent.isEmpty else { return i }
        let area = wide(e).union(i.extent)
        var out = CIImage.empty()
        for n in (0..<count).reversed() {
            let (m, alpha) = place(n)
            let one = i.transformed(by: m)
            guard alpha > 0.003, one.extent.intersects(area) else { continue }
            out = fade(one, alpha).composited(over: out)
        }
        return out.cropped(to: area)
    }

    private static let paths = ["Circle", "Eight", "Wave", "Square", "Heart"]
    /// A place on one of the ready paths, from -1 to 1 each way. Once around for every whole `t`.
    private static func path(_ v: Values, _ t: Double) -> CGPoint {
        let a = t * 2 * .pi
        switch Int(min(max(v("Path"), 0), 9).rounded()) {
        case 1: return CGPoint(x: sin(a), y: sin(a * 2) / 2)
        case 2:
            let x = abs((t - t.rounded(.down)) * 2 - 1) * 2 - 1
            return CGPoint(x: x, y: sin(x * 2 * .pi) * 0.4)
        case 3:
            let k = 1 / max(abs(cos(a)), abs(sin(a)))
            return CGPoint(x: sin(a) * k, y: cos(a) * k)
        case 4:
            let high: Double = 13 * cos(a) - 5 * cos(2 * a) - 2 * cos(3 * a) - cos(4 * a)
            return CGPoint(x: pow(sin(a), 3), y: high / 16)
        default: return CGPoint(x: sin(a), y: cos(a))
        }
    }

    // MARK: Motion

    private static func motion() -> [EffectSpec] {
        var s = Shelf("Motion")
        s.add("Auto-Shake", [p("Strength", 0, 200, 45), p("Speed", 0, 30, 8), p("Roughness", 0, 100, 40)]) { i, v, e in
            let t = e.time * v("Speed"), a = v("Strength") * e.u, r = v("Roughness") / 100
            let x = noise(t, 21) + r * noise(t * 2.7, 22), y = noise(t, 23) + r * noise(t * 2.7, 24)
            return i.transformed(by: CGAffineTransform(translationX: x * a, y: y * a).rotated(by: noise(t, 25) * v("Strength") * 0.0004))
        }
        s.add("Quick Shake", [p("Strength", 0, 300, 70), p("Every", 0.1, 5, 1), p("Fade", 0.05, 2, 0.35), p("Angle", 0, 360, 20)]) { i, v, e in
            let every = max(v("Every"), 0.05), since = e.time.truncatingRemainder(dividingBy: every)
            let a = v("Strength") * e.u * exp(-since * 3 / max(v("Fade"), 0.01)) * cos(since * 70), d = way(v("Angle"), a)
            return i.transformed(by: CGAffineTransform(translationX: d.x, y: d.y))
        }
        s.add("Random Displacement", [p("Distance", 0, 600, 120), p("Turn", 0, 180, 0), p("Resize", 0, 100, 0), p("Seed", 0, 100, 4)]) { i, v, e in
            let d = v("Distance") * e.u, n = v("Seed").rounded(), k = max(1 + noise(n, 34) * v("Resize") / 100, 0.01)
            return i.transformed(by: CGAffineTransform(translationX: noise(n, 31) * d, y: noise(n, 32) * d).rotated(by: noise(n, 33) * rad(v("Turn"))).scaledBy(x: k, y: k))
        }
        s.add("Random Jitter", [p("Distance", 0, 300, 50), p("Turn", 0, 90, 0), p("Rate", 1, 60, 15)]) { i, v, e in
            let n = step(v, e), d = v("Distance") * e.u
            return i.transformed(by: CGAffineTransform(translationX: noise(n, 41) * d, y: noise(n, 42) * d).rotated(by: noise(n, 43) * rad(v("Turn"))))
        }
        s.add("Blink", [p("Speed", 0, 30, 3), p("Shown", 0, 100, 50), p("Hidden opacity", 0, 100, 25)]) { i, v, e in
            let at = (e.time * v("Speed")).truncatingRemainder(dividingBy: 1)
            return at < v("Shown") / 100 ? i : fade(i, v("Hidden opacity") / 100)
        }
        s.add("Fade In/Out", [p("In", 0, 5, 0.8), p("Out", 0, 5, 0.8)]) { i, v, e in
            let a = v("In") > 0.001 ? e.time / v("In") : 1, b = v("Out") > 0.001 ? (e.length - e.time) / v("Out") : 1
            return fade(i, min(max(min(a, b), 0), 1))
        }
        s.add("Pulse Opacity", [p("Lowest", 0, 100, 20), p("Highest", 0, 100, 100), p("Speed", 0, 30, 2), p("Phase", 0, 1, 0)]) { i, v, e in
            fade(i, (v("Lowest") + (v("Highest") - v("Lowest")) * (wave(v, e) + 1) / 2) / 100)
        }
        s.add("Offset", [p("X", -100, 100, 25), p("Y", -100, 100, 0), pick("Edges", ["Repeat", "Mirror"])]) { i, v, e in
            let r = room(i, e)
            return bend(i, "miloSlip", e, [box(r), CIVector(x: v("X") / 100 * r.width, y: -v("Y") / 100 * r.height), v("Edges")])
        }
        s.add("Move Along Path", [pick("Path", paths), p("Width", 0, 1500, 300), p("Height", 0, 1500, 300), p("Start", 0, 100, 0), p("Speed", -5, 5, 0.3), pick("Turn along", ["Off", "On"])]) { i, v, e in
            let t = v("Start") / 100 + e.time * v("Speed"), w = v("Width") / 2 * e.u, h = v("Height") / 2 * e.u, here = path(v, t), next = path(v, t + 0.004 * (v("Speed") < 0 ? -1 : 1))
            let m = CGAffineTransform(translationX: here.x * w, y: here.y * h)
            return i.transformed(by: v("Turn along") > 0.5 ? m.rotated(by: atan2((next.y - here.y) * h, (next.x - here.x) * w)) : m)
        }
        s.add("Float", [p("Distance", 0, 300, 40), p("Turn", 0, 45, 4), p("Speed", 0, 5, 0.4)]) { i, v, e in
            let t = e.time * v("Speed") * 2 * .pi, d = v("Distance") * e.u
            return i.transformed(by: CGAffineTransform(translationX: sin(t * 0.6) * d * 0.4, y: sin(t) * d).rotated(by: sin(t * 0.8 + 1) * rad(v("Turn"))))
        }
        return s.list
    }

    // MARK: 3D

    private static func solids() -> [EffectSpec] {
        var s = Shelf("3D")
        func solid(_ id: String, _ kind: Double, _ x: Double, _ y: Double, depth: Double? = nil, aspect: Double? = nil, side: (Double, Double, Double) = (12, 13, 17)) {
            let thick = depth.map { [p("Depth", 0, 100, $0)] } ?? []
            s.add(id, [p("Turn X", -360, 360, x), p("Turn Y", -360, 360, y), p("Turn Z", -360, 360, 0), p("Spin", -60, 60, 0), p("Size", 5, 300, 100)], thick,
                  [p("Shading", 0, 100, 75)], c("Side color", side.0, side.1, side.2)) { i, v, e in
                var r = room(i, e)
                if let aspect {   // a screen takes the middle of the picture in its own shape
                    let w = min(r.width, r.height * aspect), h = w / aspect
                    r = CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h)
                }
                let size = v("Size") / 100 * short(e) * (kind >= 14 ? 0.42 : 0.34), turn = CIVector(x: rad(v("Turn X")), y: rad(v("Turn Y") + e.time * v("Spin") * 6), z: rad(-v("Turn Z")))
                let half = size * (kind >= 14 ? 2.6 : 2.3)
                let deep: Double = kind >= 14 ? 0.01 + v("Depth") / 100 * 0.5 : 0.05 + v("Depth") / 100 * 0.95
                return bend(i, "miloSolid", e, out: CGRect(x: -half, y: -half, width: half * 2, height: half * 2),
                            [box(r), kind, turn, size, deep, v("Shading") / 100, lit(v, "Side color")])
            }
        }
        solid("Cube", 0, 24, 36)
        solid("3D Box", 1, 20, 32, depth: 35)
        solid("Cylinder", 2, 20, 20)
        solid("Ellipsoid", 3, 10, 20, depth: 62)
        solid("Torus", 4, 40, 20, depth: 45)
        solid("Ring", 5, 35, 30, depth: 40)
        solid("Pyramid", 6, 14, 30)
        solid("Octahedron", 7, 14, 26)
        solid("Hexagonal Prism", 8, 24, 34, depth: 45)
        solid("Star Prism", 9, 14, 32, depth: 30)
        solid("Star Polyhedron", 10, 18, 28)
        solid("Heart Prism", 11, 8, 30, depth: 32)
        solid("Three-axis Cross", 12, 24, 34)
        solid("Hollow Box", 13, 22, 34, depth: 26)
        solid("3D Phone", 14, 8, 28, depth: 8, aspect: 0.47)
        solid("3D Tablet", 14, 10, 28, depth: 6, aspect: 0.75)
        solid("3D Monitor", 14, 6, 26, depth: 8, aspect: 1.72)
        solid("3D Book", 15, 14, 34, depth: 30, aspect: 0.7, side: (34, 16, 14))

        s.add("Flip Layer", [p("Angle", -360, 360, 40), p("Axis", 0, 360, 90), p("Perspective", 0, 100, 50)]) { i, v, e in
            let r = room(i, e), a = rad(v("Angle")), turn = -rad(v("Axis")), far = short(e) * (0.9 + (100 - v("Perspective")) / 100 * 8)
            guard !r.isEmpty, abs(cos(a)) > 0.01 else { return .empty() }
            func put(_ x: Double, _ y: Double) -> CIVector {
                let px = (x - r.midX) * cos(turn) + (y - r.midY) * sin(turn), py = -(x - r.midX) * sin(turn) + (y - r.midY) * cos(turn)
                let k = far / max(far + py * sin(a), far * 0.1), qx = px * k, qy = py * cos(a) * k
                return CIVector(x: r.midX + qx * cos(turn) - qy * sin(turn), y: r.midY + qx * sin(turn) + qy * cos(turn))
            }
            return i.cropped(to: r).applyingFilter("CIPerspectiveTransform", parameters: [
                "inputTopLeft": put(r.minX, r.maxY), "inputTopRight": put(r.maxX, r.maxY), "inputBottomLeft": put(r.minX, r.minY), "inputBottomRight": put(r.maxX, r.minY)])
        }
        s.add("Raster Extrude", [p("Depth", 0, 400, 90), p("Angle", 0, 360, 45), pick("Color from", ["Side color", "Picture"]), p("Darken", 0, 100, 45)], c("Side color", 25, 45, 100)) { i, v, e in
            let d = v("Depth") * e.u, n = min(max(d, 1), 64), move = way(v("Angle"), d / n)
            return bend(i, "miloExtrude", e, grow: d, [move, n, lit(v, "Side color"), v("Color from"), v("Darken") / 100])
        }
        func curl(_ id: String, _ angle: Double, _ amount: Double, _ radius: Double) {
            s.add(id, [p("Progress", 0, 100, amount), p("Angle", 0, 360, angle), p("Radius", 5, 400, radius)], c("Paper", 92, 92, 90)) { i, v, e in
                let r = room(i, e), d = way(v("Angle")), R = max(v("Radius") * e.u, 1)
                let hi = max(d.x * r.minX, d.x * r.maxX) + max(d.y * r.minY, d.y * r.maxY), lo = min(d.x * r.minX, d.x * r.maxX) + min(d.y * r.minY, d.y * r.maxY)
                return bend(i, "miloCurl", e, grow: R, [box(r), d, hi - v("Progress") / 100 * (hi - lo + R), R, lit(v, "Paper")])
            }
        }
        curl("Page Curl", 50, 35, 90)
        curl("Curl", 0, 30, 160)
        s.add("Spherize", [p("Size", 5, 300, 85), p("Turn X", -360, 360, 0), p("Turn Y", -360, 360, 0), p("Shading", 0, 100, 60)], spot) { i, v, e in
            let R = v("Size") / 100 * short(e) / 2, at = centre(v, e), r = room(i, e)
            return bend(i, "miloBall", e, out: CGRect(x: at.x - R, y: at.y - R, width: R * 2, height: R * 2), [at, max(R, 1), v("Shading") / 100, CIVector(x: rad(v("Turn Y")), y: rad(v("Turn X"))), box(r)])
        }
        s.add("Tunnel", [p("Size", 5, 300, 60), p("Twist", -20, 20, 2), p("Speed", -5, 5, 0.5), p("Darkness", 0, 100, 80), p("Repeats", 1, 12, 2)]) { i, v, e in
            bend(i, "miloTunnel", e, out: e.frame, [box(room(i, e)), max(v("Size") / 100 * short(e) / 2, 1), v("Twist"), e.time * v("Speed"), v("Darkness") / 100, v("Repeats").rounded()])
        }
        func around(_ id: String, _ whole: Double, _ params: [ParamSpec]) {
            s.add(id, [p("Left and right", -360, 360, 40), p("Up and down", -180, 180, 15), p("Roll", -360, 360, 0)], params) { i, v, e in
                bend(i, "miloAround", e, [box(room(i, e)), CIVector(x: rad(v("Left and right")), y: rad(-v("Up and down")), z: rad(v("Roll"))), rad(whole > 0.5 ? 90 : v("View")), whole])
            }
        }
        around("360 Viewer", 0, [p("View", 20, 160, 90)])
        around("360 Reorient Sphere", 1, [])
        s.add("3D Copies", [p("Count", 1, 30, 8), p("Distance", 0, 300, 45), p("Angle", 0, 360, 315), p("Shrink", 0, 30, 6), p("Fade", 0, 100, 60)]) { i, v, e in
            let n = count(v, "Count")
            return copies(i, n, e) { k in
                let d = way(v("Angle"), v("Distance") * e.u * Double(k)), z = max(pow(1 - v("Shrink") / 100, Double(k)), 0.001)
                return (CGAffineTransform(translationX: d.x, y: d.y).scaledBy(x: z, y: z), 1 - v("Fade") / 100 * Double(k) / Double(n))
            }
        }
        func burst(_ id: String, _ glass: Double, _ size: Double, _ amount: Double, _ fall: Double) {
            s.add(id, [p("Progress", 0, 100, amount), p("Piece size", 10, 500, size), p("Spread", 0, 100, 70), p("Spin", 0, 720, 180), p("Fall", 0, 100, fall), p("Seed", 0, 100, 3)]) { i, v, e in
                guard v("Progress") > 0.05 else { return i }
                let cell = max(v("Piece size") * e.u, 2)
                return bend(i, "miloShatter", e, grow: cell * 2, near: cell * 4, [cell, v("Progress") / 100, v("Spread") / 100, rad(v("Spin")), v("Seed").rounded(), glass, v("Fall") / 100])
            }
        }
        burst("3D Scatter", 0, 90, 40, 0)
        burst("3D Fracture", 1, 170, 40, 30)
        return s.list
    }

    // MARK: Light

    private static func lights() -> [EffectSpec] {
        var s = Shelf("Light")
        /// The bright parts of a picture, in one tint.
        func bright(_ i: CIImage, _ cut: Double, _ tone: CIVector = CIVector(x: 1, y: 1, z: 1)) -> CIImage {
            i.applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: tone.x, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: tone.y, z: 0, w: 0), "inputBVector": CIVector(x: 0, y: 0, z: tone.z, w: 0),
                                                           "inputBiasVector": CIVector(x: -cut * tone.x, y: -cut * tone.y, z: -cut * tone.z, w: 0)]).applyingFilter("CIColorClamp")
        }
        s.add("Glow", [p("Strength", 0, 300, 130), p("Radius", 0, 300, 50)], c("Color", 30, 60, 100)) { i, v, e in
            let halo = blur(paint(i, rgb(v, "Color")), v("Radius") * e.u), k = v("Strength") / 100
            return i.composited(over: k > 1 ? fade(halo, k - 1).composited(over: fade(halo, 1)) : fade(halo, k))
        }
        s.add("Inner Glow", [p("Strength", 0, 100, 90), p("Radius", 0, 300, 45)], c("Color", 30, 60, 100)) { i, v, e in
            let r = room(i, e), R = v("Radius") * e.u
            let out = plain(lit(v, "Color"), r.insetBy(dx: -R * 3 - 4, dy: -R * 3 - 4)).applyingFilter("CISourceOutCompositing", parameters: [kCIInputBackgroundImageKey: i])
            return atop(blur(out, R), i, v("Strength") / 100)
        }
        s.add("Soft Glow", [p("Strength", 0, 100, 65), p("Radius", 0, 200, 35)]) { i, v, e in
            atop(screen(blur(i.clampedToExtent(), v("Radius") * e.u).cropped(to: room(i, e)), i), i, v("Strength") / 100)
        }
        s.add("Light Glow", [p("Strength", 0, 300, 140), p("Radius", 0, 300, 70), p("Threshold", 0, 100, 30)]) { i, v, e in light(blur(bright(i, linear(v("Threshold") / 100)), v("Radius") * e.u), over: i, v("Strength") / 100) }
        s.add("Dark Glow", [p("Strength", 0, 100, 80), p("Radius", 0, 300, 50)]) { i, v, e in
            let dark = blur(i.clampedToExtent(), v("Radius") * e.u).cropped(to: room(i, e)).applyingFilter("CIMultiplyBlendMode", parameters: [kCIInputBackgroundImageKey: i])
            return atop(dark, i, v("Strength") / 100)
        }
        s.add("Warm Glow", [p("Strength", 0, 300, 120), p("Radius", 0, 300, 90), p("Threshold", 0, 100, 25)], c("Color", 100, 62, 24)) { i, v, e in
            light(blur(bright(i, linear(v("Threshold") / 100), rgb(v, "Color")), v("Radius") * e.u), over: i, v("Strength") / 100)
        }
        func sweep(_ id: String, _ only: Bool, _ width: Double) {
            s.add(id, [p("Position", -20, 120, 45), p("Speed", -3, 3, 0), p("Angle", 0, 360, 20), p("Width", 5, 1000, width), p("Strength", 0, 300, 90)], only ? [p("Glow", 0, 200, 50)] : [], c("Color", 100, 100, 100)) { i, v, e in
                let r = room(i, e), d = way(v("Angle")), half = (abs(d.x) * r.width + abs(d.y) * r.height) / 2
                var at = v("Position") / 100
                if v("Speed") != 0 { let x = (at + e.time * v("Speed") + 0.2) / 1.4; at = (x - x.rounded(.down)) * 1.4 - 0.2 }
                let line = d.x * r.midX + d.y * r.midY + (at * 2 - 1) * half, k = v("Strength") / 100
                let band = shade(i, "miloBand", [d, line, v("Width") * e.u, k, lit(v, "Color"), only ? 1.0 : 0.0])
                return only ? light(blur(band, v("Glow") * e.u), over: light(band, over: i, k * 0.5), k) : band
            }
        }
        sweep("Light Sweep", false, 140)
        sweep("Glow Scan", true, 180)
        s.add("Light & Shadow", spot(40, 40), [p("Radius", 10, 2000, 520), p("Softness", 0, 100, 80), p("Darkness", 0, 100, 70), p("Strength", 0, 300, 130)], c("Color", 100, 92, 78)) { i, v, e in
            shade(i, "miloLamp", [centre(v, e), max(v("Radius") * e.u, 1), v("Softness") / 100, v("Darkness") / 100, v("Strength") / 100, lit(v, "Color")])
        }
        s.add("Long Shadow", [p("Length", 0, 1500, 300), p("Angle", 0, 360, 45), p("Fade", 0, 100, 60), p("Opacity", 0, 100, 60)], c("Color", 0, 0, 0)) { i, v, e in
            let d = v("Length") * e.u, n = min(max(d, 1), 64)
            return bend(i, "miloCast", e, out: room(i, e).insetBy(dx: -d, dy: -d).intersection(wide(e).union(room(i, e))), [way(v("Angle"), d / n), n, v("Fade") / 100, lit(v, "Color", v("Opacity") / 100)])
        }
        s.add("Radial Shadow", [p("Length", 0, 300, 90), p("Fade", 0, 100, 70), p("Opacity", 0, 100, 60)], spot(50, 20), c("Color", 0, 0, 0)) { i, v, e in
            bend(i, "miloCastRound", e, out: wide(e).union(room(i, e)), [centre(v, e), v("Length") / 100, v("Fade") / 100, lit(v, "Color", v("Opacity") / 100)])
        }
        func trail(_ id: String, _ params: [ParamSpec], _ light: Double, _ cut: Double, _ f: @escaping (Values, Env) -> (centre: CIVector, turn: Double, grow: Double, slide: CIVector, side: Double)) {
            s.add(id, params, [p("Strength", 0, 1000, light), p("Threshold", 0, 100, cut)]) { i, v, e in
                let t = f(v, e)
                return bend(i, "miloTrail", e, out: e.frame.union(room(i, e)), [t.centre, t.turn, t.grow, t.slide, t.side, 0.0, max(linear(v("Threshold") / 100), 0.001), v("Strength") / 100])
            }
        }
        let still = CIVector(x: 0, y: 0)
        trail("Rays", [p("Length", 0, 100, 60)] + spot(50, 50), 400, 35) { v, e in (centre(v, e), 0, -v("Length") / 100, still, 0) }
        trail("Linear Streaks", [p("Length", 0, 1500, 500), p("Angle", 0, 360, 0)], 400, 45) { v, e in (still, 0, 0, way(v("Angle"), v("Length") * e.u), 0.5) }
        trail("Spin Streaks", [p("Turn", 0, 180, 40)] + spot, 300, 45) { v, e in (centre(v, e), rad(v("Turn")), 0, still, 0.5) }
        trail("Zoom Streaks", [p("Length", 0, 200, 70)] + spot, 300, 45) { v, e in (centre(v, e), 0, v("Length") / 100, still, 0.5) }
        func beams(_ id: String, _ random: Double, _ params: [ParamSpec], _ count: Double, _ width: Double, _ inner: Double, _ opacity: Double, _ r: Double, _ g: Double, _ b: Double) {
            s.add(id, [p("Count", 2, 200, count), p("Width", 1, 100, width), p("Inner radius", 0, 1000, inner), p("Opacity", 0, 100, opacity)], params, spot, c("Color", r, g, b)) { i, v, e in
                let at = centre(v, e), far = hypot(e.frame.width, e.frame.height) * 0.75
                return made("miloBeams", e.frame, [at, v("Count").rounded(), v("Width") / 100, v("Inner radius") * e.u, far, random > 0.5 ? 0.0 : e.time * v("Spin") / 360, random, random > 0.5 ? step(v, e) : 0.0, lit(v, "Color", v("Opacity") / 100)]).composited(over: i)
            }
        }
        beams("Radial Rays", 0, [p("Spin", -180, 180, 10)], 16, 45, 40, 45, 100, 90, 60)
        beams("Spike Lines", 1, [p("Rate", 0, 30, 10)], 90, 60, 330, 100, 100, 100, 100)
        s.add("Lens Flare", [p("Size", 10, 500, 100), p("Strength", 0, 300, 100)], spot(30, 28), c("Color", 100, 78, 48)) { i, v, e in
            light(made("miloFlare", e.frame, [centre(v, e), max(v("Size") / 100 * short(e) * 0.45, 1), v("Strength") / 100, lit(v, "Color"), e.time]), over: i)
        }
        func bolt(_ id: String, _ width: Double, _ jag: Double, _ scale: Double, _ speed: Double, _ count: Double, _ color: (Double, Double, Double)) {
            s.add(id, [p("Start X", 0, 100, 12), p("Start Y", 0, 100, 30), p("End X", 0, 100, 88), p("End Y", 0, 100, 68), p("Width", 1, 100, width), p("Jaggedness", 0, 400, jag), p("Branches", 1, 4, count), p("Speed", 0, 20, speed), p("Evolution", -50, 50, 0)], c("Color", color.0, color.1, color.2)) { i, v, e in
                light(made("miloBolt", e.frame, [centre(v, e, "Start X", "Start Y"), centre(v, e, "End X", "End Y"), max(v("Width") * e.u, 0.2), v("Jaggedness") * e.u, scale * e.u, e.time * v("Speed") + v("Evolution"), v("Branches").rounded(), lit(v, "Color")]), over: i)
            }
        }
        bolt("Lightning", 5, 190, 130, 5, 3, (45, 62, 100))
        bolt("Energy Beam", 20, 22, 200, 4, 1, (20, 90, 100))
        s.add("Electric Edges", [p("Strength", 0, 500, 260), p("Spread", 0, 200, 26), p("Detail", 5, 500, 70), p("Line", 1, 20, 3), p("Speed", 0, 20, 3)], c("Color", 30, 55, 100)) { i, v, e in
            let k = v("Spread") * e.u
            return bend(i, "miloSpark", e, grow: k, near: k + v("Line") * e.u * 2, [max(v("Detail") * e.u, 1), k, max(v("Line") * e.u, 0.5), v("Strength") / 100, e.time * v("Speed"), lit(v, "Color")])
        }
        s.add("Iridescence", [p("Strength", 0, 100, 75), p("Scale", 10, 1000, 220), p("Speed", -5, 5, 0.3)]) { i, v, e in
            shade(i, "miloFilm", [max(v("Scale") * e.u, 1), e.time * v("Speed"), v("Strength") / 100])
        }
        func relief(_ id: String, _ alpha: Double, _ k: Double, _ shine: Double, _ soft: Double) {
            s.add(id, [p("Strength", 0, 300, k), p("Angle", 0, 360, 225), p(alpha > 0.5 ? "Width" : "Softness", 1, 100, soft), p("Shine", 0, 200, shine)], c("Light color", 100, 100, 100), c("Shadow color", 0, 0, 0)) { i, v, e in
                let w = max(v(alpha > 0.5 ? "Width" : "Softness") * e.u, 0.5), map = blur(i, w * 0.6)
                return bend(i, "miloRelief", e, and: map, [way(v("Angle")), max(w * 0.5, 1), v("Strength") / 100 * (alpha > 0.5 ? 1.6 : 2.5), v("Shine") / 100, lit(v, "Light color"), lit(v, "Shadow color"), alpha])
            }
        }
        relief("Bump Map", 0, 120, 60, 6)
        relief("Smooth Bevel", 1, 100, 40, 26)
        return s.list
    }

    // MARK: Color

    private static func colors() -> [EffectSpec] {
        var s = Shelf("Color")
        s.add("Brightness / Contrast", [p("Brightness", -100, 100, 10), p("Contrast", -100, 100, 30)]) { i, v, _ in
            eyes(i) { $0.applyingFilter("CIColorControls", parameters: ["inputBrightness": v("Brightness") / 200, "inputContrast": 1 + v("Contrast") / 100]) }
        }
        s.add("Exposure / Gamma", [p("Exposure", -5, 5, 0.5), p("Offset", -50, 50, 0), p("Gamma", 10, 400, 110)]) { i, v, _ in
            let lift = v("Offset") / 100, lifted = i.applyingFilter("CIExposureAdjust", parameters: ["inputEV": v("Exposure")])
            return shade(lifted, "miloLevels", [-lift, 1 - lift, v("Gamma") / 100, CIVector(x: 0, y: 1)])
        }
        s.add("Levels", [p("Black in", 0, 100, 10), p("White in", 0, 100, 85), p("Gamma", 10, 400, 100), p("Black out", 0, 100, 0), p("White out", 0, 100, 100)]) { i, v, _ in
            shade(i, "miloLevels", [v("Black in") / 100, v("White in") / 100, v("Gamma") / 100, CIVector(x: v("Black out") / 100, y: v("White out") / 100)])
        }
        s.add("Saturation / Vibrance", [p("Saturation", -100, 100, 30), p("Vibrance", -100, 100, 40)]) { i, v, _ in
            eyes(i) { $0.applyingFilter("CIVibrance", parameters: ["inputAmount": v("Vibrance") / 100]).applyingFilter("CIColorControls", parameters: ["inputSaturation": 1 + v("Saturation") / 100]) }
        }
        s.add("Color Temperature", [p("Temperature", -100, 100, 35), p("Tint", -100, 100, 0)]) { i, v, _ in
            i.applyingFilter("CITemperatureAndTint", parameters: ["inputNeutral": CIVector(x: 6500 + v("Temperature") * 35, y: v("Tint")), "inputTargetNeutral": CIVector(x: 6500, y: 0)])
        }
        s.add("Highlights and Shadows", [p("Highlights", 0, 100, 40), p("Shadows", -100, 100, 70), p("Radius", 0, 100, 10)]) { i, v, e in
            i.applyingFilter("CIHighlightShadowAdjust", parameters: ["inputHighlightAmount": 1 - v("Highlights") / 100 * 0.7, "inputShadowAmount": v("Shadows") / 100, "inputRadius": v("Radius") * e.u]).cropped(to: i.extent)
        }
        s.add("Hue & Saturation", [p("Hue", -180, 180, 40), p("Saturation", -100, 100, 10), p("Lightness", -100, 100, 0)]) { i, v, _ in
            shade(i, "miloHues", [0.0, 0.5, v("Hue") / 360, 1 + v("Saturation") / 100, v("Lightness") / 100])
        }
        s.add("HSL", [pick("Colors", ["Red", "Orange", "Yellow", "Green", "Aqua", "Blue", "Purple", "Pink"], 1), p("Reach", 5, 120, 45), p("Hue", -180, 180, 60), p("Saturation", -100, 100, 20), p("Lightness", -100, 100, 0)]) { i, v, _ in
            let hues: [Double] = [0, 30, 58, 120, 180, 220, 275, 320]
            return shade(i, "miloHues", [hues[min(max(Int(v("Colors").rounded()), 0), 7)] / 360, v("Reach") / 360, v("Hue") / 360, 1 + v("Saturation") / 100, v("Lightness") / 100])
        }
        s.add("Color Balance", sliders("Shadows", -100, 100, -10, 5, 35), sliders("Midtones", -100, 100, 10, 0, -10), sliders("Highlights", -100, 100, 30, 5, -25)) { i, v, _ in
            shade(i, "miloBalance", [three(v, "Shadows", 0.004), three(v, "Midtones", 0.004), three(v, "Highlights", 0.004)])
        }
        s.add("Color Tune", sliders("Lift", -100, 100, 0, 4, 14), sliders("Gamma", 10, 300, 110, 100, 95), sliders("Gain", 0, 300, 115, 100, 88)) { i, v, _ in
            shade(i, "miloTune", [three(v, "Lift", 0.005), three(v, "Gamma", 0.01), three(v, "Gain", 0.01)])
        }
        s.add("Colorize", [p("Hue", 0, 360, 210), p("Saturation", 0, 100, 60), p("Lightness", -100, 100, 0), p("Amount", 0, 100, 100)]) { i, v, _ in
            mix(i, shade(i, "miloColorize", [v("Hue") / 360, v("Saturation") / 100, v("Lightness") / 100]), v("Amount") / 100)
        }
        s.add("Sepia", [p("Amount", 0, 100, 90)]) { i, v, _ in i.applyingFilter("CISepiaTone", parameters: ["inputIntensity": v("Amount") / 100]) }
        s.add("Tint", c("Black to", 6, 10, 30), c("White to", 100, 88, 62), [p("Amount", 0, 100, 80)]) { i, v, _ in
            let a = seen(v, "Black to"), b = seen(v, "White to"), m = CIVector(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2, z: (a.z + b.z) / 2, w: 1)
            return mix(i, shade(i, "miloMap", [a, m, b, 0.5]), v("Amount") / 100)
        }
        s.add("Gradient Map", c("Dark", 8, 5, 32), c("Middle", 88, 22, 42), c("Light", 100, 90, 55), [p("Middle at", 1, 99, 50), p("Amount", 0, 100, 100)]) { i, v, _ in
            mix(i, shade(i, "miloMap", [seen(v, "Dark"), seen(v, "Middle"), seen(v, "Light"), v("Middle at") / 100]), v("Amount") / 100)
        }
        s.add("Hot Color", [p("Shift", 0, 100, 0), p("Speed", -5, 5, 0), p("Amount", 0, 100, 100)]) { i, v, e in
            let t = v("Shift") / 100 + e.time * v("Speed"), stops: [(Double, Double, Double)] = [(0.02, 0, 0.08), (0.55, 0, 0.2), (1, 0.3, 0), (1, 0.8, 0.1), (1, 1, 0.92)]
            return mix(i, shade(i, "miloRamp", stops.map { CIVector(x: $0.0, y: $0.1, z: $0.2, w: 1) as Any } + [t - t.rounded(.down)]), v("Amount") / 100)
        }
        s.add("Spectral Map", [p("Shift", 0, 360, 200), p("Spread", 10, 500, 100), p("Saturation", 0, 100, 80), p("Speed", -5, 5, 0), p("Amount", 0, 100, 100)]) { i, v, e in
            mix(i, shade(i, "miloSpectrum", [v("Shift") / 360 + e.time * v("Speed"), v("Spread") / 100, v("Saturation") / 100]), v("Amount") / 100)
        }
        s.add("Palette Map", c("Color 1", 10, 10, 18), c("Color 2", 22, 36, 62), c("Color 3", 90, 40, 32), c("Color 4", 95, 72, 40), c("Color 5", 98, 94, 86), [p("Softness", 0, 100, 0)]) { i, v, _ in
            shade(i, "miloPalette", (1...5).map { seen(v, "Color \($0)") as Any } + [v("Softness") / 100])
        }
        s.add("3 Tones", c("Dark", 8, 10, 24), c("Middle", 30, 48, 100), c("Light", 96, 96, 92), [p("Dark until", 0, 100, 33), p("Light from", 0, 100, 66), p("Softness", 0, 100, 2)]) { i, v, _ in
            shade(i, "miloTones", [seen(v, "Dark"), seen(v, "Middle"), seen(v, "Light"), v("Dark until") / 100, v("Light from") / 100, v("Softness") / 200])
        }
        s.add("Threshold", [p("Level", 0, 100, 50), p("Softness", 0, 100, 1)], c("Dark", 0, 0, 0), c("Light", 100, 100, 100)) { i, v, _ in
            shade(i, "miloThreshold", [v("Level") / 100, v("Softness") / 200, seen(v, "Dark"), seen(v, "Light")])
        }
        s.add("Posterize", [p("Levels", 2, 30, 4)]) { i, v, _ in eyes(i) { $0.applyingFilter("CIColorPosterize", parameters: ["inputLevels": max(v("Levels").rounded(), 2)]) } }
        s.add("Spot Color", c("Keep", 90, 20, 20), [p("Tolerance", 0, 100, 12), p("Softness", 0, 100, 12), p("Rest", 0, 100, 0)]) { i, v, _ in
            shade(i, "miloSpot", [seen(v, "Keep"), v("Tolerance") / 100, v("Softness") / 100, v("Rest") / 100])
        }
        s.add("Replace Color", c("From", 90, 20, 20), c("To", 20, 55, 100), [p("Tolerance", 0, 100, 18), p("Softness", 0, 100, 12)]) { i, v, _ in
            shade(i, "miloReplace", [seen(v, "From"), seen(v, "To"), v("Tolerance") / 100, v("Softness") / 100])
        }
        let parts = ["Brightness", "Darkness", "None", "Full"]
        s.add("Channel Remap (RGB)", [pick("Red from", ["Red", "Green", "Blue"] + parts, 2), pick("Green from", ["Red", "Green", "Blue"] + parts, 1), pick("Blue from", ["Red", "Green", "Blue"] + parts, 0)]) { i, v, _ in
            shade(i, "miloRemap", [v("Red from"), v("Green from"), v("Blue from"), 0.0])
        }
        s.add("Channel Remap (HSV)", [pick("Hue from", ["Hue", "Saturation", "Value"] + parts, 2), pick("Saturation from", ["Hue", "Saturation", "Value"] + parts, 1), pick("Value from", ["Hue", "Saturation", "Value"] + parts, 2)]) { i, v, _ in
            shade(i, "miloRemap", [v("Hue from"), v("Saturation from"), v("Value from"), 1.0])
        }
        s.add("Channel Mixer", sliders("Red out", -200, 200, 70, 40, 0), sliders("Green out", -200, 200, 0, 100, 0), sliders("Blue out", -200, 200, 30, 0, 90)) { i, v, _ in
            shade(i, "miloMixer", [three(v, "Red out", 0.01), three(v, "Green out", 0.01), three(v, "Blue out", 0.01)])
        }
        s.add("Difference", c("Color", 100, 60, 20), [p("Amount", 0, 100, 100)]) { i, v, e in
            let other = plain(lit(v, "Color"), room(i, e))
            return mix(i, eyes(inside(other, i)) { _ in
                inside(other, i).applyingFilter("CILinearToSRGBToneCurve").applyingFilter("CIDifferenceBlendMode", parameters: [kCIInputBackgroundImageKey: i.applyingFilter("CILinearToSRGBToneCurve")])
            }, v("Amount") / 100)
        }
        s.add("Retro Dither", [p("Pixel size", 1, 40, 6), p("Steps", 2, 16, 2), pick("Colors", ["Two colors", "Own colors"])], c("Dark", 6, 9, 20), c("Light", 78, 92, 100)) { i, v, e in
            let size = max(v("Pixel size") * e.u, 1), square = i.applyingFilter("CIPixellate", parameters: ["inputCenter": CIVector(x: 0, y: 0), "inputScale": size]).cropped(to: i.extent)
            return shade(square, "miloDither", [size, v("Steps").rounded(), seen(v, "Dark"), seen(v, "Light"), v("Colors")])
        }
        s.add("Gradient Overlay", c("Color A", 20, 45, 100), c("Color B", 100, 35, 65), [pick("Shape", ["Straight", "Round"]), p("Angle", 0, 360, 45), p("Size", 10, 300, 100), p("Opacity", 0, 100, 75)], spot) { i, v, e in
            let r = room(i, e), at = centre(v, e), d = way(v("Angle")), a = lit(v, "Color A"), b = lit(v, "Color B"), space = CGColorSpace(name: CGColorSpace.linearSRGB)!
            let from = CIColor(red: a.x, green: a.y, blue: a.z, colorSpace: space) ?? .white, to = CIColor(red: b.x, green: b.y, blue: b.z, colorSpace: space) ?? .black, half = (abs(d.x) * r.width + abs(d.y) * r.height) / 2 * v("Size") / 100
            let g: CIImage?
            if v("Shape") > 0.5 {
                g = CIFilter(name: "CIRadialGradient", parameters: ["inputCenter": at, "inputRadius0": 0, "inputRadius1": max(half, 1), "inputColor0": from, "inputColor1": to])?.outputImage
            } else {
                g = CIFilter(name: "CILinearGradient", parameters: ["inputPoint0": CIVector(x: at.x - d.x * half, y: at.y - d.y * half), "inputPoint1": CIVector(x: at.x + d.x * half, y: at.y + d.y * half), "inputColor0": from, "inputColor1": to])?.outputImage
            }
            return atop((g ?? .empty()).cropped(to: r), i, v("Opacity") / 100)
        }
        func corners(_ id: String, _ speed: [ParamSpec], _ opacity: Double, _ tones: [(Double, Double, Double)]) {
            s.add(id, zip(["Top left", "Top right", "Bottom left", "Bottom right"], tones).flatMap { c($0, $1.0, $1.1, $1.2) }, speed, [p("Opacity", 0, 100, opacity)]) { i, v, e in
                let r = room(i, e)
                return atop(made("miloCorners", r, [box(r), lit(v, "Top left"), lit(v, "Top right"), lit(v, "Bottom left"), lit(v, "Bottom right"), speed.isEmpty ? 0.0 : 0.01 + e.time * v("Speed")]), i, v("Opacity") / 100)
            }
        }
        corners("Four-color Gradient", [], 80, [(100, 80, 20), (100, 25, 40), (20, 75, 100), (35, 25, 90)])
        corners("Gradient Flow", [p("Speed", 0, 10, 1.5)], 85, [(20, 45, 100), (10, 85, 90), (95, 40, 60), (100, 75, 35)])
        return s.list
    }

    // MARK: Blur

    private static func blurs() -> [EffectSpec] {
        var s = Shelf("Blur")
        s.add("Box Blur", [p("Radius", 0, 150, 24)]) { i, v, e in v("Radius") * e.u < 0.5 ? i : i.applyingFilter("CIBoxBlur", parameters: ["inputRadius": v("Radius") * e.u * 2]) }
        s.add("Precise Box Blur", [p("Width", 0, 300, 60), p("Height", 0, 300, 0)]) { i, v, e in
            let w = v("Width") * e.u, h = v("Height") * e.u
            let across = w < 0.5 ? i : i.applyingFilter("CIMotionBlur", parameters: ["inputRadius": w / 2, "inputAngle": 0])
            return h < 0.5 ? across : across.applyingFilter("CIMotionBlur", parameters: ["inputRadius": h / 2, "inputAngle": Double.pi / 2])
        }
        s.add("Lens Blur", [p("Radius", 0, 100, 18), p("Ring", 0, 100, 40), p("Softness", 0, 100, 30)]) { i, v, e in
            v("Radius") * e.u < 0.5 ? i : i.applyingFilter("CIBokehBlur", parameters: ["inputRadius": v("Radius") * e.u, "inputRingAmount": v("Ring") / 100, "inputRingSize": 0.1, "inputSoftness": v("Softness") / 50])
        }
        s.add("Inner Blur", [p("Radius", 0, 150, 24)]) { i, v, e in inside(blur(i.clampedToExtent(), v("Radius") * e.u), i).cropped(to: i.extent) }
        s.add("Mask Blur", [p("Radius", 0, 150, 30), p("Clear area", 0, 1000, 220), p("Softness", 0, 1000, 260)], spot, [pick("Blur", ["Outside", "Inside"])]) { i, v, e in
            let at = centre(v, e), from = v("Clear area") * e.u, g = CIFilter.radialGradient()
            g.center = CGPoint(x: at.x, y: at.y)
            g.radius0 = Float(from)
            g.radius1 = Float(from + max(v("Softness") * e.u, 1))
            g.color0 = v("Blur") > 0.5 ? .white : .black
            g.color1 = v("Blur") > 0.5 ? .black : .white
            return blur(i, v("Radius") * e.u).applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: i, kCIInputMaskImageKey: g.outputImage!])
        }
        s.add("Unsharp Mask", [p("Amount", 0, 500, 150), p("Radius", 0, 60, 12)]) { i, v, e in
            i.applyingFilter("CIUnsharpMask", parameters: ["inputRadius": max(v("Radius") * e.u, 0.3), "inputIntensity": v("Amount") / 100]).cropped(to: i.extent)
        }
        s.add("Denoise", [p("Strength", 1, 8, 4), p("Sharpness", 0, 200, 40)]) { i, v, e in
            let calm = (0..<count(v, "Strength", 8)).reduce(i) { a, _ in a.applyingFilter("CIMedianFilter") }
            return calm.applyingFilter("CINoiseReduction", parameters: ["inputNoiseLevel": 0.02 * v("Strength") / 4, "inputSharpness": v("Sharpness") / 100]).cropped(to: i.extent)
        }
        func trail(_ id: String, _ params: [ParamSpec]..., draw f: @escaping (Values, Env) -> (centre: CIVector, turn: Double, grow: Double, slide: CIVector, side: Double, split: Double)) {
            s.add(id, params.flatMap { $0 }) { i, v, e in
                let t = f(v, e)
                return bend(i, "miloTrail", e, out: wide(e).intersection(room(i, e).insetBy(dx: -e.frame.width, dy: -e.frame.height)).union(room(i, e)), [t.centre, t.turn, t.grow, t.slide, t.side, t.split, 0.0, 1.0])
            }
        }
        let still = CIVector(x: 0, y: 0)
        trail("Spin Blur", [p("Angle", 0, 180, 24)], spot) { v, e in (centre(v, e), rad(v("Angle")), 0, still, 0.5, 0) }
        trail("Vortex Blur", [p("Angle", 0, 180, 30), p("Zoom", 0, 100, 30)], spot) { v, e in (centre(v, e), rad(v("Angle")), v("Zoom") / 100, still, 0.5, 0) }
        trail("Chromatic Zoom Blur", [p("Amount", 0, 100, 28), p("Color split", 0, 100, 60)], spot) { v, e in (centre(v, e), 0, v("Amount") / 100, still, 0.5, v("Color split") / 100) }
        trail("Smear", [p("Length", 0, 1000, 220), p("Angle", 0, 360, 0)]) { v, e in (still, 0, 0, way(v("Angle"), -v("Length") * e.u), 0, 0) }
        s.add("Warp Blur", [p("Length", 0, 400, 90), p("Scale", 20, 1000, 260), p("Speed", 0, 5, 0.2)]) { i, v, e in
            let d = v("Length") * e.u
            return bend(i, "miloStir", e, grow: d, near: d, [max(v("Scale") * e.u, 1), d, e.time * v("Speed")])
        }
        s.add("Streak Strips", [p("Strip size", 1, 300, 26), p("Length", 0, 100, 80), pick("Way", ["Across", "Down"]), p("Seed", 0, 100, 5)]) { i, v, e in
            bend(i, "miloStrips", e, [box(room(i, e)), max(v("Strip size") * e.u, 1), v("Length") / 100, v("Seed").rounded(), v("Way")])
        }
        return s.list
    }

    // MARK: Distort

    private static func bends() -> [EffectSpec] {
        var s = Shelf("Distort")
        s.add("Bend", [p("Angle", -360, 360, 90), p("Axis", 0, 360, 0)]) { i, v, e in
            let r = room(i, e)
            return bend(i, "miloBend", e, out: r.insetBy(dx: -r.width / 2, dy: -r.width / 2 - r.height / 2), [box(r), rad(v("Angle")), -rad(v("Axis"))])
        }
        s.add("Flag Wave", [p("Height", 0, 200, 34), p("Length", 50, 2000, 460), p("Speed", 0, 20, 5), p("Shading", 0, 100, 35)]) { i, v, e in
            let a = v("Height") * e.u
            return bend(i, "miloFlag", e, grow: a, [box(room(i, e)), a, max(v("Length") * e.u, 1), e.time * v("Speed"), v("Shading") / 100])
        }
        s.add("Circular Ripple", [p("Height", 0, 150, 22), p("Length", 10, 600, 110), p("Speed", -30, 30, 6), p("Reach", 50, 5000, 900)], spot) { i, v, e in
            let a = v("Height") * e.u
            return bend(i, "miloRipple", e, grow: a, [centre(v, e), max(v("Length") * e.u, 1), a, e.time * v("Speed"), max(v("Reach") * e.u, 1)])
        }
        s.add("Ripple", [p("Progress", 0, 100, 45), p("Width", 10, 600, 160), p("Strength", -400, 400, 130)], spot) { i, v, e in
            bend(i, "miloShock", e, [centre(v, e), v("Progress") / 100 * hypot(e.frame.width, e.frame.height) / 2, max(v("Width") * e.u, 1), v("Strength") * e.u])
        }
        func pinch(_ id: String, _ held: Bool, _ k: Double) {
            s.add(id, [p("Strength", -100, 100, k), p("Radius", 10, 1500, 480)], spot) { i, v, e in
                let out = bend(i, "miloBulge", e, out: room(i, e).union(e.frame), [centre(v, e), max(v("Radius") * e.u, 1), v("Strength") / 100 * 1.5])
                return held ? inside(out, i) : out
            }
        }
        pinch("Pinch/Bulge", false, 60)
        pinch("Inner Pinch/Bulge", true, -45)
        s.add("Magnify", [p("Zoom", 100, 800, 200), p("Radius", 10, 1000, 260), p("Border", 0, 60, 10)], spot, c("Border color", 100, 100, 100)) { i, v, e in
            let at = centre(v, e), R = v("Radius") * e.u, k = v("Zoom") / 100, w = v("Border") * e.u
            func disc(_ r: Double) -> CIImage {
                let g = CIFilter.radialGradient()
                g.center = CGPoint(x: at.x, y: at.y)
                g.radius0 = Float(max(r - 1, 0))
                g.radius1 = Float(r)
                g.color0 = .white
                g.color1 = .clear
                return g.outputImage!.cropped(to: CGRect(x: at.x - r, y: at.y - r, width: r * 2, height: r * 2))
            }
            let big = i.transformed(by: CGAffineTransform(translationX: at.x, y: at.y).scaledBy(x: k, y: k).translatedBy(x: -at.x, y: -at.y))
            let ring = w > 0.3 ? inside(plain(lit(v, "Border color"), disc(R + w).extent), disc(R + w)) : .empty()
            return inside(big, disc(R)).composited(over: ring).composited(over: i)
        }
        s.add("Fractal Warp", [p("Amount", 0, 100, 30), p("Scale", 20, 1500, 320), p("Speed", 0, 5, 0.4)]) { i, v, e in
            let k = v("Scale") * e.u
            return bend(i, "miloFractal", e, grow: k * v("Amount") / 100 * 1.2, [max(k, 1), v("Amount") / 100, e.time * v("Speed")])
        }
        func rough(_ id: String, _ amount: Double, _ size: Double, _ depth: Double, _ speed: Double) {
            s.add(id, [p("Amount", 0, 500, amount), p("Size", 5, 1000, size), p("Detail", 1, 6, depth), p("Speed", 0, 10, speed), p("Evolution", -50, 50, 0), pick("Way", ["Both", "Across", "Down"])]) { i, v, e in
                let a = v("Amount") * e.u
                return bend(i, "miloTurb", e, grow: a, near: a, [max(v("Size") * e.u, 1), a, e.time * v("Speed") + v("Evolution"), v("Detail").rounded(), v("Way")])
            }
        }
        rough("Turbulent Displace", 130, 240, 3, 0.5)
        rough("Noise Displace", 60, 26, 2, 4)
        func map(_ id: String, _ round: Double) {
            s.add(id, [p("Amount", -500, 500, 130), p("Angle", 0, 360, 0), p("Map softness", 0, 100, 14)].filter { round < 0.5 || $0.key != "Angle" }) { i, v, e in
                bend(i, "miloSelf", e, grow: abs(v("Amount")) * e.u, and: blur(i, v("Map softness") * e.u), [way(round < 0.5 ? v("Angle") : 0), v("Amount") * e.u, round])
            }
        }
        map("Displacement Map", 0)
        map("Polar Displacement Map", 1)
        s.add("Polar Coordinates", [pick("Way", ["Flat to round", "Round to flat"]), p("Amount", 0, 100, 100)]) { i, v, e in
            bend(i, "miloPolar", e, [box(room(i, e)), v("Way"), v("Amount") / 100])
        }
        s.add("Squeeze", [p("Amount", -100, 90, 45), pick("Way", ["Sides", "Top and bottom"])]) { i, v, e in
            let r = room(i, e), k = v("Amount") / 100
            return bend(i, "miloSqueeze", e, out: r.insetBy(dx: k < 0 ? r.width * k / 2 : 0, dy: k < 0 ? r.height * k / 2 : 0), [box(r), k, v("Way")])
        }
        s.add("Stretch Axis", [p("Stretch", 1, 500, 160), p("Angle", 0, 360, 30)], spot) { i, v, e in
            let at = centre(v, e), a = -rad(v("Angle"))
            return i.transformed(by: CGAffineTransform(translationX: at.x, y: at.y).rotated(by: a).scaledBy(x: max(v("Stretch") / 100, 0.01), y: 1).rotated(by: -a).translatedBy(x: -at.x, y: -at.y))
        }
        s.add("Stretch Segment", [p("Start", 0, 100, 45), p("End", 0, 100, 55), p("Stretch", 0, 2000, 260), p("Angle", 0, 360, 0)]) { i, v, e in
            let r = room(i, e), d = way(v("Angle")), half = (abs(d.x) * r.width + abs(d.y) * r.height) / 2, mid = d.x * r.midX + d.y * r.midY, more = v("Stretch") * e.u
            let a = mid + (min(v("Start"), v("End")) / 50 - 1) * half, b = mid + (max(v("Start"), v("End")) / 50 - 1) * half
            return bend(i, "miloSegment", e, grow: more / 2, [d, a, max(b, a + 0.5), more])
        }
        func glass(_ id: String, _ kind: Double?, _ size: Double, _ amount: Double) {
            s.add(id, kind == nil ? [pick("Pattern", ["Ribs", "Blocks", "Drops", "Frost"])] : [], [p("Size", 4, 500, size), p("Amount", 0, 400, amount), p("Angle", 0, 360, 0)].filter { kind != 3 || $0.key == "Amount" }) { i, v, e in
                let a = v("Amount") * e.u
                return bend(i, "miloGlass", e, near: a * 1.5, [max((kind == 3 ? 60 : v("Size")) * e.u, 2), a, kind ?? v("Pattern"), kind == 3 ? 0.0 : -rad(v("Angle"))])
            }
        }
        glass("Glass", nil, 70, 130)
        glass("Mosaic Glass", 2, 110, 110)
        glass("Diffusion", 3, 60, 34)
        s.add("Liquid Glass", [p("Width", 20, 2000, 620), p("Height", 20, 2000, 380), p("Corner", 0, 500, 120), p("Edge", 5, 300, 90), p("Bend", 0, 500, 190), p("Shine", 0, 200, 70), p("Tint amount", 0, 100, 8)], spot, c("Tint", 100, 100, 100)) { i, v, e in
            let w = v("Width") / 2 * e.u, h = v("Height") / 2 * e.u, r = min(v("Corner") * e.u, min(w, h))
            return bend(i, "miloLiquid", e, [centre(v, e), CIVector(x: w, y: h), r, max(v("Edge") * e.u, 1), v("Bend") * e.u, v("Shine") / 100, lit(v, "Tint", v("Tint amount") / 100)])
        }
        s.add("Corner Pin", [p("Top left X", -100, 100, 12), p("Top left Y", -100, 100, 10), p("Top right X", -100, 100, -4), p("Top right Y", -100, 100, 0),
                             p("Bottom left X", -100, 100, 0), p("Bottom left Y", -100, 100, 0), p("Bottom right X", -100, 100, -14), p("Bottom right Y", -100, 100, -12)]) { i, v, e in
            let r = room(i, e)
            func at(_ n: String, _ x: Double, _ y: Double) -> CIVector { CIVector(x: x + v(n + " X") / 100 * r.width, y: y - v(n + " Y") / 100 * r.height) }
            return i.cropped(to: r).applyingFilter("CIPerspectiveTransform", parameters: ["inputTopLeft": at("Top left", r.minX, r.maxY), "inputTopRight": at("Top right", r.maxX, r.maxY),
                                                                                         "inputBottomLeft": at("Bottom left", r.minX, r.minY), "inputBottomRight": at("Bottom right", r.maxX, r.minY)])
        }
        s.add("Mosaic", [p("Width", 1, 400, 70), p("Height", 1, 400, 40)]) { i, v, e in
            let w = max(v("Width") * e.u, 1), h = max(v("Height") * e.u, 1)
            return i.transformed(by: CGAffineTransform(scaleX: 1, y: w / h)).applyingFilter("CIPixellate", parameters: ["inputCenter": CIVector(x: 0, y: 0), "inputScale": w])
                .transformed(by: CGAffineTransform(scaleX: 1, y: h / w)).cropped(to: i.extent)
        }
        s.add("Water Reflection", [p("Water line", 0, 100, 60), p("Ripple height", 0, 200, 16), p("Ripple length", 5, 400, 50), p("Speed", 0, 10, 0.8), p("Fade", 0, 100, 60)]) { i, v, e in
            let r = room(i, e), line = r.maxY - v("Water line") / 100 * r.height
            return bend(i, "miloWater", e, out: CGRect(x: r.minX, y: 2 * line - r.maxY, width: r.width, height: 2 * (r.maxY - line)).union(CGRect(x: r.minX, y: line, width: r.width, height: max(r.maxY - line, 1))),
                        [line, v("Ripple height") * e.u, max(v("Ripple length") * e.u, 1), e.time * v("Speed"), v("Fade") / 100])
        }
        s.add("Melting Screen", [p("Progress", 0, 100, 45), p("Strip size", 2, 300, 60), p("Seed", 0, 100, 2)]) { i, v, e in
            guard v("Progress") > 0.05 else { return i }
            return bend(i, "miloMelt", e, [box(room(i, e)), max(v("Strip size") * e.u, 1), v("Progress") / 100, v("Seed").rounded()])
        }
        s.add("Broken Glass", [p("Piece size", 20, 800, 220), p("Shift", 0, 200, 45), p("Crack width", 0, 30, 5), p("Seed", 0, 100, 8)]) { i, v, e in
            let d = v("Shift") * e.u
            return bend(i, "miloCracks", e, near: d, [max(v("Piece size") * e.u, 2), d, v("Crack width") * e.u, v("Seed").rounded()])
        }
        return s.list
    }

    // MARK: Glitch

    private static func glitches() -> [EffectSpec] {
        var s = Shelf("Glitch")
        s.add("Glitch RandomPattern", [p("Amount", 0, 500, 130), p("Block", 4, 300, 50), p("Split", 0, 100, 18), p("Rate", 0, 30, 10)]) { i, v, e in
            let a = (v("Amount") + v("Split")) * e.u
            return bend(i, "miloBlocks", e, grow: a, near: a, [max(v("Block") * e.u, 1), v("Amount") * e.u, v("Split") * e.u, step(v, e)])
        }
        s.add("VHS", [p("Shake", 0, 300, 100), p("Color split", 0, 60, 9), p("Noise", 0, 100, 45)]) { i, v, e in
            bend(i, "miloTape", e, [max(e.u, 0.05), v("Shake") / 100, v("Color split") * e.u, v("Noise") / 100, e.time])
        }
        s.add("VHS Distortion", [p("Shake", 0, 1000, 420), p("Color split", 0, 100, 22), p("Noise", 0, 100, 80)]) { i, v, e in
            bend(i, "miloTape", e, grow: v("Shake") * 0.1 * e.u, [max(e.u, 0.05), v("Shake") / 100, v("Color split") * e.u, v("Noise") / 100, e.time * 1.6])
        }
        s.add("Datamosh", [p("Amount", 0, 500, 180), p("Block", 4, 200, 34), p("Speed", 0, 20, 4)]) { i, v, e in
            bend(i, "miloMosh", e, [max(v("Block") * e.u, 1), v("Amount") * e.u, e.time * v("Speed")])
        }
        s.add("Sprite Corruption", [p("Amount", 0, 100, 35), p("Block", 4, 300, 64), p("Rate", 0, 30, 6), p("Seed", 0, 100, 1)]) { i, v, e in
            bend(i, "miloSprite", e, [box(room(i, e)), max(v("Block") * e.u, 1), v("Amount") / 100, step(v, e), v("Seed").rounded()])
        }
        s.add("Code Disintegration", [p("Progress", 0, 100, 50), p("Letter size", 6, 100, 24)], c("Color", 20, 100, 45)) { i, v, e in
            let cell = max(v("Letter size") * e.u, 3)
            return bend(i, "miloCode", e, out: room(i, e).insetBy(dx: 0, dy: -cell * 7).offsetBy(dx: 0, dy: -cell * 7), [cell, v("Progress") / 100, e.time, lit(v, "Color")])
        }
        s.add("Pixel Sort", [p("Length", 0, 1000, 300), p("Threshold", 0, 100, 35), p("Angle", 0, 360, 90)]) { i, v, e in
            bend(i, "miloSort", e, [way(v("Angle")), max(v("Length") * e.u, 1), v("Threshold") / 100])
        }
        s.add("Bitwise Corruption", [pick("Kind", ["Flip", "Keep", "Add", "Roll"]), p("Value", 0, 255, 90), p("Amount", 0, 100, 100)]) { i, v, _ in
            shade(i, "miloBits", [v("Value").rounded(), v("Kind"), v("Amount") / 100])
        }
        s.add("Scanlines", [p("Spacing", 2, 100, 12), p("Strength", 0, 100, 60), p("Speed", -10, 10, 1)]) { i, v, e in
            shade(i, "miloScan", [max(v("Spacing") * e.u, 2), v("Strength") / 100, e.time * v("Speed")])
        }
        s.add("Film Grain", [p("Amount", 0, 100, 30), p("Size", 1, 20, 3), p("Rate", 0, 60, 24), pick("Color", ["Grey", "Colored"])]) { i, v, e in
            shade(i, "miloGrain", [max(v("Size") * e.u, 1), v("Amount") / 100, step(v, e), v("Color")])
        }
        s.add("Static", [p("Amount", 0, 100, 60), p("Size", 1, 40, 5), p("Rate", 0, 60, 24)]) { i, v, e in
            let r = room(i, e)
            return atop(made("miloField", r, [9.0, max(v("Size") * e.u * 12, 12), step(v, e) / 24, 1.0, CIVector(x: 0.9, y: 0.9, z: 0.95, w: 1), CIVector(x: 0.01, y: 0.01, z: 0.015, w: 1)]), i, v("Amount") / 100)
        }
        return s.list
    }

    // MARK: Mattes

    private static func mattes() -> [EffectSpec] {
        var s = Shelf("Matte")
        s.add("Radial Wipe", [p("Start", 0, 100, 0), p("End", 0, 100, 70), p("Turn", 0, 360, 0), p("Softness", 0, 100, 2)], spot) { i, v, e in
            let at = centre(v, e), a = rad(v("Turn")), turned = i.transformed(by: CGAffineTransform(translationX: at.x, y: at.y).rotated(by: a).translatedBy(x: -at.x, y: -at.y))
            return shade(turned, "miloClock", [at, v("Start") / 100, v("End") / 100, v("Softness") / 200])
                .transformed(by: CGAffineTransform(translationX: at.x, y: at.y).rotated(by: -a).translatedBy(x: -at.x, y: -at.y))
        }
        s.add("Dissolve", [p("Progress", 0, 100, 45), p("Size", 5, 1000, 150), p("Softness", 0, 100, 10), p("Seed", 0, 100, 1)]) { i, v, e in
            v("Progress") < 0.05 ? i : shade(i, "miloGone", [max(v("Size") * e.u, 1), v("Progress") / 100, v("Softness") / 100, v("Seed").rounded(), 0.0])
        }
        s.add("Block Dissolve", [p("Progress", 0, 100, 40), p("Block", 2, 400, 60), p("Seed", 0, 100, 1)]) { i, v, e in
            v("Progress") < 0.05 ? i : shade(i, "miloGone", [max(v("Block") * e.u, 1), v("Progress") / 100, 0.01, v("Seed").rounded(), 1.0])
        }
        s.add("MaskLines", [p("Line width", 2, 500, 70), p("Shown", 0, 100, 60), p("Angle", 0, 360, 45)]) { i, v, e in
            shade(i, "miloBlinds", [way(v("Angle")), max(v("Line width") * e.u, 1), v("Shown") / 100])
        }
        s.add("Vaporize", [p("Progress", 0, 100, 50), p("Dust size", 2, 200, 16), p("Rise", 0, 1000, 320), p("Seed", 0, 100, 1)]) { i, v, e in
            let up = v("Rise") * e.u
            return v("Progress") < 0.05 ? i : bend(i, "miloVapour", e, grow: up, [max(v("Dust size") * e.u, 1), v("Progress") / 100, up, v("Seed").rounded()])
        }
        s.add("Break Transition", [p("Progress", 0, 100, 45), p("Pieces", 2, 40, 9), p("Seed", 0, 100, 6)]) { i, v, e in
            guard v("Progress") > 0.05 else { return i }
            let cell = max(room(i, e).width / max(v("Pieces").rounded(), 1), 2)
            return bend(i, "miloShatter", e, grow: cell, near: cell * 4, [cell, v("Progress") / 100, 0.55, 3.4, v("Seed").rounded(), 1.0, 0.9])
        }
        s.add("Crop", [p("Left", 0, 100, 12), p("Top", 0, 100, 12), p("Right", 0, 100, 12), p("Bottom", 0, 100, 12), p("Softness", 0, 200, 0)]) { i, v, e in
            let r = room(i, e), soft = v("Softness") * e.u
            let to = CGRect(x: r.minX + v("Left") / 100 * r.width, y: r.minY + v("Bottom") / 100 * r.height, width: max(r.width * (1 - (v("Left") + v("Right")) / 100), 0), height: max(r.height * (1 - (v("Top") + v("Bottom")) / 100), 0))
            guard !to.isEmpty else { return .empty() }
            return soft < 0.5 ? i.cropped(to: to) : inside(i, blur(plain(CIVector(x: 1, y: 1, z: 1, w: 1), to.insetBy(dx: min(soft, to.width / 3), dy: min(soft, to.height / 3))), soft / 2))
        }
        s.add("Feather", [p("Radius", 0, 200, 36)]) { i, v, e in
            let r = v("Radius") * e.u
            guard r > 0.5 else { return i }
            let small = paint(i, CIVector(x: 1, y: 1, z: 1, w: 0)).applyingFilter("CIMorphologyMinimum", parameters: ["inputRadius": r])
            return inside(i, blur(small, r / 2))
        }
        s.add("Matte Choker", [p("Choke", -60, 60, 12), p("Softness", 0, 60, 3)]) { i, v, e in
            let r = v("Choke") * e.u, mask = paint(i, CIVector(x: 1, y: 1, z: 1, w: 0))
            guard abs(r) > 0.5 else { return i }
            if r > 0 { return inside(i, blur(mask.applyingFilter("CIMorphologyMinimum", parameters: ["inputRadius": r]), v("Softness") * e.u)) }
            return i.composited(over: i.applyingFilter("CIMorphologyMaximum", parameters: ["inputRadius": -r]))
        }
        s.add("Matte Fringe", [p("Width", 0, 60, 10), p("Strength", 0, 100, 100)]) { i, v, e in
            let w = v("Width") * e.u
            guard w > 0.5 else { return i }
            // The rim takes its color from just inside of it.
            let core = inside(i, paint(i, CIVector(x: 1, y: 1, z: 1, w: 0)).applyingFilter("CIMorphologyMinimum", parameters: ["inputRadius": w]))
            let wide = core.applyingFilter("CIMorphologyMaximum", parameters: ["inputRadius": w * 1.5])
            return atop(core.composited(over: inside(wide, i)), i, v("Strength") / 100)
        }
        s.add("Solid Matte", c("Color", 12, 14, 20), [p("Space around", 0, 500, 60), p("Opacity", 0, 100, 100)]) { i, v, e in
            let d = v("Space around") * e.u
            return i.composited(over: fade(plain(lit(v, "Color"), room(i, e).insetBy(dx: -d, dy: -d)), v("Opacity") / 100))
        }
        s.add("Fill Behind", [p("Blur", 0, 200, 50), p("Zoom", 100, 400, 110), p("Brightness", -100, 100, -20), p("Saturation", 0, 200, 110), p("Tint amount", 0, 100, 0)], c("Tint", 20, 45, 100), [p("Picture size", 10, 100, 100)]) { i, v, e in
            let r = room(i, e), k = max(e.frame.width / max(r.width, 1), e.frame.height / max(r.height, 1)) * v("Zoom") / 100, z = v("Picture size") / 100
            guard !r.isEmpty, !i.extent.isInfinite else { return i }
            func about(_ k: Double) -> CGAffineTransform { CGAffineTransform(scaleX: k, y: k).translatedBy(x: -r.midX, y: -r.midY) }
            let big = blur(i.transformed(by: about(k)).cropped(to: e.frame).clampedToExtent(), v("Blur") * e.u).cropped(to: e.frame)
            let toned = eyes(big) { $0.applyingFilter("CIColorControls", parameters: ["inputBrightness": v("Brightness") / 200, "inputSaturation": v("Saturation") / 100]) }
            return i.transformed(by: about(z).concatenating(CGAffineTransform(translationX: r.midX, y: r.midY))).composited(over: atop(plain(lit(v, "Tint"), e.frame), toned, v("Tint amount") / 100))
        }
        s.add("Advanced Chroma Key", [p("Key hue", 0, 360, 120), p("Tolerance", 0, 100, 35), p("Softness", 0, 50, 12), p("Clean color", 0, 100, 80), p("Choke", 0, 30, 2), p("Feather", 0, 30, 1)]) { i, v, e in
            let k = hue(v("Key hue"), 1, 1), r = v("Choke") * e.u
            guard let cut = Kernels.key?.apply(extent: i.extent, arguments: [i, CIVector(x: k.red, y: k.green, z: k.blue), v("Tolerance") / 100, v("Softness") / 100]) else { return i }
            let clean = shade(cut, "miloSpill", [v("Key hue") > 180 ? 1.0 : 0.0, v("Clean color") / 100])
            guard r > 0.5 else { return clean }
            return inside(clean, blur(paint(clean, CIVector(x: 1, y: 1, z: 1, w: 0)).applyingFilter("CIMorphologyMinimum", parameters: ["inputRadius": r]), v("Feather") * e.u))
        }
        s.add("Key Spill Cleaner", [pick("Screen", ["Green", "Blue"]), p("Strength", 0, 100, 100)]) { i, v, _ in shade(i, "miloSpill", [v("Screen"), v("Strength") / 100]) }
        s.add("Difference Matte", c("Background", 100, 100, 100), [p("Tolerance", 0, 100, 30), p("Softness", 0, 100, 12)]) { i, v, _ in
            shade(i, "miloFar", [seen(v, "Background"), v("Tolerance") / 100, v("Softness") / 100])
        }
        s.add("Luma Stamper", [p("Level", 0, 100, 45), p("Softness", 0, 100, 5), pick("Keep", ["Light", "Dark"]), pick("Paint with", ["Picture", "Color"])], c("Color", 100, 33, 40)) { i, v, _ in
            let cut = shade(i, "miloStamp", [v("Level") / 100, v("Softness") / 100, v("Keep")])
            return v("Paint with") > 0.5 ? paint(cut, rgb(v, "Color")) : cut
        }
        return s.list
    }

    // MARK: Edges and drawing

    private static func edges() -> [EffectSpec] {
        var s = Shelf("Edge")
        func lines(_ i: CIImage, _ v: Values, _ e: Env, _ width: Double, _ gain: Double, _ line: CIVector, _ paper: CIVector, _ fill: Double) -> CIImage {
            bend(i, "miloEdges", e, near: width * 2, [max(width, 0.5), gain, line, paper, fill])
        }
        s.add("Find Edges", [p("Width", 1, 20, 3), p("Strength", 0, 500, 160), p("Background", 0, 100, 100)], c("Line", 0, 0, 0), c("Paper", 100, 100, 100)) { i, v, e in
            lines(i, v, e, v("Width") * e.u, v("Strength") / 100, lit(v, "Line"), lit(v, "Paper"), v("Background") / 100)
        }
        s.add("Cartoon", [p("Levels", 2, 12, 5), p("Line width", 0, 20, 4), p("Line strength", 0, 500, 200), p("Saturation", 0, 200, 130)]) { i, v, e in
            let calm = blur(i.clampedToExtent(), 3 * e.u).cropped(to: i.extent)
            let flat = eyes(calm) { $0.applyingFilter("CIColorControls", parameters: ["inputSaturation": v("Saturation") / 100]).applyingFilter("CIColorPosterize", parameters: ["inputLevels": max(v("Levels").rounded(), 2)]) }
            let black = CIVector(x: 0, y: 0, z: 0, w: 1)
            return v("Line width") < 0.1 ? inside(flat, i) : atop(lines(i, v, e, v("Line width") * e.u, v("Line strength") / 100, black, black, 0), inside(flat, i))
        }
        s.add("Cartoon Glow", [p("Line width", 1, 20, 4), p("Strength", 0, 500, 180), p("Glow", 0, 100, 18), p("Keep image", 0, 100, 45)], c("Color", 30, 85, 100)) { i, v, e in
            let drawn = lines(i, v, e, v("Line width") * e.u, v("Strength") / 100, lit(v, "Color"), CIVector(x: 0, y: 0, z: 0, w: 1), 0)
            return light(blur(drawn, v("Glow") * e.u), over: light(drawn, over: tint(i, v("Keep image") / 100)), 1.4)
        }
        s.add("Emboss", [p("Strength", 0, 500, 180), p("Angle", 0, 360, 225), p("Width", 1, 40, 5), pick("Look", ["Grey", "On picture"])]) { i, v, e in
            let w = max(v("Width") * e.u, 0.7)
            return bend(i, "miloEmboss", e, near: w, [way(v("Angle"), w), v("Strength") / 100, v("Look") > 0.5 ? 0.0 : 1.0])
        }
        func print(_ id: String, _ kind: Double, _ size: Double, _ angle: Double, _ ink: (Double, Double, Double), _ paper: (Double, Double, Double)) {
            s.add(id, [p("Size", 3, 150, size), p("Angle", 0, 360, angle)], kind > 1.5 ? [] : c("Ink", ink.0, ink.1, ink.2), c("Paper", paper.0, paper.1, paper.2)) { i, v, e in
                bend(i, "miloPrint", e, [max(v("Size") * e.u, 2), rad(v("Angle")), kind, kind > 1.5 ? CIVector(x: 0, y: 0, z: 0, w: 1) : seen(v, "Ink"), seen(v, "Paper")])
            }
        }
        print("Halftone Dots", 0, 20, 45, (0, 0, 0), (100, 100, 100))
        print("Halftone Lines", 1, 18, 30, (8, 14, 38), (96, 96, 92))
        print("CMYK Halftone Dots", 2, 18, 15, (0, 0, 0), (100, 100, 98))
        print("Newsprint", 0, 11, 30, (14, 12, 10), (90, 86, 74))
        s.add("ASCII", [p("Letter size", 6, 100, 24), pick("Colors", ["One color", "Own colors"])], c("Letters", 40, 100, 60), c("Background", 0, 2, 1)) { i, v, e in
            bend(i, "miloTypes", e, [max(v("Letter size") * e.u, 3), v("Colors"), lit(v, "Letters"), lit(v, "Background")])
        }
        s.add("Pixel Tiles", [p("Size", 4, 200, 44), p("Gap", 0, 40, 6), p("Raise", 0, 100, 45)]) { i, v, e in
            bend(i, "miloStuds", e, [max(v("Size") * e.u, 2), v("Gap") / 100, v("Raise") / 100])
        }
        func contour(_ id: String, _ kind: Double, _ count: Double, _ a: (Double, Double, Double), _ b: (Double, Double, Double)) {
            s.add(id, [p("Count", 1, 40, count), p("Softness", 0, 60, 7), p("Shift", 0, 1, 0), p("Speed", -5, 5, 0)], kind < 0.5 ? [p("Line width", 0.5, 20, 3), p("Keep image", 0, 100, 0)] : [], c("Color A", a.0, a.1, a.2), kind < 0.5 ? [] : c("Color B", b.0, b.1, b.2)) { i, v, e in
                let calm = blur(i.clampedToExtent(), v("Softness") * e.u).cropped(to: room(i, e)), other = kind < 0.5 ? CIVector(x: 0, y: 0, z: 0, w: 1) : seen(v, "Color B")
                let out = bend(calm, "miloContour", e, near: 2, [v("Count").rounded(), kind < 0.5 ? v("Line width") * e.u : 1.0, v("Shift") + e.time * v("Speed"), kind < 0.5 ? lit(v, "Color A") : seen(v, "Color A"), other, kind])
                return kind < 0.5 ? atop(inside(out, i), tint(i, v("Keep image") / 100)) : inside(out, i)
            }
        }
        contour("Contour Lines", 0, 8, (100, 100, 100), (0, 0, 0))
        contour("Contour Gradient", 1, 7, (100, 78, 42), (10, 16, 52))
        contour("Contour Strips", 2, 9, (96, 96, 100), (12, 30, 90))
        s.add("Roughen Edges", [p("Amount", 0, 200, 90), p("Width", 1, 100, 18), p("Scale", 2, 300, 34), p("Speed", 0, 10, 0), p("Evolution", -50, 50, 0)]) { i, v, e in
            let w = v("Width") * e.u
            return bend(i, "miloRough", e, and: blur(i, w), [max(v("Scale") * e.u, 1), v("Amount") / 100, e.time * v("Speed") + v("Evolution")])
        }
        s.add("Smooth Edges", [p("Radius", 0, 100, 22), p("Level", 5, 95, 50)]) { i, v, e in
            let w = v("Radius") * e.u
            return w < 0.5 ? i : bend(i, "miloSmooth", e, and: blur(i, w), [v("Level") / 100])
        }
        return s.list
    }

    // MARK: Generate

    private static func patterns() -> [EffectSpec] {
        var s = Shelf("Generate")
        func pattern(_ id: String, _ kind: Double, _ size: Double, _ width: Double?, and params: [ParamSpec] = [], _ a: (Double, Double, Double), _ b: (Double, Double, Double)) {
            s.add(id, [p("Size", 4, 800, size)], width.map { [p("Width", 1, 100, $0)] } ?? [], params, [p("Angle", 0, 360, 0), p("Softness", 0, 100, 0), p("Opacity", 0, 100, 100), p("Background", 0, 100, 100)],
                  c("Color", a.0, a.1, a.2), c("Background color", b.0, b.1, b.2)) { i, v, e in
                let t = e.time * v("Speed")   // 0 for patterns without that setting
                let g = made("miloPattern", room(i, e), [kind, max(v("Size") * e.u, 2), width == nil ? 1.0 : v("Width") / 100, -rad(v("Angle")), v("Softness") / 100, t, lit(v, "Color"), lit(v, "Background color", v("Background") / 100)])
                return atop(g, i, v("Opacity") / 100)
            }
        }
        let move = [p("Speed", -5, 5, 0.3)]
        pattern("Checker", 0, 120, nil, (94, 94, 96), (20, 22, 30))
        pattern("Stripes", 1, 90, 50, and: move, (100, 78, 18), (14, 14, 18))
        pattern("Grid", 2, 110, 6, (70, 84, 100), (8, 14, 36))
        pattern("Box", 2, 200, 30, (14, 16, 24), (30, 55, 100))
        pattern("Dots", 3, 80, 55, (100, 100, 100), (92, 24, 38))
        pattern("Block Noise", 4, 46, nil, and: move, (100, 100, 100), (0, 0, 0))
        pattern("Hexagons", 5, 130, 12, (18, 34, 74), (30, 82, 100))
        pattern("Star", 6, 190, 70, (100, 80, 20), (16, 22, 60))
        pattern("Heart", 7, 170, 60, (100, 32, 48), (100, 90, 90))
        pattern("Ribbon", 8, 210, 60, and: move, (36, 60, 100), (6, 8, 20))

        func field(_ id: String, _ kind: Double, _ size: Double, _ speed: Double, _ hard: Double, opacity: Double = 100, _ a: (Double, Double, Double), _ b: (Double, Double, Double)) {
            s.add(id, [p("Size", 10, 2000, size), p("Speed", 0, 10, speed), p("Evolution", -50, 50, 0), p("Contrast", 10, 500, hard), p("Opacity", 0, 100, opacity), p("Background", 0, 100, 100)], c("Color", a.0, a.1, a.2), c("Background color", b.0, b.1, b.2)) { i, v, e in
                atop(made("miloField", room(i, e), [kind, max(v("Size") * e.u, 2), e.time * v("Speed") + v("Evolution"), v("Contrast") / 100, lit(v, "Color"), lit(v, "Background color", v("Background") / 100)]), i, v("Opacity") / 100)
            }
        }
        field("Clouds", 0, 300, 0.2, 230, (100, 100, 100), (22, 46, 86))
        field("Turbulence", 1, 300, 0.3, 150, (100, 100, 100), (0, 0, 0))
        field("Fractal Ridges", 2, 320, 0.2, 130, (100, 82, 50), (12, 6, 20))
        field("Smoke", 3, 340, 0.4, 100, (86, 88, 94), (4, 5, 8))
        field("Voronoi Cells", 4, 150, 0.6, 150, (60, 92, 100), (4, 14, 44))
        field("Cell Lines", 5, 170, 0.6, 100, (100, 100, 100), (10, 24, 60))
        field("Metaballs", 6, 150, 1, 100, (100, 36, 60), (16, 8, 34))
        field("Liquid Color", 7, 220, 0.8, 100, (20, 84, 100), (90, 24, 66))
        field("Grunge", 8, 260, 0, 130, opacity: 70, (10, 9, 8), (86, 82, 74))
        field("Noise", 9, 60, 1, 100, (100, 100, 100), (0, 0, 0))

        s.add("Volumetric Clouds", [p("Size", 20, 2000, 360), p("Speed", 0, 5, 0.5), p("Thickness", 0, 300, 100), p("Opacity", 0, 100, 100)], c("Light", 100, 97, 92), c("Shadow", 46, 52, 66)) { i, v, e in
            atop(made("miloAir", room(i, e), [max(v("Size") * e.u, 2), e.time * v("Speed"), v("Thickness") / 100, lit(v, "Light"), lit(v, "Shadow")]), i, v("Opacity") / 100)
        }
        func sky(_ id: String, _ fly: Double, _ speed: Double) {
            s.add(id, [p("Spacing", 10, 600, fly > 0.5 ? 170 : 90), p("Star size", 0.5, 30, 4), p("Speed", -3, 3, speed), p("Strength", 0, 300, 140)], c("Color", 74, 84, 100)) { i, v, e in
                light(made("miloSky", room(i, e), [max(v("Spacing") * e.u, 2), v("Star size") * e.u, v("Speed"), e.time, lit(v, "Color"), fly]), over: i, v("Strength") / 100)
            }
        }
        sky("Starfield", 1, 0.25)
        sky("Simple Starfield", 0, 0.1)
        s.add("Retro Grid", [p("Spacing", 20, 400, 100), p("Speed", -5, 5, 0.6), p("Line width", 10, 400, 100), p("Glow", 0, 200, 70), p("Opacity", 0, 100, 100)], c("Lines", 100, 20, 70), c("Sky", 24, 8, 46), c("Sun", 100, 72, 24)) { i, v, e in
            atop(made("miloHorizon", room(i, e), [CIVector(x: e.frame.width, y: e.frame.height), v("Spacing") / 100, e.time * v("Speed"), v("Line width") / 100, v("Glow") / 100, lit(v, "Lines"), lit(v, "Sky"), lit(v, "Sun")]), i, v("Opacity") / 100)
        }
        return s.list
    }

    // MARK: Repeat

    private static func repeats() -> [EffectSpec] {
        var s = Shelf("Repeat")
        s.add("Repeat", [p("Count", 1, 40, 5), p("X", -1000, 1000, 110), p("Y", -1000, 1000, 50), p("Turn", -180, 180, 8), p("Scale", 10, 200, 90), p("Fade", 0, 100, 50)]) { i, v, e in
            var m = CGAffineTransform.identity, all: [CGAffineTransform] = []
            let k = max(v("Scale") / 100, 0.001)
            for _ in 0..<count(v, "Count") { all.append(m); m = CGAffineTransform(translationX: v("X") * e.u, y: -v("Y") * e.u).rotated(by: -rad(v("Turn"))).scaledBy(x: k, y: k).concatenating(m) }
            return copies(i, all.count, e) { (all[$0], 1 - v("Fade") / 100 * Double($0) / Double(all.count)) }
        }
        s.add("Linear Repeat", [p("Count", 1, 40, 5), p("Distance", 0, 1500, 170), p("Angle", 0, 360, 0), pick("From", ["Middle", "Start"])]) { i, v, e in
            let n = count(v, "Count"), first: Double = v("From") > 0.5 ? 0 : Double(n - 1) / 2
            return copies(i, n, e) { k in let d = way(v("Angle"), v("Distance") * e.u * (Double(k) - first)); return (CGAffineTransform(translationX: d.x, y: d.y), 1) }
        }
        s.add("Radial Repeat", [p("Count", 1, 40, 8), p("Radius", 0, 1500, 300), p("Start angle", -360, 360, 0), p("Scale", 1, 200, 45), pick("Turn along", ["On", "Off"])]) { i, v, e in
            let n = count(v, "Count"), z = max(v("Scale") / 100, 0.001)
            return copies(i, n, e) { k in
                let a = -rad(v("Start angle") + 360 * Double(k) / Double(n)), m = CGAffineTransform(rotationAngle: a).translatedBy(x: 0, y: v("Radius") * e.u)
                return ((v("Turn along") > 0.5 ? m.rotated(by: -a) : m).scaledBy(x: z, y: z), 1)
            }
        }
        s.add("Grid Repeat", [p("Columns", 1, 10, 3), p("Rows", 1, 10, 3), p("Gap X", 0, 1500, 360), p("Gap Y", 0, 1500, 360), p("Scale", 1, 200, 32)]) { i, v, e in
            let w = count(v, "Columns", 12), h = count(v, "Rows", 12), z = max(v("Scale") / 100, 0.001)
            return copies(i, w * h, e) { k in
                let x = Double(k % w) - Double(w - 1) / 2, y = Double(k / w) - Double(h - 1) / 2
                return (CGAffineTransform(translationX: x * v("Gap X") * e.u, y: -y * v("Gap Y") * e.u).scaledBy(x: z, y: z), 1)
            }
        }
        s.add("Hexagon Array", [p("Rings", 1, 4, 2), p("Distance", 0, 1000, 300), p("Scale", 1, 200, 28)]) { i, v, e in
            let n = count(v, "Rings", 5), z = max(v("Scale") / 100, 0.001), d = v("Distance") * e.u
            var at: [CGPoint] = []
            for a in -n...n { for b in max(-n, -a - n)...min(n, -a + n) { at.append(CGPoint(x: (Double(a) + Double(b) / 2) * d, y: Double(b) * d * 0.866)) } }
            return copies(i, at.count, e) { (CGAffineTransform(translationX: at[$0].x, y: at[$0].y).scaledBy(x: z, y: z), 1) }
        }
        s.add("Repeat Along Path", [pick("Path", paths), p("Count", 1, 60, 14), p("Width", 0, 3000, 1000), p("Height", 0, 3000, 700), p("Shift", -5, 5, 0), p("Speed", -5, 5, 0), p("Scale", 1, 200, 20)]) { i, v, e in
            let n = count(v, "Count"), z = max(v("Scale") / 100, 0.001)
            return copies(i, n, e) { k in
                let at = path(v, Double(k) / Double(n) + v("Shift") + e.time * v("Speed"))
                return (CGAffineTransform(translationX: at.x * v("Width") / 2 * e.u, y: at.y * v("Height") / 2 * e.u).scaledBy(x: z, y: z), 1)
            }
        }
        func scatter(_ id: String, _ params: [ParamSpec], _ many: Double, _ scale: Double, _ f: @escaping (Int, Values, Env) -> (CGPoint, Double, Double)) {
            s.add(id, [p("Count", 1, 60, many), p("Scale", 1, 200, scale), p("Scale variation", 0, 100, 50), p("Turn variation", 0, 180, 40), p("Seed", 0, 100, 2)], params) { i, v, e in
                let seed = v("Seed").rounded() * 17
                return copies(i, count(v, "Count"), e) { k in
                    let (at, alpha, more) = f(k, v, e), z = max(v("Scale") / 100 * (1 + noise(Double(k), seed + 3) * v("Scale variation") / 100) * more, 0.001)
                    return (CGAffineTransform(translationX: at.x, y: at.y).rotated(by: rad(noise(Double(k), seed + 4) * v("Turn variation"))).scaledBy(x: z, y: z), alpha)
                }
            }
        }
        scatter("Scatter Repeat", [p("Width", 0, 3000, 1300), p("Height", 0, 3000, 900)], 18, 24) { k, v, e in
            let seed = v("Seed").rounded() * 17
            return (CGPoint(x: noise(Double(k), seed + 1) * v("Width") / 2 * e.u, y: noise(Double(k), seed + 2) * v("Height") / 2 * e.u), 1, 1)
        }
        scatter("Scatter Field", [p("Speed", 0, 3, 0.25), p("Depth", 1, 10, 4)], 30, 30) { k, v, e in
            let seed = v("Seed").rounded() * 17, x = Double(k) / Double(count(v, "Count")) + e.time * v("Speed"), z = x - x.rounded(.down), near = 1 / (v("Depth") * (1 - z) + 0.4)
            return (CGPoint(x: noise(Double(k), seed + 1) * e.frame.width * near, y: noise(Double(k), seed + 2) * e.frame.height * near), min(z * 4, 1) * min((1 - z) * 6, 1), near)
        }
        scatter("Popcorn", [p("Speed", 0.1, 3, 0.7), p("Height", 0, 3000, 900), p("Width", 0, 3000, 900)], 20, 20) { k, v, e in
            let seed = v("Seed").rounded() * 17, x = Double(k) * 0.618 + e.time * v("Speed"), t = x - x.rounded(.down), up = 0.6 + 0.4 * noise(Double(k), seed + 2)
            return (CGPoint(x: noise(Double(k), seed + 1) * v("Width") * e.u * t, y: (4 * t * (1 - t) * up - 0.5) * v("Height") * e.u), 1, 1)
        }
        s.add("Directional Echo", [p("Count", 1, 30, 7), p("Distance", 0, 400, 55), p("Angle", 0, 360, 180), p("Fade", 0, 100, 85)]) { i, v, e in
            let n = count(v, "Count")
            return copies(i, n, e) { k in let d = way(v("Angle"), v("Distance") * e.u * Double(k)); return (CGAffineTransform(translationX: d.x, y: d.y), k == 0 ? 1 : max(1 - v("Fade") / 100 * (0.4 + 0.6 * Double(k) / Double(n)), 0)) }
        }
        s.add("Video Feedback", [p("Count", 1, 30, 9), p("Scale", 10, 150, 82), p("Turn", -90, 90, 6), p("X", -500, 500, 0), p("Y", -500, 500, 0), p("Fade", 0, 100, 0)]) { i, v, e in
            let n = count(v, "Count"), k = max(v("Scale") / 100, 0.001)
            var m = CGAffineTransform.identity, all: [CGAffineTransform] = []
            for _ in 0..<n { all.append(m); m = CGAffineTransform(translationX: v("X") * e.u, y: -v("Y") * e.u).rotated(by: -rad(v("Turn"))).scaledBy(x: k, y: k).concatenating(m) }
            if k < 1 { all.reverse() }   // the smaller picture lies on top
            return copies(i, n, e) { (all[$0], 1 - v("Fade") / 100 * Double(k < 1 ? n - 1 - $0 : $0) / Double(n)) }
        }
        func cells(_ id: String, _ hex: Double, _ params: [ParamSpec], _ size: Double) {
            s.add(id, [p("Size", 10, 1000, size)], params) { i, v, e in
                let w = max(v("Size") * e.u, 2), has = Set(params.map(\.key))
                let turn: Double = has.contains("Turn") ? rad(-v("Turn")) : 0, move = has.contains("Distance") ? way(v("Angle"), v("Distance") * e.u) : CIVector(x: 0, y: 0)
                return bend(i, "miloCells", e, [box(room(i, e)), CIVector(x: w, y: w), hex, turn, move, has.contains("Mirror") ? v("Mirror") : 0.0, has.contains("Variation") && v("Variation") > 0.5 ? 1.0 + v("Variation").rounded() : 0.0])
            }
        }
        let vary = p("Variation", 0, 50, 0)
        cells("Tile Rotate", 0, [p("Turn", -360, 360, 45), vary], 220)
        cells("Tile Shift", 0, [p("Distance", 0, 1000, 120), p("Angle", 0, 360, 90), vary], 200)
        cells("Hexagon Tiling", 1, [pick("Mirror", ["Off", "On"], 1), p("Turn", -360, 360, 60)], 260)
        cells("Hexagon Tile Rotate", 1, [p("Turn", -360, 360, 40), vary], 220)
        cells("Hexagon Tile Shift", 1, [p("Distance", 0, 1000, 110), p("Angle", 0, 360, 0), vary], 200)
        s.add("Kaleidoscope", [p("Slices", 2, 32, 8), p("Turn", -360, 360, 0), p("Spin", -60, 60, 0), p("Zoom", 20, 400, 100)], spot) { i, v, e in
            bend(i, "miloKaleido", e, [box(room(i, e)), centre(v, e), v("Slices").rounded(), rad(v("Turn") + e.time * v("Spin") * 6), v("Zoom") / 100])
        }
        return s.list
    }

    // MARK: Beat

    /// 1 on a beat, falling to 0. Follows the beat markers of the project, and a steady tempo where there are none.
    static func beat(_ v: Values, _ e: Env) -> (now: Double, number: Int) {
        let since: Double, number: Int
        if e.beats.isEmpty {
            let gap = 60 / max(v("Tempo"), 1), n = (e.time / gap + 1e-6).rounded(.down)
            since = max(e.time - n * gap, 0); number = Int(n)
        } else {
            guard let last = e.beats.lastIndex(where: { $0 <= e.time + 1e-4 }) else { return (0, 0) }
            since = e.time - e.beats[last]; number = last
        }
        return (exp(-since * 3 / max(v("Fade"), 0.01)), number)
    }

    private static func beats() -> [EffectSpec] {
        var s = Shelf("Beat")
        let time = [p("Fade", 0.05, 2, 0.5), p("Tempo", 30, 240, 120)]
        s.add("Beat Zoom", [p("Zoom", -50, 200, 25)], time) { i, v, e in let k = max(1 + v("Zoom") / 100 * beat(v, e).now, 0.01); return i.transformed(by: CGAffineTransform(scaleX: k, y: k)) }
        s.add("Beat Pulse", [p("Stretch", 0, 100, 25)], time) { i, v, e in let b = beat(v, e), k = v("Stretch") / 100 * b.now, flat = b.number % 2 == 0; return i.transformed(by: CGAffineTransform(scaleX: flat ? 1 + k : 1 - k * 0.6, y: flat ? 1 - k * 0.6 : 1 + k)) }
        s.add("Beat Shake", [p("Strength", 0, 400, 110), p("Speed", 1, 60, 18)], time) { i, v, e in
            let a = beat(v, e).now * v("Strength") * e.u, t = e.time * v("Speed")
            return i.transformed(by: CGAffineTransform(translationX: noise(t, 61) * a, y: noise(t, 62) * a))
        }
        s.add("Beat Rotate", [p("Angle", -180, 180, 20), pick("Way", ["Left and right", "Same way"])], time) { i, v, e in
            let b = beat(v, e), side: Double = v("Way") < 0.5 && b.number % 2 == 1 ? -1 : 1
            return i.transformed(by: CGAffineTransform(rotationAngle: -rad(v("Angle")) * b.now * side))
        }
        s.add("Beat Flash", [p("Strength", 0, 100, 80)], c("Color", 100, 100, 100), time) { i, v, e in atop(paint(i, rgb(v, "Color")), i, v("Strength") / 100 * beat(v, e).now) }
        s.add("Beat Glow", [p("Strength", 0, 500, 260), p("Radius", 0, 300, 70)], time) { i, v, e in light(blur(i, v("Radius") * e.u), over: i, v("Strength") / 100 * beat(v, e).now) }
        s.add("Beat Blur", [p("Radius", 0, 200, 60)], time) { i, v, e in blur(i, v("Radius") * e.u * beat(v, e).now) }
        s.add("Beat RGB Split", [p("Distance", 0, 200, 70), p("Angle", 0, 360, 0)], time) { i, v, e in
            guard let split = named("RGB Split") else { return i }
            let d = v("Distance") * beat(v, e).now
            return split.apply([i], { $0 == "Distance" ? d : v("Angle") }, e)
        }
        s.add("Beat Glitch", [p("Amount", 0, 500, 200), p("Block", 4, 300, 50), p("Split", 0, 100, 24)], time) { i, v, e in
            let b = beat(v, e), a = (v("Amount") + v("Split")) * e.u
            return b.now < 0.05 ? i : bend(i, "miloBlocks", e, grow: a, near: a, [max(v("Block") * e.u, 1), v("Amount") * e.u * b.now, v("Split") * e.u * b.now, Double(b.number) + (b.now * 5).rounded(.down)])
        }
        return s.list
    }

    // MARK: Sound

    /// How loud each pitch is. It jumps up with the sound and sinks slowly.
    private static func heard(_ v: Values, _ e: Env) -> [Double] {
        let fall = 0.03 + min(max(v("Smoothness"), 0), 100) / 100 * 0.4, k = min(max(v("Sensitivity"), 0), 1000) / 100
        var out = [Double](repeating: 0, count: Hearing.bands)
        for n in 0..<min(Int(fall * 3 / 0.02), 60) {
            let back = Double(n) * 0.02, left = exp(-back / fall) * k
            for (i, x) in e.heard(back).enumerated() where i < out.count { out[i] = max(out[i], Double(x) * left) }
        }
        return out
    }

    private static func sounds() -> [EffectSpec] {
        var s = Shelf("Beat")
        let hearing = [p("Sensitivity", 10, 400, 100), p("Smoothness", 0, 100, 35)]
        s.add("Audio React", [pick("Listen to", ["Everything", "Low", "Middle", "High"], 1)], hearing,
              [p("Quiet below", 0, 90, 25), p("Size", -100, 300, 35), p("Turn", -180, 180, 0), p("X", -1500, 1500, 0), p("Y", -1500, 1500, 0), p("Brightness", -100, 300, 0), p("Opacity when quiet", 0, 100, 100)]) { i, v, e in
            let all = heard(v, e), part = [0..<32, 0..<9, 9..<22, 22..<32][Int(min(max(v("Listen to"), 0), 3).rounded())], floor = min(max(v("Quiet below") / 100, 0), 0.95)
            let loud = (all[part].reduce(0, +) / Double(part.count) + (all[part].max() ?? 0)) / 2, now = min(max((loud - floor) / (1 - floor), 0), 2), k = max(1 + v("Size") / 100 * now, 0.001)
            let m = CGAffineTransform(translationX: v("X") * e.u * now, y: -v("Y") * e.u * now).rotated(by: -rad(v("Turn")) * now).scaledBy(x: k, y: k)
            var out = now > 0.0001 ? i.transformed(by: m) : i
            if abs(v("Brightness")) > 0.1 { out = out.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: min(max(v("Brightness") / 100 * now, -8), 8)]) }
            return fade(out, min(max(v("Opacity when quiet") / 100 + (1 - v("Opacity when quiet") / 100) * now, 0), 1))
        }
        s.add("Audio Spectrum", [pick("Style", ["Bars", "Both ways", "Line", "Circle"]), p("Bars", 4, 64, 40), p("Width", 5, 100, 80), p("Height", 1, 100, 35), p("Thickness", 5, 100, 60)], hearing, spot(50, 72),
              [pick("Keep image", ["Off", "On"], 1)], c("Color", 100, 100, 100)) { i, v, e in
            let levels = heard(v, e), n = min(max(Int(min(max(v("Bars"), 0), 100).rounded()), 2), 64), kind = min(max(v("Style"), 0), 3).rounded()
            var row: [Float] = []
            for b in 0..<n {
                let at = Double(b) / Double(n - 1) * Double(Hearing.bands - 1), a = Int(at), x = at - Double(a), level = levels[a] * (1 - x) + levels[min(a + 1, Hearing.bands - 1)] * x
                row += [Float(min(max(level, 0), 1.5)), 0, 0, 1]
            }
            let table = CIImage(bitmapData: row.withUnsafeBytes { Data($0) }, bytesPerRow: n * 16, size: CGSize(width: n, height: 1), format: .RGBAf, colorSpace: nil)
            let area = room(i, e).union(e.frame), wide = kind > 2.5 ? short(e) * v("Width") / 200 : e.frame.width * v("Width") / 100
            let drawn = Kernels.named("miloBars")?.apply(extent: area, roiCallback: { _, _ in table.extent }, arguments: [table, CIVector(x: kind, y: Double(n), z: max(v("Thickness") / 100, 0.01), w: 0), CIVector(x: max(wide, 2), y: max(e.frame.height * v("Height") / 100, 1)), centre(v, e), lit(v, "Color")])
            guard let drawn else { return i }
            return v("Keep image") > 0.5 ? drawn.composited(over: i) : drawn
        }
        return s.list
    }

    // MARK: Pins and bones

    /// Moves every part of a picture with the pins near it, and keeps its shape as far as it can. Each pin says where it is and where it came from.
    private static func pinned(_ i: CIImage, _ e: Env, hard: Double, _ pins: [(to: CGPoint, from: CGPoint)]) -> CIImage {
        let far = pins.map { hypot($0.to.x - $0.from.x, $0.to.y - $0.from.y) }.max() ?? 0
        guard far > 0.01 else { return i }
        let all = (0..<8).map { n -> CIVector in
            let q = pins[min(n, pins.count - 1)]
            return CIVector(x: q.to.x, y: q.to.y, z: q.from.x, w: q.from.y)
        }
        return bend(i, "miloPins", e, grow: min(far * 1.5, short(e) * 2), all + [Double(min(pins.count, 8)), min(max(hard, 0.5), 4), short(e)])
    }

    private static func rigs() -> [EffectSpec] {
        var s = Shelf("Distort")
        func at(_ v: Values, _ e: Env, _ name: String) -> CGPoint { let c = centre(v, e, name + " X", name + " Y"); return CGPoint(x: c.x, y: c.y) }
        func pin(_ n: Int, _ x: Double, _ y: Double, _ dx: Double, _ dy: Double) -> [ParamSpec] {
            [p("Pin \(n) X", 0, 100, x), p("Pin \(n) Y", 0, 100, y), p("Move \(n) X", -1000, 1000, dx), p("Move \(n) Y", -1000, 1000, dy)]
        }
        s.add("Puppet Pin", pin(1, 50, 25, 170, -40), pin(2, 30, 55, 0, 0), pin(3, 70, 55, 0, 0), pin(4, 50, 85, 0, 0), [p("Stiffness", 0, 100, 40)]) { i, v, e in
            pinned(i, e, hard: 1 + v("Stiffness") / 50, (1...4).map { n in
                let from = at(v, e, "Pin \(n)")
                return (to: CGPoint(x: from.x + v("Move \(n) X") * e.u, y: from.y - v("Move \(n) Y") * e.u), from: from)
            })
        }
        s.add("2D Bones", [p("Shoulder X", 0, 100, 50), p("Shoulder Y", 0, 100, 45), p("Elbow X", 0, 100, 38), p("Elbow Y", 0, 100, 36), p("Hand X", 0, 100, 26), p("Hand Y", 0, 100, 28)],
              [p("Upper turn", -180, 180, 20), p("Lower turn", -180, 180, 35), p("Body X", 0, 100, 55), p("Body Y", 0, 100, 75), p("Stiffness", 0, 100, 50)]) { i, v, e in
            let a = at(v, e, "Shoulder"), b = at(v, e, "Elbow"), c = at(v, e, "Hand"), body = at(v, e, "Body"), up = -rad(v("Upper turn")), low = up - rad(v("Lower turn"))
            func turned(_ q: CGPoint, _ m: CGPoint, _ angle: Double, to n: CGPoint) -> CGPoint {
                let x = q.x - m.x, y = q.y - m.y
                return CGPoint(x: n.x + x * cos(angle) - y * sin(angle), y: n.y + x * sin(angle) + y * cos(angle))
            }
            func middle(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
            let elbow = turned(b, a, up, to: a), upper = middle(a, b), lower = middle(b, c), side = short(e) * 0.15
            return pinned(i, e, hard: 1 + v("Stiffness") / 50, [
                (to: a, from: a), (to: turned(upper, a, up, to: a), from: upper), (to: elbow, from: b), (to: turned(lower, b, low, to: elbow), from: lower), (to: turned(c, b, low, to: elbow), from: c),
                (to: body, from: body), (to: CGPoint(x: body.x - side, y: body.y), from: CGPoint(x: body.x - side, y: body.y)), (to: CGPoint(x: body.x + side, y: body.y), from: CGPoint(x: body.x + side, y: body.y)),
            ])
        }
        var m = Shelf("Motion")
        m.add("2D Sprite Controller", [p("Columns", 1, 32, 4), p("Rows", 1, 32, 4), p("First", 1, 1024, 1), p("Pictures", 1, 1024, 16), p("Pictures a second", 0, 60, 12), pick("Play", ["Again and again", "Once", "Back and forth"]), p("Size", 5, 400, 100)]) { i, v, e in
            let r = room(i, e), across = count(v, "Columns", 64), down = count(v, "Rows", 64), all = count(v, "Pictures", 4096), step = Int(min(max((e.time * v("Pictures a second") + 1e-6).rounded(.down), 0), 1e8))
            guard !r.isEmpty else { return i }
            let now: Int = switch Int(min(max(v("Play"), 0), 2).rounded()) {
            case 1: min(step, all - 1)
            case 2: all < 2 ? 0 : (all - 1) - abs(step % (2 * all - 2) - (all - 1))
            default: step % all
            }
            let n = (count(v, "First", 4096) - 1 + now) % (across * down), w = r.width / Double(across), h = r.height / Double(down)
            let cell = CGRect(x: r.minX + Double(n % across) * w, y: r.maxY - Double(n / across + 1) * h, width: w, height: h), k = Double(min(across, down)) * max(v("Size") / 100, 0.001)
            return i.cropped(to: cell).transformed(by: CGAffineTransform(scaleX: k, y: k).translatedBy(x: -cell.midX, y: -cell.midY)).transformed(by: CGAffineTransform(translationX: r.midX, y: r.midY))
        }
        return s.list + m.list
    }

    // MARK: Names

    /// What an effect is called on screen where projects keep an older name for it.
    private static let titles = ["Mirror Tile": "Tiles", "Pulse": "Pulse Size", "Fill": "Solid Color", "Green Screen": "Chroma Key", "Lens": "Fisheye", "Wave": "Wave Warp", "Twirl": "Swirl"]
    static func title(_ id: String) -> String { titles[id] ?? id }
    var title: String { Self.title(id) }

    /// Other names people look for.
    private static let also = [
        "Shake": "Camera Shake", "Mirror Tile": "Mirror Tile Motion Tile Repeat Tile", "Transform": "Raster Transform Scale Assist", "Gaussian Blur": "Blur", "Deep Glow": "DeepGlow V2 Glow Gaussian", "Twirl": "Twirl", "Lens": "Lens Distortion",
        "Wave": "Wave", "Pulse": "Pulse Scale", "Fill": "Fill Stroke Color", "Green Screen": "Green Screen Key", "Turbulent Displace": "Warp Turbulence", "Glass": "Omino Glass", "Retro Dither": "Omino Diffusion+", "Magnify": "Loupe", "Copy Background": "Magnify Background",
        "Ripple": "Shockwave", "Bump Map": "Bump Map 2", "Retro Grid": "Retro Grid V2 Synthwave", "Spike Lines": "Spikes Lines Speed Lines", "Glitch RandomPattern": "Random Glitch", "Raster Extrude": "3D Extrude", "3 Tones": "Tritone",
        "Auto-Shake": "Wiggle", "Corner Pin": "Perspective", "Duotone": "Two Colors", "Motion Blur": "True Motion Blur", "Font Weight": "Bold", "Text Progress": "Typewriter", "Text Transform": "Text Animator", "Count Up/Down": "Counter Number", "Chromatic Zoom Blur": "Chromatic Aberration", "RGB Split": "Chromatic Aberration", "Hue & Saturation": "HSL", "Outline": "Stroke Border",
    ]
    func found(by words: String) -> Bool {
        [id, title, category, Self.also[id] ?? ""].contains { $0.localizedCaseInsensitiveContains(words) }
    }
}

extension Kernels {
    private static let lock = NSLock()
    private static var made: [String: CIKernel] = [:]

    /// Any kernel in the library, made once.
    static func named(_ name: String, color: Bool = false) -> CIKernel? {
        lock.lock()
        defer { lock.unlock() }
        if let hit = made[name] { return hit }
        let kernel: CIKernel? = color ? library.flatMap { try? CIColorKernel(functionName: name, fromMetalLibraryData: $0) } : make(name)
        made[name] = kernel
        return kernel
    }
}
