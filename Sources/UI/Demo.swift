#if DEBUG
import CoreImage
import Darwin
import Foundation

/// Footage and a project drawn in code, for screenshots and tests. Not in release builds.
enum Demo {
    /// A small Alight Motion scene for the tests, which cannot use the system's file chooser.
    static let alight = """
    <?xml version='1.0' encoding='UTF-8' ?>
    <scene title="Neon intro" width="1080" height="1920" fps="30" totalTime="3000" bgcolor="#ff101820">
      <video id="1" label="Holiday" startTime="0" endTime="3000" src="amproj:holiday.mp4" fillType="media" s=".rect">
        <property name="size" type="vec2" value="540,304" />
      </video>
      <shape id="2" label="Square" startTime="0" endTime="3000" fillType="color" s=".rect">
        <transform><location><kf t="0" v="270,480,0" /><kf t="0.66666667" v="810,480,0" e="cubicBezier 0.3 0 0.3 1" /></location></transform>
        <fillColor value="#ffff0000" />
        <property name="size" type="vec2" value="150,150" />
        <effect id="com.alightcreative.effects.oscillate"><property name="mag" type="float" value="40" /></effect>
        <effect id="com.alightcreative.effects.strangefilter" />
      </shape>
      <text id="3" label="Words" startTime="500" endTime="3000" fillType="color" size="40" align="center">
        <transform><location value="540,1300,0" /></transform>
        <fillColor value="#ffffffff" />
        <content>Hello from Alight Motion</content>
      </text>
    </scene>
    """
    static var importFile: URL? {
        guard ProcessInfo.processInfo.arguments.contains("-demo") else { return nil }
        let url = URL.temporaryDirectory.appending(path: "Neon intro.xml")
        return (try? Data(alight.utf8).write(to: url)).map { url }
    }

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

    private enum Trace {
        static let most: Int32 = 64, frames = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: 64)
        static var count: Int32 = 0
    }
    /// Notes every time the screen stops answering, and how much the app itself worked meanwhile. Little work means the machine was the slow one.
    static func watch() {
        let main = pthread_self()
        _ = backtrace(Trace.frames, Trace.most)   // loads what it needs now, not in the middle of a pause
        signal(SIGUSR1) { _ in Trace.count = backtrace(Trace.frames, Trace.most) }
        Thread.detachNewThread {
            while true {
                let asked = Date(), work = Darwin.clock(), answered = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { answered.signal() }
                if answered.wait(timeout: .now() + 1) == .timedOut {
                    // Ask the main thread where it is. Its answer comes without waiting for it to finish.
                    Trace.count = 0
                    pthread_kill(main, SIGUSR1)
                    usleep(50_000)
                    if let names = backtrace_symbols(Trace.frames, Trace.count) {
                        for i in 2..<max(Int(Trace.count), 2) {
                            // "3  MiloMotion  0x0000 name + 12": the library and the name are what matter.
                            let words: [String] = names[i].map { String(cString: $0).split(separator: " ").map(String.init) } ?? []
                            if words.count > 3 { NSLog("DEMO busy %ld %@ %@", i, words[1], words[3]) }
                        }
                        free(names)
                    }
                    answered.wait()
                    NSLog("DEMO stalled %.1f s with %.1f s of work", Date().timeIntervalSince(asked), Double(Darwin.clock() - work) / Double(CLOCKS_PER_SEC))
                }
                Thread.sleep(forTimeInterval: 0.25)
            }
        }
    }

    static func clip(frames: Int = 90, fps: Int = 30, size: CGSize = CGSize(width: 640, height: 360)) async throws -> String {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".mov")
        try await Synthetic.write(to: url, size: size, frames: frames, fps: fps) { frame($0, size) }
        defer { try? FileManager.default.removeItem(at: url) }
        return try Files.importMedia(url)
    }

    @MainActor private(set) static var failure: String?
    @MainActor private static var made = false   // the home screen asks again each time it appears

    /// A phone that freezes while a new title opens, which a slow test machine only does now and then.
    @MainActor static func stallIfAsked() {
        guard ProcessInfo.processInfo.environment["STALL"] != nil else { return }
        for (after, seconds) in [(0.3, 3.0), (3.7, 2.0)] { DispatchQueue.main.asyncAfter(deadline: .now() + after) { Thread.sleep(forTimeInterval: seconds) } }
    }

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
