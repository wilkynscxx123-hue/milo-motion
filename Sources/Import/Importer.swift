import Foundation

/// A project or preset from Alight Motion, Maki Motion or After Effects, opened but not yet turned into layers.
/// The kind is told by what is inside the file, never by its name.
final class ImportFile {
    enum Scene { case alight(Node), composition(AfterEffects, Int), preset(AfterEffects) }

    let name: String
    private(set) var app = ""
    private(set) var scenes: [(name: String, scene: Scene)] = []
    private var zip: Zip?
    private var fonts: [String: String] = [:]

    init(_ url: URL) throws {
        name = Files.title(url.deletingPathExtension().lastPathComponent)
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        // Mapped, so a big zip with clips inside is not loaded into memory. The copy outlives the file.
        let copy = URL.temporaryDirectory.appending(path: "import-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: url, to: copy)
        defer { try? FileManager.default.removeItem(at: copy) }
        let data = try Data(contentsOf: copy, options: .alwaysMapped)
        var failure: Error?
        if data.starts(with: [0x50, 0x4B]) {
            let z = try Zip(data)
            zip = z
            let wanted = z.entries.filter { e in
                let n = e.name.lowercased()
                return !n.contains("__macosx") && [".xml", ".aep", ".aepx", ".ffx"].contains { n.hasSuffix($0) }
            }
            for e in z.entries.filter({ [".ttf", ".otf"].contains(($0.name as NSString).lastPathComponent.lowercased().suffix(4)) }).prefix(40) {
                guard let d = try? z.data(e, limit: 40 << 20), let font = Typeface.install(d) else { continue }
                // Inside the file they are numbered: 1_Name.ttf.
                let file = (e.name as NSString).lastPathComponent.lowercased()
                fonts[file] = font
                if let cut = file.firstIndex(of: "_"), file[..<cut].allSatisfy(\.isNumber) { fonts[String(file[file.index(after: cut)...])] = font }
            }
            for e in wanted.prefix(50) {
                do { try read(z.data(e, limit: 200 << 20), (e.name as NSString).lastPathComponent, wanted.count > 1) } catch { failure = failure ?? error }
            }
        } else {
            guard size < 400 << 20 else { throw ImportProblem.tooBig }
            try read(data, name, false)
        }
        guard !scenes.isEmpty else { throw failure ?? ImportProblem.unknown }
    }

    private func read(_ data: Data, _ file: String, _ several: Bool) throws {
        if data.starts(with: Data("RIFX".utf8)) {
            let (form, root) = try Chunk.read(data)
            effects(try AfterEffects(form: form, root: root), file, several)
            return
        }
        // Everything else has to be XML. The first bytes may be a byte order mark or blank lines.
        guard String(decoding: data.prefix(200), as: UTF8.self).contains("<") else { throw ImportProblem.unknown }
        let root = try Node.read(data)
        if root.name == "AfterEffectsProject" {
            effects(try AfterEffects(form: "Egg!", root: Chunk.read(root)), file, several)
            return
        }
        func scene(_ n: Node, _ depth: Int) -> Node? { n.name == "scene" ? n : depth > 6 ? nil : n.children.lazy.compactMap { scene($0, depth + 1) }.first }
        guard let found = scene(root, 0) else { throw ImportProblem.unknown }
        app = found["am"] == "app.makimotion" ? "Maki Motion" : "Alight Motion"
        let title = found["title"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        scenes.append((title.isEmpty ? (file as NSString).deletingPathExtension : title, .alight(found)))
    }

    private func effects(_ ae: AfterEffects, _ file: String, _ several: Bool) {
        app = "After Effects"
        let title = (file as NSString).deletingPathExtension
        if ae.isPreset { scenes.append((several ? title : name, .preset(ae))) }
        else { for i in ae.comps.indices { scenes.append((ae.comps[i].name, .composition(ae, i))) } }
    }

    func build(_ i: Int) throws -> Imported {
        var out: Imported
        switch scenes[i].scene {
        case .alight(let n): out = try AlightMotion.read(n, name: scenes[i].name, fonts: fonts)
        case .composition(let ae, let c): out = try ae.project(ae.comps[c])
        case .preset(let ae): out = try ae.look(named: scenes[i].name)
        }
        out.project.name = String(out.project.name.prefix(80))
        return out
    }

    /// Takes the clips that travel inside the same file.
    func unpack(_ out: inout Imported) async {
        guard let zip else { return }
        // A small file can claim to hold far more than it weighs, so clips only come along while the phone keeps room to spare.
        let disk = try? URL.temporaryDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        let free = max(Int(disk?.volumeAvailableCapacityForImportantUsage ?? 0), disk?.volumeAvailableCapacity ?? 0)
        var room = min(free - 1 << 30, 16 << 30)
        for wanted in out.missing.keys.sorted() {
            guard !Task.isCancelled else { return }
            let plain = ImportFile.plain(wanted)
            guard let e = zip.entries.first(where: { !$0.name.lowercased().contains("__macosx") && ImportFile.plain($0.name) == plain }), e.size > 0, e.size < 2 << 30 else { continue }
            guard e.size <= room else { out.notes.drop("Clips that need more free space on this phone"); continue }
            room -= e.size
            let kind = (e.name as NSString).pathExtension.filter { $0.isLetter || $0.isNumber }.prefix(8)
            let temp = URL.temporaryDirectory.appending(path: UUID().uuidString + "." + kind)
            defer { try? FileManager.default.removeItem(at: temp) }
            do {
                try zip.save(e, to: temp)
                try await out.use(temp, for: wanted)
            } catch { continue }   // it stays on the list of missing clips
        }
    }

    fileprivate static func plain(_ path: String) -> String {
        (path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? path).precomposedStringWithCanonicalMapping.lowercased()
    }
}

extension Imported {
    /// Gives a clip to every layer that waits for it.
    mutating func use(_ url: URL, for name: String) async throws {
        let stored = try await Task.detached { try Files.importMedia(url) }.value
        let found = try await Media.layer(for: stored, title: name)
        for id in missing[name] ?? [] { project[id]?.take(found) }
        missing[name] = nil
        project.mend()
    }

    /// Matches chosen files by name. A single file goes to a single missing clip whatever it is called. Returns how many fitted.
    mutating func find(_ urls: [URL]) async -> Int {
        var used = 0
        for u in urls {
            let file = ImportFile.plain(u.lastPathComponent), stem = (file as NSString).deletingPathExtension
            let name = missing.keys.first { ImportFile.plain($0) == file }
                ?? missing.keys.first { (ImportFile.plain($0) as NSString).deletingPathExtension == stem }
                ?? (urls.count == 1 && missing.count == 1 ? missing.keys.first : nil)
            if let name, (try? await use(u, for: name)) != nil { used += 1 }
        }
        return used
    }
}

extension Layer {
    /// Swaps the clip and keeps everything done to it.
    mutating func take(_ clip: Layer) {
        media = clip.media
        mediaDuration = clip.mediaDuration
        mediaFPS = clip.mediaFPS
        mediaTurns = clip.mediaTurns
        cutout = nil
        // Sound taken from a video stays sound.
        if !(kind == .audio && clip.kind == .video) { kind = clip.kind }
        if hasSpeed {
            if trim >= mediaDuration - 0.05 { trim = 0 }
            fitToMedia()
        }
    }
}
