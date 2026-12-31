import SwiftUI

@main
struct MiloMotionApp: App {
    @State private var library: Library
    @State private var drive: DriveSync
    @State private var community = Community()

    init() {
        let l = Library()
        l.cleanUp()
        Files.clearTemporary()
        // Bars are drawn by UIKit, which does not see SwiftUI's fonts.
        UINavigationBar.appearance().titleTextAttributes = [.font: UIFont.archivo(16, 680, width: 114), .foregroundColor: UIColor(Color.paper)]
        for state in [UIControl.State.normal, .highlighted, .disabled] { UIBarButtonItem.appearance().setTitleTextAttributes([.font: UIFont.archivo(15, 600, width: 100)], for: state) }
        _library = State(initialValue: l)
        _drive = State(initialValue: DriveSync(l))
    }

    var body: some Scene {
        WindowGroup { HomeView(library: library, drive: drive, community: community).font(.text).preferredColorScheme(.dark).tint(.accent) }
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
                            HStack { VStack(alignment: .leading, spacing: Gap.hair) { Text(Workspace.preset(m).name).foregroundStyle(Color.paper); Text(Workspace.hint(m)).font(.micro).foregroundStyle(Color.muted) }; Spacer(); if project.layout.mode == m { Image(systemName: "checkmark").foregroundStyle(Color.accent) } }.contentShape(Rectangle())
                        }
                    }
                }
            }.listRowBackground(Color.raised) }.sheetStyle()
            .navigationTitle("New project").navigationBarTitleDisplayMode(.inline).tint(.accent)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Create") { dismiss(); create(project) }.disabled(project.name.trimmingCharacters(in: .whitespaces).isEmpty) }
            }
        }
    }
}
