import Foundation
import Observation
import CryptoKit

enum Files {
    static let root: URL = {
        let base = URL.applicationSupportDirectory.appending(path: "Milo")
        for d in ["Projects", "Unsaved", "Media", "Mattes", "Paths"] {
            try? FileManager.default.createDirectory(at: base.appending(path: d), withIntermediateDirectories: true)
        }
        return base
    }()
    static var projects: URL { root.appending(path: "Projects") }
    static var unsaved: URL { root.appending(path: "Unsaved") }
    static var mattes: URL { root.appending(path: "Mattes") }
    static var paths: URL { root.appending(path: "Paths") }
    /// Names come from project files, so nothing in one may point outside the media folder.
    static func media(_ name: String) -> URL {
        let last = (name as NSString).lastPathComponent
        return root.appending(path: "Media").appending(path: last.isEmpty || last.hasPrefix(".") || last == "/" ? "missing" : last)
    }

    /// A project name made safe for a file: no folders, no hidden files, and short enough for the disk.
    static func title(_ name: String) -> String {
        var out = String(name.unicodeScalars.map { "/:\\".unicodeScalars.contains($0) || CharacterSet.controlCharacters.contains($0) ? "-" : Character($0) })
        while out.utf8.count > 120 { out.removeLast() }
        out = out.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return out.isEmpty ? "Milo Motion" : out
    }

    /// Empties the temporary folder, where shared exports and half-finished copies would otherwise pile up.
    static func clearTemporary() {
        for f in (try? FileManager.default.contentsOfDirectory(at: .temporaryDirectory, includingPropertiesForKeys: nil)) ?? [] { try? FileManager.default.removeItem(at: f) }
    }

    /// Copies a file in under its content hash, so the same clip is stored once and matches across devices.
    static func importMedia(_ url: URL) throws -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 4 << 20), !data.isEmpty { hash.update(data: data) }
        let name = hash.finalize().prefix(16).map { String(format: "%02x", $0) }.joined() + "." + url.pathExtension.lowercased()
        let to = media(name), size = { (f: URL) in (try? FileManager.default.attributesOfItem(atPath: f.path))?[.size] as? Int }
        // The name stands for the content, so a file of another length is a copy that was cut short.
        if let there = size(to), there == size(url) { return name }
        // Copied under another name first: if the app stops halfway, the half file is never taken for the clip.
        let part = media(UUID().uuidString + ".part")
        defer { try? FileManager.default.removeItem(at: part) }
        try FileManager.default.copyItem(at: url, to: part)
        try? FileManager.default.removeItem(at: to)
        try FileManager.default.moveItem(at: part, to: to)
        return name
    }
}

/// The project list on this device. Built-in storage is capped; projects kept in Drive do not count.
@MainActor @Observable
final class Library {
    static let limit = 500_000

    enum Problem: LocalizedError {
        case full
        var errorDescription: String? { "Built-in storage is full (500 KB). Sign in with Google or delete a project. Your latest edits are kept on this device." }
    }

    private(set) var projects: [Project] = []
    private(set) var unreadable = 0
    /// Ids that live in Drive. Set by DriveSync.
    var inDrive: Set<UUID> = [] { didSet { if inDrive != oldValue { refresh() } } }   // reading every project again is slow
    private(set) var unsaved: Set<UUID> = []
    /// Called after every save, so the account can catch up.
    var onSave: () -> Void = {}
    private let folder: URL, spare: URL

    init(folder: URL = Files.projects, spare: URL = Files.unsaved) {
        self.folder = folder
        self.spare = spare
        refresh()
    }

    var used: Int { usage(excluding: nil) }

    private func usage(excluding id: UUID?) -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { sum, f in
            let owner = UUID(uuidString: f.deletingPathExtension().lastPathComponent)
            if let owner, owner == id || inDrive.contains(owner) { return sum }
            return sum + ((try? f.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
    }

    private func file(_ id: UUID, _ dir: URL) -> URL { dir.appending(path: id.uuidString + ".json") }

    func refresh() {
        func load(_ dir: URL) -> [Project] {
            ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).compactMap { url in
                guard let data = try? Data(contentsOf: url), let p = try? Project.read(data) else { unreadable += 1; return nil }
                return p
            }
        }
        unreadable = 0
        let waiting = load(spare)
        unsaved = Set(waiting.map(\.id))
        projects = (load(folder).filter { !unsaved.contains($0.id) } + waiting).sorted { $0.updated > $1.updated }
    }

    /// Never drops work: a save that does not fit under the limit is parked next to the last good version.
    func save(_ project: Project) throws {
        let data = try JSONEncoder().encode(project)
        let fits = inDrive.contains(project.id) || usage(excluding: project.id) + data.count <= Self.limit
        try data.write(to: file(project.id, fits ? folder : spare), options: .atomic)
        if fits { try? FileManager.default.removeItem(at: file(project.id, spare)); unsaved.remove(project.id) } else { unsaved.insert(project.id) }
        // Only this project changed. Reading all of them again after every edit would slow a full library down.
        projects.removeAll { $0.id == project.id }
        projects.insert(project, at: projects.firstIndex { $0.updated <= project.updated } ?? projects.count)
        onSave()
        if !fits { throw Problem.full }
    }

    /// Tries parked projects again after space was freed.
    func retryUnsaved() {
        for p in projects where unsaved.contains(p.id) { try? save(p) }
    }

    func create(_ project: Project) throws {
        let size = try JSONEncoder().encode(project).count
        guard used + size <= Self.limit, unsaved.isEmpty else { throw Problem.full }
        try save(project)
    }

    func duplicate(_ project: Project) throws {
        var copy = project
        copy.id = UUID()
        copy.name += " copy"
        copy.updated = Date()
        for i in copy.layers.indices { copy.layers[i].cutout = try copy.layers[i].cutout.map { try MatteStore.duplicate($0) } }
        try create(copy)
    }

    func delete(_ id: UUID) {
        for d in [folder, spare] { try? FileManager.default.removeItem(at: file(id, d)) }
        refresh()
        retryUnsaved()
    }

    /// Removes media and mattes nothing uses. Skipped if any project could not be read, since it may still need them.
    func cleanUp(keeping fonts: [String]) {
        guard unreadable == 0 else { return }
        let layers = projects.flatMap(\.layers)
        let media = Set(layers.compactMap(\.media)), mattes = Set(layers.compactMap { $0.cutout?.id.uuidString })
        func sweep(_ dir: URL, keep: Set<String>) {
            for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] where !keep.contains(f.lastPathComponent) {
                try? FileManager.default.removeItem(at: f)
            }
        }
        sweep(Files.root.appending(path: "Media"), keep: media)
        sweep(Files.mattes, keep: mattes)
        sweep(Files.paths, keep: Set(media.map { Follow.Shelf.file($0).lastPathComponent }))
        sweep(Files.root.appending(path: "Fonts"), keep: Set((layers.map(\.font) + fonts).map { $0 + ".ttf" }))
    }
}

/// Saved curves, looks and workspace layouts, shared by all projects.
struct Look: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var props: [String: Animated] = [:]
    var effects: [Effect] = []
    var wires: [Wire] = []
}
struct NamedEase: Codable, Equatable, Identifiable { var id = UUID(); var name: String; var ease: Ease }

@MainActor @Observable
final class Presets {
    static let shared = Presets()
    var looks: [Look] { didSet { store(looks, "looks") } }
    var curves: [NamedEase] { didSet { store(curves, "curves") } }
    var workspaces: [Workspace] { didSet { store(workspaces, "workspaces") } }
    var recent: [String] { didSet { store(recent, "effects.recent") } }
    var favorites: [String] { didSet { store(favorites, "effects.favorites") } }
    /// Fonts the person brought in themselves. They stay, also while no title uses them.
    var fonts: [String] { didSet { store(fonts, "fonts") } }
    var recentFonts: [String] { didSet { store(recentFonts, "fonts.recent") } }
    var favoriteFonts: [String] { didSet { store(favoriteFonts, "fonts.favorites") } }

    /// What travels with the account.
    struct Kept: Codable, Equatable { var looks: [Look], curves: [NamedEase], workspaces: [Workspace], recent: [String], favorites: [String]
        var fonts: [String]?, recentFonts: [String]?, favoriteFonts: [String]?   // missing in what older versions saved
    }
    var kept: Kept { Kept(looks: looks, curves: curves, workspaces: workspaces, recent: recent, favorites: favorites, fonts: fonts, recentFonts: recentFonts, favoriteFonts: favoriteFonts) }
    var onChange: () -> Void = {}
    private(set) var dirty = false { didSet { disk.set(dirty, forKey: "presets.dirty") } }           // changed here since it was last saved
    private(set) var stamp: String? { didSet { disk.set(stamp, forKey: "presets.stamp") } }         // the version this device has seen
    private var quiet = false
    private let disk: UserDefaults

    /// Takes the account's version. Changes made here as well are kept next to it.
    func take(_ theirs: Kept, _ stamp: String) {
        let mine = kept, both = dirty
        var k = theirs
        if both {
            k.looks += mine.looks.filter { m in !theirs.looks.contains { $0.id == m.id } }
            k.curves += mine.curves.filter { m in !theirs.curves.contains { $0.id == m.id } }
            k.workspaces += mine.workspaces.filter { m in !theirs.workspaces.contains { $0.name == m.name } }
            k.recent = mine.recent + theirs.recent.filter { !mine.recent.contains($0) }
            k.favorites += mine.favorites.filter { !theirs.favorites.contains($0) }
            func join(_ a: [String]?, _ b: [String]?) -> [String] { (a ?? []) + (b ?? []).filter { a?.contains($0) != true } }
            k.fonts = join(theirs.fonts, mine.fonts)
            k.recentFonts = join(mine.recentFonts, theirs.recentFonts)
            k.favoriteFonts = join(theirs.favoriteFonts, mine.favoriteFonts)
        }
        set(k)
        self.stamp = stamp
        dirty = both && k != theirs
    }
    func sent(_ k: Kept, _ stamp: String) { self.stamp = stamp; dirty = kept != k }
    func clear() { set(Kept(looks: [], curves: [], workspaces: [], recent: [], favorites: [], fonts: [], recentFonts: [], favoriteFonts: [])); stamp = nil; dirty = false }
    private func set(_ k: Kept) {
        quiet = true
        defer { quiet = false }
        looks = k.looks; curves = k.curves; workspaces = k.workspaces; recent = k.recent; favorites = k.favorites
        fonts = k.fonts ?? fonts; recentFonts = k.recentFonts ?? recentFonts; favoriteFonts = k.favoriteFonts ?? favoriteFonts
    }

    init(_ disk: UserDefaults = .standard) {
        self.disk = disk
        let was = disk.object(forKey: "presets.dirty") as? Bool
        func load<T: Decodable>(_ key: String) -> [T] {
            disk.data(forKey: key).flatMap { try? JSONDecoder().decode([T].self, from: $0) } ?? []
        }
        looks = load("looks")
        curves = load("curves")
        workspaces = load("workspaces")
        recent = load("effects.recent")
        favorites = load("effects.favorites")
        fonts = load("fonts")
        recentFonts = load("fonts.recent")
        favoriteFonts = load("fonts.favorites")
        stamp = disk.string(forKey: "presets.stamp")
        // Versions before accounts never marked anything as changed.
        dirty = was ?? !(looks.isEmpty && curves.isEmpty && workspaces.isEmpty && favorites.isEmpty)
    }
    private func store<T: Encodable>(_ v: T, _ key: String) {
        disk.set(try? JSONEncoder().encode(v), forKey: key)
        if !quiet { dirty = true; onChange() }
    }

    /// Built-in transitions are ordinary keyframes and effects, so they can be edited after applying.
    static let builtIn: [Look] = {
        func keys(_ a: Double, _ b: Double, _ d: Double, _ e: Ease) -> Animated { Animated(b, keys: [Key(time: 0, value: a, ease: e), Key(time: d, value: b)]) }
        func effect(_ type: String, _ values: [String: Animated]) -> Effect {
            var e = EffectSpec.named(type)!.make()
            e.params.merge(values) { $1 }
            return e
        }
        return [
            Look(name: "Fade in", props: [Prop.opacity.rawValue: keys(0, 100, 0.4, .smooth)]),
            Look(name: "Zoom punch", props: [Prop.scale.rawValue: keys(180, 100, 0.5, .snap)], effects: [effect("Zoom Blur", ["Amount": keys(40, 0, 0.35, .snap)])]),
            Look(name: "Whip left", props: [Prop.x.rawValue: keys(1500, 0, 0.45, .snap)], effects: [effect("Mirror Tile", [:]), effect("Directional Blur", ["Length": keys(160, 0, 0.4, .snap)])]),
            Look(name: "Spin in", props: [Prop.rotation.rawValue: keys(-180, 0, 0.6, .snap), Prop.scale.rawValue: keys(40, 100, 0.6, .overshoot)], effects: [effect("Mirror Tile", [:])]),
            Look(name: "Glitch in", effects: [effect("Glitch", ["Amount": keys(260, 0, 0.4, .step), "Split": keys(50, 0, 0.5, .smooth)])]),
            Look(name: "Flip in", props: [Prop.tiltY.rawValue: keys(80, 0, 0.5, .overshoot), Prop.opacity.rawValue: keys(0, 100, 0.15, .linear)]),
            Look(name: "Beat shake", effects: [effect("Mirror Tile", [:]), effect("Shake", ["Strength": keys(140, 0, 0.6, .snap), "Rotate": keys(8, 0, 0.6, .snap)])]),
        ]
    }()

    static let filters: [(String, [String: Double])] = [
        ("Warm film", ["Contrast": 94, "Saturation": 88, "Warmth": 45]), ("Cold steel", ["Contrast": 112, "Saturation": 70, "Warmth": -50]),
        ("Vivid", ["Contrast": 112, "Saturation": 150]), ("Mono", ["Saturation": 0, "Contrast": 115]),
        ("Night", ["Exposure": -0.7, "Saturation": 75, "Warmth": -35]), ("Faded", ["Contrast": 78, "Brightness": 6, "Saturation": 75]),
    ]
}

extension Layer {
    mutating func apply(_ look: Look) {
        props.merge(look.props) { $1 }
        // Copies straight chains in order; a wired look replaces the graph so its connections stay intact.
        var source = Layer(name: "", kind: .null)
        source.effects = look.effects
        source.wires = look.wires
        if look.wires.isEmpty || source.chain != nil {
            let order = source.chain?.compactMap { id in look.effects.first { $0.id == id } } ?? look.effects
            for var e in order { e.id = UUID(); addEffect(e) }
        } else {
            let ids = Dictionary(uniqueKeysWithValues: look.effects.map { ($0.id, UUID()) })
            effects = look.effects.map { var e = $0; e.id = ids[$0.id]!; return e }
            wires = look.wires.map { Wire(from: ids[$0.from] ?? $0.from, to: ids[$0.to] ?? $0.to, port: $0.port) }
        }
    }
}
