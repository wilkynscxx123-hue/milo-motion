import SwiftUI

/// What floats behind Home and the community: small blue lights rising slowly at three depths, near ones larger and faster.
/// The editor stays plain, since anything moving beside the picture gets in the way of judging it.
struct Backdrop: View {
    var covered = false   // by another screen, so there is no reason to draw
    @Environment(\.accessibilityReduceMotion) private var calm
    @State private var saving = ProcessInfo.processInfo.isLowPowerModeEnabled

    var body: some View {
        ZStack {
            Color.ink
            LinearGradient(stops: [.init(color: Color(hex: 0x1B4A94, 0.5), location: 0), .init(color: Color(hex: 0x14305F, 0.22), location: 0.3), .init(color: .clear, location: 0.65)], startPoint: .top, endPoint: .bottom)
            FloatingLights(covered: covered, moving: !calm && !saving)
        }
        .ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: DispatchQueue.main)) { _ in saving = ProcessInfo.processInfo.isLowPowerModeEnabled }
    }
}

/// Each light is a layer with one endless movement that the system plays by itself, so the app does no work while they float.
/// Redrawing them from the app kept it too busy to do anything else, and a particle emitter starts with an empty screen.
struct FloatingLights: UIViewRepresentable {
    var covered: Bool
    var moving: Bool
    func makeUIView(context: Context) -> Sky { Sky() }
    func updateUIView(_ v: Sky, context: Context) { v.isHidden = covered; v.moving = moving }

    final class Sky: UIView {
        static let margin: CGFloat = 80   // more than the largest radius, so nothing appears or ends in view
        var moving = true { didSet { if moving != oldValue { fill() } } }
        private var made = CGSize.zero

        override func layoutSubviews() {
            super.layoutSubviews()
            if bounds.size != made { fill() }
        }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { fill() }
        }

        private func fill() {
            guard bounds.width > 0, bounds.height > 0 else { return }
            made = bounds.size
            layer.sublayers?.forEach { $0.removeFromSuperlayer() }
            // Places follow the clock, so the lights carry on where they were when another screen opens.
            let now = CACurrentMediaTime(), low = bounds.height + Self.margin, way = bounds.height + Self.margin * 2
            for m in Mote.all {
                let l = CALayer(), risen = m.risen(now), lasts = 1 / m.speed
                l.contents = m.soft ? Self.glow : Self.dot
                l.opacity = Float(m.strength)
                l.bounds = CGRect(x: 0, y: 0, width: m.radius * 2, height: m.radius * 2)
                l.position = CGPoint(x: m.x * bounds.width, y: low - risen * way)
                if moving {
                    let up = CABasicAnimation(keyPath: "position.y")
                    up.fromValue = low
                    up.toValue = -Self.margin
                    up.duration = lasts
                    up.timeOffset = risen * lasts
                    up.repeatCount = .infinity
                    up.isRemovedOnCompletion = false   // survives leaving the app and coming back
                    l.add(up, forKey: "up")
                }
                layer.addSublayer(l)
            }
        }

        private static func draw(_ side: CGFloat, _ color: UInt32, _ stops: [CGFloat], _ alphas: [Double]) -> CGImage? {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { ctx in
                guard let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: alphas.map { UIColor(Color(hex: color, $0)).cgColor } as CFArray, locations: stops) else { return }
                let mid = CGPoint(x: side / 2, y: side / 2)
                ctx.cgContext.drawRadialGradient(g, startCenter: mid, startRadius: 0, endCenter: mid, endRadius: side / 2, options: [])
            }.cgImage
        }
        private static let glow = draw(128, 0x4C95FF, [0, 1], [1, 0]), dot = draw(24, 0x8FC0FF, [0, 0.8, 1], [1, 1, 0])
    }
}

/// One floating light.
struct Mote {
    let x, start, radius, speed, strength: Double
    let soft: Bool   // out of focus, large and faint

    /// How far up it is at a time, from 0 below the screen to 1 above it.
    func risen(_ t: Double) -> Double { (start + t * speed).truncatingRemainder(dividingBy: 1) }

    static let all: [Mote] = {
        var seed: UInt64 = 20
        func next(_ a: Double, _ b: Double) -> Double {   // the same sky on every launch
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return a + (b - a) * Double(seed >> 33) / Double(1 << 31)
        }
        func some(_ n: Int, radius: (Double, Double), speed: (Double, Double), strength: (Double, Double), soft: Bool = false) -> [Mote] {
            (0..<n).map { _ in Mote(x: next(0, 1), start: next(0, 1), radius: next(radius.0, radius.1), speed: next(speed.0, speed.1), strength: next(strength.0, strength.1), soft: soft) }
        }
        return some(10, radius: (26, 70), speed: (0.004, 0.008), strength: (0.08, 0.16), soft: true)
            + some(38, radius: (0.8, 1.4), speed: (0.006, 0.012), strength: (0.25, 0.5))
            + some(18, radius: (1.6, 2.8), speed: (0.014, 0.024), strength: (0.35, 0.65))
    }()
}

extension View {
    /// Bars at the bottom. Almost solid: a live blur over moving lights would cost far more than it shows.
    func bar() -> some View { background { Color.ink.opacity(0.88).ignoresSafeArea(edges: [.bottom, .horizontal]) }.hairline(.top) }
}
