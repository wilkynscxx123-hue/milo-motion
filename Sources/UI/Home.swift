import AVFoundation
import SwiftUI

/// Small pictures of projects. Kept in Caches, since they can always be drawn again.
@MainActor @Observable
final class Thumbs {
    static let shared = Thumbs()
    private var images: [UUID: UIImage] = [:]
    @ObservationIgnored private var drawn: [UUID: Date] = [:]   // which state of the project a picture shows
    static func file(_ id: UUID) -> URL { URL.cachesDirectory.appending(path: "thumb-\(id.uuidString).jpg") }

    private static var files: [URL] { ((try? FileManager.default.contentsOfDirectory(at: .cachesDirectory, includingPropertiesForKeys: nil)) ?? []).filter { $0.lastPathComponent.hasPrefix("thumb-") } }

    func image(_ id: UUID) -> UIImage? { images[id] }

    /// The pictures belong to the projects, so they leave with them.
    func clear() {
        images = [:]; drawn = [:]
        for f in Self.files { try? FileManager.default.removeItem(at: f) }
    }

    /// What the editor showed last stands in until the real picture is drawn.
    func show(_ image: UIImage, for id: UUID) { if images[id] == nil { images[id] = image } }

    func load(_ p: Project) async {
        if p.layers.isEmpty { images[p.id] = nil; drawn[p.id] = nil; return }
        if drawn[p.id] == nil, let saved = UIImage(contentsOfFile: Self.file(p.id).path) {
            images[p.id] = saved
            drawn[p.id] = (try? FileManager.default.attributesOfItem(atPath: Self.file(p.id).path))?[.modificationDate] as? Date
        }
        // An edit here or on another device makes the picture old. It stays up until the new one is there.
        if let d = drawn[p.id], images[p.id] != nil, d > p.updated.addingTimeInterval(-1) { return }
        await draw(p)
    }

    private func draw(_ p: Project) async {
        guard let t = try? await Timeline.build(p) else { return }
        let g = AVAssetImageGenerator(asset: t.composition)
        g.videoComposition = t.video(p, height: min(p.height, 480), final: false)
        guard let cg = try? await g.image(at: cm(p.duration * 0.4)).image, !Task.isCancelled else { return }
        let image = UIImage(cgImage: cg), file = Self.file(p.id)
        images[p.id] = image; drawn[p.id] = p.updated
        try? image.jpegData(compressionQuality: 0.8)?.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.modificationDate: p.updated], ofItemAtPath: file.path)
    }

    /// Deleted projects leave no pictures behind.
    func tidy(keep: [UUID]) {
        let names = Set(keep.map { Self.file($0).lastPathComponent })
        for f in Self.files where !names.contains(f.lastPathComponent) { try? FileManager.default.removeItem(at: f) }
    }
}

struct HomeView: View {
    var library: Library
    var drive: DriveSync
    var community: Community
    @Binding var incoming: URL?
    enum Shelf: String, CaseIterable { case projects = "Projects", saved = "Saved" }
    enum Order: String, CaseIterable { case recent = "Newest", name = "Name", length = "Length" }

    @State private var editor: EditorModel?
    @State private var shelf = Shelf.projects
    @State private var order = Order.recent
    @State private var folder: String?
    @State private var search = ""
    @State private var creating = false
    @State private var importing = false
    @State private var storage = false
    @State private var social = false
    @State private var doomed: Project?
    @State private var tossing: Toss?
    private struct Toss { var name: String; var remove: () -> Void }
    @State private var filing: Project?
    @State private var folderName = ""
    @State private var problem: String?
    @Namespace private var stage
    @State private var opened = ""          // the picture that grew into the editor
    @State private var returning = false    // coming back, everything is already in its place
    @Environment(\.scenePhase) private var phase
    @Environment(\.horizontalSizeClass) private var across
    @Environment(\.verticalSizeClass) private var down
    private var low: Bool { down == .compact }                   // a phone on its side
    private var wide: Bool { low || across == .regular }

    private var folders: [String] { Array(Set(library.projects.compactMap(\.folder))).sorted() }
    /// The latest project gets the big picture, and is not repeated in the grid below it.
    private var latest: Project? { search.isEmpty && shelf == .projects && order == .recent && folder == nil ? library.projects.first : nil }
    private var shown: [Project] {
        let top = latest?.id
        let found = library.projects.filter { $0.id != top && (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)) && (folder == nil || $0.folder == folder) }
        switch order {
        case .recent: return found
        case .name: return found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .length: return found.sorted { $0.duration > $1.duration }
        }
    }
    private var sections: [(title: String, items: [Project])] {
        guard order == .recent else { return [("", shown)] }
        return Dictionary(grouping: shown) { Calendar.current.startOfDay(for: $0.updated) }.sorted { $0.key > $1.key }
            .map { day, items in (Calendar.current.isDateInToday(day) ? "Today" : Calendar.current.isDateInYesterday(day) ? "Yesterday" : day.formatted(date: .abbreviated, time: .omitted), items) }
    }

    var body: some View {
        ZStack {
            if let editor {
                EditorView(model: editor, drive: drive, stage: stage, from: opened) {
                    returning = true
                    Motion.run { self.editor = nil }
                    Task { await drive.sync() }
                }.id(editor.project.id).transition(.opacity).zIndex(1)
            } else { home.transition(.stay) }
        }
        .onChange(of: incoming) { _, url in if url != nil { editor?.message = "Close this project to import the file." } }
    }

    private var home: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Gap.two) {
                HStack {
                    Text("Milo Motion").font(.screen).tracking(-0.4).foregroundStyle(Color.paper).accessibilityAddTraits(.isHeader)
                    Spacer()
                    round("bubble.left.and.bubble.right", "Community") { social = true }.accessibilityIdentifier("Community")
                    round(driveSymbol, "Account and storage") { storage = true }.accessibilityIdentifier("Storage")
                }
                if library.unreadable > 0 { Label(library.unreadable == 1 ? "One project file could not be read. It was left untouched." : "\(library.unreadable) project files could not be read. They were left untouched.", systemImage: "exclamationmark.triangle").font(.note).foregroundStyle(Color.danger) }
                if drive.account != nil, !drive.connected {
                    HStack(spacing: Gap.two) {
                        Text("Your Google sign-in ran out. New edits are only on this device.").font(.note).foregroundStyle(Color.sand).frame(maxWidth: .infinity, alignment: .leading)
                        Button("Sign in") { Task { await drive.signIn() } }.buttonStyle(Chip(on: true, height: 40))
                    }
                }
                if let latest { resume(latest).arrive(place(1)) }
                HStack(spacing: Gap.one) {
                    Tabs(items: Shelf.allCases, selection: $shelf) { $0.rawValue }
                    Spacer()
                    if shelf == .projects, library.projects.count > 1 {
                        Menu { Picker("Order", selection: $order) { ForEach(Order.allCases, id: \.self) { Text($0.rawValue) } } } label: { Label(order.rawValue, systemImage: "arrow.up.arrow.down") }.buttonStyle(Chip())
                    }
                }
                if shelf == .projects { projects } else { saved }
            }.padding(.horizontal, Gap.two).padding(.top, Gap.one).padding(.bottom, Gap.two)
        }
        .scrollDismissesKeyboard(.immediately)
        .background(Backdrop(covered: social || creating || storage))
        .safeAreaInset(edge: .bottom, spacing: 0) {
            (wide ? AnyLayout(HStackLayout(spacing: Gap.two)) : AnyLayout(VStackLayout(spacing: Gap.one))) {
                HStack(spacing: Gap.one) {
                    Button { creating = true } label: { Text("New project") }.buttonStyle(BigButton()).accessibilityIdentifier("New project")
                    Button { importing = true } label: { Label("Import", systemImage: "square.and.arrow.down") }.buttonStyle(Chip(height: 48)).accessibilityIdentifier("Import")
                        .accessibilityHint("Opens a Maki Motion, Alight Motion or After Effects file")
                        .importing($importing, incoming: $incoming, open: { p in try library.create(p); open(p) }) { problem = $0 }
                }
                SearchField(prompt: shelf == .projects ? "Search projects" : "Search saved", text: $search)
            }.padding(.horizontal, Gap.two).padding(.top, Gap.one).padding(.bottom, Gap.two).bar()
        }
        .sheet(isPresented: $creating) { NewProjectSheet { p in attempt { try library.create(p); open(p) } }.preferredColorScheme(.dark) }
        .sheet(isPresented: $storage) { AccountSheet(drive: drive, library: library, community: community).preferredColorScheme(.dark) }
        .fullScreenCover(isPresented: $social) { CommunityView(community: community, drive: drive).preferredColorScheme(.dark).tint(.accent) }
        .alert("Delete “\(doomed?.name ?? "")”?", isPresented: Binding(get: { doomed != nil }, set: { if !$0 { doomed = nil } }), presenting: doomed) { p in
            Button("Delete", role: .destructive) { drive.delete(p) }
            Button("Cancel", role: .cancel) {}
        } message: { p in Text(library.inDrive.contains(p.id) ? "It is removed from this device and moved to the trash in your Google Drive." : "This cannot be undone.") }
        .alert("Delete “\(tossing?.name ?? "")”?", isPresented: Binding(get: { tossing != nil }, set: { if !$0 { tossing = nil } }), presenting: tossing) { t in
            Button("Delete", role: .destructive, action: t.remove)
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("Projects that use it stay as they are. This cannot be undone.") }
        .alert("New folder", isPresented: Binding(get: { filing != nil }, set: { if !$0 { filing = nil } }), presenting: filing) { p in
            TextField("Folder name", text: $folderName)
            Button("Move") { let n = folderName.trimmingCharacters(in: .whitespaces); if !n.isEmpty { file(p, n) } }
            Button("Cancel", role: .cancel) {}
        } message: { p in Text("“\(p.name)” moves into it.") }
        .alert("Milo Motion", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) { Button("OK") {} } message: { Text(problem ?? "") }
        .task { Thumbs.shared.tidy(keep: library.projects.map(\.id)); await drive.sync() }
        .onChange(of: phase) { _, p in if p == .active { Task { await drive.sync() } } }
        #if DEBUG
        .task { if let p = await Demo.projectIfAsked(library) { open(p) } else if let why = Demo.failure { problem = why } }
        #endif
    }

    private func round(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.icon(15)).foregroundStyle(Color.paper).frame(width: 36, height: 36).surface().frame(width: 44, height: 44).contentShape(Rectangle()) }.accessibilityLabel(label)
    }

    // MARK: Projects

    private func resume(_ p: Project) -> some View {
        Button { open(p, from: "last-\(p.id)") } label: {
            (wide ? AnyLayout(HStackLayout(alignment: .bottom, spacing: Gap.three)) : AnyLayout(VStackLayout(alignment: .leading, spacing: Gap.one))) {
                Color.clear.aspectRatio(16 / 9, contentMode: .fit).overlay { framed(p, "last-\(p.id)") }.frame(maxWidth: wide ? (low ? 260 : 460) : nil)
                VStack(alignment: .leading, spacing: Gap.one) {
                    Strip(project: p)
                    HStack(alignment: .firstTextBaseline) {
                        Text(p.name).font(.title).foregroundStyle(Color.paper).lineLimit(1)
                        Spacer()
                        Text(clock(p.duration, p.fps)).font(.time).foregroundStyle(Color.soft)
                    }
                    Text("Pick up where you left off").font(.note).foregroundStyle(Color.muted)
                    overLimit(p)
                }
            }.contentShape(Rectangle())
        }.buttonStyle(Press()).accessibilityLabel("Continue \(p.name)").accessibilityIdentifier("project-\(p.name)").contextMenu { options(p) }
    }

    @ViewBuilder private var projects: some View {
        if !folders.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    Button("All") { folder = nil }.buttonStyle(Chip(on: folder == nil))
                    ForEach(folders, id: \.self) { f in Button { folder = f } label: { Label(f, systemImage: "folder") }.buttonStyle(Chip(on: folder == f)) }
                }
            }
        }
        if library.projects.isEmpty, case .syncing = drive.state {
            Blank("Getting your projects", symbol: "icloud.and.arrow.down", hint: "They appear here as they arrive from your account.", inset: 0)
        } else if library.projects.isEmpty {
            Blank("Make something move", symbol: "film", hint: "Tap New project to start, or Import to open a Maki Motion, Alight Motion or After Effects file.", inset: 0)
        } else if shown.isEmpty, latest == nil {
            Blank("Nothing here", symbol: "folder", hint: "Try another folder or search.", inset: 0)
        }
        if library.projects.count < 2, search.isEmpty, folder == nil { starters }
        ForEach(sections, id: \.title) { s in
            if !s.items.isEmpty {
                VStack(alignment: .leading, spacing: Gap.one) {
                    if !s.title.isEmpty { Text(s.title).font(.section).foregroundStyle(Color.paper) }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: Gap.two)], spacing: Gap.three) { ForEach(Array(s.items.enumerated()), id: \.element.id) { i, p in card(p).arrive(place(i + 3)) } }
                }
            }
        }
    }

    /// A project in one tap, while the list is still short.
    private var starters: some View {
        VStack(alignment: .leading, spacing: Gap.one) {
            Text("Start with a shape").font(.section).foregroundStyle(Color.paper)
            HStack(spacing: Gap.one) {
                ForEach([("Vertical", "9:16", 1080, 1920), ("Wide", "16:9", 1920, 1080), ("Square", "1:1", 1080, 1080), ("Portrait", "4:5", 1080, 1350)], id: \.0) { name, ratio, w, h in
                    Button { attempt { var p = Project(); p.width = w; p.height = h; try library.create(p); open(p) } } label: {
                        VStack(spacing: Gap.half) {
                            RoundedRectangle(cornerRadius: 3).strokeBorder(Color.accent, lineWidth: 1.5).aspectRatio(CGFloat(w) / CGFloat(h), contentMode: .fit).frame(width: 38, height: 38).padding(.bottom, Gap.half)
                            Text(name).font(.label).foregroundStyle(Color.paper).lineLimit(1).minimumScaleFactor(0.8)
                            Text(ratio).font(.micro).foregroundStyle(Color.muted)
                        }.frame(maxWidth: .infinity).padding(.vertical, Gap.two).surface(radius: Round.card).contentShape(Rectangle())
                    }.buttonStyle(Press()).accessibilityLabel("New \(name.lowercased()) project, \(ratio)").accessibilityIdentifier("start-\(name)")
                }
            }.frame(maxWidth: 560)
        }.padding(.top, Gap.one)
    }

    private func card(_ p: Project) -> some View {
        Button { open(p, from: "card-\(p.id)") } label: {
            VStack(alignment: .leading, spacing: Gap.half) {
                framed(p, "card-\(p.id)").frame(height: 104).frame(maxWidth: .infinity)
                Strip(project: p).padding(.vertical, Gap.half)
                Text(p.name).font(.strong).foregroundStyle(Color.paper).lineLimit(1)
                Text(verbatim: "\(clock(p.duration, p.fps)) · \(min(p.width, p.height))p · \(p.fps) fps").font(.micro).foregroundStyle(Color.muted)
                overLimit(p)
            }.contentShape(Rectangle())
        }
        .buttonStyle(Press())
        .accessibilityLabel(p.name).accessibilityIdentifier("project-\(p.name)")
        .contextMenu { options(p) }
    }
    @ViewBuilder private func overLimit(_ p: Project) -> some View { if library.unsaved.contains(p.id) { Text("Over the 500 KB limit. Kept here until there is room.").font(.micro).foregroundStyle(Color.sand) } }
    @ViewBuilder private func options(_ p: Project) -> some View {
        Button("Duplicate", systemImage: "plus.square.on.square") { attempt { try library.duplicate(p) } }
        Menu("Move to folder", systemImage: "folder") {
            ForEach(folders.filter { $0 != p.folder }, id: \.self) { f in Button(f) { file(p, f) } }
            Button("New folder", systemImage: "folder.badge.plus") { folderName = ""; filing = p }
            if p.folder != nil { Button("Take out of folder") { file(p, nil) } }
        }
        Button("Delete", systemImage: "trash", role: .destructive) { doomed = p }
    }

    /// The picture that travels between its place here and the editor.
    private func framed(_ p: Project, _ id: String) -> some View {
        picture(p).clipShape(RoundedRectangle(cornerRadius: Round.card)).overlay { RoundedRectangle(cornerRadius: Round.card).strokeBorder(Color.line, lineWidth: 1) }
            .overlay(alignment: .topTrailing) { if library.inDrive.contains(p.id) { Image(systemName: "checkmark.icloud.fill").font(.icon(15)).foregroundStyle(Color.good).padding(Gap.one).accessibilityLabel("In Google Drive") } }
            .matchedGeometryEffect(id: id, in: stage)
    }
    private func picture(_ p: Project) -> some View {
        Color.raised
            .overlay {
                if let image = Thumbs.shared.image(p.id) { Image(uiImage: image).resizable().scaledToFill() }
                else { Image(systemName: p.layers.last?.kind.symbol ?? "film").font(.icon(22)).foregroundStyle(p.layers.last?.kind.tint ?? .muted) }
            }
            .clipped()
            .task(id: "\(p.id) \(p.updated.timeIntervalSince1970)") { await Thumbs.shared.load(p) }
    }

    // MARK: Saved looks and curves

    @ViewBuilder private var saved: some View {
        let store = Presets.shared
        let looks = store.looks.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }, curves = store.curves.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
        if store.looks.isEmpty && store.curves.isEmpty {
            Blank("Nothing saved yet", symbol: "swatchpalette", hint: "Save a look or a curve while editing, or import a preset, and it shows up here for every project.", inset: 0)
        } else if looks.isEmpty && curves.isEmpty {
            Blank("Nothing here", symbol: "magnifyingglass", hint: "Try another search.", inset: 0)
        }
        ForEach(looks) { k in keepsake(k.name, "\(k.effects.count) effect\(k.effects.count == 1 ? "" : "s")", "swatchpalette") { store.looks.removeAll { $0.id == k.id } } }
        ForEach(curves) { c in keepsake(c.name, "Curve", "point.topleft.down.to.point.bottomright.curvepath") { store.curves.removeAll { $0.id == c.id } } }
    }
    private func keepsake(_ name: String, _ kind: String, _ symbol: String, _ remove: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: symbol).font(.icon(17)).foregroundStyle(Color.soft).frame(width: 34)
            VStack(alignment: .leading) { Text(name).font(.strong).foregroundStyle(Color.paper); Text(kind).font(.micro).foregroundStyle(Color.muted) }
            Spacer()
            IconButton(symbol: "trash", label: "Delete \(name)") { tossing = Toss(name: name, remove: remove) }
        }.padding(Gap.one).surface(radius: Round.card)
    }

    // MARK: Actions

    private func open(_ p: Project, from picture: String = "") {
        #if DEBUG
        NSLog("DEMO open asked")   // tells a tap that never arrived from one that did nothing
        #endif
        let model = EditorModel(p, library: library)
        model.repairImport()
        opened = picture
        Motion.run { editor = model }
    }
    private func place(_ i: Int) -> Int { returning ? Motion.last + 1 : i }
    private func file(_ p: Project, _ name: String?) {
        var q = p
        q.folder = name
        q.updated = Date()
        attempt { try library.save(q) }
        if let folder, !folders.contains(folder) { self.folder = nil }
    }
    private func attempt(_ f: () throws -> Void) { do { try f() } catch { problem = error.localizedDescription } }
    private var driveSymbol: String {
        switch drive.state { case .off: "person.crop.circle"; case .failed: "exclamationmark.icloud"; case .offline: "icloud.slash"; case .syncing: "arrow.triangle.2.circlepath.icloud"; case .idle: "checkmark.icloud" }
    }
}
