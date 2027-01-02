import CoreImage
import CoreImage.CIFilterBuiltins

enum Kernels {
    static let library: Data? = Bundle.main.url(forResource: "default", withExtension: "metallib").flatMap { try? Data(contentsOf: $0) }
    static func make(_ name: String) -> CIKernel? { library.flatMap { try? CIKernel(functionName: name, fromMetalLibraryData: $0) } }

    static let tile = make("miloTile"), lens = make("miloLens"), wave = make("miloWave"), glitch = make("miloGlitch"), dissolve = make("miloDissolve")
    static let particles = make("miloParticles"), flow = make("miloFlow")
    static let light = library.flatMap { try? CIColorKernel(functionName: "miloLight", fromMetalLibraryData: $0) }
    static let luma = library.flatMap { try? CIColorKernel(functionName: "miloLuma", fromMetalLibraryData: $0) }
    static let key = library.flatMap { try? CIColorKernel(functionName: "miloKey", fromMetalLibraryData: $0) }
}

struct ParamSpec {
    var key: String
    var min, max, normal: Double
    var color: String?             // the color this is the red, green or blue part of
    var choices: [String] = []     // names for 0, 1, 2… where only those make sense
}

struct EffectSpec: Identifiable {
    /// u is pixels per canvas unit. frame is the canvas in pixels, centred on the origin.
    /// length is how long the layer lasts, beats are the beat markers counted from its start.
    struct Env { var time: Double; var u: Double; var frame: CGRect; var length = 5.0; var beats: [Double] = []; var full = false /* a clip that fills its box */
        var heard: (Double) -> [Float] = { _ in [] } /* how loud each pitch was that many seconds ago */ }
    typealias Values = (String) -> Double

    var id: String
    var category: String
    var inputs = 1
    var params: [ParamSpec]
    var apply: ([CIImage], Values, Env) -> CIImage

    func make() -> Effect {
        Effect(type: id, params: Dictionary(uniqueKeysWithValues: params.map { ($0.key, Animated($0.normal)) }))
    }

    static func named(_ id: String) -> EffectSpec? { index[id] }
    private static let index = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
    static let categories = ["Motion", "Beat", "3D", "Light", "Color", "Blur", "Distort", "Glitch", "Matte", "Edge", "Text", "Generate", "Repeat", "Combine"]

    private static func one(_ id: String, _ category: String, _ params: [ParamSpec],
                            _ f: @escaping (CIImage, Values, Env) -> CIImage) -> EffectSpec {
        EffectSpec(id: id, category: category, params: params) { f($0[0], $1, $2) }
    }
    static func p(_ k: String, _ min: Double, _ max: Double, _ normal: Double) -> ParamSpec {
        ParamSpec(key: k, min: min, max: max, normal: normal)
    }

    /// A color as three values in percent, so each can have keys like any other value.
    static func c(_ name: String, _ r: Double, _ g: Double, _ b: Double) -> [ParamSpec] {
        zip(["R", "G", "B"], [r, g, b]).map { ParamSpec(key: "\(name) \($0)", min: 0, max: 100, normal: $1, color: name) }
    }
    static func pick(_ k: String, _ choices: [String], _ normal: Double = 0) -> ParamSpec { ParamSpec(key: k, min: 0, max: Double(choices.count - 1), normal: normal, choices: choices) }

    static let all = basic + more
    private static let basic: [EffectSpec] = [
        // Motion
        one("Shake", "Motion", [p("Strength", 0, 200, 40), p("Speed", 0, 20, 6), p("Rotate", 0, 30, 2), p("Zoom", 0, 50, 4)]) { i, v, e in
            let t = e.time * v("Speed"), a = v("Strength") * e.u
            let zoom = 1 + v("Zoom") / 100 * abs(noise(t, 3))
            return i.transformed(by: CGAffineTransform(translationX: noise(t, 0) * a, y: noise(t, 1) * a)
                .rotated(by: noise(t, 2) * v("Rotate") * .pi / 180).scaledBy(x: zoom, y: zoom))
        },
        one("Mirror Tile", "Motion", [p("Mirror", 0, 1, 1), p("Scale", 10, 200, 100), p("Offset X", -100, 100, 0), p("Offset Y", -100, 100, 0)]) { i, v, e in
            let r = i.extent, area = e.frame.insetBy(dx: -e.frame.width, dy: -e.frame.height)
            guard !r.isEmpty, !r.isInfinite, let k = Kernels.tile else { return i }
            let s = v("Scale") / 100
            let move = CGAffineTransform(scaleX: s, y: s).translatedBy(x: v("Offset X") / 100 * r.width, y: v("Offset Y") / 100 * r.height)
            let need = area.applying(move.inverted())
            let tiled = k.apply(extent: need, roiCallback: { _, _ in r }, arguments: [i, CIVector(cgRect: r), v("Mirror")])
            return tiled?.transformed(by: move).cropped(to: area) ?? i
        },
        one("Transform", "Motion", [p("X", -1500, 1500, 0), p("Y", -1500, 1500, 0), p("Scale", 0, 400, 100), p("Width", 0, 400, 100), p("Height", 0, 400, 100), p("Rotation", -360, 360, 0),
                                    p("Pivot X", -1500, 1500, 0), p("Pivot Y", -1500, 1500, 0), p("Opacity", 0, 100, 100)]) { i, v, e in
            let s = v("Scale") / 1e4
            let turn: Double = -v("Rotation") * .pi / 180, wide: Double = s * v("Width"), high: Double = s * v("Height")
            var m = CGAffineTransform(translationX: v("X") * e.u, y: -v("Y") * e.u)
            m = m.rotated(by: turn).scaledBy(x: wide, y: high)
            m = m.translatedBy(x: -v("Pivot X") * e.u, y: v("Pivot Y") * e.u)
            return fade(i.transformed(by: m), v("Opacity") / 100)
        },
        one("Oscillate", "Motion", [p("Distance", 0, 500, 25), p("Angle", 0, 360, 45), p("Speed", 0, 30, 2), p("Phase", 0, 1, 0)]) { i, v, e in
            let d = v("Distance") * e.u * wave(v, e), a = v("Angle") * .pi / 180
            return i.transformed(by: CGAffineTransform(translationX: cos(a) * d, y: -sin(a) * d))
        },
        one("Swing", "Motion", [p("From", -180, 180, -30), p("To", -180, 180, 30), p("Speed", 0, 30, 2), p("Phase", 0, 1, 0)]) { i, v, e in
            let way: Double = (wave(v, e) + 1) / 2, turn: Double = v("From") + (v("To") - v("From")) * way
            return i.transformed(by: CGAffineTransform(rotationAngle: -turn * .pi / 180))
        },
        one("Pulse", "Motion", [p("Smallest", 0, 200, 90), p("Largest", 0, 400, 110), p("Speed", 0, 30, 2), p("Phase", 0, 1, 0)]) { i, v, e in
            let way: Double = (wave(v, e) + 1) / 2, size: Double = v("Smallest") + (v("Largest") - v("Smallest")) * way, k = max(size / 100, 0.0001)
            return i.transformed(by: CGAffineTransform(scaleX: k, y: k))
        },
        one("Spin", "Motion", [p("Turns a minute", -300, 300, 60)]) { i, v, e in
            let turns: Double = (e.time * v("Turns a minute") / 60).truncatingRemainder(dividingBy: 1)
            return i.transformed(by: CGAffineTransform(rotationAngle: -turns * 2 * .pi))
        },
        one("Wipe", "Motion", [p("Start", 0, 100, 0), p("End", 0, 100, 60), p("Angle", 0, 360, 0), p("Softness", 0, 100, 5)]) { i, v, _ in
            let r = i.extent, a = v("Angle") * .pi / 180, dx = cos(a), dy = -sin(a)
            guard !r.isInfinite, !r.isEmpty else { return i }
            let length = abs(dx) * r.width + abs(dy) * r.height, soft = max(v("Softness") / 100 * length, 1)
            /// Keeps what lies past a line across the picture, counted in percent along the angle.
            func past(_ i: CIImage, _ at: Double, _ way: Double) -> CIImage {
                let d: Double = (at / 100 - 0.5) * length, from: Double = d - way * soft / 2, to: Double = d + way * soft / 2, g = CIFilter.smoothLinearGradient()
                g.point0 = CGPoint(x: r.midX + dx * from, y: r.midY + dy * from)
                g.point1 = CGPoint(x: r.midX + dx * to, y: r.midY + dy * to)
                g.color0 = .clear
                g.color1 = .white
                return i.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: g.outputImage!])
            }
            let begun = v("Start") <= 0 ? i : past(i, v("Start"), 1)
            return v("End") >= 100 ? begun : past(begun, v("End"), -1)
        },

        // Light
        one("Deep Glow", "Light", [p("Amount", 0, 300, 80), p("Radius", 0, 300, 60), p("Threshold", 0, 100, 40)]) { i, v, e in
            let cut = v("Threshold") / 100, lit = i.applyingFilter("CIColorMatrix", parameters: [
                "inputBiasVector": CIVector(x: -cut, y: -cut, z: -cut, w: 0)]).applyingFilter("CIColorClamp")
            var out = i
            for (scale, weight) in [(0.15, 0.5), (0.4, 0.3), (1.0, 0.2)] {
                out = light(blur(lit, v("Radius") * scale * e.u), over: out, v("Amount") / 100 * weight * 2)
            }
            return out
        },
        one("Edge Glow", "Light", [p("Intensity", 0, 20, 6), p("Glow", 0, 60, 12), p("Keep image", 0, 100, 0)]) { i, v, e in
            let edges = i.applyingFilter("CIEdges", parameters: ["inputIntensity": v("Intensity")]).applyingFilter("CIColorClamp")
            let lines = light(blur(edges, v("Glow") * e.u), over: edges)
            return light(lines, over: tint(i, v("Keep image") / 100)).applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: i])
        },
        one("Vignette", "Light", [p("Amount", 0, 100, 50), p("Size", 10, 150, 80)]) { i, v, e in
            let r = hypot(e.frame.width, e.frame.height) / 2 * v("Size") / 100
            let ring = CIFilter.radialGradient()
            ring.center = .zero
            ring.radius0 = Float(r * 0.4)
            ring.radius1 = Float(r)
            ring.color0 = .clear
            ring.color1 = CIColor(red: 0, green: 0, blue: 0, alpha: v("Amount") / 100)
            return ring.outputImage?.applyingFilter("CISourceAtopCompositing", parameters: [kCIInputBackgroundImageKey: i]) ?? i
        },

        one("Drop Shadow", "Light", [p("Distance", 0, 300, 24), p("Angle", 0, 360, 135), p("Softness", 0, 200, 20), p("Opacity", 0, 100, 60)]) { i, v, e in
            let d = v("Distance") * e.u, a = v("Angle") * .pi / 180
            let dark = blur(fade(tint(i, 0), v("Opacity") / 100), v("Softness") * e.u)
            return i.composited(over: dark.transformed(by: CGAffineTransform(translationX: sin(a) * d, y: cos(a) * d)))
        },
        one("Outline", "Light", [p("Width", 0, 80, 10)] + c("Color", 100, 100, 100) + [p("Softness", 0, 60, 0), p("Opacity", 0, 100, 100)]) { i, v, e in
            let w = v("Width") * e.u
            guard w > 0.2 else { return i }
            let wide = tint(i, 0).applyingFilter("CIMorphologyMaximum", parameters: ["inputRadius": w])
            return i.composited(over: fade(blur(paint(wide, rgb(v, "Color")), v("Softness") * e.u), v("Opacity") / 100))
        },
        one("Flicker", "Light", [p("Amount", 0, 100, 75), p("Speed", 0, 30, 7)]) { i, v, e in
            fade(i, 1 - v("Amount") / 100 * (noise(e.time * v("Speed"), 5) + 1) / 2)
        },

        // Color
        one("Color Adjust", "Color", [p("Exposure", -3, 3, 0), p("Contrast", 50, 150, 100), p("Saturation", 0, 200, 100), p("Brightness", -50, 50, 0), p("Warmth", -100, 100, 0)]) { i, v, _ in
            i.applyingFilter("CIExposureAdjust", parameters: ["inputEV": v("Exposure")])
                // Contrast turns around mid grey as people see it. In linear light it would sink the shadows to black.
                .applyingFilter("CILinearToSRGBToneCurve")
                .applyingFilter("CIColorControls", parameters: ["inputContrast": v("Contrast") / 100, "inputSaturation": v("Saturation") / 100, "inputBrightness": v("Brightness") / 100])
                .applyingFilter("CISRGBToneCurveToLinear")
                .applyingFilter("CITemperatureAndTint", parameters: ["inputNeutral": CIVector(x: 6500 + v("Warmth") * 25, y: 0), "inputTargetNeutral": CIVector(x: 6500, y: 0)])
        },
        one("Hue Shift", "Color", [p("Degrees", -180, 180, 60)]) { i, v, _ in
            i.applyingFilter("CIHueAdjust", parameters: ["inputAngle": v("Degrees") * .pi / 180])
        },
        one("Duotone", "Color", [p("Dark hue", 0, 360, 250), p("Light hue", 0, 360, 30), p("Amount", 0, 100, 100)]) { i, v, _ in
            let toned = i.applyingFilter("CIFalseColor", parameters: ["inputColor0": hue(v("Dark hue"), 0.8, 0.3), "inputColor1": hue(v("Light hue"), 0.4, 1)])
            return mix(i, toned, v("Amount") / 100)
        },
        one("Gradient Fill", "Color", [p("Hue A", 0, 360, 20), p("Hue B", 0, 360, 320), p("Angle", 0, 360, 90), p("Amount", 0, 100, 100)]) { i, v, _ in
            let r = i.extent, a = v("Angle") * .pi / 180, d = CGPoint(x: cos(a) * r.width / 2, y: sin(a) * r.height / 2)
            guard !r.isInfinite, !r.isEmpty else { return i }
            let g = CIFilter.linearGradient()
            g.point0 = CGPoint(x: r.midX - d.x, y: r.midY - d.y)
            g.point1 = CGPoint(x: r.midX + d.x, y: r.midY + d.y)
            g.color0 = hue(v("Hue A"), 0.75, 1)
            g.color1 = hue(v("Hue B"), 0.75, 1)
            let fill = g.outputImage!.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: i])
            return mix(i, fill, v("Amount") / 100)
        },
        one("Fill", "Color", [p("Red", 0, 100, 100), p("Green", 0, 100, 100), p("Blue", 0, 100, 100), p("Amount", 0, 100, 100)]) { i, v, _ in
            mix(i, paint(i, CIVector(x: linear(v("Red") / 100), y: linear(v("Green") / 100), z: linear(v("Blue") / 100), w: 0)), v("Amount") / 100)
        },
        one("Invert", "Color", [p("Amount", 0, 100, 100)]) { i, v, _ in
            let flipped = i.applyingFilter("CILinearToSRGBToneCurve").applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: -1, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: -1, z: 0, w: 0), "inputBVector": CIVector(x: 0, y: 0, z: -1, w: 0),
                "inputBiasVector": CIVector(x: 1, y: 1, z: 1, w: 0)]).applyingFilter("CISRGBToneCurveToLinear")
            return mix(i, flipped, v("Amount") / 100)
        },
        one("Green Screen", "Color", [p("Key hue", 0, 360, 120), p("Tolerance", 0, 100, 35), p("Softness", 0, 50, 10)]) { i, v, _ in
            let c = hue(v("Key hue"), 1, 1)
            return Kernels.key?.apply(extent: i.extent, arguments: [i, CIVector(x: c.red, y: c.green, z: c.blue), v("Tolerance") / 100, v("Softness") / 100]) ?? i
        },
        one("Luma Key", "Color", [p("Level", 0, 100, 40), p("Softness", 0, 100, 15)]) { i, v, _ in
            Kernels.luma?.apply(extent: i.extent, arguments: [i, v("Level") / 100, v("Softness") / 100]) ?? i
        },

        // Blur
        one("Gaussian Blur", "Blur", [p("Radius", 0, 150, 20)]) { i, v, e in blur(i, v("Radius") * e.u) },
        one("Directional Blur", "Blur", [p("Length", 0, 200, 40), p("Angle", 0, 360, 0)]) { i, v, e in
            v("Length") <= 0 ? i : i.applyingFilter("CIMotionBlur", parameters: ["inputRadius": v("Length") * e.u, "inputAngle": v("Angle") * .pi / 180])
        },
        one("Zoom Blur", "Blur", [p("Amount", 0, 100, 20)]) { i, v, e in
            v("Amount") <= 0 ? i : i.applyingFilter("CIZoomBlur", parameters: ["inputCenter": CIVector(x: 0, y: 0), "inputAmount": v("Amount") * e.u])
        },

        one("Sharpen", "Blur", [p("Amount", 0, 300, 80), p("Radius", 1, 30, 4)]) { i, v, e in
            i.applyingFilter("CIUnsharpMask", parameters: ["inputRadius": v("Radius") * e.u, "inputIntensity": v("Amount") / 100]).cropped(to: i.extent)
        },

        // Distort
        one("Lens", "Distort", [p("Curve", -100, 100, 30)]) { i, v, e in
            let r = i.extent
            guard !r.isInfinite, let k = Kernels.lens else { return i }
            return k.apply(extent: e.frame.union(r), roiCallback: { _, _ in r },
                           arguments: [i, CIVector(x: e.frame.width / 2, y: e.frame.height / 2), v("Curve") / 100]) ?? i
        },
        one("RGB Split", "Distort", [p("Distance", 0, 100, 12), p("Angle", 0, 360, 0)]) { i, v, e in
            let a = v("Angle") * .pi / 180, d = v("Distance") * e.u, dx = cos(a) * d, dy = sin(a) * d
            func only(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CIImage {
                i.applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: r, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: g, z: 0, w: 0), "inputBVector": CIVector(x: 0, y: 0, z: b, w: 0)])
            }
            return [only(0, 1, 0), only(0, 0, 1).transformed(by: .init(translationX: -dx, y: -dy))].reduce(only(1, 0, 0).transformed(by: .init(translationX: dx, y: dy))) {
                $1.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: $0])
            }
        },
        one("Glitch", "Distort", [p("Amount", 0, 300, 80), p("Block", 4, 200, 36), p("Split", 0, 60, 10), p("Rate", 1, 30, 12)]) { i, v, e in
            let r = i.extent, reach = (v("Amount") + v("Split")) * e.u
            guard !r.isInfinite, let k = Kernels.glitch else { return i }
            return k.apply(extent: r.insetBy(dx: -reach, dy: 0), roiCallback: { _, q in q.insetBy(dx: -reach, dy: 0) },
                           arguments: [i, v("Amount") * e.u, max(v("Block") * e.u, 1), v("Split") * e.u, (e.time * v("Rate")).rounded(.down)]) ?? i
        },
        one("Digital Dissolve", "Distort", [p("Amount", 0, 100, 35), p("Block", 4, 200, 48), p("Strength", 0, 300, 90), p("Split", 0, 60, 20), p("Rate", 0, 30, 12), p("Seed", 0, 100, 19)]) { i, v, e in
            let r = i.extent, gone = v("Amount") / 100, reach = (v("Strength") + v("Split")) * e.u
            guard gone > 0.001 else { return i }
            guard gone < 0.999 else { return .empty() }
            guard !r.isInfinite, let k = Kernels.dissolve else { return i }
            return k.apply(extent: r.insetBy(dx: -reach, dy: 0), roiCallback: { _, q in q.insetBy(dx: -reach, dy: 0) },
                           arguments: [i, gone, max(v("Block") * e.u, 1), v("Strength") * e.u, v("Split") * e.u, (e.time * v("Rate")).rounded(.down), v("Seed")]) ?? i
        },
        one("Mirror", "Distort", [p("Angle", 0, 360, 90), p("Center X", 0, 100, 50), p("Center Y", 0, 100, 50), p("Side", 0, 1, 0)]) { i, v, _ in
            let r = i.extent, a = v("Angle") * .pi / 180
            guard !r.isInfinite, !r.isEmpty else { return i }
            // The line runs along the angle. n points across it, away from the side that is kept.
            let way: Double = v("Side") < 0.5 ? 1 : -1, nx = sin(a) * way, ny = -cos(a) * way
            let cx = r.minX + v("Center X") / 100 * r.width, cy = r.maxY - v("Center Y") / 100 * r.height, off = 2 * (cx * nx + cy * ny)
            func half(_ i: CIImage, _ s: Double) -> CIImage {
                let g = CIFilter.smoothLinearGradient()
                g.point0 = CGPoint(x: cx + nx * s * 0.5, y: cy + ny * s * 0.5)
                g.point1 = CGPoint(x: cx - nx * s * 0.5, y: cy - ny * s * 0.5)
                g.color0 = .clear
                g.color1 = .white
                return i.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: g.outputImage!])
            }
            let turned = i.transformed(by: CGAffineTransform(a: 1 - 2 * nx * nx, b: -2 * nx * ny, c: -2 * nx * ny, d: 1 - 2 * ny * ny, tx: off * nx, ty: off * ny)).cropped(to: r)
            return half(i, 1).applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: half(turned, -1)]).cropped(to: r)
        },
        one("Wave", "Distort", [p("Height", 0, 200, 30), p("Length", 20, 1000, 260), p("Speed", 0, 20, 5)]) { i, v, e in
            let r = i.extent, a = v("Height") * e.u
            guard !r.isInfinite, let k = Kernels.wave else { return i }
            return k.apply(extent: r.insetBy(dx: -a, dy: 0), roiCallback: { _, q in q.insetBy(dx: -a, dy: 0) },
                           arguments: [i, a, max(v("Length") * e.u, 1), e.time * v("Speed")]) ?? i
        },
        one("Twirl", "Distort", [p("Angle", -720, 720, 90), p("Radius", 10, 1500, 500)]) { i, v, e in
            i.applyingFilter("CITwirlDistortion", parameters: ["inputCenter": CIVector(x: 0, y: 0), "inputRadius": v("Radius") * e.u, "inputAngle": v("Angle") * .pi / 180])
        },
        one("Pixelate", "Distort", [p("Size", 1, 200, 24)]) { i, v, e in
            i.applyingFilter("CIPixellate", parameters: ["inputCenter": CIVector(x: 0, y: 0), "inputScale": max(v("Size") * e.u, 1)]).cropped(to: i.extent)
        },

        // Generate
        one("Particles", "Generate", [p("Size", 1, 60, 10), p("Spacing", 30, 600, 200), p("Drift X", -400, 400, 20), p("Drift Y", -400, 400, 80), p("Twinkle", 0, 100, 60), p("Hue", 0, 360, 45)]) { i, v, e in
            guard let dots = Kernels.particles?.apply(extent: e.frame, roiCallback: { _, _ in .null }, arguments: [
                v("Spacing") * e.u, v("Size") * e.u, CIVector(x: v("Drift X") * e.u, y: v("Drift Y") * e.u), v("Twinkle") / 100, e.time]) else { return i }
            let c = hue(v("Hue"), 0.4, 1)
            return dots.applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: c.red, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: c.green, z: 0, w: 0), "inputBVector": CIVector(x: 0, y: 0, z: c.blue, w: 0)])
                .applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: i])
        },

        // Combine: two inputs, wired in the node view
        EffectSpec(id: "Mix", category: "Combine", inputs: 2, params: [p("Amount", 0, 100, 50)]) { i, v, _ in mix(i[0], i[1], v("Amount") / 100) },
        EffectSpec(id: "Add Light", category: "Combine", inputs: 2, params: [p("Amount", 0, 200, 100)]) { i, v, _ in
            light(i[1], over: i[0], v("Amount") / 100)
        },
        EffectSpec(id: "Luma Mask", category: "Combine", inputs: 2, params: [p("Invert", 0, 1, 0)]) { i, v, _ in
            let mask = v("Invert") > 0.5 ? i[1].applyingFilter("CIColorInvert") : i[1]
            return i[0].applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: CIImage.empty(), kCIInputMaskImageKey: mask])
        },
    ]

    // MARK: Helpers

    /// -1...1 and back, `Speed` times a second.
    static func wave(_ v: Values, _ e: Env) -> Double { sin((e.time * v("Speed") + v("Phase")) * 2 * .pi) }
    static func blur(_ i: CIImage, _ radius: Double) -> CIImage {
        radius < 0.1 ? i : i.applyingFilter("CIGaussianBlur", parameters: ["inputRadius": radius])
    }
    static func light(_ l: CIImage, over i: CIImage, _ k: Double = 1) -> CIImage { Kernels.light?.apply(extent: l.extent.union(i.extent), arguments: [l, i, k]) ?? i }
    /// Scales color and leaves opacity alone.
    static func tint(_ i: CIImage, _ k: Double) -> CIImage {
        i.applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: k, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: k, z: 0, w: 0),
                                                       "inputBVector": CIVector(x: 0, y: 0, z: k, w: 0)])
    }
    /// From how a color is written down to how light adds up, which is what kernels work with.
    static func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    /// The color kept in the three values that start with this name.
    static func rgb(_ v: Values, _ name: String) -> CIVector { CIVector(x: linear(v(name + " R") / 100), y: linear(v(name + " G") / 100), z: linear(v(name + " B") / 100), w: 0) }
    /// One color wherever the picture is, as solid as it was.
    static func paint(_ i: CIImage, _ color: CIVector) -> CIImage { tint(i, 0).applyingFilter("CIColorMatrix", parameters: ["inputBiasVector": color]) }
    static func fade(_ i: CIImage, _ alpha: Double) -> CIImage {
        alpha >= 1 ? i : i.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: max(alpha, 0))])
    }
    static func mix(_ a: CIImage, _ b: CIImage, _ t: Double) -> CIImage {
        t <= 0 ? a : t >= 1 ? b : a.applyingFilter("CIDissolveTransition", parameters: ["inputTargetImage": b, "inputTime": t])
    }
    static func hue(_ degrees: Double, _ s: Double, _ v: Double) -> CIColor {
        func f(_ n: Double) -> Double {
            let k = (n + degrees / 60).truncatingRemainder(dividingBy: 6)
            return v - v * s * max(0, min(k, 4 - k, 1))
        }
        return CIColor(red: f(5), green: f(3), blue: f(1))
    }
    /// Smooth repeatable noise in -1...1.
    static func noise(_ t: Double, _ seed: Double) -> Double {
        func h(_ n: Double) -> Double {
            let x = sin(n * 127.1 + seed * 311.7) * 43758.5453
            return (x - x.rounded(.down)) * 2 - 1
        }
        let i = t.rounded(.down), f = t - i, s = f * f * (3 - 2 * f)
        return h(i) + (h(i + 1) - h(i)) * s
    }
}
