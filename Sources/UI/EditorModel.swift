import AVFoundation
import Observation
import Photos
import SwiftUI

enum Panel: String, CaseIterable, Identifiable {
    case tools = "Tools", add = "Add", content = "Style", edit = "Edit", move = "Move", effects = "Effects", looks = "Looks"   // in the order of the tool bar
    case speed = "Speed", sound = "Sound", blend = "Blend", link = "Link", color = "Color", shadow = "Border and shadow"
    /// What tool bars offer. Color and shadow have their own button only in Layer Stack; elsewhere they are part of Style and Effects.
    static let bar = allCases.filter { ![.tools, .add, .color, .shadow].contains($0) }
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .tools: "square.grid.2x2"; case .add: "plus.circle.fill"; case .edit: "scissors"; case .move: "arrow.up.and.down.and.arrow.left.and.right"
        case .effects: "camera.filters"; case .looks: "swatchpalette"; case .content: "paintbrush"; case .speed: "gauge.with.needle"
        case .sound: "speaker.wave.2"; case .blend: "circle.lefthalf.filled.inverse"; case .link: "link"
        case .color: "paintpalette"; case .shadow: "square.on.square.squareshape.controlhandles"
        }
    }
    func fits(_ l: Layer?) -> Bool {
        guard let l else { return self == .add }
        switch self {
        case .tools, .add, .edit: return true
        case .move, .link: return l.kind != .audio && l.kind != .adjustment
        case .effects, .looks, .blend, .color: return l.isVisual
        case .shadow: return l.isVisual && l.kind != .adjustment
        case .content: return l.kind == .text || l.kind == .shape
        case .speed, .sound: return l.hasSpeed
        }
    }
}

/// What the Add panel offers.
enum Source: String, CaseIterable {
    case media = "Media", audio = "Audio", text = "Text", sticker = "Stickers", shape = "Shapes", object = "Objects"
    var symbol: String {
        switch self { case .media: "photo.on.rectangle"; case .audio: "waveform"; case .shape: "square.on.circle"; case .text: "textformat"; case .sticker: "face.smiling"; case .object: "scope" }
    }
}

/// The one editing session behind all workspace layouts.
/// What was copied, from one project to the next. Watched, so the paste buttons show up at once.
@MainActor @Observable
final class Clipboard {
    var layers: [Layer] = []
    private(set) var look: Look?        // the effects alone
    private(set) var source: UUID?      // the layer they came from
    func take(_ l: Layer) { look = Look(name: l.name, effects: l.effects, wires: l.wires); source = l.id }
    func clear() { layers = []; look = nil; source = nil }
}

@MainActor @Observable
final class EditorModel {
    private(set) var project: Project
    var selection: UUID? { didSet { if selection != oldValue { node = nil; param = .prop(Prop.allCases.first { layer?[$0].keys.isEmpty == false } ?? .x); viewing = false; if selection == nil { panel = .add; curving = false } else if oldValue == nil || !panel.fits(layer) { panel = .tools } } } }
    var panel = Panel.add
    var source = Source.media
    var param = ParamRef.prop(.x)
    var node: UUID?
    var message: String?
    var cutting = false   // the cutout screen is open
    var curving = false   // Beat Edit draws the curve over the picture
    var viewing = false   // two fingers and drags move the view, also while a layer is selected
    @ObservationIgnored private var silenced: [UUID: Animated] = [:]   // the loudness a muted clip had
    @ObservationIgnored var fresh: UUID?   // a title that still says what every new title says
    var canCut: Bool { layer?.kind == .video || layer?.kind == .image }
    func openCutout() { pause(); cutting = true }
    var busy: String?
    private(set) var working: Task<Void, Never>?   // a clip being studied, which a tap on the notice stops
    private(set) var time = 0.0
    private(set) var playing = false
    private(set) var undoStack: [Project] = []
    private(set) var redoStack: [Project] = []
    private(set) var loading = false
    var snapping = true
    let player = AVPlayer()

    static let clipboard = Clipboard()

    @ObservationIgnored private let library: Library
    @ObservationIgnored private var timeline: Timeline?
    @ObservationIgnored private var built: [Timing] = []
    @ObservationIgnored private var lastTag: (tag: String, at: Date, drag: Int)?
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var building: Task<Void, Never>?
    @ObservationIgnored private var seeking = false
    @ObservationIgnored private var wanted: Double?
    @ObservationIgnored private var observer: Any?
    @ObservationIgnored private var stops: [Any] = []
    @ObservationIgnored var shown: () -> CGImage? = { nil }   // the picture the preview shows right now
    @ObservationIgnored var hold: (Bool) -> Void = { _ in }   // the preview keeps its picture while this is on
    @ObservationIgnored private var left: Date?   // the version that was saved when this editor closed

    var layer: Layer? { selection.flatMap { project[$0] } }
    /// Playhead inside the selected layer.
    var local: Double { time - (layer?.start ?? 0) }
    var tolerance: Double { project.frame * 0.5 }

    init(_ project: Project, library: Library) {
        self.project = project
        self.library = library
        player.actionAtItemEnd = .pause
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t.seconds) }
        }
        // A call or unplugged headphones stop the sound, so the play button has to follow.
        for name in [AVAudioSession.interruptionNotification, AVAudioSession.routeChangeNotification] {
            stops.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard Self.stopsSound(note) else { return }
                MainActor.assumeIsolated { self?.pause() }
            })
        }
        rebuild()
    }

    /// Brings in fonts somebody picked, and gives the first one to the selected title.
    func importFonts(_ urls: [URL]) {
        let names = urls.flatMap { Typeface.bring($0) }
        guard let first = names.first else { message = "No font in there. Pick a .ttf or .otf file."; return }
        let store = Presets.shared
        // Fonts that came with the phone have no file of their own, and need none.
        store.fonts += Typeface.own.map(\.font).filter { names.contains($0) && !store.fonts.contains($0) }
        use(font: first)
        message = Set(names).count == 1 ? "Font added" : "\(Set(names).count) fonts added"
    }
    func use(font: String) {
        editLayer { if $0.kind == .text { $0.font = font } }
        Presets.shared.recentFonts = Array(([font] + Presets.shared.recentFonts.filter { $0 != font }).prefix(12))
    }
    /// A font that a title still needs stays, or that title would change its look.
    func removeFont(_ name: String) {
        guard !(library.projects.flatMap(\.layers) + project.layers).contains(where: { $0.kind == .text && $0.font == name }) else { message = "A title still uses this font"; return }
        let store = Presets.shared
        store.fonts.removeAll { $0 == name }; store.recentFonts.removeAll { $0 == name }; store.favoriteFonts.removeAll { $0 == name }
        if let file = Typeface.file(name) { try? FileManager.default.removeItem(at: file) }
    }

    /// Puts right what an older version imported wrongly, as one step that Undo takes back.
    func repairImport() {
        guard let p = project.repaired() else { return }
        edit { $0 = p }
        message = "Clips from the old import are back at full size"
    }

    func close() {
        if !project.layers.isEmpty, Thumbs.shared.image(project.id) == nil, let now = shown() { Thumbs.shared.show(UIImage(cgImage: now), for: project.id) }
        pause()
        building?.cancel()
        working?.cancel()
        saveNow()
        left = project.updated
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
        stops.forEach(NotificationCenter.default.removeObserver)
        stops = []
        player.replaceCurrentItem(with: nil)
    }

    // MARK: Editing

    /// Every change goes through here. Changes with the same tag in quick succession undo as one step.
    func edit(_ tag: String? = nil, _ change: (inout Project) -> Void) {
        var next = project
        change(&next)
        guard next != project else { return }
        if let tag, let last = lastTag, last.tag == tag, Date().timeIntervalSince(last.at) < 1 || Finger.down && last.drag == Finger.drag { } else {
            undoStack.append(project)
            if undoStack.count > 100 { undoStack.removeFirst() }
        }
        lastTag = tag.map { ($0, Date(), Finger.drag) }
        redoStack = []
        apply(next)
    }

    func editLayer(_ tag: String? = nil, _ change: (inout Layer) -> Void) {
        guard let id = selection, project[id] != nil, unlocked else { return }
        edit(tag.map { "\(id)\($0)" }) { p in if var l = p[id] { change(&l); p[id] = l } }
    }

    private func apply(_ next: Project) {
        project = next
        project.updated = Date()
        if let s = selection, project[s] == nil { selection = nil }
        refresh()
        saveSoon()
    }

    func undo() { guard let p = undoStack.popLast() else { return }; redoStack.append(project); lastTag = nil; restore(p) }
    func redo() { guard let p = redoStack.popLast() else { return }; undoStack.append(project); lastTag = nil; restore(p) }
    private func restore(_ p: Project) {
        var p = p
        p.layout = project.layout   // the workspace is a view choice, not an edit
        apply(p)
    }

    func setLayout(_ w: Workspace) {
        project.layout = w
        project.updated = Date()
        saveSoon()
    }

    private func saveSoon() {
        saving?.cancel()
        saving = Task { try? await Task.sleep(for: .seconds(0.6)); if !Task.isCancelled { saveNow() } }
    }
    func saveNow() {
        saving?.cancel()
        if let left {
            // Something slow, like adding a clip, finished after closing. Newer edits and a deleted project win over it.
            guard library.projects.first(where: { $0.id == project.id })?.updated == left else { return }
            self.left = project.updated
        }
        do { try library.save(project) } catch { message = error.localizedDescription }
    }

    func value(_ ref: ParamRef) -> Double { layer?[ref]?.at(local) ?? 0 }
    func set(_ ref: ParamRef, _ v: Double) {
        if ref == .prop(.speed), let id = selection, layer?[.speed].keys.isEmpty == true {
            guard unlocked else { return }
            edit("speed\(id)") { $0.setSpeed(id, v) }
            return
        }
        let t = local, tol = tolerance
        editLayer("set\(ref)") { l in
            l[ref]?.set(v, at: t, tolerance: tol)
            if ref == .prop(.speed) { l.fitToMedia() }
        }
    }
    func toggleKey(_ ref: ParamRef) {
        param = ref
        let t = local, tol = tolerance
        editLayer { $0[ref]?.toggleKey(at: t, tolerance: tol) }
    }

    // MARK: Layers

    func add(_ l: Layer, at start: Double? = nil) {
        var l = l
        l.start = start ?? time
        edit { p in
            // New layers land right above the selection, inside the same group.
            if let s = selection, let i = p.layers.firstIndex(where: { $0.id == s }) {
                l.group = p.layers[i].group
                p.layers.insert(l, at: i + 1)
            } else { p.layers.append(l) }
        }
        selection = l.id
    }

    func addText(_ text: String = "Your text", size: Double = 140, y: Double = 0, look: [String] = []) {
        var l = Layer(name: text, kind: .text)
        l.text = text
        l.size = size
        if y != 0 { l[.y] = Animated(y) }
        for e in look.compactMap(EffectSpec.named) { l.addEffect(e.make()) }
        add(l)
        fresh = l.id
        panel = .content
    }
    func addShape(_ s: ShapeKind) { var l = Layer(name: s.rawValue.capitalized, kind: .shape); l.shape = s; l.color = Color.accent.rgba; add(l); panel = .content }
    func addNull() {
        var l = Layer(name: "Null", kind: .null)
        l.start = 0
        l.duration = project.duration
        add(l, at: 0)
    }
    func addAdjustment() { var l = Layer(name: "Adjustment", kind: .adjustment); l.duration = max(project.duration - time, 1); add(l); panel = .effects }

    /// Makes a null that carries every top-level layer without a parent, ready for camera shakes.
    func rigAll() {
        var rig = Layer(name: "Camera rig", kind: .null)
        rig.duration = project.duration
        edit { p in
            for i in p.layers.indices where p.layers[i].parent == nil && p.layers[i].group == nil && p.layers[i].isVisual && p.layers[i].kind != .adjustment { p.layers[i].parent = rig.id }
            p.layers.append(rig)
        }
        selection = rig.id
        panel = .move
    }

    /// `sound` takes only what can be heard, also from a video.
    func importFile(_ url: URL, title: String, sound: Bool = false) async {
        busy = "Adding \(title)"
        defer { busy = nil }
        do {
            let name = try await Task.detached { try Files.importMedia(url) }.value
            var l = try await Media.layer(for: name, title: title)
            if sound {
                guard l.hasSpeed else { message = "There is no sound in \(title)."; return }
                l.kind = .audio
            }
            // In track workspaces clips line up after each other, as in any fast cutter.
            let isMain = l.kind == .video || l.kind == .image
            let end = project.layers.filter { ($0.kind == .video || $0.kind == .image) && $0.group == nil }.map(\.end).max()
            l.start = project.layout.timeline == .tracks && isMain ? end ?? 0 : time
            add(l, at: l.start)
        } catch { message = "Could not add \(title). \(error.localizedDescription)" }
    }

    /// Another file in the same place, with the same timing, movement and effects.
    func replaceClip(_ url: URL) async {
        guard let id = selection, unlocked else { return }
        busy = "Replacing the clip"
        defer { busy = nil }
        do {
            let name = try await Task.detached { try Files.importMedia(url) }.value
            let clip = try await Media.layer(for: name, title: "")
            edit { $0[id]?.take(clip) }
        } catch { message = "Could not use that file. \(error.localizedDescription)" }
    }

    var unlocked: Bool {
        guard let l = layer, l.locked else { return true }
        message = "“\(l.name)” is locked. Unlock it in Edit."
        return false
    }

    func split() {
        guard let id = selection, unlocked else { return }
        guard layer?.kind != .group else { message = "Open the group's members to split them."; return }
        let t = time
        var right: UUID?
        edit { right = $0.split(id, at: t) }
        if let right { selection = right } else { message = "Move the playhead inside the layer to split it." }
    }
    func delete(ripple: Bool = false) {
        guard let id = selection, unlocked else { return }
        edit { ripple ? $0.rippleDelete(id) : $0.remove(id) }
        selection = nil
    }
    func copy() {
        guard let l = layer else { return }
        Self.clipboard.layers = project.copy(l.id)
        if !l.effects.isEmpty { Self.clipboard.take(l) }
        message = "Copied"
    }
    func paste() { let at = time; put(Self.clipboard.layers) { $0.paste($1, at: at) } }
    func copyEffects() { if let l = layer { Self.clipboard.take(l); message = "Effects copied" } }
    func pasteEffects() { if let look = Self.clipboard.look { editLayer { $0.apply(look) } } }
    func pasteEffectsEverywhere() {
        guard let look = Self.clipboard.look else { return }
        var n = 0
        edit { n = $0.addEffects(look, toClipsExcept: Self.clipboard.source) }
        message = n == 0 ? "There are no other unlocked clips." : "Added the effects to \(n) clip\(n == 1 ? "" : "s")"
    }
    func duplicate() { if let id = selection, put(project.copy(id), { $0.duplicate(id, $1) }) { message = "Duplicated. The copy is right above." } }
    /// Every copy gets its own cutout frames, so correcting one never changes the other.
    @discardableResult private func put(_ layers: [Layer], _ place: (inout Project, [Layer]) -> UUID?) -> Bool {
        do {
            let items = try layers.map { l in var l = l; l.cutout = try l.cutout.map(MatteStore.duplicate); return l }
            var new: UUID?
            edit { new = place(&$0, items) }
            if let new { selection = new }
            return new != nil
        } catch { message = error.localizedDescription; return false }
    }
    func reorder(_ step: Int) {
        guard let id = selection, unlocked else { return }
        edit { p in
            guard let i = p.layers.firstIndex(where: { $0.id == id }) else { return }
            let peers = p.layers.indices.filter { p.layers[$0].group == p.layers[i].group }
            guard let at = peers.firstIndex(of: i), peers.indices.contains(at + step) else { return }
            p.layers.swapAt(i, peers[at + step])
        }
    }

    /// Moves a layer up or down in the list, past others of the same group. Returns how far it got.
    @discardableResult func restack(_ id: UUID, by steps: Int) -> Int {
        var left = steps
        edit("stack\(id)") { p in
            while left != 0 {
                guard let i = p.layers.firstIndex(where: { $0.id == id }), !p.layers[i].locked else { break }
                let peers = p.layers.indices.filter { p.layers[$0].group == p.layers[i].group }
                guard let at = peers.firstIndex(of: i), peers.indices.contains(at + left.signum()) else { break }
                p.layers.swapAt(i, peers[at + left.signum()])
                left -= left.signum()
            }
        }
        return steps - left
    }

    var muted: Bool { layer.map { $0.hasSpeed && $0[.volume].keys.isEmpty && $0[.volume].value == 0 } ?? false }
    func toggleMute() {
        guard let l = layer, l.hasSpeed, unlocked else { return }
        let back = silenced[l.id] ?? Animated(100), off = muted
        if !off { silenced[l.id] = l[.volume] }
        editLayer { $0[.volume] = off ? back : Animated(0) }
    }
    private var clips: [Layer] { project.layers.filter { $0.kind == .video } }
    var clipsMuted: Bool { let all = clips; return !all.isEmpty && all.allSatisfy { $0[.volume].keys.isEmpty && $0[.volume].value == 0 } }
    /// The sound of every clip off, or back to what it was. Music stays.
    func muteClips() {
        let all = clips.filter { !$0.locked }, off = clipsMuted
        guard !all.isEmpty else { message = "There is no video clip with sound yet."; return }
        if !off { for l in all where !(l[.volume].keys.isEmpty && l[.volume].value == 0) { silenced[l.id] = l[.volume] } }
        edit { p in for l in all { p[l.id]?[.volume] = off ? silenced[l.id] ?? Animated(100) : Animated(0) } }
    }
    /// Cuts away everything before or after the playhead.
    func trim(start: Bool) {
        guard let l = layer, unlocked else { return }
        let t = time
        guard t > l.start + project.frame / 2, t < l.end - project.frame / 2 else { message = "Move the playhead inside the layer to cut it there."; return }
        edit { start ? $0.trimStart(l.id, to: t) : $0.trimEnd(l.id, to: t) }
    }
    /// To the edge of the selected layer first, then to the end of the project.
    func goToEdge(start: Bool) {
        let last = project.duration - project.frame
        guard let l = layer else { return scrub(start ? 0 : last) }
        if start { scrub(time > l.start + tolerance ? l.start : 0) } else { scrub(time < l.end - project.frame - tolerance ? l.end - project.frame : last) }
    }
    func addSticker(_ s: String) {
        var l = Layer(name: s, kind: .text)
        l.text = s
        l.size = 320
        add(l)
    }

    func extractAudio() {
        guard let l = layer, l.kind == .video, unlocked else { return }
        var a = l
        a.id = UUID()
        a.kind = .audio
        a.name = l.name + " sound"
        a.effects = []
        a.wires = [Wire(from: Wire.source, to: Wire.output)]
        a.cutout = nil
        a.parent = nil
        edit { p in
            p.layers.insert(a, at: 0)
            p[l.id]?[.volume] = Animated(0)
        }
        selection = a.id
    }

    func freeze() async {
        guard let l = layer, l.kind == .video, let name = l.media, local >= 0, local < l.duration else { message = "Move the playhead over a video first."; return }
        guard unlocked else { return }
        let t = time, at = local   // both may move on while the frame is read
        busy = "Freezing this frame"
        defer { busy = nil }
        do {
            let image = try await Self.still(name, l.sourceTime(at))
            guard let data = UIImage(cgImage: image).pngData() else { return }
            let temp = URL.temporaryDirectory.appending(path: UUID().uuidString + ".png")
            try data.write(to: temp)
            defer { try? FileManager.default.removeItem(at: temp) }
            // Everything else stays as it was, or the picture would jump when it freezes.
            var f = l
            f.id = UUID()
            f.name = "Freeze"
            f.kind = .image
            f.media = try Files.importMedia(temp)
            f.mediaTurns = 0
            f.trim = 0
            f.slowMotion = .off
            f.cutout = try l.cutout.flatMap { try MatteStore.still($0, l.sourceFrame(at)) }
            f.shiftKeys(by: -at)
            f.start = t
            f.duration = 1
            edit { p in
                let right = p.split(l.id, at: t)
                // Make room so the clip continues after the held frame.
                if let right { p.move(right, to: t + f.duration) }
                p.layers.insert(f, at: (p.layers.firstIndex { $0.id == l.id } ?? 0) + 1)
            }
            selection = f.id
        } catch { message = error.localizedDescription }
    }

    static func still(_ name: String, _ t: Double) async throws -> CGImage {
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: Files.media(name)))
        g.appliesPreferredTrackTransform = true
        g.requestedTimeToleranceBefore = .zero
        g.requestedTimeToleranceAfter = .zero
        return try await g.image(at: cm(t)).image
    }

    /// Studies the clip for the effect that asks for it. The effect says what comes of it.
    func study(_ e: Effect) {
        guard working == nil, let l = layer, l.kind == .video, let name = l.media, let used = Captions.used(by: l) else { message = "Put this effect on a video clip."; return }
        let turns = l.mediaTurns, now = min(max(local, 0), l.duration), canvas = project.canvas, end = l.mediaDuration > 0 ? min(used.upperBound, l.mediaDuration) : used.upperBound
        func value(_ key: String) -> Double { e.params[key]?.at(now) ?? EffectSpec.named(e.type)?.params.first { $0.key == key }?.normal ?? 0 }
        let spot = CGPoint(x: value("X") / 100, y: value("Y") / 100), side = value("Box") / 100, calm = value("Steadiness") / 100 * 0.6, from = e.type == "Object Tracking" ? l.sourceTime(now) : used.lowerBound
        guard end - from > 0.1 else { message = "Move the playhead to where it should begin."; return }
        pause()
        let words = e.type == "Stabilizer" ? "Studying the clip" : "Following"
        busy = words + ". Tap to stop."
        let step: (Double) -> Void = { [weak self] done in Task { @MainActor [weak self] in if self?.working != nil { self?.busy = "\(words) \(Int(min(max(done, 0), 1) * 100))%. Tap to stop." } } }
        working = Task {
            defer { working = nil; busy = nil }
            do {
                let job = Task.detached(priority: .userInitiated) { () -> Follow.Found in
                    switch e.type {
                    case "Object Tracking": return try await Follow.object(name, turns: turns, from...end, at: spot, side: side, step)
                    case "Face Tracking": return try await Follow.face(name, turns: turns, from...end, step)
                    default:
                        let steps = try await Follow.wander(name, turns: turns, from...end, step)
                        return Follow.Found(steps: steps, aspect: 1)
                    }
                }
                let found = try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
                try Task.checkCancellation()
                guard let clip = project[l.id] else { return }   // it may be gone by now
                if e.type == "Stabilizer" {
                    try Follow.Shelf.shared.keep(found.steps, name)
                    redraw()
                    message = "The clip is steady now. Zoom hides the edges."
                } else {
                    let null = Follow.follower(found, of: clip, canvas: canvas, steadiness: calm)
                    edit { p in p.layers.insert(null, at: p.layers.firstIndex { $0.id == clip.id }.map { $0 + 1 } ?? p.layers.count) }
                    message = (found.lost ? "It was lost on the way, so the follower stops there. " : "") + "Choose “Follower” as the parent of a text or a picture, and it goes along."
                }
            } catch { if !(error is CancellationError) { message = error.localizedDescription } }
        }
    }

    func findBeats() async {
        guard let l = layer, l.hasSpeed, let name = l.media else { message = "Select a song or a clip with sound."; return }
        busy = "Finding beats"
        defer { busy = nil }
        do {
            let hits = try await Task.detached { try await Beats.find(in: Files.media(name)) }.value
            var out: [Double] = []
            for s in l.segments() { out += hits.filter { $0 >= s.source && $0 < s.source + s.length * s.rate }.map { l.start + s.local + ($0 - s.source) / s.rate } }
            let moved = (project[l.id]?.start ?? l.start) - l.start   // the clip may have been dragged meanwhile
            out = out.map { $0 + moved }
            edit { $0.beats = out }
            message = out.isEmpty ? "No clear beats found. Tap the marker button to add your own." : "\(out.count) beat\(out.count == 1 ? "" : "s") marked"
        } catch { message = error.localizedDescription }
    }
    func toggleBeat() {
        let t = time, tol = tolerance
        edit { p in if let i = p.beats.firstIndex(where: { abs($0 - t) <= tol }) { p.beats.remove(at: i) } else { p.beats = (p.beats + [t]).sorted() } }
    }
    func cutToBeats() {
        guard let id = selection, unlocked else { return }
        var n = 0
        edit { n = $0.splitAtBeats(id) }
        message = n == 0 ? "No beat markers fall inside this layer." : "Split at \(n) beat\(n == 1 ? "" : "s")"
    }

    func caption() async {
        guard let l = layer else { return }
        busy = "Listening on this device"
        defer { busy = nil }
        do {
            let lines = try await Captions.make(for: l), moved = (project[l.id]?.start ?? l.start) - l.start   // dragged meanwhile
            edit { p in
                for line in lines {
                    var t = Layer(name: line.text, kind: .text)
                    t.text = line.text
                    t.size = 84
                    t.start = max(line.start + moved, 0)
                    t.duration = line.end - line.start
                    t[.y] = Animated(p.canvas.height * 0.34)
                    p.layers.append(t)
                }
            }
            message = "Added \(lines.count) caption\(lines.count == 1 ? "" : "s")"
        } catch { message = error.localizedDescription }
    }

    func saveFrame() async {
        busy = "Saving this frame"
        defer { busy = nil }
        do {
            let t = try await Timeline.build(project)
            let g = AVAssetImageGenerator(asset: t.composition)
            g.videoComposition = t.video(project, height: project.height, final: true)
            g.requestedTimeToleranceBefore = .zero
            g.requestedTimeToleranceAfter = .zero
            let image = UIImage(cgImage: try await g.image(at: cm(min(time, project.duration - project.frame))).image)
            try await Exporter.saveToPhotos { PHAssetChangeRequest.creationRequestForAsset(from: image) }
            message = "Frame saved to Photos"
        } catch { message = error.localizedDescription }
    }

    // MARK: Playback

    private struct Timing: Equatable { var id: UUID; var a, b, c, d: Double; var media: String?; var slow: SlowMotion; var speed, volume: Animated; var time: [Double] = [] /* what effects ask of the decoders */ }
    private static func timing(_ p: Project) -> [Timing] {
        [Timing(id: p.id, a: p.duration, b: 0, c: 0, d: Hearing.wanted(p) ? 1 : 0, slow: .off, speed: Animated(1), volume: Animated(1))]
            + p.layers.filter { $0.hasSpeed && !$0.hidden }.map {
                Timing(id: $0.id, a: $0.start, b: $0.duration, c: $0.trim, d: $0.mediaFPS, media: $0.media, slow: $0.slowMotion, speed: $0[.speed], volume: $0[.volume],
                       time: [Timeline.holds($0) ? Renderer.setting("Time Quantization", $0, 0)?("Steps a second") ?? 0 : 0] + (Renderer.slices($0, 0).map { [Double($0.count), $0.delay] } ?? []))
            }
    }

    private func refresh() {
        guard left == nil else { return }
        if Self.timing(project) != built { rebuild() } else { redraw() }
    }

    /// Swapping the video composition redraws the paused frame without touching the decoders.
    func redraw() {
        guard let timeline, let item = player.currentItem else { return }
        item.videoComposition = timeline.video(project, height: min(project.height, 540), fps: playing ? min(project.fps, 60) : project.fps, final: !playing)
    }

    private func rebuild() {
        building?.cancel()
        loading = true
        building = Task {
            try? await Task.sleep(for: .milliseconds(built.isEmpty ? 0 : 120))   // let a drag settle
            guard !Task.isCancelled else { return }
            let snapshot = project
            do {
                let t = try await Timeline.build(snapshot)
                guard !Task.isCancelled else { return }
                let resume = playing
                timeline = t
                built = Self.timing(snapshot)
                let item = AVPlayerItem(asset: t.composition)
                item.videoComposition = t.video(project, height: min(project.height, 540), fps: resume ? min(project.fps, 60) : project.fps, final: !resume)
                item.audioMix = t.audioMix
                item.audioTimePitchAlgorithm = .spectral
                hold(true)
                player.replaceCurrentItem(with: item)
                seeking = false
                await player.seek(to: cm(min(time, project.duration - project.frame)), toleranceBefore: .zero, toleranceAfter: .zero)
                hold(false)
                if resume { player.play() }
            } catch { if !(error is CancellationError) { message = "Preview failed. \(error.localizedDescription)" } }
            loading = false
        }
    }

    private func tick(_ t: Double) {
        guard playing, !seeking, t.isFinite else { return }
        time = t
        if t >= project.duration - project.frame { pause() }
    }

    nonisolated static func stopsSound(_ n: Notification) -> Bool {
        if n.name == AVAudioSession.interruptionNotification { return n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue }
        return n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
    }

    func toggle() { playing ? pause() : play() }
    func play() {
        if time >= project.duration - project.frame * 1.5 { scrub(0) }
        playing = true
        redraw()
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        try? AVAudioSession.sharedInstance().setActive(true)
        player.play()
    }
    func pause() {
        guard playing else { return }
        playing = false
        player.pause()
        redraw()
    }

    /// Always stops playback first, so moving the timeline can never start sound.
    func scrub(_ t: Double) {
        pause()
        time = min(max(t, 0), project.duration)
        wanted = time
        chase()
    }
    private func chase() {
        guard !seeking, let t = wanted else { return }
        wanted = nil
        seeking = true
        player.seek(to: cm(min(t, project.duration - project.frame)), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in self?.seeking = false; self?.chase() }
        }
    }
    func step(_ frames: Int) { scrub(((time * Double(project.fps)).rounded() + Double(frames)) / Double(project.fps)) }
    func jumpKey(_ direction: Int) {
        guard let l = layer else { return }
        let keys = l.keyTimes.map { $0 + l.start }
        if let t = direction > 0 ? keys.first(where: { $0 > time + tolerance }) : keys.last(where: { $0 < time - tolerance }) { scrub(t) }
    }
}
