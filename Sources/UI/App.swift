import SwiftUI

@main
struct MiloMotionApp: App {
    @State private var library: Library
    @State private var drive: DriveSync
    @State private var community: Community
    @State private var incoming: URL?      // a file another app sent here
    @Environment(\.scenePhase) private var phase

    init() {
        Keychain.forgetAfterReinstall()
        let l = Library()
        l.cleanUp(keeping: Presets.shared.fonts)
        Typeface.announce()
        Files.clearTemporary()
        // Bars are drawn by UIKit, which does not see SwiftUI's fonts.
        UINavigationBar.appearance().titleTextAttributes = [.font: UIFont.archivo(16, 680, width: 114), .foregroundColor: UIColor(Color.paper)]
        for state in [UIControl.State.normal, .highlighted, .disabled] { UIBarButtonItem.appearance().setTitleTextAttributes([.font: UIFont.archivo(15, 600, width: 100)], for: state) }
        _library = State(initialValue: l)
        var d: DriveSync?
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-demo") {
            Demo.watch()
            for k in ["demo.links", "drive.trash"] { UserDefaults.standard.removeObject(forKey: k) }
            FakeDrive.who = ProcessInfo.processInfo.environment["GOOGLE"] ?? FakeDrive.who
            d = DriveSync(l, linksKey: "demo.links", google: FakeDrive.door)
            if !args.contains("-welcome") { d?.skip() }
        }
        #endif
        _drive = State(initialValue: d ?? DriveSync(l, presets: .shared))
        _community = State(initialValue: Community())
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                if drive.welcome { WelcomeView(drive: drive).transition(.opacity).zIndex(1) }
                else { HomeView(library: library, drive: drive, community: community, incoming: $incoming) }
            }
            .onOpenURL { if $0.isFileURL { incoming = $0 } }
            .motion(Motion.settle, value: drive.welcome)
            .font(.text).preferredColorScheme(Desk.shared.scheme).tint(.accent)
        }
        .onChange(of: phase) { _, p in if p == .background { drive.finishInBackground() } }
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
                            HStack(spacing: 14) { LayoutPicture(mode: m); VStack(alignment: .leading, spacing: Gap.hair) { Text(Workspace.preset(m).name).foregroundStyle(Color.paper); Text(Workspace.hint(m)).font(.micro).foregroundStyle(Color.muted) }; Spacer(); if project.layout.mode == m { Image(systemName: "checkmark").foregroundStyle(Color.accent) } }.contentShape(Rectangle())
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
