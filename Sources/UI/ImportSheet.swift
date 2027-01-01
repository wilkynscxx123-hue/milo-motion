import SwiftUI
import UniformTypeIdentifiers

/// Shows what came over from another app before anything is kept.
struct ImportSheet: View {
    var file: ImportFile
    var open: ((Project) throws -> Void)?      // missing inside the editor, where only presets make sense
    @State private var choice = 0
    @State private var found: Imported?
    @State private var problem: String?
    @State private var working = false
    @State private var finding = false
    @State private var saved = false
    @Environment(\.dismiss) private var dismiss

    private var projects: Bool { open != nil && found?.presetOnly != true }

    var body: some View {
        NavigationStack {
            Form { Group {
                if file.scenes.count > 1 {
                    Section(file.app == "After Effects" ? "Composition" : "Project") {
                        Picker("Import", selection: $choice) { ForEach(file.scenes.indices, id: \.self) { Text(file.scenes[$0].name).tag($0) } }.pickerStyle(.menu).disabled(working).accessibilityIdentifier("composition")
                    }
                }
                if let found { report(found) }
                else if let problem { Label(problem, systemImage: "exclamationmark.triangle").font(.note).foregroundStyle(Color.danger) }
                else { HStack(spacing: Gap.one) { ProgressView(); Text("Reading the file").font(.note).foregroundStyle(Color.soft) } }
            }.listRowBackground(Color.raised) }
            .sheetStyle()
            .safeAreaInset(edge: .bottom, spacing: 0) { if let found { actions(found) } }
            .navigationTitle("Import from \(file.app)").navigationBarTitleDisplayMode(.inline).tint(.accent)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(saved && !projects ? "Done" : "Cancel") { dismiss() } } }
        }
        .task(id: choice) { await read() }
        .pickFiles($finding, [.movie, .image, .audio], several: true) { urls in
            guard var next = found else { return }
            Task {
                working = true
                let n = await next.find(urls)
                found = next
                working = false
                problem = n < urls.count ? "\(urls.count - n) of the files did not match a missing clip. The names have to be the same." : nil
            }
        }
    }

    private func read() async {
        found = nil; problem = nil; saved = false
        let file = file, choice = choice
        do {
            var out = try await Task.detached(priority: .userInitiated) { try file.build(choice) }.value
            await file.unpack(&out)
            if !Task.isCancelled { found = out }
        } catch { if !Task.isCancelled { problem = error.localizedDescription } }
    }

    @ViewBuilder private func report(_ r: Imported) -> some View {
        Section("What came over") {
            if r.presetOnly {
                line(r.looks.isEmpty ? "Nothing in this preset has a match in Milo" : "\(count(r.notes.effects, "effect")) and \(count(r.notes.keys, "keyframe"))", r.looks.isEmpty ? "exclamationmark.triangle" : "checkmark", r.looks.isEmpty ? .danger : .good)
            } else {
                line("\(count(r.notes.layers, "layer")), \(count(r.notes.effects, "effect")) and \(count(r.notes.keys, "keyframe"))", "checkmark", .good)
                Text(verbatim: "\(r.project.width) × \(r.project.height), \(r.project.fps) fps, \(clock(r.project.duration, r.project.fps))").font(.note).foregroundStyle(Color.soft)
            }
            if let problem { Text(problem).font(.note).foregroundStyle(Color.danger) }
        }
        if !r.missing.isEmpty, projects {
            Section {
                ForEach(r.missing.keys.sorted(), id: \.self) { line($0, "film", .sand) }
                Button(working ? "Adding clips" : "Find missing clips") { finding = true }.font(.strong).foregroundStyle(working ? Color.muted : .accent).disabled(working).accessibilityIdentifier("find clips")
            } header: { Text("Missing clips") } footer: {
                Text("This file names these clips but does not hold them. Choose files with the same names, or open the project now and add them later with Replace from Files under Edit. Until then they are grey.").font(.micro).foregroundStyle(Color.muted)
            }
        }
        list("Close, but not the same", r.notes.close, "approximatelyequal")
        list("Left out", r.notes.left, "minus.circle")
    }
    @ViewBuilder private func list(_ title: String, _ lines: [ImportNotes.Line], _ symbol: String) -> some View {
        if !lines.isEmpty { Section(title) { ForEach(lines) { l in line(l.count > 1 ? "\(l.text) (\(l.count) times)" : l.text, symbol, .soft) } } }
    }
    private func line(_ text: String, _ symbol: String, _ tint: Color) -> some View {
        Label { Text(text).font(.note).foregroundStyle(Color.paper) } icon: { Image(systemName: symbol).font(.icon(14)).foregroundStyle(tint) }
    }
    private func count(_ n: Int, _ thing: String) -> String { "\(n) \(thing)\(n == 1 ? "" : "s")" }

    private func actions(_ r: Imported) -> some View {
        VStack(spacing: Gap.one) {
            if projects, let open {
                Button { do { try open(r.project); dismiss() } catch { problem = error.localizedDescription } } label: { Text("Open as project") }
                    .buttonStyle(BigButton()).disabled(working).accessibilityIdentifier("open import")
            }
            if !r.looks.isEmpty {
                let title = saved ? "Saved to your looks" : r.looks.count == 1 ? "Save as preset" : "Save \(r.looks.count) presets"
                if projects { Button { keep(r) } label: { Text(title).frame(maxWidth: .infinity) }.buttonStyle(Chip(height: 48)).disabled(saved).accessibilityIdentifier("save presets") }
                else { Button(title) { keep(r) }.buttonStyle(BigButton()).disabled(saved).accessibilityIdentifier("save presets") }
            }
        }.padding(.horizontal, Gap.two).padding(.vertical, Gap.one).bar()
    }
    private func keep(_ r: Imported) { Presets.shared.looks.append(contentsOf: r.looks); saved = true }
}

extension View {
    /// A file chooser that ends in the import sheet. So does a file sent from another app.
    func importing(_ choosing: Binding<Bool>, incoming: Binding<URL?> = .constant(nil), open: ((Project) throws -> Void)? = nil, problem: @escaping (String) -> Void) -> some View {
        modifier(Importing(choosing: choosing, incoming: incoming, open: open, problem: problem))
    }
}

private struct Importing: ViewModifier {
    @Binding var choosing: Bool
    @Binding var incoming: URL?
    var open: ((Project) throws -> Void)?
    var problem: (String) -> Void
    @State private var chosen: Chosen?
    private struct Chosen: Identifiable { let id = UUID(); var file: ImportFile }

    func body(content: Content) -> some View {
        content
            .pickFiles(asking, [.item]) { load($0[0]) }
            .task(id: incoming) { if let url = incoming { incoming = nil; load(url) } }
            .sheet(item: $chosen) { ImportSheet(file: $0.file, open: open).preferredColorScheme(.dark) }
            #if DEBUG
            .onChange(of: choosing) { _, now in if now, let sample = Demo.importFile { choosing = false; load(sample) } }
            #endif
    }
    /// Tests cannot use the system's file chooser, so they get a file of their own.
    private var asking: Binding<Bool> {
        #if DEBUG
        Binding { choosing && Demo.importFile == nil } set: { choosing = $0 }
        #else
        $choosing
        #endif
    }
    private func load(_ url: URL) {
        Task {
            do { chosen = Chosen(file: try await Task.detached(priority: .userInitiated) { try ImportFile(url) }.value) }
            catch { problem(error.localizedDescription) }
            // iOS leaves its copy of a sent file here. Never anything outside Milo's own folder.
            let inbox = URL.documentsDirectory.appending(path: "Inbox").resolvingSymlinksInPath().path + "/"
            if url.resolvingSymlinksInPath().path.hasPrefix(inbox) { try? FileManager.default.removeItem(at: url) }
        }
    }
}
