import SwiftUI

enum Place: Hashable { case thread(String), person(String), blocked, queue }

struct CommunityView: View {
    var community: Community
    @State private var path: [Place] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                switch community.stage {
                case .starting: ProgressView()
                case .unreachable(let why):
                    Blank(title: "Can't reach the community", symbol: "wifi.slash", hint: why) {
                        Button("Try again") { Task { await community.open() } }.buttonStyle(Chip(on: true, height: 44))
                    }
                case .signedOut: SignInView(community: community)
                case .newcomer: JoinView(community: community)
                case .ready: FeedView(community: community) { path.append($0) }
                }
            }
            .screen("Community")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.accessibilityIdentifier("Close community") } }
            .navigationDestination(for: Place.self) { place in
                switch place {
                case .thread(let id): ThreadView(community: community, id: id) { path.append($0) }
                case .person(let id): PersonView(community: community, id: id) { path.append($0) }
                case .blocked: BlockedView(community: community)
                case .queue: QueueView(community: community) { path.append($0) }
                }
            }
        }
        .notices(community)
        .task { await community.open() }
        .onChange(of: community.stage) { _, s in if s != .ready { path = [] } }
    }
}

extension View {
    func screen(_ title: String) -> some View {
        frame(maxWidth: 680, maxHeight: .infinity).frame(maxWidth: .infinity).background(Color.ink.ignoresSafeArea())
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline).toolbarBackground(Color.ink, for: .navigationBar)
            .toolbar { ToolbarItem(placement: .principal) { Text(title).font(.sheetTitle).foregroundStyle(Color.paper).accessibilityAddTraits(.isHeader) } }
    }
    func notices(_ community: Community) -> some View { modifier(Notices(community: community)) }
    func dock<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let inside = content().padding(.horizontal, Gap.two).padding(.vertical, Gap.one).background(Color.ink.ignoresSafeArea(edges: .bottom)).hairline(.top)
        return safeAreaInset(edge: .bottom, spacing: 0) { inside }
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    /// Counts the way the database does, where one emoji can be several.
    func fits(_ limit: Int) -> Bool { !isEmpty && unicodeScalars.count <= limit }
}

/// Short messages at the top. Unlike an alert, they can show over any sheet.
private struct Notices: ViewModifier {
    var community: Community
    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            if let text = community.notice {
                Button { community.notice = nil } label: {
                    Text(text).font(.label).foregroundStyle(Color.paper).multilineTextAlignment(.leading).padding(Gap.two).frame(maxWidth: .infinity, alignment: .leading).surface(.pressed, radius: Round.card, line: .lineStrong)
                }
                .buttonStyle(Press()).padding(.horizontal, Gap.two).padding(.top, Gap.four + Gap.three)
                .accessibilityIdentifier("notice").accessibilityHint("Dismisses this message")
                .transition(.move(edge: .top).combined(with: .opacity))
                .task(id: text) {
                    AccessibilityNotification.Announcement(text).post()
                    do { try await Task.sleep(for: .seconds(6)); community.notice = nil } catch {}
                }
            }
        }.animation(.easeOut(duration: 0.2), value: community.notice)
    }
}

// MARK: Getting in

private struct SignInView: View {
    var community: Community
    @State private var new = true
    @State private var email = ""
    @State private var password = ""
    @State private var busy = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Gap.two) {
                Text(new ? "Join the community" : "Welcome back").font(.screen).foregroundStyle(Color.paper).accessibilityAddTraits(.isHeader)
                Text("Share edits, ask questions and follow people whose work you like.").font(.text).foregroundStyle(Color.soft)
                Tabs(items: [true, false], selection: $new) { $0 ? "New here" : "I have an account" }
                TextField("Email", text: $email, prompt: .hint("Email")).keyboardType(.emailAddress).textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled().field(height: 48).accessibilityIdentifier("email")
                SecureField("Password", text: $password, prompt: .hint("Password")).textContentType(.password).onSubmit(go).field(height: 48).accessibilityIdentifier("password")
                Button(new ? "Create account" : "Sign in", action: go)
                    .buttonStyle(BigButton(busy: busy)).disabled(!ready).accessibilityIdentifier("enter")
                Text(new ? "Use at least 8 characters and keep the password somewhere safe. It can't be reset by email yet. Other people never see your email." : "Forgot your password? It can't be reset by email yet.")
                    .font(.note).foregroundStyle(Color.muted)
            }.padding(Gap.two).frame(maxWidth: 480).frame(maxWidth: .infinity)
        }.scrollDismissesKeyboard(.interactively)
    }
    private var ready: Bool { !busy && email.contains("@") && password.count >= (new ? 8 : 1) }
    private func go() {
        guard ready else { return }
        busy = true
        Task { await community.enter(email: email, password: password, new: new); busy = false }
    }
}

private struct JoinView: View {
    var community: Community
    @State private var handle = ""
    @State private var name = ""
    @State private var agreed = false
    @State private var busy = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Gap.two) {
                Text("Set up your profile").font(.screen).foregroundStyle(Color.paper).accessibilityAddTraits(.isHeader)
                TextField("Username", text: $handle, prompt: .hint("Username")).textInputAutocapitalization(.never).autocorrectionDisabled().field(height: 48).accessibilityIdentifier("handle")
                    .onChange(of: handle) { _, h in handle = String(h.lowercased().replacing(" ", with: "_").filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }.prefix(20)) }
                Text("3 to 20 letters, numbers or underscores. You can't change it later.").font(.note).foregroundStyle(Color.muted)
                TextField("Name", text: $name, prompt: .hint("Name")).field(height: 48).accessibilityIdentifier("display name")
                VStack(alignment: .leading, spacing: Gap.one) {
                    Text("Community rules").font(.section).foregroundStyle(Color.paper)
                    Text("Be kind. No harassment, hate, threats, nudity or spam.\nOnly post work you have the right to share.\nDon't share anyone's private details.\nModerators can remove posts and suspend accounts.").font(.note).foregroundStyle(Color.soft).lineSpacing(4)
                }.padding(Gap.two).frame(maxWidth: .infinity, alignment: .leading).surface(radius: Round.card)
                Button { agreed.toggle() } label: {
                    HStack(spacing: Gap.one) {
                        Image(systemName: agreed ? "checkmark.circle.fill" : "circle").font(.icon(20)).foregroundStyle(agreed ? Color.accent : .muted)
                        Text("I am 13 or older and I agree to the rules").font(.text).foregroundStyle(Color.paper)
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.accessibilityIdentifier("agree").accessibilityAddTraits(agreed ? .isSelected : [])
                Button("Join", action: join)
                    .buttonStyle(BigButton(busy: busy)).disabled(busy || !agreed || handle.count < 3 || !name.trimmed.fits(40)).accessibilityIdentifier("Join")
                Button("Sign out") { Task { await community.signOut() } }.font(.label).foregroundStyle(Color.muted).frame(maxWidth: .infinity, minHeight: 44)
            }.padding(Gap.two).frame(maxWidth: 480).frame(maxWidth: .infinity)
        }.scrollDismissesKeyboard(.interactively)
    }
    private func join() { busy = true; Task { await community.join(handle: handle, name: name.trimmed); busy = false } }
}

// MARK: Reading

private struct FeedView: View {
    var community: Community
    var open: (Place) -> Void
    @State private var everyone: PostList
    @State private var following: PostList
    @State private var onlyFollowing = false
    @State private var writing = false

    init(community: Community, open: @escaping (Place) -> Void) {
        self.community = community; self.open = open
        _everyone = State(initialValue: PostList(community, .everyone)); _following = State(initialValue: PostList(community, .following))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack { Tabs(items: [false, true], selection: $onlyFollowing) { $0 ? "Following" : "Everyone" }; Spacer() }.padding(.horizontal, Gap.two).hairline(.bottom)
            PostsView(community: community, list: onlyFollowing ? following : everyone,
                      empty: onlyFollowing ? ("No posts here yet", "Follow people from their profile and their posts show up here.") : ("Nothing posted yet", "Be the first to share something."), open: open) { EmptyView() }
                .id(onlyFollowing)
        }
        .onChange(of: onlyFollowing) { _, on in if on { Task { await following.refresh() } } }
        .dock {
            if community.canWrite { Button { writing = true } label: { Text("New post") }.buttonStyle(BigButton()).accessibilityIdentifier("New post") }
            else { Text("Your account is suspended. You can read, but not post.").font(.note).foregroundStyle(Color.danger).frame(maxWidth: .infinity) }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if community.me?.moderator == true { Button { open(.queue) } label: { Image(systemName: "shield") }.accessibilityLabel("Reports").accessibilityIdentifier("Reports") }
                if let me = community.me { Button { open(.person(me.id)) } label: { Avatar(name: me.name, handle: me.handle, size: 30) }.accessibilityLabel("Your profile").accessibilityIdentifier("Your profile") }
            }
        }
        .sheet(isPresented: $writing) { Composer(community: community, replyTo: nil) { Task { onlyFollowing = false; await everyone.refresh() } } }
    }
}

struct PostsView<Header: View>: View {
    var community: Community
    var list: PostList
    var empty: (title: String, hint: String)
    var also: () async -> Void = {}
    var open: (Place) -> Void
    @ViewBuilder var header: Header

    var body: some View {
        let posts = list.posts
        ScrollView {
            LazyVStack(spacing: 0) {
                header
                ForEach(Array(posts.enumerated()), id: \.element.id) { i, p in
                    PostCard(community: community, post: p, open: open).arrive(i).onAppear { if p.id == posts.last?.id { Task { await list.next() } } }
                }
                if let why = list.problem {
                    VStack(spacing: Gap.one) {
                        Text(why).font(.note).foregroundStyle(Color.soft)
                        Button("Try again") { Task { if posts.isEmpty { await list.refresh() } else { await list.next() } } }.buttonStyle(Chip(on: true, height: 40))
                    }.padding(Gap.three)
                } else if list.loading { ProgressView().padding(Gap.three) }
                else if list.loaded, posts.isEmpty { Blank(empty.title, symbol: "bubble.left.and.bubble.right", hint: empty.hint) }
            }.padding(.horizontal, Gap.two).padding(.vertical, Gap.one).frame(maxWidth: 640).frame(maxWidth: .infinity)
        }
        // Its own task: the list changing under the spinner must not cancel the refresh.
        .refreshable { await Task { await also(); await list.refresh() }.value }
        .task { if !list.loaded { await list.refresh() } }
    }
}

private struct ThreadView: View {
    var community: Community
    var id: String
    var open: (Place) -> Void
    @State private var replies: PostList
    @State private var looked = false
    @State private var writing = false

    init(community: Community, id: String, open: @escaping (Place) -> Void) {
        self.community = community; self.id = id; self.open = open
        _replies = State(initialValue: PostList(community, .replies(id)))
    }

    var body: some View {
        let post = community.posts[id]
        Group {
            if post == nil, looked { Blank("This post is gone", symbol: "bubble.left", hint: "It was deleted, or you can't see this person's posts.") }
            else {
                PostsView(community: community, list: replies, empty: ("No replies yet", "Say something nice."), also: { await community.fetch(id) }, open: open) {
                    if let up = post?.reply_to { Button { open(.thread(up)) } label: { Label("See the post this replies to", systemImage: "arrow.turn.left.up") }.buttonStyle(Chip(height: 40)).frame(maxWidth: .infinity, alignment: .leading) }
                    if let post { PostCard(community: community, post: post, main: true, open: open) }
                }
            }
        }
        .screen("Post")
        .dock { if community.canWrite, post != nil { Button { writing = true } label: { Text("Reply") }.buttonStyle(BigButton()).accessibilityIdentifier("write reply") } }
        .task { await community.fetch(id); looked = true }
        .sheet(isPresented: $writing) { Composer(community: community, replyTo: post) { Task { await community.fetch(id); await replies.refresh() } } }
    }
}
