import SwiftUI

/// All movement in the app. `duration` is how long a spring takes to feel finished, `bounce` is overshoot: 0 is none, 0.2 is already playful.
/// Only position, scale and opacity move, which the GPU does without laying the screen out again.
enum Motion {
    /// Under the finger: buttons going down and up, borders lighting.
    static let press = Animation.spring(duration: 0.18, bounce: 0)
    /// The highlight travelling between tabs and tools.
    static let slide = Animation.spring(duration: 0.34, bounce: 0.06)
    /// Content and whole screens coming to rest.
    static let settle = Animation.spring(duration: 0.5, bounce: 0)
    /// Delay between neighbours arriving. Past `last` they arrive together, so long lists never keep anyone waiting.
    static let stagger = 0.04, last = 8
    /// What everything becomes with Reduce Motion: a short fade.
    static let calm = Animation.easeOut(duration: 0.15)

    @MainActor static func run(_ a: Animation = settle, _ change: () -> Void) { withAnimation(UIAccessibility.isReduceMotionEnabled ? calm : a, change) }
}

private struct Moves<V: Equatable>: ViewModifier {
    var animation: Animation
    var value: V
    @Environment(\.accessibilityReduceMotion) private var calm
    func body(content: Content) -> some View { content.animation(calm ? Motion.calm : animation, value: value) }
}

/// Fades and rises into place once, a beat after the one before it.
private struct Arrive: ViewModifier {
    var index: Int
    @State private var here = false
    @Environment(\.accessibilityReduceMotion) private var calm
    func body(content: Content) -> some View {
        let shown = here || index > Motion.last
        content.opacity(shown ? 1 : 0).offset(y: shown || calm ? 0 : 14)
            .onAppear { withAnimation(calm ? Motion.calm : Motion.settle.delay(Double(index) * Motion.stagger)) { here = true } }
    }
}

private struct Pressable: ViewModifier {
    var down: Bool
    @Environment(\.accessibilityReduceMotion) private var calm
    func body(content: Content) -> some View {
        content.scaleEffect(down && !calm ? 0.965 : 1).opacity(down ? 0.82 : 1).animation(Motion.press, value: down).hoverEffect(.highlight)
    }
}

/// Anything tappable that has no look of its own.
struct Press: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label.pressable(configuration.isPressed) }
}

private struct Dim: ViewModifier { var to: Double; func body(content: Content) -> some View { content.opacity(to) } }
extension AnyTransition {
    /// Stays in full view underneath while the next screen fades in on top, so nothing dips to black.
    static let stay = AnyTransition.modifier(active: Dim(to: 0.99), identity: Dim(to: 1))
}

// iOS can take a touch away, for a call or a second finger, and then `onEnded` never comes.
extension Gesture {
    /// True for as long as the gesture lasts, however it ends.
    func marks(_ on: GestureState<Bool>) -> GestureStateGesture<Self, Bool> { updating(on) { _, now, _ in now = true } }
}

/// Whether a drag is under way. However long a finger rests, its drag is one step for Undo.
enum Finger {
    static var drag = 0   // counts them, so two drags never become one step
    static var down = false { didSet { if down, !oldValue { drag += 1 } } }
}

extension View {
    /// Runs when a marked gesture is over, also one that was taken away.
    func whenOver(_ on: Bool, _ done: @escaping () -> Void) -> some View { onChange(of: on) { _, now in Finger.down = now; if !now { done() } } }
    func motion<V: Equatable>(_ a: Animation, value: V) -> some View { modifier(Moves(animation: a, value: value)) }
    func arrive(_ index: Int = 0) -> some View { modifier(Arrive(index: index)) }
    func pressable(_ down: Bool) -> some View { modifier(Pressable(down: down)) }

    /// A thumbnail that grows into the screen it opens. Older systems use their normal transition.
    @ViewBuilder func zoomSource(_ id: String, in space: Namespace.ID) -> some View {
        if #available(iOS 18, *) { matchedTransitionSource(id: id, in: space) } else { self }
    }
    @ViewBuilder func zoomed(from id: String, in space: Namespace.ID) -> some View {
        if #available(iOS 18, *) { navigationTransition(.zoom(sourceID: id, in: space)) } else { self }
    }
}
