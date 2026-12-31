import AVKit
import PhotosUI
import SwiftUI

struct Avatar: View {
    var name: String, handle: String
    var size: CGFloat
    private static let tints = [0x3B82F6, 0xF59E0B, 0xA855F7, 0x10B981, 0xEC4899, 0x06B6D4].map { Color(hex: $0) }
    var body: some View {
        let pick = handle.unicodeScalars.reduce(0) { $0 + Int($1.value) } % Self.tints.count
        Text(name.prefix(1).uppercased()).font(.system(size: size * 0.44, weight: .bold)).foregroundStyle(.white).frame(width: size, height: size)
            .background(Self.tints[pick].opacity(0.55), in: Circle())
            .overlay { Circle().strokeBorder(Color.lineStrong, lineWidth: 1) }.accessibilityHidden(true)
    }
}

struct PostCard: View {
    var community: Community
    var post: Post
    var main = false
    var open: (Place) -> Void
    @State private var viewing = false
    @State private var deleting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Button { open(.person(post.author)) } label: {
                    HStack(spacing: 10) {
                        Avatar(name: post.name, handle: post.handle, size: 38)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(post.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                            Text("@\(post.handle) · \(age)").font(.system(size: 12)).foregroundStyle(Color.muted).lineLimit(1)
                        }
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("\(post.name), \(age)").accessibilityIdentifier("author-\(post.handle)")
                Spacer(minLength: 0)
                menu
            }
            if post.reply_to != nil, !main { Label("Reply", systemImage: "arrow.turn.down.right").font(.micro).foregroundStyle(Color.muted) }
            if !post.body.isEmpty {
                Text(verbatim: post.body).font(.system(size: main ? 17 : 15)).foregroundStyle(.white).lineSpacing(3).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            }
            if let media = post.media { picture(media) }
            HStack(spacing: 6) {
                count(post.liked ? "heart.fill" : "heart", post.likes, on: post.liked) { Task { await community.like(post.id) } }
                    .accessibilityLabel(post.liked ? "Unlike" : "Like").accessibilityValue("\(post.likes)").accessibilityIdentifier("like-\(post.id)")
                if !main { count("bubble.left", post.replies) { open(.thread(post.id)) }.accessibilityLabel("Replies").accessibilityValue("\(post.replies)").accessibilityIdentifier("replies-\(post.id)") }
                Spacer()
            }.padding(.leading, -8).padding(.bottom, -6)
        }
        .padding(14).surface(.panel, radius: 16)
        .contentShape(Rectangle()).onTapGesture { if !main { open(.thread(post.id)) } }
        .accessibilityElement(children: .contain)
        .fullScreenCover(isPresented: $viewing) { if let m = post.media { MediaView(url: community.client.link(m), video: post.media_type == "video") } }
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
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 15))
                if n > 0 { Text(n.formatted(.number.notation(.compactName))).font(.label.monospacedDigit()) }
            }.foregroundStyle(on ? Color.coral : .muted).padding(.horizontal, 8).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(Press())
    }
    private func picture(_ path: String) -> some View {
        let video = post.media_type == "video", shape = min(max(Double(post.width ?? 16) / Double(max(post.height ?? 9, 1)), 0.75), 2)
        return Button { viewing = true } label: {
            RemoteImage(url: community.client.link(video ? path + ".jpg" : path)).aspectRatio(shape, contentMode: .fit)
                .overlay { if video { Image(systemName: "play.fill").font(.system(size: 20)).foregroundStyle(.white).frame(width: 54, height: 54).background(.black.opacity(0.55), in: Circle()) } }
                .clipShape(RoundedRectangle(cornerRadius: 12)).overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.line, lineWidth: 1) }
        }.buttonStyle(.plain).accessibilityLabel(video ? "Play video" : "Open picture").accessibilityIdentifier("media-\(post.id)")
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
        } label: { Image(systemName: "ellipsis").font(.system(size: 15)).foregroundStyle(Color.muted).frame(width: 44, height: 44).contentShape(Rectangle()) }
            .padding(.trailing, -10).accessibilityLabel("More").accessibilityIdentifier("more-\(post.id)")
    }
}

private struct RemoteImage: View {
    var url: URL
    var fill = true
    @State private var image: UIImage?
    @State private var failed = false
    private static let cache: NSCache<NSURL, UIImage> = { let c = NSCache<NSURL, UIImage>(); c.countLimit = 40; return c }()

    var body: some View {
        (fill ? Color.raised : Color.clear).overlay {
            if let image { Image(uiImage: image).resizable().aspectRatio(contentMode: fill ? .fill : .fit) }
            else if failed { Image(systemName: "photo.badge.exclamationmark").font(.system(size: 22)).foregroundStyle(Color.muted).accessibilityLabel("Picture unavailable") }
            else { ProgressView() }
        }.clipped()
        .task(id: url) {
            if let kept = Self.cache.object(forKey: url as NSURL) { image = kept; return }
            failed = false
            do {
                let (data, _) = try await URLSession.shared.data(from: url)
                guard let cg = await Task.detached(operation: { Upload.small(data, 1600) }).value else { failed = true; return }
                let new = UIImage(cgImage: cg)
                Self.cache.setObject(new, forKey: url as NSURL)
                image = new
            } catch { if !Community.stopped(error) { failed = true } }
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
            if video { VideoPlayer(player: player).padding(.top, 52) } else { RemoteImage(url: url, fill: false).ignoresSafeArea() }
            IconButton(symbol: "xmark", label: "Close media", width: 44) { dismiss() }.background(.black.opacity(0.5), in: Circle()).padding(8)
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
                VStack(alignment: .leading, spacing: 14) {
                    if let r = replyTo { Text("Replying to @\(r.handle)").font(.system(size: 13)).foregroundStyle(Color.muted) }
                    TextField("", text: $text, prompt: Text(replyTo == nil ? "What are you working on?" : "Write a reply").foregroundStyle(Color.faint), axis: .vertical)
                        .font(.system(size: 17)).foregroundStyle(.white).lineLimit(4...).focused($focused).accessibilityLabel("Post text").accessibilityIdentifier("post text")
                    if let preview {
                        Image(uiImage: preview).resizable().scaledToFit().frame(maxHeight: 260).clipShape(RoundedRectangle(cornerRadius: 12))
                            .overlay(alignment: .topTrailing) { IconButton(symbol: "xmark", label: "Remove attachment", width: 44) { drop() }.background(.black.opacity(0.6), in: Circle()).padding(6).disabled(posting) }
                    } else if preparing { HStack(spacing: 10) { ProgressView(); Text("Getting it ready to share").font(.system(size: 13)).foregroundStyle(Color.soft) } }
                }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            }
            .dock {
                HStack {
                    PhotosPicker(selection: $pick, matching: .any(of: [.images, .videos])) { Label("Photo or video", systemImage: "photo.on.rectangle") }.buttonStyle(Chip(height: 44)).disabled(preparing || posting)
                    Spacer()
                    Text("\(count) of 500").font(.micro.monospacedDigit()).foregroundStyle(count > 500 ? Color.danger : .muted)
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
        .presentationBackground(Color.panel).notices(community).preferredColorScheme(.dark).tint(.coral)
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
