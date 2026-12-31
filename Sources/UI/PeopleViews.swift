import SwiftUI

struct PersonView: View {
    var community: Community
    var id: String
    var open: (Place) -> Void
    @State private var list: PostList
    @State private var person: Person?
    @State private var looked = false
    @State private var editing = false
    @State private var leaving = false
    @State private var busy = false

    init(community: Community, id: String, open: @escaping (Place) -> Void) {
        self.community = community; self.id = id; self.open = open
        _list = State(initialValue: PostList(community, .person(id)))
    }
    private var mine: Bool { id == community.me?.id }

    var body: some View {
        Group {
            if let p = mine ? community.me : person {
                PostsView(community: community, list: list, empty: p.blocked ? ("You blocked @\(p.handle)", "Unblock them to see their posts.") : ("No posts yet", mine ? "What you share shows up here." : "Check back later."), also: load, open: open) { header(p) }
            } else if looked { ContentUnavailableView("Can't show this profile", systemImage: "person.slash", description: Text("The account may be gone, or you can't see it.")) }
            else { ProgressView() }
        }
        .screen(mine ? "Your profile" : "Profile")
        .toolbar { ToolbarItem(placement: .primaryAction) { menu } }
        .task { await load(); looked = true }
        .sheet(isPresented: $editing) { EditView(community: community) }
        .alert("Delete your account?", isPresented: $leaving) {
            Button("Delete account", role: .destructive) { change { await community.deleteAccount() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Your profile, posts, pictures and videos are deleted for good. Projects on this phone stay.") }
    }

    private func load() async {
        if mine { await community.open() } else { await community.attempt { person = try await community.client.person(id) } }
    }
    private func change(_ f: @escaping () async -> Void) { busy = true; Task { await f(); busy = false } }

    private func header(_ p: Person) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Avatar(name: p.name, handle: p.handle, size: 64)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(p.name).font(.system(size: 18, weight: .bold)).foregroundStyle(.white)
                        if p.moderator { Image(systemName: "shield.fill").font(.system(size: 12)).foregroundStyle(Color.lilac).accessibilityLabel("Moderator") }
                    }
                    Text("@\(p.handle)").font(.system(size: 13)).foregroundStyle(Color.muted)
                }
                Spacer(minLength: 0)
            }
            if !p.bio.isEmpty { Text(verbatim: p.bio).font(.system(size: 14)).foregroundStyle(Color.soft) }
            if p.banned { Label("Suspended", systemImage: "exclamationmark.octagon").font(.label).foregroundStyle(Color.danger) }
            HStack(spacing: 16) { number(p.followers, "followers"); number(p.following, "following") }
            if mine { Button("Edit profile") { editing = true }.buttonStyle(Chip(height: 40)).accessibilityIdentifier("Edit profile") }
            else if p.blocked { Button("Unblock") { change { if await community.block(id, p.handle, false) { await load(); await list.refresh() } } }.buttonStyle(Chip(on: true, height: 40)) }
            else { Button(p.followed ? "Following" : "Follow") { follow(p) }.buttonStyle(Chip(on: !p.followed, height: 40)).accessibilityIdentifier("Follow") }
        }.disabled(busy).padding(14).frame(maxWidth: .infinity, alignment: .leading).surface(.panel, radius: 16)
    }
    private func number(_ n: Int, _ what: String) -> some View {
        HStack(spacing: 4) { Text("\(n)").fontWeight(.bold).foregroundStyle(.white); Text(what).foregroundStyle(Color.muted) }.font(.system(size: 13)).accessibilityElement(children: .combine)
    }
    private func follow(_ p: Person) {
        change {
            guard await community.follow(id, !p.followed) else { return }
            person?.followed = !p.followed
            person?.followers += p.followed ? -1 : 1
        }
    }

    private var menu: some View {
        Menu {
            if mine {
                Button("Blocked people", systemImage: "hand.raised") { open(.blocked) }
                Button("Sign out", systemImage: "rectangle.portrait.and.arrow.right") { change { await community.signOut() } }
                Button("Delete account", systemImage: "trash", role: .destructive) { leaving = true }
            } else if let p = person {
                if !p.blocked { Button("Block @\(p.handle)", systemImage: "hand.raised", role: .destructive) { change { if await community.block(id, p.handle, true) { await load() } } } }
                if community.me?.moderator == true, !p.moderator {
                    Button(p.banned ? "Lift suspension" : "Suspend account", systemImage: "exclamationmark.octagon", role: p.banned ? nil : .destructive) { change { if await community.ban(id, !p.banned) { person?.banned = !p.banned } } }
                }
            }
        } label: { Image(systemName: "ellipsis.circle") }.disabled(busy).accessibilityLabel("More").accessibilityIdentifier("profile menu")
    }
}

private struct EditView: View {
    var community: Community
    @State private var name: String
    @State private var bio: String
    @State private var busy = false
    @Environment(\.dismiss) private var dismiss
    init(community: Community) {
        self.community = community
        _name = State(initialValue: community.me?.name ?? ""); _bio = State(initialValue: community.me?.bio ?? "")
    }
    var body: some View {
        NavigationStack {
            Form { Group {
                TextField("Name", text: $name)
                Section { TextField("About you", text: $bio, axis: .vertical).lineLimit(3...6) } footer: { Text("\(bio.trimmed.unicodeScalars.count) of 160") }
            }.listRowBackground(Color.raised) }.sheetStyle()
            .navigationTitle("Edit profile").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).disabled(busy || !name.trimmed.fits(40) || bio.trimmed.unicodeScalars.count > 160) }
            }
        }.notices(community).preferredColorScheme(.dark).tint(.coral)
    }
    private func save() {
        busy = true
        Task { if await community.edit(name: name.trimmed, bio: bio.trimmed) { dismiss() }; busy = false }
    }
}

struct BlockedView: View {
    var community: Community
    @State private var people: [Person]?
    @State private var failed = false
    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                if let people {
                    if people.isEmpty { ContentUnavailableView("Nobody is blocked", systemImage: "hand.raised", description: Text("People you block can't see your posts, and you won't see theirs.")) }
                    ForEach(people) { row($0) }
                } else if failed { Button("Try again") { Task { await load() } }.buttonStyle(Chip(on: true, height: 40)).padding(40) }
                else { ProgressView().padding(40) }
            }.padding(16).frame(maxWidth: 640).frame(maxWidth: .infinity)
        }.screen("Blocked people").task { await load() }
    }
    private func row(_ p: Person) -> some View {
        HStack(spacing: 10) {
            Avatar(name: p.name, handle: p.handle, size: 38)
            VStack(alignment: .leading) {
                Text(p.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                Text("@\(p.handle)").font(.system(size: 12)).foregroundStyle(Color.muted)
            }
            Spacer()
            Button("Unblock") { Task { if await community.block(p.id, p.handle, false) { people?.removeAll { $0.id == p.id } } } }.buttonStyle(Chip(height: 40))
        }.padding(12).surface(.panel, radius: 14)
    }
    private func load() async {
        failed = false
        let ok = await community.attempt { people = try await community.client.blocked() }
        failed = !ok
    }
}

/// Reported posts, for moderators. The database refuses this to everyone else.
struct QueueView: View {
    var community: Community
    var open: (Place) -> Void
    private struct Case { var post: String; var why: [String] }
    @State private var cases: [Case]?
    @State private var failed = false
    @State private var busy = false

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 14) {
                if let cases {
                    let waiting = cases.filter { community.posts[$0.post] != nil }
                    if waiting.isEmpty { ContentUnavailableView("No reports", systemImage: "checkmark.shield", description: Text("Reported posts wait here until you decide.")) }
                    ForEach(waiting, id: \.post) { c in if let p = community.posts[c.post] { row(c, p) } }
                } else if failed { Button("Try again") { Task { await load() } }.buttonStyle(Chip(on: true, height: 40)).padding(40) }
                else { ProgressView().padding(40) }
            }.padding(16).frame(maxWidth: 640).frame(maxWidth: .infinity)
        }
        .screen("Reports").refreshable { await Task { await load() }.value }.task { await load() }
    }
    private func row(_ c: Case, _ p: Post) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(Set(c.why).sorted().joined(separator: ", ") + (c.why.count > 1 ? " (\(c.why.count) reports)" : ""), systemImage: "flag.fill").font(.label).foregroundStyle(Color.sand)
            PostCard(community: community, post: p, open: open)
            HStack(spacing: 8) {
                Button("Keep post") { act { if await community.attempt({ try await community.client.close(reportsOn: p.id) }) { cases?.removeAll { $0.post == p.id } } } }.buttonStyle(Chip(height: 44)).accessibilityIdentifier("keep-\(p.id)")
                Button("Delete post") { act { await community.delete(p) } }.buttonStyle(Chip(on: true, height: 44)).accessibilityIdentifier("remove-\(p.id)")
                Spacer()
            }.disabled(busy)
        }
    }
    private func act(_ f: @escaping () async -> Void) { busy = true; Task { await f(); busy = false } }
    private func load() async {
        failed = false
        let ok = await community.attempt {
            var found: [Case] = []
            for r in try await community.client.reports() {
                if let i = found.firstIndex(where: { $0.post == r.post }) { found[i].why.append(r.reason) } else { found.append(Case(post: r.post, why: [r.reason])) }
            }
            for c in found { if let p = try await community.client.post(c.post) { community.keep([p]) } }
            cases = found
        }
        failed = !ok
    }
}
