import SwiftUI

/// The first screen. One button, because there is one way in.
struct WelcomeView: View {
    var drive: DriveSync
    @State private var busy = false
    @Environment(\.verticalSizeClass) private var down

    var body: some View {
        GeometryReader { g in
            ScrollView {
                VStack(alignment: .leading, spacing: Gap.three) {
                    Text("Milo Motion").font(.section).foregroundStyle(Color.soft)
                    Spacer(minLength: Gap.two)
                    VStack(alignment: .leading, spacing: Gap.two) {
                        Text("Your edits, safe in your Google account").font(.screen).tracking(-0.4).foregroundStyle(Color.paper).accessibilityAddTraits(.isHeader)
                        Text("Every project saves by itself. Delete the app or change phones, sign in again, and it is all still there.").font(.text).foregroundStyle(Color.soft)
                    }.fixedSize(horizontal: false, vertical: true).arrive(0)
                    VStack(alignment: .leading, spacing: Gap.one) {
                        fact("lock", "You type your password on Google's page. Milo Motion never sees it.")
                        fact("folder", "Milo Motion can only open files it made, not the rest of your Drive.")
                    }.arrive(1)
                    VStack(spacing: Gap.one) {
                        if case .failed(let why) = drive.state { Text(why).font(.note).foregroundStyle(Color.danger).frame(maxWidth: .infinity, alignment: .leading).accessibilityIdentifier("sign in problem") }
                        Button("Continue with Google") { busy = true; Task { await drive.signIn(); busy = false } }.buttonStyle(BigButton(busy: busy)).accessibilityIdentifier("google")
                        Button("Use without signing in") { drive.skip() }.buttonStyle(Press()).font(.label).foregroundStyle(Color.soft).frame(minHeight: 44)
                        Text("Without an account, projects are only on this device and are lost if you delete the app.").font(.note).foregroundStyle(Color.muted).multilineTextAlignment(.center)
                    }.disabled(busy).arrive(2)
                }
                .padding(.horizontal, Gap.two).padding(.vertical, Gap.three).frame(maxWidth: 480, minHeight: g.size.height, alignment: .bottomLeading).frame(maxWidth: .infinity)
            }.scrollBounceBehavior(.basedOnSize)
        }.background(Backdrop())
    }
    private func fact(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Gap.one) {
            Image(systemName: symbol).font(.icon(14)).foregroundStyle(Color.accent).frame(width: 22)
            Text(text).font(.note).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Who is signed in, whether everything is saved, and how much room is left without an account.
struct AccountSheet: View {
    var drive: DriveSync
    var library: Library
    var community: Community
    @State private var busy = false
    @State private var leaving = false
    @State private var stuck = false

    var body: some View {
        NavigationStack {
            Form { Group {
                if let who = drive.account {
                    Section {
                        VStack(alignment: .leading, spacing: Gap.hair) {
                            if !who.name.isEmpty { Text(who.name).font(.strong).foregroundStyle(Color.paper) }
                            Text(who.email).font(.note).foregroundStyle(Color.soft)
                        }.accessibilityElement(children: .combine).accessibilityIdentifier("account")
                        Text(status).foregroundStyle(problem ? Color.danger : .paper).accessibilityIdentifier("drive status")
                        if drive.connected { Button("Save now", systemImage: "arrow.triangle.2.circlepath") { Task { await drive.sync() } }.disabled(syncing) }
                        else { Button("Sign in again", systemImage: "person.crop.circle") { signIn() } }
                        Button(role: .destructive) { leaving = true } label: { HStack { Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right"); Spacer(); if busy { ProgressView() } } }.accessibilityIdentifier("Sign out")
                    } header: { Text("Google account") } footer: {
                        Text("Projects, their clips and their fonts are in a Drive folder called Milo Motion, the only files this app can open there. If a project changed in two places, both versions are kept. Cutouts are rendered again on a new device.").font(.micro).foregroundStyle(Color.muted)
                    }.disabled(busy)
                } else {
                    Section("Google account") {
                        Text(problem ? status : "Sign in and every project saves to your account by itself. Now they are only on this device.").foregroundStyle(problem ? Color.danger : .paper).accessibilityIdentifier("drive status")
                        Button("Continue with Google") { signIn() }.disabled(busy).accessibilityIdentifier("google")
                    }
                }
                Section("Built-in storage") {
                    ProgressView(value: min(Double(library.used) / Double(Library.limit), 1)).tint(library.used > Library.limit * 9 / 10 ? .danger : .paper)
                    Text("\(library.used / 1000) of \(Library.limit / 1000) KB used by projects. Projects saved to your account do not count, and neither do your clips.").font(.note).foregroundStyle(Color.muted)
                }
            }.listRowBackground(Color.raised) }.sheetStyle().navigationTitle("Account").navigationBarTitleDisplayMode(.inline).tint(.accent)
        }
        .interactiveDismissDisabled(busy)
        .alert("Sign out?", isPresented: $leaving) {
            Button("Sign out", role: .destructive) { signOut() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Everything is saved first, then your projects leave this device. They come back when you sign in again. Cutouts have to be rendered again.") }
        .alert("Not everything is saved", isPresented: $stuck) {
            Button("Sign out anyway", role: .destructive) { signOut(anyway: true) }
            Button("Stay signed in", role: .cancel) {}
        } message: { Text("Milo Motion couldn't save to Google just now. If you sign out anyway, your projects stay on this device and are added to whichever account signs in next.") }
    }

    private func signIn() { busy = true; Task { await drive.signIn(); busy = false } }
    private func signOut(anyway: Bool = false) {
        busy = true
        Task {
            if await drive.signOut(anyway: anyway) { EditorModel.clipboard.clear(); await community.signOut(); if !anyway { Thumbs.shared.clear() } } else { stuck = true }
            busy = false
        }
    }
    private var syncing: Bool { if case .syncing = drive.state { true } else { false } }
    private var problem: Bool { if case .failed = drive.state { true } else { false } }
    private var status: String {
        switch drive.state {
        case .off: "Not signed in"
        case .idle: drive.waiting > 0 ? "Saving soon" : drive.lastSync.map { "All projects saved. Last checked \($0.formatted(date: .omitted, time: .shortened))." } ?? "Signed in"
        case .syncing(let what): what + "…"
        case .offline: DriveError.offline.localizedDescription
        case .failed(let why): why
        }
    }
}
