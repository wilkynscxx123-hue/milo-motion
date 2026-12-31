#if DEBUG
import CoreImage
import Foundation

/// Footage and a project drawn in code, for screenshots and tests. Not in release builds.
enum Demo {
    /// A tall "subject" that slides in from the left edge over a two-tone background.
    static func frame(_ i: Int, _ size: CGSize) -> CIImage {
        let w = size.width, h = size.height, all = CGRect(origin: .zero, size: size)
        let x = -0.1 * w + Double(i) * w / 120
        let ground = CIImage(color: CIColor(red: 0.16, green: 0.22, blue: 0.34)).cropped(to: all)
        let floor = CIImage(color: CIColor(red: 0.30, green: 0.34, blue: 0.44)).cropped(to: CGRect(x: 0, y: 0, width: w, height: h * 0.3))
        let body = CIImage(color: CIColor(red: 0.95, green: 0.45, blue: 0.3)).cropped(to: CGRect(x: x, y: h * 0.15, width: w * 0.16, height: h * 0.45))
        let head = CIImage(color: CIColor(red: 0.98, green: 0.82, blue: 0.6)).cropped(to: CGRect(x: x + w * 0.035, y: h * 0.62, width: w * 0.09, height: h * 0.18))
        return head.composited(over: body).composited(over: floor).composited(over: ground).cropped(to: all)
    }

    static func clip(frames: Int = 90, fps: Int = 30, size: CGSize = CGSize(width: 640, height: 360)) async throws -> String {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".mov")
        try await Synthetic.write(to: url, size: size, frames: frames, fps: fps) { frame($0, size) }
        defer { try? FileManager.default.removeItem(at: url) }
        return try Files.importMedia(url)
    }

    @MainActor private(set) static var failure: String?
    @MainActor private static var made = false   // the home screen asks again each time it appears

    @MainActor static func projectIfAsked(_ library: Library) async -> Project? {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("-demo"), !made else { return nil }
        made = true
        // Its own task: the screen restarting must not cancel it halfway.
        return await Task { await make(library) }.value
    }

    @MainActor private static func make(_ library: Library) async -> Project? {
        let began = Date()
        func step(_ s: String) { NSLog("DEMO %@ after %.1fs", s, Date().timeIntervalSince(began)) }
        step("started")
        for p in library.projects { library.delete(p.id) }
        do {
            var p = Project()
            p.name = "Demo"
            let file = try await Self.clip()
            step("clip written")
            var clip = try await Media.layer(for: file, title: "Clip")
            step("clip read")
            clip[.scale] = Animated(100, keys: [Key(time: 0, value: 130, ease: .velocity), Key(time: 1.4, value: 100)])
            clip.addEffect(EffectSpec.named("Mirror Tile")!.make())
            clip.addEffect(EffectSpec.named("Color Adjust")!.make())
            var title = Layer(name: "Title", kind: .text)
            title.text = "MILO"
            title.size = 260
            title.start = 0.3
            title.duration = 2.4
            title[.y] = Animated(0, keys: [Key(time: 0, value: 300, ease: .overshoot), Key(time: 0.8, value: -60)])
            title.addEffect(EffectSpec.named("Gradient Fill")!.make())
            title.addEffect(EffectSpec.named("Deep Glow")!.make())
            var shape = Layer(name: "Ring", kind: .shape)
            shape.shape = .ring
            shape.size = 200
            shape.start = 1
            shape.duration = 1.8
            shape[.x] = Animated(520)
            shape[.rotation] = Animated(0, keys: [Key(time: 0, value: 0), Key(time: 1.5, value: 180)])
            var rig = Layer(name: "Rig", kind: .null)
            rig.duration = 0.5
            title.parent = rig.id
            p.layers = [clip, shape, title, rig]
            p.beats = [0.5, 1, 1.5, 2]
            try library.create(p)
            step("saved")
            return p
        } catch { step("failed: \(error)"); failure = "Demo: \(error)"; return nil }
    }
}
#endif
