import AVFoundation
import SwiftUI

/// Small pictures of projects. Kept in Caches, since they can always be drawn again.
@MainActor @Observable
final class Thumbs {
    static let shared = Thumbs()
    private var images: [UUID: UIImage] = [:]
    private static func file(_ id: UUID) -> URL { URL.cachesDirectory.appending(path: "thumb-\(id.uuidString).jpg") }

    func image(_ id: UUID) -> UIImage? { images[id] }

    func load(_ p: Project) async {
        guard images[p.id] == nil else { return }
        if let saved = UIImage(contentsOfFile: Self.file(p.id).path) { images[p.id] = saved } else { await draw(p) }
    }

    func draw(_ p: Project) async {
        guard !p.layers.isEmpty, let t = try? await Timeline.build(p) else { return }
        let g = AVAssetImageGenerator(asset: t.composition)
        g.videoComposition = t.video(p, height: min(p.height, 480), final: false)
        guard let cg = try? await g.image(at: cm(p.duration * 0.4)).image else { return }
        let image = UIImage(cgImage: cg)
        images[p.id] = image
        try? image.jpegData(compressionQuality: 0.8)?.write(to: Self.file(p.id), options: .atomic)
    }
}

struct HomeView: View {
    var library: Library
    var drive: DriveSync
    var community: Community
    enum Shelf: String, CaseIterable { case projects = "Projects", saved = "Saved" }
    enum Order: String, CaseIterable { case recent = "Newest", name = "Name", length = "Length" }

    @State private var editor: EditorModel?
    @State private var shelf = Shelf.projects
    @State private var order = Order.recent
    @State private var folder: String?
    @State private var search = ""
    @State private var creating = false
    @State private var storage = false
    @State private var social = false
    @State private var doomed: Project?
    @State private var filing: Project?
    @State private var folderName = ""
    @State private var problem: String?
    @Environment(\.scenePhase) private var phase

    private var folders: [String] { Array(Set(library.projects.compactMap(\.folder))).sorted() }
    private var shown: [Project] {
        let found = library.projects.filter { (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)) && (folder == nil || $0.folder == folder) }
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
        if let editor {
            EditorView(model: editor, drive: drive) {
                let done = editor.project
                self.editor = nil
                Task { await Thumbs.shared.draw(done); await drive.sync() }
            }.id(editor.project.id)
        } else { home }
    }

    private var home: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Milo Motion").font(.screen).tracking(-0.48).foregroundStyle(.white).accessibilityAddTraits(.isHeader)
                    Spacer()
                    round("bubble.left.and.bubble.right", "Community") { social = true }.accessibilityIdentifier("Community")
                    round(driveSymbol, "Storage and Google Drive") { storage = true }.accessibilityIdentifier("Storage")
                }
                if library.unreadable > 0 { Label("\(library.unreadable) project file could not be read. It was left untouched.", systemImage: "exclamationmark.triangle").font(.system(size: 12)).foregroundStyle(Color.danger) }
                if let last = library.projects.first, search.isEmpty, shelf == .projects { resume(last) }
                HStack(spacing: 8) {
                    ForEach(Shelf.allCases, id: \.self) { s in Button(s.rawValue) { shelf = s }.buttonStyle(Chip(on: shelf == s)) }
                    Spacer()
                    if shelf == .projects {
                        Menu { Picker("Order", selection: $order) { ForEach(Order.allCases, id: \.self) { Text($0.rawValue) } } } label: { Label(order.rawValue, systemImage: "arrow.up.arrow.down") }.buttonStyle(Chip())
                    }
                }
                if shelf == .projects { projects } else { saved }
            }.padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 16)
        }
        .scrollDismissesKeyboard(.immediately)
        .background(Color.ink.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 10) {
                Button { creating = true } label: { Label("New project", systemImage: "plus") }.buttonStyle(BigButton()).accessibilityIdentifier("New project")
                SearchField(prompt: "Search projects", text: $search)
            }.padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 12).background(Color.ink.ignoresSafeArea(edges: .bottom)).hairline(.top)
        }
        .sheet(isPresented: $creating) { NewProjectSheet { p in attempt { try library.create(p); open(p) } }.preferredColorScheme(.dark) }
        .sheet(isPresented: $storage) { DriveSheet(drive: drive, library: library).preferredColorScheme(.dark) }
        .fullScreenCover(isPresented: $social) { CommunityView(community: community).preferredColorScheme(.dark).tint(.coral) }
        .alert("Delete “\(doomed?.name ?? "")”?", isPresented: Binding(get: { doomed != nil }, set: { if !$0 { doomed = nil } }), presenting: doomed) { p in
            Button("Delete", role: .destructive) { drive.delete(p) }
            Button("Cancel", role: .cancel) {}
        } message: { p in Text(library.inDrive.contains(p.id) ? "It is removed from this device and moved to the trash in Google Drive." : "This cannot be undone.") }
        .alert("New folder", isPresented: Binding(get: { filing != nil }, set: { if !$0 { filing = nil } }), presenting: filing) { p in
            TextField("Folder name", text: $folderName)
            Button("Move") { let n = folderName.trimmingCharacters(in: .whitespaces); if !n.isEmpty { file(p, n) } }
            Button("Cancel", role: .cancel) {}
        } message: { p in Text("“\(p.name)” moves into it.") }
        .alert("Milo Motion", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) { Button("OK") {} } message: { Text(problem ?? "") }
        .task { await drive.sync() }
        .onChange(of: phase) { _, p in if p == .active { Task { await drive.sync() } } }
        #if DEBUG
        .task { if let p = await Demo.projectIfAsked(library) { open(p) } }
        #endif
    }

    private func round(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 15)).foregroundStyle(.white).frame(width: 36, height: 36).surface(radius: 18).frame(width: 44, height: 44).contentShape(Rectangle()) }.accessibilityLabel(label)
    }

    // MARK: Projects

    private func resume(_ p: Project) -> some View {
        Button { open(p) } label: {
            Color.clear.aspectRatio(16 / 9, contentMode: .fit).overlay { picture(p) }
                .overlay { LinearGradient(stops: [.init(color: .ink.opacity(0.95), location: 0), .init(color: .ink.opacity(0.4), location: 0.55), .init(color: .clear, location: 1)], startPoint: .bottom, endPoint: .top) }
                .overlay(alignment: .bottom) {
                    HStack(alignment: .bottom) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Pick up where you left off").font(.micro).foregroundStyle(Color.soft)
                            Text(p.name).font(.system(size: 18, weight: .bold)).foregroundStyle(.white).lineLimit(1)
                        }
                        Spacer()
                        Image(systemName: "arrow.right").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white).frame(width: 38, height: 38).background(Color.coral, in: Circle()).shadow(color: .black.opacity(0.45), radius: 8, y: 3)
                    }.padding(14)
                }
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(Color.line, lineWidth: 1) }
        }.buttonStyle(Press()).accessibilityLabel("Continue \(p.name)").accessibilityIdentifier("continue")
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
        if library.projects.isEmpty {
            ContentUnavailableView("Make something move", systemImage: "point.topleft.down.to.point.bottomright.curvepath", description: Text("Tap New project to start."))
        } else if shown.isEmpty {
            ContentUnavailableView("Nothing here", systemImage: "folder", description: Text("Try another folder or search."))
        }
        ForEach(sections, id: \.title) { s in
            if !s.items.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    if !s.title.isEmpty { Text(s.title).font(.section).foregroundStyle(.white) }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 14) { ForEach(s.items) { card($0) } }
                }
            }
        }
    }

    private func card(_ p: Project) -> some View {
        Button { open(p) } label: {
            VStack(alignment: .leading, spacing: 5) {
                picture(p).frame(height: 104).frame(maxWidth: .infinity).clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.line, lineWidth: 1) }
                    .overlay(alignment: .topTrailing) { if library.inDrive.contains(p.id) { Image(systemName: "checkmark.icloud.fill").foregroundStyle(Color.lilac).padding(7).accessibilityLabel("In Google Drive") } }
                Text(p.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                Text(verbatim: "\(clock(p.duration, p.fps)) · \(min(p.width, p.height))p · \(p.fps) fps").font(.micro.monospacedDigit()).foregroundStyle(Color.muted)
                if library.unsaved.contains(p.id) { Text("Over the 500 KB limit. Kept here until there is room.").font(.micro).foregroundStyle(Color.coral) }
            }.contentShape(Rectangle())
        }
        .buttonStyle(Press())
        .accessibilityLabel(p.name).accessibilityIdentifier("project-\(p.name)")
        .contextMenu {
            Button("Duplicate", systemImage: "plus.square.on.square") { attempt { try library.duplicate(p) } }
            Menu("Move to folder", systemImage: "folder") {
                ForEach(folders.filter { $0 != p.folder }, id: \.self) { f in Button(f) { file(p, f) } }
                Button("New folder", systemImage: "folder.badge.plus") { folderName = ""; filing = p }
                if p.folder != nil { Button("Take out of folder") { file(p, nil) } }
            }
            Button("Delete", systemImage: "trash", role: .destructive) { doomed = p }
        }
    }

    private func picture(_ p: Project) -> some View {
        Color.raised
            .overlay {
                if let image = Thumbs.shared.image(p.id) { Image(uiImage: image).resizable().scaledToFill() }
                else { Image(systemName: p.layers.last?.kind.symbol ?? "sparkles").font(.system(size: 22)).foregroundStyle(p.layers.last?.kind.tint ?? .muted) }
            }
            .clipped()
            .task(id: p.id) { await Thumbs.shared.load(p) }
    }

    // MARK: Saved looks and curves

    @ViewBuilder private var saved: some View {
        let store = Presets.shared
        if store.looks.isEmpty && store.curves.isEmpty {
            ContentUnavailableView("Nothing saved yet", systemImage: "wand.and.stars", description: Text("Save a look or a curve while editing and it shows up here for every project."))
        }
        ForEach(store.looks) { k in keepsake(k.name, "\(k.effects.count) effects", "wand.and.stars") { store.looks.removeAll { $0.id == k.id } } }
        ForEach(store.curves) { c in keepsake(c.name, "Curve", "point.topleft.down.to.point.bottomright.curvepath") { store.curves.removeAll { $0.id == c.id } } }
    }
    private func keepsake(_ name: String, _ kind: String, _ symbol: String, _ remove: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: symbol).foregroundStyle(Color.lilac).frame(width: 34)
            VStack(alignment: .leading) { Text(name).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white); Text(kind).font(.micro).foregroundStyle(Color.muted) }
            Spacer()
            IconButton(symbol: "trash", label: "Delete \(name)", action: remove)
        }.padding(10).surface(radius: 12)
    }

    // MARK: Actions

    private func open(_ p: Project) { editor = EditorModel(p, library: library) }
    private func file(_ p: Project, _ name: String?) {
        var q = p
        q.folder = name
        q.updated = Date()
        attempt { try library.save(q) }
        if let folder, !folders.contains(folder) { self.folder = nil }
    }
    private func attempt(_ f: () throws -> Void) { do { try f() } catch { problem = error.localizedDescription } }
    private var driveSymbol: String {
        switch drive.state { case .off: "externaldrive"; case .failed: "exclamationmark.icloud"; case .offline: "icloud.slash"; case .syncing: "arrow.triangle.2.circlepath.icloud"; case .idle: "checkmark.icloud" }
    }
}
