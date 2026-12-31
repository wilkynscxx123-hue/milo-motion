import SwiftUI

/// What floats behind Home and the community: small blue lights rising slowly at three depths, near ones larger and faster.
/// The editor stays plain, since anything moving beside the picture gets in the way of judging it.
struct Backdrop: View {
    var still = false   // covered by something else, so there is no reason to draw
    @Environment(\.accessibilityReduceMotion) private var calm
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ZStack {
            Color.ink
            LinearGradient(stops: [.init(color: Color(hex: 0x1B4A94, 0.5), location: 0), .init(color: Color(hex: 0x14305F, 0.22), location: 0.3), .init(color: .clear, location: 0.65)], startPoint: .top, endPoint: .bottom)
            // 30 frames a second is smooth at this speed and easy on the battery.
            TimelineView(.animation(minimumInterval: 1 / 30, paused: still || calm || phase != .active || ProcessInfo.processInfo.isLowPowerModeEnabled)) { clock in
                Canvas { ctx, size in
                    let t = clock.date.timeIntervalSinceReferenceDate
                    for m in Mote.all {
                        let p = m.place(t), at = CGPoint(x: p.x * size.width, y: p.y * size.height), light = Color(hex: m.soft ? 0x4C95FF : 0x8FC0FF)
                        let dot = Path(ellipseIn: CGRect(x: at.x - m.radius, y: at.y - m.radius, width: m.radius * 2, height: m.radius * 2))
                        if m.soft { ctx.fill(dot, with: .radialGradient(Gradient(colors: [light.opacity(m.light(t)), light.opacity(0)]), center: at, startRadius: 0, endRadius: m.radius)) }
                        else { ctx.fill(dot, with: .color(light.opacity(m.light(t)))) }
                    }
                }
            }
        }
        .ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// One floating light. Where it is depends only on the time, so nothing has to be stored or stepped.
struct Mote {
    let x, y, radius, speed, sway, phase, strength: Double
    let soft: Bool   // out of focus, large and faint

    /// In fractions of the screen. Leaves a little past the top and comes back a little below the bottom.
    func place(_ t: Double) -> CGPoint {
        let risen = (y - t * speed).truncatingRemainder(dividingBy: 1), up = risen < 0 ? risen + 1 : risen
        return CGPoint(x: x + sin(t * 0.18 + phase) * sway, y: up * 1.2 - 0.1)
    }
    func light(_ t: Double) -> Double { strength * (0.7 + 0.3 * sin(t * 0.7 + phase * 3)) }

    static let all: [Mote] = {
        var seed: UInt64 = 20
        func next(_ a: Double, _ b: Double) -> Double {   // the same sky on every launch
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return a + (b - a) * Double(seed >> 33) / Double(1 << 31)
        }
        func some(_ n: Int, radius: (Double, Double), speed: (Double, Double), strength: (Double, Double), soft: Bool = false) -> [Mote] {
            (0..<n).map { _ in Mote(x: next(0, 1), y: next(0, 1), radius: next(radius.0, radius.1), speed: next(speed.0, speed.1), sway: next(0.01, 0.04), phase: next(0, 6.28), strength: next(strength.0, strength.1), soft: soft) }
        }
        return some(9, radius: (26, 70), speed: (0.004, 0.008), strength: (0.08, 0.16), soft: true)
            + some(34, radius: (0.8, 1.4), speed: (0.006, 0.012), strength: (0.25, 0.5))
            + some(16, radius: (1.6, 2.8), speed: (0.014, 0.024), strength: (0.35, 0.65))
    }()
}

extension View {
    /// Bars at the bottom: frosted, so the lights show through without getting in the way of the buttons.
    func bar() -> some View { background { Rectangle().fill(.ultraThinMaterial).overlay(Color.ink.opacity(0.5)).ignoresSafeArea(edges: .bottom) }.hairline(.top) }
}
