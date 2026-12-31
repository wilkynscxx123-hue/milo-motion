import Photos
import SwiftUI

struct LayoutSheet: View {
    var model: EditorModel
    @State private var name = ""
    private var work: Workspace { model.project.layout }

    var body: some View {
        NavigationStack {
            List { Group {
                Section {
                    ForEach(Workspace.Mode.allCases, id: \.self) { m in
                        choice(Workspace.preset(m).name, Workspace.hint(m), work.mode == m && work.name == Workspace.preset(m).name) { model.setLayout(.preset(m)) }
                    }
                } footer: { Text("Switching only rearranges the screen. Layers, keys, effects and wires stay as they are.") }
                if !Presets.shared.workspaces.isEmpty {
                    Section("Saved") {
                        ForEach(Presets.shared.workspaces, id: \.name) { w in choice(w.name, "Custom", work == w) { model.setLayout(w) } }
                            .onDelete { Presets.shared.workspaces.remove(atOffsets: $0) }
                    }
                }
                Section("Mix panels") {
                    Picker("Timeline", selection: bind(\.timeline)) { ForEach(Workspace.Timeline.allCases, id: \.self) { Text($0.rawValue) } }
                    Toggle("Tool names", isOn: bind(\.tools))
                    Toggle("Inspector always open", isOn: bind(\.inspector))
                    Toggle("Graph editor", isOn: bind(\.graph))
                    Toggle("Node canvas", isOn: bind(\.nodes))
                    Toggle("Presets and beat bar", isOn: bind(\.quickBar))
                    HStack {
                        TextField("Name this workspace", text: $name, prompt: .hint("Name this workspace"))
                        Button("Save") {
                            var w = work
                            w.name = name
                            w.mode = .hybrid
                            Presets.shared.workspaces.removeAll { $0.name == name }
                            Presets.shared.workspaces.append(w)
                            model.setLayout(w)
                            name = ""
                        }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }.listRowBackground(Color.raised) }.sheetStyle().navigationTitle("Workspace").navigationBarTitleDisplayMode(.inline).tint(.accent)
        }
    }

    private func choice(_ title: String, _ hint: String, _ on: Bool, _ tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            HStack { VStack(alignment: .leading, spacing: Gap.hair) { Text(title).foregroundStyle(Color.paper); Text(hint).font(.micro).foregroundStyle(Color.muted) }; Spacer(); if on { Image(systemName: "checkmark").foregroundStyle(Color.accent) } }.contentShape(Rectangle())
        }.accessibilityIdentifier("layout-\(title)")
    }

    /// Changing one panel turns the current preset into a hybrid.
    private func bind<T>(_ key: WritableKeyPath<Workspace, T>) -> Binding<T> {
        Binding(get: { work[keyPath: key] }, set: { v in var w = work; w[keyPath: key] = v; w.mode = .hybrid; w.name = "Custom mix"; model.setLayout(w) })
    }
}

struct ProjectSheet: View {
    @Bindable var model: EditorModel
    var body: some View {
        NavigationStack {
            Form { Group {
                TextField("Name", text: Binding(get: { model.project.name }, set: { v in model.edit("name") { $0.name = v } }))
                CanvasFields(width: bind(\.width, "w"), height: bind(\.height, "h"), fps: bind(\.fps, "fps"))
                ColorPicker("Background", selection: Binding(get: { Color(model.project.background) }, set: { v in model.edit("bg") { $0.background = v.rgba } }))
                Toggle("Snap in the timeline", isOn: $model.snapping)
                if !model.project.beats.isEmpty { Button("Clear beat markers", role: .destructive) { model.edit { $0.beats = [] } } }
            }.listRowBackground(Color.raised) }.sheetStyle().navigationTitle("Project").navigationBarTitleDisplayMode(.inline).tint(.accent)
        }
    }
    private func bind(_ k: WritableKeyPath<Project, Int>, _ tag: String) -> Binding<Int> { Binding(get: { model.project[keyPath: k] }, set: { v in model.edit("canvas") { $0[keyPath: k] = v } }) }
}

struct CanvasFields: View {
    @Binding var width: Int
    @Binding var height: Int
    @Binding var fps: Int
    private static let shapes: [(String, Int, Int)] = [("16:9", 16, 9), ("9:16", 9, 16), ("1:1", 1, 1), ("4:5", 4, 5), ("4:3", 4, 3), ("21:9", 21, 9)]
    private var short: Int { min(width, height) }

    var body: some View {
        Picker("Shape", selection: Binding(get: { Self.shapes.first { $0.1 * height == $0.2 * width || abs(Double($0.1) / Double($0.2) - Double(width) / Double(height)) < 0.01 }?.0 ?? "" }, set: { n in if let s = Self.shapes.first(where: { $0.0 == n }) { set(s.1, s.2, short) } })) {
            ForEach(Self.shapes, id: \.0) { Text($0.0).tag($0.0) }
        }
        Picker("Size", selection: Binding(get: { short }, set: { set(width, height, $0) })) { ForEach([720, 1080, 1440, 2160], id: \.self) { Text(verbatim: "\($0)p").tag($0) } }
        Picker("Frame rate", selection: $fps) { ForEach([24, 25, 30, 60, 120], id: \.self) { Text("\($0) fps").tag($0) } }
    }
    private func set(_ w: Int, _ h: Int, _ s: Int) {
        let even = { (v: Double) in Int((v / 2).rounded()) * 2 }, k = Double(s) / Double(min(w, h))
        width = even(Double(w) * k)
        height = even(Double(h) * k)
    }
}

struct ExportSheet: View {
    var project: Project
    var saveFrame: () -> Void
    @State private var exporter = Exporter()
    @State private var short = 1080
    @State private var fps = 30
    @State private var hevc = true
    @State private var note: String?
    @State private var saved = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form { Group {
                switch exporter.state {
                case .running(let p):
                    Section {
                        ProgressView(value: p).tint(.accent)
                        Text("\(Int(p * 100))%  \(exporter.remaining ?? "Working out the time left")").accessibilityIdentifier("export progress")
                        Button("Cancel export", role: .destructive) { exporter.cancel() }
                    } footer: { Text("Keep Milo Motion open. If you leave, the export starts again when you return.") }
                case .done(let url):
                    Section {
                        Label("Export finished", systemImage: "checkmark.circle.fill").foregroundStyle(Color.good).accessibilityIdentifier("export done")
                        LabeledContent("Video") { Text(verbatim: facts(url)).foregroundStyle(Color.soft) }.accessibilityIdentifier("export facts")
                        ShareLink(item: url)
                        Button("Export again") { exporter.cancel() }
                        if let note { Text(note).font(.note).foregroundStyle(Color.muted) }
                    }
                case .idle, .failed:
                    if case .failed(let why) = exporter.state { Section { Label(why, systemImage: "exclamationmark.triangle").foregroundStyle(Color.danger) } }
                    Section {
                        Picker("Size", selection: $short) { ForEach([720, 1080, 1440, 2160], id: \.self) { Text(verbatim: $0 == 2160 ? "4K" : "\($0)p").tag($0) } }
                        Picker("Frame rate", selection: $fps) { ForEach(Array(Set([24, 30, 60, 120, project.fps])).sorted(), id: \.self) { Text("\($0) fps").tag($0) } }
                        Toggle("Smaller file (HEVC)", isOn: $hevc)
                        LabeledContent("Video") { Text(verbatim: "\(clock(project.duration, project.fps)) at \(width) × \(height)").foregroundStyle(Color.soft) }
                    } footer: { if let w = warning { Text(w).foregroundStyle(Color.sand) } }
                    Section {
                        Button("Save this frame to Photos") { dismiss(); saveFrame() }
                    }
                }
            }.listRowBackground(Color.raised) }.sheetStyle()
            // Always in reach, whatever the height of the sheet.
            .safeAreaInset(edge: .bottom, spacing: Gap.two) {
                Group {
                    switch exporter.state {
                    case .running: EmptyView()
                    case .done(let url): Button("Save to Photos") { save(url) }.disabled(saved)
                    case .idle, .failed: Button("Export video") { note = nil; saved = false; exporter.start(project, height: height, fps: fps, hevc: hevc) }.accessibilityIdentifier("export start")
                    }
                }.buttonStyle(BigButton()).padding(.horizontal, Gap.two).padding(.vertical, Gap.one).background(Color.panel.ignoresSafeArea(edges: .bottom))
            }
            .navigationTitle("Export").navigationBarTitleDisplayMode(.inline).tint(.accent)
        }
        .interactiveDismissDisabled(running)
        .onAppear { short = min(project.width, project.height); fps = project.fps }
        .onDisappear { exporter.cancel() }
    }

    private func save(_ url: URL) {
        saved = true   // one tap, one copy in Photos
        Task {
            do { try await Exporter.saveToPhotos { PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url) }; note = "Saved to Photos" }
            catch { note = error.localizedDescription; saved = false }
        }
    }
    private var running: Bool { if case .running = exporter.state { true } else { false } }
    private var height: Int { project.height <= project.width ? short : Int((Double(short) * Double(project.height) / Double(project.width) / 2).rounded()) * 2 }

    private var width: Int { Int((Double(height) * Double(project.width) / Double(project.height) / 2).rounded()) * 2 }
    /// The finished file itself, not a guess.
    private func facts(_ url: URL) -> String {
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        return "\(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)) at \(width) × \(height)"
    }

    private var warning: String? {
        let missing = project.layers.filter { l in l.media.map { !FileManager.default.fileExists(atPath: Files.media($0).path) } ?? false }
        if !missing.isEmpty { return "Missing media: \(missing.map(\.name).joined(separator: ", ")). These layers will be empty." }
        for l in project.layers where l.kind == .video {
            guard let c = l.cutout, c.enabled else { continue }
            let need = l.sourceFrame(0)...max(l.sourceFrame(0), l.sourceFrame(max(l.duration - 0.001, 0))), have = MatteStore(c.id).frames.filter(need.contains).count
            if have < need.count { return "The cutout on “\(l.name)” has \(need.count - have) frames that are not rendered. Those show the full picture." }
        }
        return nil
    }
}

struct DriveSheet: View {
    @Bindable var drive: DriveSync
    var library: Library
    @State private var help = false

    var body: some View {
        NavigationStack {
            Form { Group {
                Section("Built-in storage") {
                    ProgressView(value: min(Double(library.used) / Double(Library.limit), 1)).tint(library.used > Library.limit * 9 / 10 ? .danger : .paper)
                    Text("\(library.used / 1000) of \(Library.limit / 1000) KB used by projects. Projects kept in Drive do not count, and neither do your clips.").font(.note).foregroundStyle(Color.muted)
                }
                Section("Google Drive") {
                    Text(status).foregroundStyle(problem ? Color.danger : .paper).accessibilityIdentifier("drive status")
                    if drive.connected {
                        Button("Sync now") { Task { await drive.sync() } }
                        Button("Disconnect", role: .destructive) { drive.disconnect() }
                    } else {
                        TextField("iOS client ID", text: $drive.clientID, prompt: .hint("iOS client ID")).textInputAutocapitalization(.never).autocorrectionDisabled()
                        Button("Connect Google Drive") { Task { await drive.connect() } }.disabled(drive.clientID.isEmpty)
                        DisclosureGroup("How to get a client ID", isExpanded: $help) {
                            Text("1. Open console.cloud.google.com and make a project.\n2. Turn on the Google Drive API.\n3. Set up the consent screen and add yourself as a test user.\n4. Create credentials: OAuth client ID, type iOS, bundle ID app.milomotion.ios.\n5. Paste the client ID here.").font(.note)
                        }
                    }
                }
                Section { Text("Milo Motion can only see files it made. Projects and their clips go in a folder called Milo Motion. If a project changed in two places, both versions are kept.").font(.note).foregroundStyle(Color.muted) }
            }.listRowBackground(Color.raised) }.sheetStyle().navigationTitle("Storage").navigationBarTitleDisplayMode(.inline).tint(.accent)
        }
    }
    private var problem: Bool { if case .failed = drive.state { true } else { false } }
    private var status: String {
        switch drive.state {
        case .off: "Not connected"
        case .idle: drive.lastSync.map { "Up to date. Last sync \($0.formatted(date: .omitted, time: .shortened))." } ?? "Connected"
        case .syncing(let what): what + "…"
        case .offline: DriveError.offline.localizedDescription
        case .failed(let why): why
        }
    }
}
