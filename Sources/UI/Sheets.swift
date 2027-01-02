import AVKit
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
                    LayoutChoice(chosen: work.name == Workspace.preset(work.mode).name ? work.mode : nil) { model.setLayout(.preset($0)) }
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
            HStack(spacing: 14) { VStack(alignment: .leading, spacing: Gap.hair) { Text(title).foregroundStyle(Color.paper); Text(hint).font(.micro).foregroundStyle(Color.muted) }; Spacer(); if on { Image(systemName: "checkmark").foregroundStyle(Color.accent) } }.contentShape(Rectangle())
        }.accessibilityIdentifier("layout-\(title)")
    }

    /// Changing one panel turns the current preset into a hybrid.
    private func bind<T>(_ key: WritableKeyPath<Workspace, T>) -> Binding<T> {
        Binding(get: { work[keyPath: key] }, set: { v in var w = work; w[keyPath: key] = v; w.mode = .hybrid; w.name = "Custom mix"; model.setLayout(w) })
    }
}

/// All five next to each other, so none waits below the edge of a small sheet.
struct LayoutChoice: View {
    var chosen: Workspace.Mode?
    var pick: (Workspace.Mode) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 6) {
                ForEach(Workspace.Mode.allCases, id: \.self) { m in
                    let on = m == chosen, name = Workspace.preset(m).name
                    Button { pick(m) } label: {
                        VStack(spacing: 6) {
                            LayoutPicture(mode: m).overlay { if on { RoundedRectangle(cornerRadius: 7).strokeBorder(Color.accent, lineWidth: 2.5) } }
                            Text(name).font(.tiny).foregroundStyle(on ? Color.accent : .paper).multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.8)
                        }.frame(maxWidth: .infinity).contentShape(Rectangle())
                    }.buttonStyle(Press()).accessibilityLabel(name).accessibilityHint(Workspace.hint(m)).accessibilityAddTraits(on ? .isSelected : []).accessibilityIdentifier("layout-\(name)")
                }
            }
            Text(chosen.map(Workspace.hint) ?? "Your own mix of panels.").font(.micro).foregroundStyle(Color.muted)
        }.padding(.vertical, 6)
    }
}

/// A workspace in miniature: its ground, its rows and its tools.
struct LayoutPicture: View {
    var mode: Workspace.Mode
    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height, white = mode == .beat
            func box(_ x: Double, _ y: Double, _ bw: Double, _ bh: Double, _ c: Color, _ r: Double = 1) { ctx.fill(Path(roundedRect: CGRect(x: x * w, y: y * h, width: bw * w, height: bh * h), cornerRadius: r), with: .color(c)) }
            box(0, 0, 1, 1, white ? .white : Color(hex: 0x0A0F1A), 0)
            box(0, mode == .nodes ? 0 : 0.08, 1, 0.36, Color(hex: 0x3A4A66), 0)
            let film = Color(hex: 0x6F9FD8), gold = Color(hex: 0xE6AE4C), green = Color(hex: 0x42B48C), line = white ? Color(hex: 0x10151F) : .white
            switch mode {
            case .quick:
                box(0.3, 0.52, 0.7, 0.13, film); box(0.3, 0.67, 0.4, 0.06, gold); box(0.5, 0.75, 0.3, 0.06, green)
                for n in 0..<5 { box(0.08 + Double(n) * 0.18, 0.89, 0.1, 0.055, .white.opacity(0.75)) }
                box(0.49, 0.48, 0.025, 0.36, line, 0)
            case .layers:
                for (n, c) in [gold, film, green, film, gold].enumerated() { let y = 0.53 + Double(n) * 0.085; box(0.04, y, 0.2, 0.06, .white.opacity(0.3), 3); box(0.28 + Double(n % 3) * 0.08, y, 0.6 - Double(n % 2) * 0.2, 0.06, c) }
                ctx.fill(Path(ellipseIn: CGRect(x: w * 0.76, y: h * 0.86, width: w * 0.17, height: w * 0.17)), with: .color(.plus))
            case .beat:
                box(0.15, 0.52, 0.85, 0.07, Color(hex: 0x10151F), 2); box(0.3, 0.61, 0.5, 0.07, film, 2); box(0.5, 0.455, 0.02, 0.25, line, 0)
                for n in 0..<8 { box(0.07 + Double(n % 4) * 0.225, 0.75 + Double(n / 4) * 0.12, 0.185, 0.095, Color(hex: 0xDFE6F1), 3) }
            case .nodes:
                box(0, 0.36, 1, 0.05, Color(hex: 0x2C78E4), 0)
                for (n, c) in [Color(hex: 0x14607A), Color(hex: 0x2B6A22), Color(hex: 0x875619), Color(hex: 0xE5484D)].enumerated() { box(0.05 + Double(n) * 0.2, 0.44, 0.17, 0.09, c, 1) }
                for (n, c) in [Color(hex: 0x27459B), Color(hex: 0x2B6A22), Color(hex: 0x7A2338), Color(hex: 0x875619)].enumerated() { box(0, 0.56 + Double(n) * 0.065, 1, 0.055, c, 0) }
                box(0, 0.84, 1, 0.07, Color(hex: 0x566B1F), 0)
            case .hybrid:
                box(0.1, 0.52, 0.8, 0.09, film); box(0.3, 0.63, 0.5, 0.06, gold)
                ctx.stroke(Path { p in p.move(to: CGPoint(x: w * 0.1, y: h * 0.86)); p.addCurve(to: CGPoint(x: w * 0.9, y: h * 0.74), control1: CGPoint(x: w * 0.5, y: h * 0.86), control2: CGPoint(x: w * 0.5, y: h * 0.74)) }, with: .color(.white), lineWidth: 1.5)
                for n in 0..<5 { box(0.06 + Double(n) * 0.185, 0.91, 0.14, 0.055, .white.opacity(0.4), 2) }
            }
        }.frame(width: 54, height: 104).clipShape(RoundedRectangle(cornerRadius: 7)).overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(Color.lineStrong) }.accessibilityHidden(true)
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

/// The usual choices, plus the one in use. An imported project can have any size or speed, and a picker without it shows nothing.
func choices(_ usual: [Int], _ now: Int) -> [Int] { usual.contains(now) ? usual : (usual + [now]).sorted() }

struct CanvasFields: View {
    @Binding var width: Int
    @Binding var height: Int
    @Binding var fps: Int
    private static let shapes: [(String, Int, Int)] = [("16:9", 16, 9), ("9:16", 9, 16), ("1:1", 1, 1), ("4:5", 4, 5), ("4:3", 4, 3), ("21:9", 21, 9)]
    private var short: Int { min(width, height) }
    private var shape: String { Self.shapes.first { $0.1 * height == $0.2 * width || abs(Double($0.1) / Double($0.2) - Double(width) / Double(height)) < 0.01 }?.0 ?? "" }

    var body: some View {
        Picker("Shape", selection: Binding(get: { shape }, set: { n in if let s = Self.shapes.first(where: { $0.0 == n }) { set(s.1, s.2, short) } })) {
            ForEach(Self.shapes, id: \.0) { Text($0.0).tag($0.0) }
            if shape.isEmpty { Text(verbatim: "\(width) × \(height)").tag("") }
        }
        Picker("Size", selection: Binding(get: { short }, set: { set(width, height, $0) })) { ForEach(choices([720, 1080, 1440, 2160], short), id: \.self) { Text(verbatim: "\($0)p").tag($0) } }
        Picker("Frame rate", selection: $fps) { ForEach(choices([24, 25, 30, 60, 120], fps), id: \.self) { Text("\($0) fps").tag($0) } }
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
    @State private var saving = false
    @State private var saved = false
    @State private var leaving = false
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
                        Finished(url: url).listRowInsets(EdgeInsets())
                        HStack {
                            Label("Export finished", systemImage: "checkmark.circle.fill").foregroundStyle(Color.good).accessibilityIdentifier("export done")
                            Spacer()
                            Text(verbatim: facts(url)).font(.note).foregroundStyle(Color.soft).accessibilityIdentifier("export facts")
                        }
                        if let note { Label(note, systemImage: "exclamationmark.triangle").foregroundStyle(Color.danger) }
                        ShareLink(item: url)
                        Button("Export again", systemImage: "arrow.clockwise") { exporter.cancel() }.disabled(saving)
                    }
                case .idle, .failed:
                    if case .failed(let why) = exporter.state { Section { Label(why, systemImage: "exclamationmark.triangle").foregroundStyle(Color.danger) } }
                    Section {
                        Picker("Size", selection: $short) { ForEach(choices([720, 1080, 1440, 2160], min(project.width, project.height)), id: \.self) { Text(verbatim: $0 == 2160 ? "4K" : "\($0)p").tag($0) } }
                        Picker("Frame rate", selection: $fps) { ForEach(choices([24, 30, 60, 120], project.fps), id: \.self) { Text("\($0) fps").tag($0) } }
                        Toggle("Smaller file (HEVC)", isOn: $hevc)
                        LabeledContent("Video") { Text(verbatim: "\(clock(project.duration, project.fps)) at \(width) × \(height)").foregroundStyle(Color.soft) }
                    } footer: { if let w = warning { Text(w).foregroundStyle(Color.sand) } }
                    Section {
                        Button("Save this frame to Photos", systemImage: "photo") { dismiss(); saveFrame() }
                    }
                }
            }.listRowBackground(Color.raised) }.sheetStyle()
            // Always in reach, whatever the height of the sheet.
            .safeAreaInset(edge: .bottom, spacing: Gap.two) {
                Group {
                    switch exporter.state {
                    case .running: EmptyView()
                    case .done(let url): Button(saved ? "Saved to Photos" : "Save to Photos") { save(url) }.disabled(saving || saved)
                    case .idle, .failed: Button("Export video") { note = nil; saved = false; exporter.start(project, height: height, fps: fps, hevc: hevc) }.accessibilityIdentifier("export start")
                    }
                }.buttonStyle(BigButton()).padding(.horizontal, Gap.two).padding(.vertical, Gap.one).background(Color.panel.ignoresSafeArea(edges: .bottom))
            }
            .navigationTitle("Export").navigationBarTitleDisplayMode(.inline).tint(.accent)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { if unsaved { leaving = true } else { dismiss() } }.disabled(running || saving).accessibilityIdentifier("Close export") } }
            .alert("Close without saving?", isPresented: $leaving) {
                Button("Close", role: .destructive) { dismiss() }
                Button("Keep open", role: .cancel) {}
            } message: { Text("This video is not in Photos yet. If you shared it already, you can close.") }
        }
        .interactiveDismissDisabled(running || unsaved)
        .onAppear { short = min(project.width, project.height); fps = project.fps }
        .onDisappear { exporter.cancel() }
    }

    private func save(_ url: URL) {
        saving = true   // one tap, one copy in Photos
        note = nil
        Task {
            defer { saving = false }
            do { try await Exporter.saveToPhotos { PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url) }; saved = true }
            catch { note = error.localizedDescription }
        }
    }
    private var running: Bool { if case .running = exporter.state { true } else { false } }
    private var unsaved: Bool { if case .done = exporter.state { !saved } else { false } }
    private var height: Int { project.height <= project.width ? short : Int((Double(short) * Double(project.height) / Double(project.width) / 2).rounded()) * 2 }

    private var width: Int { Int((Double(height) * Double(project.width) / Double(project.height) / 2).rounded()) * 2 }
    /// The finished file itself, not a guess.
    private func facts(_ url: URL) -> String {
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        return "\(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)) at \(width) × \(height)"
    }

    private var warning: String? {
        let missing = project.layers.filter { l in l.media.map { !FileManager.default.fileExists(atPath: Files.media($0).path) } ?? (l.hasSpeed || l.kind == .image) }
        if !missing.isEmpty { return "Missing media: \(missing.map(\.name).joined(separator: ", ")). These layers will be empty or grey. Use Replace from Files in Edit." }
        for l in project.layers where l.kind == .video {
            guard let c = l.cutout, c.enabled else { continue }
            let need = l.sourceFrame(0)...max(l.sourceFrame(0), l.sourceFrame(max(l.duration - 0.001, 0))), have = MatteStore(c.id).frames.filter(need.contains).count
            if have < need.count { return "The cutout on “\(l.name)” has \(need.count - have) frames that are not rendered. Those show the full picture." }
        }
        return nil
    }
}

/// The finished video, to look at before it is saved.
private struct Finished: View {
    var url: URL
    @State private var player = AVPlayer()
    var body: some View {
        VideoPlayer(player: player).frame(height: 170).accessibilityIdentifier("export video")
            .task(id: url) { player.replaceCurrentItem(with: AVPlayerItem(url: url)) }
            .onDisappear { player.pause() }
    }
}
