import SwiftUI

@main
struct MiloMotionApp: App {
    @State private var library: Library
    @State private var drive: DriveSync
    @State private var community = Community()

    init() {
        let l = Library()
        l.cleanUp()
        _library = State(initialValue: l)
        _drive = State(initialValue: DriveSync(l))
    }

    var body: some Scene {
        WindowGroup { HomeView(library: library, drive: drive, community: community).preferredColorScheme(.dark).tint(.coral) }
    }
}

struct NewProjectSheet: View {
    var create: (Project) -> Void
    @State private var project = Project()
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form { Group {
                TextField("Name", text: $project.name).accessibilityIdentifier("project name")
                CanvasFields(width: $project.width, height: $project.height, fps: $project.fps)
                Section("Workspace") {
                    ForEach(Workspace.Mode.allCases, id: \.self) { m in
                        Button { project.layout = .preset(m) } label: {
                            HStack { VStack(alignment: .leading, spacing: 2) { Text(Workspace.preset(m).name).foregroundStyle(.white); Text(Workspace.hint(m)).font(.micro).foregroundStyle(Color.muted) }; Spacer(); if project.layout.mode == m { Image(systemName: "checkmark").foregroundStyle(Color.coral) } }.contentShape(Rectangle())
                        }
                    }
                }
            }.listRowBackground(Color.raised) }.sheetStyle()
            .navigationTitle("New project").navigationBarTitleDisplayMode(.inline).tint(.coral)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Create") { dismiss(); create(project) }.disabled(project.name.trimmingCharacters(in: .whitespaces).isEmpty) }
            }
        }
    }
}
