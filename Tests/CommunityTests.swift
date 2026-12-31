import AVFoundation
import CoreImage
import ImageIO
import XCTest
@testable import MiloMotion

@MainActor
final class CommunityTests: XCTestCase {
    private func proof(_ who: String) -> Google.Identity { Google.Identity(token: FakeDrive.token(who + "@example.com", nonce: Google.hash("n")), nonce: "n") }

    func testOnlyMatchingGoogleProofGetsIn() async {
        let c = Community(FakeCommunity.client())
        await c.enter { var p = self.proof("nova"); p.nonce = "someone else's"; return p }
        XCTAssertEqual(c.stage, .starting); XCTAssertNil(c.me); XCTAssertNotNil(c.notice)
        c.notice = nil
        await c.enter { throw DriveError.cancelled }
        XCTAssertNil(c.notice, "changing your mind is not an error")
    }

    private func signedIn(_ who: String = "nova") async -> Community {
        let c = Community(FakeCommunity.client())
        await c.open(); XCTAssertEqual(c.stage, .signedOut)
        await c.enter { self.proof(who) }
        XCTAssertEqual(c.stage, .ready); XCTAssertEqual(c.me?.handle, who)
        return c
    }

    func testJoinPostReplyAndLikeStayInStepEverywhere() async throws {
        let c = Community(FakeCommunity.client())
        await c.enter { self.proof("ada") }
        XCTAssertEqual(c.stage, .newcomer)
        await c.join(handle: "nova", name: "Ada")
        XCTAssertEqual(c.stage, .newcomer); XCTAssertEqual(c.notice, CommunityError.handleTaken.localizedDescription)
        await c.join(handle: "milo", name: "Milo")
        XCTAssertEqual(c.stage, .newcomer); XCTAssertEqual(c.notice, CommunityError.handleReserved.localizedDescription)
        await c.join(handle: "ada", name: "Ada")
        XCTAssertEqual(c.stage, .ready)

        let feed = PostList(c, .everyone)
        await feed.refresh()
        XCTAssertEqual(feed.posts.map(\.id), ["p4", "p3", "p1"], "newest first, replies stay in their thread")
        await c.like("p1")
        XCTAssertEqual(c.posts["p1"]?.likes, 2); XCTAssertEqual(feed.posts.last?.liked, true)
        for _ in 0..<2 { let sent = await c.publish(id: "mine", body: "Hello", replyTo: "p1", attachment: nil); XCTAssertTrue(sent) }
        let thread = PostList(c, .replies("p1"))
        await thread.refresh(); await c.fetch("p1")
        XCTAssertEqual(thread.posts.map(\.id), ["p2", "mine"], "sending twice posts once")
        XCTAssertEqual(feed.posts.last?.replies, 2)
        await c.delete(try XCTUnwrap(c.posts["mine"]))
        XCTAssertEqual(thread.posts.map(\.id), ["p2"]); XCTAssertEqual(feed.posts.last?.replies, 1)
    }

    func testFailuresUndoTheLikeAndKeepThePosts() async {
        let c = await signedIn(), feed = PostList(c, .everyone)
        await feed.refresh()
        FakeCommunity.offline = true
        defer { FakeCommunity.offline = false }
        await c.like("p3")
        XCTAssertEqual(c.posts["p3"]?.liked, false); XCTAssertEqual(c.posts["p3"]?.likes, 0); XCTAssertEqual(c.notice, CommunityError.offline.localizedDescription)
        await feed.refresh()
        XCTAssertEqual(feed.posts.count, 3); XCTAssertNotNil(feed.problem); XCTAssertEqual(c.stage, .ready)
    }

    func testBlockFollowAndSignOut() async {
        let c = await signedIn(), feed = PostList(c, .everyone), following = PostList(c, .following)
        await feed.refresh(); await following.refresh()
        XCTAssertTrue(following.posts.isEmpty)
        let followed = await c.follow("kai", true)
        await following.refresh()
        XCTAssertTrue(followed); XCTAssertEqual(following.posts.map(\.id), ["p3", "p1"])
        let blocked = await c.block("kai", "kai", true)
        XCTAssertTrue(blocked); XCTAssertEqual(feed.posts.map(\.id), ["p4"]); XCTAssertTrue(following.posts.isEmpty)
        await c.signOut()
        XCTAssertEqual(c.stage, .signedOut); XCTAssertTrue(c.posts.isEmpty); XCTAssertNil(c.me)
    }

    func testLongFeedLoadsEveryPageOnce() async {
        let c = await signedIn()
        for i in 0..<65 { _ = await c.publish(id: "n\(i)", body: "Post \(i)", replyTo: nil, attachment: nil) }
        let feed = PostList(c, .everyone)
        await feed.refresh(); XCTAssertEqual(feed.posts.count, 30)
        for _ in 0..<4 { await feed.next() }
        XCTAssertEqual(feed.posts.count, 68); XCTAssertEqual(Set(feed.posts.map(\.id)).count, 68)
    }

    func testVideosAreShrunkAndForgetWhereTheyWereFilmed() async throws {
        let plain = URL.temporaryDirectory.appending(path: UUID().uuidString + ".mov"), tagged = URL.temporaryDirectory.appending(path: UUID().uuidString + ".mov")
        try await Synthetic.write(to: plain, size: CGSize(width: 1920, height: 1080), frames: 30, fps: 30) { Demo.frame($0, CGSize(width: 1920, height: 1080)) }
        let place = AVMutableMetadataItem()
        place.identifier = .quickTimeMetadataLocationISO6709
        place.dataType = kCMMetadataDataType_QuickTimeMetadataLocation_ISO6709 as String
        place.value = "+51.5007-000.1246/" as NSString
        let s = try XCTUnwrap(AVAssetExportSession(asset: AVURLAsset(url: plain), presetName: AVAssetExportPresetPassthrough))
        s.outputURL = tagged; s.outputFileType = .mov; s.metadata = [place]
        await s.export()
        func places(_ u: URL) async throws -> Int {
            try await AVURLAsset(url: u).load(.metadata).filter { $0.identifier?.rawValue.lowercased().contains("location") == true || $0.commonKey == .commonKeyLocation }.count
        }
        let before = try await places(tagged)
        XCTAssertGreaterThan(before, 0, "the test clip needs a location to lose")
        let a = try await Upload.make(tagged), out = URL.temporaryDirectory.appending(path: UUID().uuidString + ".mp4")
        try a.data.write(to: out)
        let after = try await places(out)
        XCTAssertEqual(after, 0); XCTAssertTrue(a.isVideo); XCTAssertEqual([a.width, a.height], [1280, 720])
    }

    func testPhotosAreShrunkAndForgetWhereTheyWereTaken() async throws {
        let size = CGSize(width: 3000, height: 2000)
        let cg = try XCTUnwrap(CIContext().createCGImage(Demo.frame(30, size), from: CGRect(origin: .zero, size: size)))
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".jpg"), d = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
        let gps: [CFString: Any] = [kCGImagePropertyGPSLatitude: 51.5, kCGImagePropertyGPSLatitudeRef: "N"]
        CGImageDestinationAddImage(d, cg, [kCGImagePropertyGPSDictionary: gps] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(d))
        func hasGPS(_ data: Data) -> Bool {
            guard let s = CGImageSourceCreateWithData(data as CFData, nil) else { return true }
            return (CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any])?[kCGImagePropertyGPSDictionary] != nil
        }
        XCTAssertTrue(hasGPS(try Data(contentsOf: url)))
        let a = try await Upload.make(url)
        XCTAssertFalse(hasGPS(a.data)); XCTAssertFalse(a.isVideo); XCTAssertEqual(a.width, 1600)
    }
}
