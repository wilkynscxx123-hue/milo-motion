import AVKit
import PhotosUI
import SwiftUI

struct Avatar: View {
    var name: String, handle: String
    var size: CGFloat
    private static let tints = [LayerKind.video, .text, .shape, .audio, .adjustment, .group].map(\.tint)
    var body: some View {
        let pick = handle.unicodeScalars.reduce(0) { $0 + Int($1.value) } % Self.tints.count
        Text(name.prefix(1).uppercased()).font(Font(UIFont.archivo(size * 0.46, 760, width: 112))).foregroundStyle(Color.ink).frame(width: size, height: size)
            .background(Self.tints[pick], in: Circle())
            .accessibilityHidden(true)
    }
}

struct PostCard: View {
    var community: Community
    var post: Post
    var main = false
    var open: (Place) -> Void
    @State private var viewing = false
    @State private var deleting = false
    @Namespace private var frame

    var body: some View {
        VStack(alignment: .leading, spacing: Gap.one) {
            HStack(spacing: Gap.one) {
                Button { open(.person(post.author)) } label: {
                    HStack(spacing: Gap.one) {
                        Avatar(name: post.name, handle: post.handle, size: 38)
                        VStack(alignment: .leading, spacing: Gap.hair) {
                            Text(post.name).font(.strong).foregroundStyle(Color.paper).lineLimit(1)
                            Text("@\(post.handle) · \(age)").font(.note).foregroundStyle(Color.muted).lineLimit(1)
                        }
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("\(post.name), \(age)").accessibilityIdentifier("author-\(post.handle)")
                Spacer(minLength: 0)
                menu
            }
            if post.reply_to != nil, !main { Label("Reply", systemImage: "arrow.turn.down.right").font(.micro).foregroundStyle(Color.muted) }
            if !post.body.isEmpty {
                Text(verbatim: post.body).font(main ? .lead : .text).foregroundStyle(Color.paper).lineSpacing(3).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            }
            if let media = post.media { picture(media) }
            HStack(spacing: Gap.one) {
                count(post.liked ? "heart.fill" : "heart", post.likes, on: post.liked) { Task { await community.like(post.id) } }
                    .accessibilityLabel(post.liked ? "Unlike" : "Like").accessibilityValue("\(post.likes)").accessibilityIdentifier("like-\(post.id)")
                if !main { count("bubble.left", post.replies) { open(.thread(post.id)) }.accessibilityLabel("Replies").accessibilityValue("\(post.replies)").accessibilityIdentifier("replies-\(post.id)") }
                Spacer()
            }.padding(.leading, -Gap.one).padding(.bottom, -Gap.one)
        }
        .padding(.vertical, Gap.two).hairline(.bottom)
        .contentShape(Rectangle()).onTapGesture { if !main { open(.thread(post.id)) } }
        .accessibilityElement(children: .contain)
        .sensoryFeedback(.impact(weight: .light), trigger: post.liked)
        .fullScreenCover(isPresented: $viewing) { if let m = post.media { MediaView(url: community.client.link(m), video: post.media_type == "video").zoomed(from: "media", in: frame) } }
        .alert("Delete this post?", isPresented: $deleting) {
            Button("Delete", role: .destructive) { Task { await community.delete(post) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Its replies go too. This cannot be undone.") }
    }

    private var age: String {
        let d = Date(timeIntervalSince1970: post.at)
        return d.timeIntervalSinceNow > -60 ? "now" : d.formatted(.relative(presentation: .numeric, unitsStyle: .narrow))
    }
    private func count(_ symbol: String, _ n: Int, on: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Gap.one) {
                Image(systemName: symbol).font(.icon(15)).contentTransition(.symbolEffect(.replace))
                if n > 0 { Text(n.formatted(.number.notation(.compactName))).font(.label).contentTransition(.numericText(value: Double(n))) }
            }.foregroundStyle(on ? Color.accent : .muted).padding(.horizontal, Gap.one).frame(minWidth: 52, minHeight: 44, alignment: .leading).contentShape(Rectangle()).motion(Motion.slide, value: n)
        }.buttonStyle(Press())
    }
    private func picture(_ path: String) -> some View {
        let video = post.media_type == "video", shape = min(max(Double(post.width ?? 16) / Double(max(post.height ?? 9, 1)), 0.75), 2)
        return Button { viewing = true } label: {
            RemoteImage(url: community.client.link(video ? path + ".jpg" : path), opened: viewing).aspectRatio(shape, contentMode: .fit)
                .overlay { if video { Image(systemName: "play.fill").font(.icon(20)).foregroundStyle(Color.paper).frame(width: 54, height: 54).background(.black.opacity(0.55), in: Circle()) } }
                .clipShape(RoundedRectangle(cornerRadius: Round.card)).overlay { RoundedRectangle(cornerRadius: Round.card).strokeBorder(Color.line, lineWidth: 1) }.zoomSource("media", in: frame)
        }.buttonStyle(Press()).accessibilityLabel(video ? "Play video" : "Open picture").accessibilityIdentifier("media-\(post.id)")
    }
    private var menu: some View {
        Menu {
            if post.author == community.me?.id { Button("Delete", systemImage: "trash", role: .destructive) { deleting = true } }
            else {
                Menu("Report", systemImage: "flag") {
                    ForEach(["Spam", "Harassment or hate", "Nudity or violence", "Someone may be in danger", "Stolen work", "Something else"], id: \.self) { r in Button(r) { Task { await community.report(post, r) } } }
                }
                Button("Block @\(post.handle)", systemImage: "hand.raised", role: .destructive) { Task { _ = await community.block(post.author, post.handle, true) } }
                if community.me?.moderator == true { Button("Delete as moderator", systemImage: "trash", role: .destructive) { deleting = true } }
            }
        } label: { Image(systemName: "ellipsis").font(.icon(15)).foregroundStyle(Color.muted).frame(width: 44, height: 44).contentShape(Rectangle()) }
            .padding(.trailing, -Gap.one).accessibilityLabel("More").accessibilityIdentifier("more-\(post.id)")
    }
}

private struct RemoteImage: View {
    var url: URL
    var fill = true
    var opened = false   // opening and closing the full view also gives a picture that failed another go
    private struct Go: Equatable { var url: URL, opened: Bool, tries: Int }
    @State private var tries = 0
    @State private var image: UIImage?
    @State private var shown: URL?
    @State private var failed = false
    private static let cache: NSCache<NSURL, UIImage> = { let c = NSCache<NSURL, UIImage>(); c.countLimit = 40; return c }()

    var body: some View {
        (fill ? Color.raised : Color.clear).overlay {
            if let image { Image(uiImage: image).resizable().aspectRatio(contentMode: fill ? .fill : .fit) }
            else if failed {
                VStack(spacing: Gap.two) {
                    Image(systemName: "photo.badge.exclamationmark").font(.icon(22)).foregroundStyle(Color.muted).accessibilityLabel("Picture unavailable")
                    // In a post the whole picture is a button already, and opening it tries again.
                    if !fill { Button("Try again") { tries += 1 }.buttonStyle(Chip(on: false)) }
                }
            }
            else { ProgressView() }
        }.clipped()
        .task(id: Go(url: url, opened: opened, tries: tries)) {
            if shown != url { image = nil; shown = url }
            if image != nil { return }
            if let kept = Self.cache.object(forKey: url as NSURL) { image = kept; return }
            failed = false
            for wait in [1, 3, 0] {   // a weak signal often only needs a second go
                do {
                    let (data, answer) = try await URLSession.shared.data(from: url)
                    if let cg = await Task.detached(operation: { Upload.small(data, 1600) }).value {
                        let new = UIImage(cgImage: cg)
                        Self.cache.setObject(new, forKey: url as NSURL)
                        if !Task.isCancelled { image = new }
                        return
                    }
                    if let code = (answer as? HTTPURLResponse)?.statusCode, code < 500 { break }   // gone or not a picture, so asking again changes nothing
                } catch { if Community.stopped(error) { return } }
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                if Task.isCancelled { return }
            }
            failed = true
        }
    }
}

private struct MediaView: View {
    var url: URL
    var video: Bool
    @State private var player: AVPlayer?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            if video { VideoPlayer(player: player).padding(.top, Gap.four + Gap.three) } else { RemoteImage(url: url, fill: false).ignoresSafeArea() }
            IconButton(symbol: "xmark", label: "Close media", width: 44) { dismiss() }.background(.black.opacity(0.5), in: Circle()).padding(Gap.one)
        }
        .onAppear {
            guard video else { return }
            try? AVAudioSession.sharedInstance().setCategory(.playback)
            player = AVPlayer(url: url)
            player?.play()
        }
        .onDisappear { player?.pause() }
    }
}

// MARK: Writing

struct Composer: View {
    var community: Community
    var replyTo: Post?
    var done: () -> Void
    @State private var text = ""
    @State private var pick: PhotosPickerItem?
    @State private var attachment: Attachment?
    @State private var preview: UIImage?
    @State private var preparing = false
    @State private var posting = false
    @State private var discarding = false
    @State private var id = UUID().uuidString.lowercased()   // the same for every try, so a lost answer cannot post twice
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    private var count: Int { text.trimmed.unicodeScalars.count }
    private var empty: Bool { count == 0 && attachment == nil }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Gap.two) {
                    if let r = replyTo { Text("Replying to @\(r.handle)").font(.note).foregroundStyle(Color.muted) }
                    TextField("", text: $text, prompt: Text(replyTo == nil ? "What are you working on?" : "Write a reply").foregroundStyle(Color.muted), axis: .vertical)
                        .font(.text).foregroundStyle(Color.paper).lineLimit(4...).focused($focused).accessibilityLabel("Post text").accessibilityIdentifier("post text")
                    if let preview {
                        Image(uiImage: preview).resizable().scaledToFit().frame(maxHeight: 260).clipShape(RoundedRectangle(cornerRadius: Round.card))
                            .overlay(alignment: .topTrailing) { IconButton(symbol: "xmark", label: "Remove attachment", width: 44) { drop() }.background(.black.opacity(0.6), in: Circle()).padding(Gap.one).disabled(posting) }
                    } else if preparing { HStack(spacing: Gap.one) { ProgressView(); Text("Getting it ready to share").font(.note).foregroundStyle(Color.soft) } }
                }.padding(Gap.two).frame(maxWidth: .infinity, alignment: .leading)
            }
            .dock {
                HStack {
                    PhotosPicker(selection: $pick, matching: .any(of: [.images, .videos])) { Label("Photo or video", systemImage: "photo.on.rectangle") }.buttonStyle(Chip(height: 44)).disabled(preparing || posting)
                    Spacer()
                    Text("\(count) of 500").font(.micro).foregroundStyle(count > 500 ? Color.danger : .muted)
                }
            }
            .background(Color.panel.ignoresSafeArea())
            .navigationTitle(replyTo == nil ? "New post" : "Reply").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { if empty && !preparing { dismiss() } else { discarding = true } }.disabled(posting) }
                ToolbarItem(placement: .confirmationAction) {
                    if posting { ProgressView() } else { Button("Post", action: post).disabled(empty || count > 500 || preparing).accessibilityIdentifier("Post") }
                }
            }
            .alert("Discard this post?", isPresented: $discarding) {
                Button("Discard", role: .destructive) { dismiss() }
                Button("Keep writing", role: .cancel) {}
            }
        }
        .interactiveDismissDisabled(!empty || preparing || posting)
        .presentationBackground(Color.panel).notices(community).preferredColorScheme(.dark).tint(.accent)
        .onAppear { focused = true }
        .task(id: pick) { await prepare() }
    }

    private func drop() { pick = nil; attachment = nil; preview = nil; id = UUID().uuidString.lowercased() }
    private func prepare() async {
        guard let pick else { return }
        attachment = nil; preview = nil; preparing = true
        id = UUID().uuidString.lowercased()
        await community.attempt {
            guard let f = try await pick.loadTransferable(type: PickedFile.self) else { throw CocoaError(.fileReadCorruptFile) }
            defer { try? FileManager.default.removeItem(at: f.url) }
            let a = try await Upload.make(f.url)
            try Task.checkCancellation()
            attachment = a
            preview = UIImage(data: a.poster ?? a.data)
        }
        guard !Task.isCancelled else { return }
        preparing = false
        if attachment == nil { self.pick = nil }
    }
    private func post() {
        posting = true
        Task {
            if await community.publish(id: id, body: text.trimmed, replyTo: replyTo?.id, attachment: attachment) { dismiss(); done() }
            posting = false
        }
    }
}
