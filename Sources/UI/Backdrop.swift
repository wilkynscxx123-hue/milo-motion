import SwiftUI

/// What floats behind Home and the community: small blue lights rising slowly at three depths, near ones larger and faster.
/// The editor stays plain, since anything moving beside the picture gets in the way of judging it.
struct Backdrop: View {
    var still = false   // covered by something else, so there is no reason to draw
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        ZStack {
            Color.ink
            LinearGradient(stops: [.init(color: Color(hex: 0x1B4A94, 0.5), location: 0), .init(color: Color(hex: 0x14305F, 0.22), location: 0.3), .init(color: .clear, location: 0.65)], startPoint: .top, endPoint: .bottom)
            FloatingLights(off: still || calm || ProcessInfo.processInfo.isLowPowerModeEnabled)
        }
        .ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Moved by the system's own particle layer. Redrawing them from the app instead kept it too busy to do anything else.
struct FloatingLights: UIViewRepresentable {
    var off: Bool
    func makeUIView(context: Context) -> Sky { Sky() }
    func updateUIView(_ v: Sky, context: Context) { v.isHidden = off }

    final class Sky: UIView {
        override static var layerClass: AnyClass { CAEmitterLayer.self }
        private var emitter: CAEmitterLayer { layer as! CAEmitterLayer }
        private var made = CGSize.zero
        var cells: [CAEmitterCell] { emitter.emitterCells ?? [] }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.size != made, bounds.width > 0, bounds.height > 0 else { return }
            made = bounds.size
            isUserInteractionEnabled = false
            emitter.emitterShape = .line   // just below the bottom edge
            emitter.emitterPosition = CGPoint(x: bounds.midX, y: bounds.height + Self.margin)
            emitter.emitterSize = CGSize(width: bounds.width * 1.1, height: 1)
            let more = min(max(bounds.width * bounds.height / 350_000, 0.6), 2)   // a tablet has room for more
            emitter.emitterCells = [
                cell(Self.glow, count: 8 * more, radius: 46, spread: 22, speed: 9, vary: 2, color: 0x4C95FF, alpha: 0.13, fade: 0.05),
                cell(Self.dot, count: 32 * more, radius: 1.1, spread: 0.3, speed: 12, vary: 3, color: 0x8FC0FF, alpha: 0.36, fade: 0.14),
                cell(Self.dot, count: 15 * more, radius: 2.2, spread: 0.6, speed: 24, vary: 6, color: 0x8FC0FF, alpha: 0.5, fade: 0.15),
            ]
        }

        static let margin: CGFloat = 80   // more than the largest radius, so nothing appears or ends in view
        private func cell(_ image: CGImage?, count: Double, radius: Double, spread: Double, speed: Double, vary: Double, color: UInt32, alpha: Float, fade: Float) -> CAEmitterCell {
            let c = CAEmitterCell(), way = Double(bounds.height + Self.margin * 2), size = Double(image?.width ?? 1) / 2
            c.contents = image
            c.color = UIColor(Color(hex: color, Double(alpha))).cgColor
            c.alphaRange = fade
            c.scale = radius / size
            c.scaleRange = spread / size
            c.velocity = speed
            c.velocityRange = vary
            c.emissionLongitude = -.pi / 2
            c.emissionRange = 0.24
            c.lifetime = Float(way / (speed - vary) * 1.05)   // long enough for the slowest to leave at the top
            c.birthRate = Float(count / (way / speed))
            return c
        }

        private static func draw(_ side: CGFloat, _ stops: [CGFloat], _ alphas: [CGFloat]) -> CGImage? {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { ctx in
                let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: alphas.map { UIColor(white: 1, alpha: $0).cgColor } as CFArray, locations: stops)!
                let mid = CGPoint(x: side / 2, y: side / 2)
                ctx.cgContext.drawRadialGradient(g, startCenter: mid, startRadius: 0, endCenter: mid, endRadius: side / 2, options: [])
            }.cgImage
        }
        private static let glow = draw(96, [0, 0.5, 1], [1, 0.4, 0]), dot = draw(24, [0, 0.8, 1], [1, 1, 0])
    }
}

extension View {
    /// Bars at the bottom. Almost solid: a live blur over moving lights would cost far more than it shows.
    func bar() -> some View { background { Color.ink.opacity(0.88).ignoresSafeArea(edges: [.bottom, .horizontal]) }.hairline(.top) }
}
