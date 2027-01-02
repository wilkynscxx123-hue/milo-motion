import Foundation

/// Cubic bezier easing between a key and the next one. Control points are in 0...1 on x; y may overshoot.
struct Ease: Codable, Equatable, Hashable {
    var x1, y1, x2, y2: Double
    var hold = false

    static let linear = Ease(x1: 0.25, y1: 0.25, x2: 0.75, y2: 0.75)
    static let smooth = Ease(x1: 0.42, y1: 0, x2: 0.58, y2: 1)
    static let snap = Ease(x1: 0.05, y1: 0.9, x2: 0.1, y2: 1)
    static let rampIn = Ease(x1: 0.9, y1: 0, x2: 0.95, y2: 0.1)
    static let velocity = Ease(x1: 0.85, y1: 0, x2: 0.15, y2: 1)
    static let overshoot = Ease(x1: 0.3, y1: 1.5, x2: 0.6, y2: 1)
    static let step = Ease(x1: 0, y1: 0, x2: 1, y2: 1, hold: true)

    static let presets: [(String, Ease)] = [
        ("Linear", .linear), ("Smooth", .smooth), ("Snap", .snap), ("Ramp in", .rampIn),
        ("Velocity", .velocity), ("Overshoot", .overshoot), ("Hold", .step),
        ("Ease in", Ease(x1: 0.42, y1: 0, x2: 1, y2: 1)), ("Ease out", Ease(x1: 0, y1: 0, x2: 0.58, y2: 1)), ("Sharp in", Ease(x1: 0.7, y1: 0, x2: 0.84, y2: 0)), ("Sharp out", Ease(x1: 0.16, y1: 1, x2: 0.3, y2: 1)), ("Sharp both", Ease(x1: 0.87, y1: 0, x2: 0.13, y2: 1)),
        ("Pull back", Ease(x1: 0.36, y1: 0, x2: 0.66, y2: -0.33)), ("Swing out", Ease(x1: 0.34, y1: 1.33, x2: 0.64, y2: 1)), ("Swing both", Ease(x1: 0.68, y1: -0.33, x2: 0.32, y2: 1.33)), ("Spring out", Ease(x1: 0.1, y1: 1.33, x2: 0.2, y2: 1.1)),
    ]

    func callAsFunction(_ t: Double) -> Double {
        if hold { return t >= 1 ? 1 : 0 }
        if t <= 0 { return 0 }
        if t >= 1 { return 1 }
        func curve(_ a: Double, _ b: Double, _ s: Double) -> Double {
            let i = 1 - s
            return 3 * i * i * s * a + 3 * i * s * s * b + s * s * s
        }
        // x is monotonic while x1 and x2 stay in 0...1, so bisection always converges.
        let a = min(max(x1, 0), 1), b = min(max(x2, 0), 1)
        var lo = 0.0, hi = 1.0
        for _ in 0..<40 {
            let mid = (lo + hi) / 2
            if curve(a, b, mid) < t { lo = mid } else { hi = mid }
        }
        return curve(y1, y2, (lo + hi) / 2)
    }
}

struct Key: Codable, Equatable {
    var time: Double
    var value: Double
    var ease = Ease.smooth
}

/// A number that may be keyframed. Times are local to the layer; keys before 0 are valid after a split.
struct Animated: Codable, Equatable {
    var value: Double
    var keys: [Key] = []

    init(_ value: Double, keys: [Key] = []) {
        self.value = value
        self.keys = keys.sorted { $0.time < $1.time }
    }

    func at(_ t: Double) -> Double {
        guard let first = keys.first, let last = keys.last else { return value }
        if t <= first.time { return first.value }
        if t >= last.time { return last.value }
        let i = keys.lastIndex { $0.time <= t }!
        let a = keys[i], b = keys[i + 1]
        let span = b.time - a.time
        return span <= 0 ? b.value : a.value + (b.value - a.value) * a.ease((t - a.time) / span)
    }

    func keyIndex(at t: Double, tolerance: Double) -> Int? {
        keys.firstIndex { abs($0.time - t) <= tolerance }
    }

    /// Changes the constant, or writes a key at `t` once the value is animated.
    mutating func set(_ v: Double, at t: Double, tolerance: Double) {
        guard !keys.isEmpty else { value = v; return }
        if let i = keyIndex(at: t, tolerance: tolerance) { keys[i].value = v } else { insert(v, at: t) }
    }

    mutating func toggleKey(at t: Double, tolerance: Double) {
        if let i = keyIndex(at: t, tolerance: tolerance) {
            let removed = keys.remove(at: i)
            if keys.isEmpty { value = removed.value }
        } else {
            insert(at(t), at: t)
        }
    }

    private mutating func insert(_ v: Double, at t: Double) {
        let ease = keys.last { $0.time < t }?.ease ?? .smooth
        keys.append(Key(time: t, value: v, ease: ease))
        keys.sort { $0.time < $1.time }
    }

    mutating func shift(by d: Double) {
        for i in keys.indices { keys[i].time += d }
    }
}
