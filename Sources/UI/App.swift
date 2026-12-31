import SwiftUI

@main
struct MiloMotionApp: App {
    @State private var library: Library
    @State private var drive: DriveSync

    init() {
        let l = Library()
        l.cleanUp()
        _library = State(initialValue: l)
        _drive = State(initialValue: DriveSync(l))
    }

    var body: some Scene {
        WindowGroup { HomeView(library: library, drive: drive).preferredColorScheme(.dark).tint(.coral) }
    }
}

struct HomeView: View {
    var library: Library
    var drive: DriveSync
    @State private var editor: EditorModel?
    @State private var search = ""
    @State private var creating = false
    @State private var storage = false
    @State private var doomed: Project?
    @State private var problem: String?
    @Environment(\.scenePhase) private var phase

    private var shown: [Project] { library.projects.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) } }

    var body: some View {
        if let editor {
            EditorView(model: editor, drive: drive) { self.editor = nil; Task { await drive.sync() } }.id(editor.project.id)
        } else { home }
    }

    private var home: some View {
        NavigationStack {
            List {
                if library.unreadable > 0 { Label("\(library.unreadable) project file could not be read. It was left untouched.", systemImage: "exclamationmark.triangle").foregroundStyle(Color.coral) }
                ForEach(shown) { p in
                    Button { editor = EditorModel(p, library: library) } label: { row(p) }
                        .listRowBackground(Color.panel).accessibilityIdentifier("project-\(p.name)")
                        .swipeActions { Button("Delete", role: .destructive) { doomed = p } }
                        .contextMenu {
                            Button("Duplicate", systemImage: "plus.square.on.square") { attempt { try library.duplicate(p) } }
                            Button("Delete", systemImage: "trash", role: .destructive) { doomed = p }
                        }
                }
            }
            .scrollContentBackground(.hidden).background(Color.ink)
            .overlay {
                if library.projects.isEmpty { ContentUnavailableView("Make something move", systemImage: "point.topleft.down.to.point.bottomright.curvepath", description: Text("Tap New project to start.")) }
                else if shown.isEmpty { ContentUnavailableView.search(text: search) }
            }
            .searchable(text: $search, prompt: "Search projects")
            .navigationTitle("Milo Motion")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button { storage = true } label: { Image(systemName: driveSymbol) }.accessibilityLabel("Storage and Google Drive").accessibilityIdentifier("Storage") }
            }
            .safeAreaInset(edge: .bottom) {
                Button { creating = true } label: { Label("New project", systemImage: "plus").font(.headline).frame(maxWidth: .infinity, minHeight: 52).background(Color.coral, in: RoundedRectangle(cornerRadius: 16)).foregroundStyle(Color.ink) }.padding(16).accessibilityIdentifier("New project")
            }
        }
        .sheet(isPresented: $creating) { NewProjectSheet { p in attempt { try library.create(p); editor = EditorModel(p, library: library) } }.preferredColorScheme(.dark) }
        .sheet(isPresented: $storage) { DriveSheet(drive: drive, library: library).preferredColorScheme(.dark) }
        .alert("Delete “\(doomed?.name ?? "")”?", isPresented: Binding(get: { doomed != nil }, set: { if !$0 { doomed = nil } }), presenting: doomed) { p in
            Button("Delete", role: .destructive) { drive.delete(p) }
            Button("Cancel", role: .cancel) {}
        } message: { p in Text(library.inDrive.contains(p.id) ? "It is removed from this device and moved to the trash in Google Drive." : "This cannot be undone.") }
        .alert("Milo Motion", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) { Button("OK") {} } message: { Text(problem ?? "") }
        .task { await drive.sync() }
        .onChange(of: phase) { _, p in if p == .active { Task { await drive.sync() } } }
        #if DEBUG
        .task { if let p = await Demo.projectIfAsked(library) { editor = EditorModel(p, library: library) } }
        #endif
    }

    private var driveSymbol: String {
        switch drive.state { case .off: "externaldrive"; case .failed: "exclamationmark.icloud"; case .offline: "icloud.slash"; case .syncing: "arrow.triangle.2.circlepath.icloud"; case .idle: "checkmark.icloud" }
    }

    private func attempt(_ f: () throws -> Void) { do { try f() } catch { problem = error.localizedDescription } }

    private func row(_ p: Project) -> some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 10).fill(LinearGradient(colors: [.lilac, .coral], startPoint: .topLeading, endPoint: .bottomTrailing)).frame(width: 52, height: 52)
                .overlay { Image(systemName: p.layers.last?.kind.symbol ?? "sparkles").foregroundStyle(Color.ink) }
            VStack(alignment: .leading, spacing: 3) {
                Text(p.name).font(.headline).foregroundStyle(.white)
                Text("\(clock(p.duration, p.fps)) · \(p.width)×\(p.height) · \(p.fps) fps · \(p.layout.name)").font(.caption).foregroundStyle(.secondary)
                if library.unsaved.contains(p.id) { Text("Over the 500 KB limit. Kept here until there is room.").font(.caption).foregroundStyle(Color.coral) }
            }
            Spacer()
            if library.inDrive.contains(p.id) { Image(systemName: "checkmark.icloud").foregroundStyle(Color.lilac).accessibilityLabel("In Google Drive") }
        }.padding(.vertical, 4)
    }
}

struct NewProjectSheet: View {
    var create: (Project) -> Void
    @State private var project = Project()
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $project.name).accessibilityIdentifier("project name")
                CanvasFields(width: $project.width, height: $project.height, fps: $project.fps)
                Section("Workspace") {
                    ForEach(Workspace.Mode.allCases, id: \.self) { m in
                        Button { project.layout = .preset(m) } label: {
                            HStack { VStack(alignment: .leading, spacing: 2) { Text(Workspace.preset(m).name).foregroundStyle(.white); Text(Workspace.hint(m)).font(.caption).foregroundStyle(Color.secondary) }; Spacer(); if project.layout.mode == m { Image(systemName: "checkmark").foregroundStyle(Color.coral) } }.contentShape(Rectangle())
                        }
                    }
                }
            }
            .navigationTitle("New project").navigationBarTitleDisplayMode(.inline).tint(.coral)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Create") { dismiss(); create(project) }.disabled(project.name.trimmingCharacters(in: .whitespaces).isEmpty) }
            }
        }
    }
}
