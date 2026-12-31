import AVFoundation
import ImageIO
import Observation
import UIKit
import UniformTypeIdentifiers

/// What every community screen shares: who is signed in, and one copy of each post so a like shows up everywhere.
@MainActor @Observable
final class Community {
    enum Stage: Equatable { case starting, signedOut, newcomer, ready, unreachable(String) }

    let client: CommunityClient
    private(set) var stage = Stage.starting
    private(set) var me: Person?
    private(set) var posts: [String: Post] = [:]
    var notice: String?
    @ObservationIgnored private var liking: Set<String> = []

    init(_ client: CommunityClient? = nil) {
        #if DEBUG
        if client == nil, ProcessInfo.processInfo.arguments.contains("-demo") { self.client = FakeCommunity.client(); return }
        #endif
        // This key is made to be public. The rules in supabase/migrations decide what each person may do.
        self.client = client ?? CommunityClient(base: URL(string: "https://jwwnljprchezrigsnmjj.supabase.co")!, key: "sb_publishable_G2RQvL0oJ_ncE2-_j11yUA_Dv03hxSa", session: Keychain.load("milo.community"), net: .unsaved) { Keychain.save("milo.community", $0) }
    }

    var canWrite: Bool { me?.banned == false }

    // MARK: Account

    func open() async {
        if stage == .ready { if let p = try? await client.myself() { me = p }; return }
        stage = .starting
        guard await client.session != nil else { stage = .signedOut; return }
        do { me = try await client.myself(); stage = me == nil ? .newcomer : .ready }
        catch CommunityError.signedOut { leave() }
        catch { stage = .unreachable(error.localizedDescription) }
    }
    func enter(email: String, password: String, new: Bool) async {
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        if await attempt({ new ? try await client.signUp(email: email, password: password) : try await client.signIn(email: email, password: password) }) { await open() }
    }
    func join(handle: String, name: String) async {
        if await attempt({ try await client.makeProfile(handle: handle, name: name) }) { await open() }
    }
    func edit(name: String, bio: String) async -> Bool {
        guard await attempt({ try await client.editProfile(name: name, bio: bio) }) else { return false }
        me?.name = name; me?.bio = bio
        for (id, p) in posts where p.author == me?.id { posts[id]?.name = name }
        return true
    }
    func signOut() async { await client.signOut(); leave() }
    func deleteAccount() async { if await attempt({ try await client.deleteAccount() }) { leave(); notice = "Your account and posts are deleted." } }
    private func leave() { me = nil; posts = [:]; stage = .signedOut; URLCache.shared.removeAllCachedResponses() }

    /// Runs something that can fail and says so in words. True when it worked.
    @discardableResult
    func attempt(_ f: @MainActor () async throws -> Void) async -> Bool {
        do { try await f(); return true } catch {
            if Self.stopped(error) { return false }
            if error as? CommunityError == .signedOut { leave() }
            notice = error.localizedDescription
            return false
        }
    }
    static func stopped(_ e: Error) -> Bool { e is CancellationError || (e as? URLError)?.code == .cancelled }

    // MARK: Posts

    func keep(_ new: [Post]) { for p in new { posts[p.id] = p } }

    @discardableResult
    func fetch(_ id: String) async -> Post? {
        await attempt { let p = try await client.post(id); posts[id] = p }
        return posts[id]
    }
    func like(_ id: String) async {
        guard let on = posts[id].map({ !$0.liked }), liking.insert(id).inserted else { return }
        defer { liking.remove(id) }
        func show(_ on: Bool) { posts[id]?.liked = on; posts[id]?.likes += on ? 1 : -1 }
        show(on)
        if await !attempt({ try await client.like(id, on) }) { show(!on) }
    }
    func publish(id: String, body: String, replyTo: String?, attachment: Attachment?) async -> Bool {
        await attempt { try await client.publish(id: id, body: body, replyTo: replyTo, attachment: attachment) }
    }
    func delete(_ p: Post) async {
        guard await attempt({ try await client.delete(p) }) else { return }
        posts[p.id] = nil
        if let up = p.reply_to { posts[up]?.replies -= 1 }
    }

    // MARK: People

    func follow(_ id: String, _ on: Bool) async -> Bool {
        guard await attempt({ try await client.follow(id, on) }) else { return false }
        for (key, p) in posts where p.author == id { posts[key]?.following = on }
        return true
    }
    func block(_ id: String, _ handle: String, _ on: Bool) async -> Bool {
        guard await attempt({ try await client.block(id, on) }) else { return false }
        if on { hide(id); notice = "You blocked @\(handle). You can undo it from your profile." }
        return true
    }
    func report(_ p: Post, _ reason: String) async {
        if await attempt({ try await client.report(p.id, reason) }) { notice = "Thanks. A moderator will look at it." }
    }
    func ban(_ id: String, _ on: Bool) async -> Bool { await attempt { try await client.ban(id, on) } }
    private func hide(_ author: String) { posts = posts.filter { $0.value.author != author } }
}

/// One scrolling list of posts, loaded a page at a time.
@MainActor @Observable
final class PostList {
    private let community: Community
    let feed: CommunityClient.Feed
    private var ids: [String] = []
    private var last: Post?
    private var more = true
    private(set) var loading = false
    private(set) var loaded = false
    private(set) var problem: String?
    @ObservationIgnored private var run = 0   // a refresh makes older answers worthless

    init(_ community: Community, _ feed: CommunityClient.Feed) { self.community = community; self.feed = feed }

    var posts: [Post] { ids.compactMap { community.posts[$0] }.filter { feed != .following || $0.following } }

    func refresh() async { run += 1; await load(from: nil) }
    func next() async { if more, !loading, loaded { await load(from: last) } }

    private func load(from after: Post?) async {
        let mine = run
        loading = true; problem = nil
        defer { if mine == run { loading = false } }
        do {
            let page = try await community.client.posts(feed, after: after)
            guard mine == run else { return }
            community.keep(page)
            if after == nil { ids = [] }
            ids += page.map(\.id).filter { !ids.contains($0) }
            last = page.last
            more = page.count == CommunityClient.page
            loaded = true
        } catch {
            guard mine == run, !Community.stopped(error) else { return }
            if error as? CommunityError == .signedOut { await community.attempt { throw error } }
            problem = error.localizedDescription
        }
    }
}

/// Makes picked photos and videos small enough to share, and drops hidden details such as where they were taken.
enum Upload {
    static let seconds = 60.0
    private static let limit = 40_000_000

    static func make(_ url: URL) async throws -> Attachment {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .movie) == true ? try await video(url) : try photo(url)
    }

    /// Decodes at the size asked for, so a huge picture never has to fit in memory.
    static func small(_ data: Data, _ side: Int) -> CGImage? {
        guard let s = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary)
    }

    private static func photo(_ url: URL) throws -> Attachment {
        guard let cg = small(try Data(contentsOf: url, options: .mappedIfSafe), 1600), let jpeg = UIImage(cgImage: cg).jpegData(compressionQuality: 0.82) else { throw CocoaError(.fileReadCorruptFile) }
        return Attachment(data: jpeg, poster: nil, width: cg.width, height: cg.height)
    }

    private static func video(_ url: URL) async throws -> Attachment {
        let asset = AVURLAsset(url: url), out = URL.temporaryDirectory.appending(path: UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: out) }
        let length = try await asset.load(.duration)
        for preset in [AVAssetExportPreset1280x720, AVAssetExportPreset960x540, AVAssetExportPreset640x480] {
            try? FileManager.default.removeItem(at: out)
            guard let s = AVAssetExportSession(asset: asset, presetName: preset) else { throw CocoaError(.featureUnsupported) }
            s.outputURL = out
            s.outputFileType = .mp4
            s.shouldOptimizeForNetworkUse = true
            s.metadataItemFilter = .forSharing()
            s.timeRange = CMTimeRange(start: .zero, duration: min(length, CMTime(seconds: seconds, preferredTimescale: 600)))
            await withTaskCancellationHandler { await s.export() } onCancel: { s.cancelExport() }
            try Task.checkCancellation()
            guard s.status == .completed else { throw s.error ?? CocoaError(.fileWriteUnknown) }
            let data = try Data(contentsOf: out)
            if data.count > limit { continue }
            let g = AVAssetImageGenerator(asset: AVURLAsset(url: out))
            g.appliesPreferredTrackTransform = true
            let cg = try await g.image(at: CMTime(seconds: min(length.seconds, seconds) * 0.1, preferredTimescale: 600)).image
            guard let poster = UIImage(cgImage: cg).jpegData(compressionQuality: 0.8) else { throw CocoaError(.fileWriteUnknown) }
            return Attachment(data: data, poster: poster, width: cg.width, height: cg.height)
        }
        throw CommunityError.tooBig
    }
}
