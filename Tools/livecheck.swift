// Runs the app's own client against a real Supabase server (started by the workflow), including attempts to break the rules.
// swiftc -parse-as-library Sources/Cloud/CommunityClient.swift Tools/livecheck.swift
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@main
struct LiveCheck {
    nonisolated(unsafe) static var failed = 0
    static func check(_ name: String, _ ok: Bool) { print(ok ? "PASS \(name)" : "FAIL \(name)"); if !ok { failed += 1 } }
    static func refused(_ name: String, _ f: () async throws -> Void) async {
        do { try await f(); check(name, false) } catch CommunityError.offline { check(name + " (server unreachable)", false) } catch { check(name, true) }
    }
    static func sql(_ q: String) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["psql", env("DB_URL"), "-v", "ON_ERROR_STOP=1", "-qc", q]
        try p.run(); p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw CommunityError.server(0, "psql failed") }
    }
    static func env(_ k: String) -> String { ProcessInfo.processInfo.environment[k]!.trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
    static func client(_ s: Session? = nil) -> CommunityClient { CommunityClient(base: URL(string: env("API_URL"))!, key: env("ANON_KEY"), session: s) { _ in } }
    static func fetch(_ u: URL) async throws -> (Data, Int) {
        let s = URLSession(configuration: .ephemeral)
        let (d, r) = try await s.data(from: URL(string: u.absoluteString + "?fresh=\(new())")!)
        return (d, (r as! HTTPURLResponse).statusCode)
    }
    static func new() -> String { UUID().uuidString.lowercased() }

    static func main() async throws {
        do { try await run() } catch { print("FAIL stopped early: \(error) \(error.localizedDescription)"); failed += 1 }
        print(failed == 0 ? "LIVE ALL PASSED" : "LIVE \(failed) FAILED")
        exit(failed == 0 ? 0 : 1)
    }

    static func run() async throws {
        let ann = client(), bob = client(), mod = client()
        for (c, n) in [(ann, "ann"), (bob, "bob"), (mod, "mod")] {
            try await c.signUp(email: "\(n)@example.com", password: "correct horse \(n)")
            let before = try await c.myself()
            check("\(n) starts without a profile", before == nil)
            try await c.makeProfile(handle: n == "mod" ? "mia" : n, name: n.capitalized)
        }
        let annID = await ann.session!.user, bobID = await bob.session!.user, modID = await mod.session!.user

        // Accounts
        do { try await client().signIn(email: "ann@example.com", password: "wrong password"); check("wrong password", false) } catch { check("wrong password", error as? CommunityError == .wrongPassword) }
        do { try await client().signUp(email: "ann@example.com", password: "another password"); check("email taken", false) } catch { check("email taken", error as? CommunityError == .emailTaken) }
        let copy = client()
        try await copy.signUp(email: "copy@example.com", password: "correct horse copy")
        do { try await copy.makeProfile(handle: "ann", name: "Copy"); check("username taken", false) } catch { check("username taken", error as? CommunityError == .handleTaken) }
        for (handle, name, want) in [("milo", "Copy", CommunityError.handleReserved), ("milo_support", "Copy", .handleReserved), ("copy", "Ann\u{202E}nimda", .nameRefused), ("copy", String(repeating: "a", count: 41), .nameRefused)] {
            do { try await copy.makeProfile(handle: handle, name: name); check("\(want) is explained", false) } catch { check("\(want) is explained", error as? CommunityError == want) }
        }
        await refused("posting without a profile") { try await copy.publish(id: new(), body: "hi", replyTo: nil, attachment: nil) }
        await refused("reading while signed out") { _ = try await client().posts(.everyone) }
        do {   // the public key alone, with no account
            var r = URLRequest(url: URL(string: env("API_URL") + "/rest/v1/feed")!)
            r.setValue(env("ANON_KEY"), forHTTPHeaderField: "apikey")
            let (d, resp) = try await URLSession.shared.data(for: r)
            check("the public key alone reads nothing", (resp as! HTTPURLResponse).statusCode >= 400 || String(decoding: d, as: UTF8.self) == "[]")
        }
        let stale = await ann.session!
        let expired = client(Session(access: stale.access, refresh: stale.refresh, expires: .distantPast, user: stale.user))
        async let one = expired.myself(), two = expired.posts(.everyone)
        let (p1, _) = try await (one, two)
        let renewed = await expired.session!
        check("an old sign-in renews itself once", p1?.handle == "ann" && renewed.refresh != stale.refresh)

        // Posts
        let first = new()
        try await expired.publish(id: first, body: "Hello + ünïcode 🎬", replyTo: nil, attachment: nil)
        try await expired.publish(id: first, body: "Hello + ünïcode 🎬", replyTo: nil, attachment: nil)
        var feed = try await bob.posts(.everyone)
        check("sending twice posts once", feed.count == 1 && feed[0].body == "Hello + ünïcode 🎬" && feed[0].handle == "ann")
        let picture = new(), jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0]) + Data(repeating: 7, count: 2000)
        try await expired.publish(id: picture, body: "", replyTo: nil, attachment: Attachment(data: jpeg, poster: nil, width: 40, height: 30))
        let shot = try await bob.post(picture)!
        let got = try await fetch(bob.link(shot.media!)).0
        check("a picture comes back unchanged", got == jpeg)
        feed = try await bob.posts(.everyone)
        let older = try await bob.posts(.everyone, after: feed[0])
        check("paging continues after the last post", feed.map(\.id) == [picture, first] && older.map(\.id) == [first])
        try await bob.publish(id: new(), body: "Nice", replyTo: first, attachment: nil)
        try await bob.like(first, true); try await bob.like(first, true)
        try await bob.follow(annID, true)
        var seen = try await bob.post(first)!
        check("likes and replies are counted once", seen.likes == 1 && seen.replies == 1 && seen.liked)
        let replies = try await expired.posts(.replies(first)), followed = try await bob.posts(.following), none = try await expired.posts(.following)
        check("replies and following", replies.map(\.body) == ["Nice"] && followed.count == 2 && none.isEmpty)
        try await bob.like(first, false)
        seen = try await bob.post(first)!
        check("unlike", seen.likes == 0 && !seen.liked)
        await refused("an empty post") { try await bob.publish(id: new(), body: "  ", replyTo: nil, attachment: nil) }
        await refused("a post over 500 characters") { try await bob.publish(id: new(), body: String(repeating: "a", count: 501), replyTo: nil, attachment: nil) }

        // Breaking the rules by talking to the server directly
        await refused("posting as someone else") { try await bob.call("POST", "rest/v1/posts", json: ["author": annID, "body": "fake"]) }
        await refused("liking as someone else") { try await bob.call("POST", "rest/v1/likes", json: ["post": first, "person": annID]) }
        await refused("making yourself a moderator") { try await bob.call("PATCH", "rest/v1/profiles", ["id": "eq.\(bobID)"], json: ["moderator": true]) }
        await refused("making a second profile") { try await bob.call("POST", "rest/v1/profiles", json: ["id": modID, "handle": "second", "name": "x"]) }
        await refused("banning without being a moderator") { try await bob.ban(annID, true) }
        await refused("changing a post") { try await bob.call("PATCH", "rest/v1/posts", ["id": "eq.\(first)"], json: ["body": "changed"]) }
        await refused("using someone else's file") { try await bob.call("POST", "rest/v1/posts", json: ["body": "x", "media": shot.media!, "media_type": "image"]) }
        await refused("uploading into someone else's folder") { try await bob.upload("\(annID)/\(new()).jpg", jpeg, "image/jpeg") }
        await refused("reaching someone else's file through a path") { try await bob.call("POST", "rest/v1/posts", json: ["body": "x", "media": "\(bobID)/../\(shot.media!)", "media_type": "image"]) }
        await refused("uploading under an odd name") { try await bob.upload("\(bobID)/note.jpg", jpeg, "image/jpeg") }
        try await copy.makeProfile(handle: "copy", name: "Zoë 👩‍🎨")
        check("ordinary names still work", try await copy.myself()?.name == "Zoë 👩‍🎨")
        try await expired.like(first, true); try await expired.follow(modID, true)
        let likes = try await bob.call("GET", "rest/v1/likes"), follows = try await copy.call("GET", "rest/v1/follows"), total = try await bob.post(first)!.likes, fans = try await bob.person(modID)!.followers
        check("who liked and who follows whom is private, totals are not", String(decoding: likes, as: UTF8.self) == "[]" && String(decoding: follows, as: UTF8.self) == "[]" && total == 1 && fans == 1)
        await refused("uploading a web page") { try await bob.upload("\(bobID)/\(new()).jpg", Data("<script>".utf8), "text/html") }
        _ = try? await bob.call("DELETE", "rest/v1/posts", ["id": "eq.\(first)"])
        _ = try? await bob.call("DELETE", "storage/v1/object/media", json: ["prefixes": [shot.media!]])
        _ = try? await bob.call("PATCH", "rest/v1/profiles", ["id": "eq.\(annID)"], json: ["name": "Hacked"])
        let safe = try await expired.post(first), still = try await fetch(bob.link(shot.media!)).0, name = try await expired.myself()?.name
        check("other people's posts, files and names stay put", safe != nil && still == jpeg && name == "Ann")

        // Blocking
        try await expired.block(bobID, true)
        let a = try await expired.post(first)!, b = try await bob.posts(.everyone), c = try await bob.person(annID), list = try await expired.blocked()
        check("blocking hides both ways and unfollows", a.replies == 0 && b.isEmpty && c == nil && list.map(\.handle) == ["bob"])
        await refused("replying to someone who blocked you") { try await bob.publish(id: new(), body: "hey", replyTo: first, attachment: nil) }
        try await expired.block(bobID, false)
        let back = try await bob.posts(.everyone)
        check("unblocking brings posts back", back.count == 2)

        // Reports and moderation
        try await bob.report(first, "Spam"); try await bob.report(first, "Spam")
        let peek = try await bob.reports()
        check("reports are private", peek.isEmpty)
        try sql("update public.profiles set moderator = true where handle = 'mia'")
        let queue = try await mod.reports()
        check("a moderator sees one report", queue.map(\.post) == [first])
        try await mod.close(reportsOn: first)
        let cleared = try await mod.reports()
        check("keeping a post clears its report", cleared.isEmpty)
        try await mod.ban(annID, true)
        let hidden = try await bob.posts(.everyone)
        check("a ban hides the person's posts", hidden.isEmpty)
        await refused("posting while banned") { try await expired.publish(id: new(), body: "still here", replyTo: nil, attachment: nil) }
        await refused("uploading while banned") { try await expired.upload("\(annID)/\(new()).jpg", jpeg, "image/jpeg") }
        try await mod.ban(annID, false)
        try await mod.delete(shot)
        let gone = try await expired.post(picture), file = try await fetch(bob.link(shot.media!)).1
        check("a moderator can remove a post and its file", gone == nil && file >= 400)

        // Flooding, then leaving
        try sql("insert into public.posts (author, body, created_at) select '\(modID)', 'old ' || n, now() - interval '1 day' from generate_series(1, 25) n")
        var told = 0
        for p in try await bob.posts(.person(modID)) { do { try await bob.report(p.id, "Spam"); told += 1 } catch { break } }
        check("report flooding is stopped", told > 5 && told <= 20)
        let day = (0..<60).map { _ in "('media', '\(bobID)/\(new()).jpg')" }.joined(separator: ",")
        try sql("insert into storage.objects (bucket_id, name) values \(day)")
        await refused("uploading more than a day's worth") { try await bob.upload("\(bobID)/\(new()).jpg", jpeg, "image/jpeg") }
        var sent = 0
        for _ in 0..<14 { do { try await bob.publish(id: new(), body: "flood", replyTo: nil, attachment: nil); sent += 1 } catch { break } }
        check("flooding is stopped", sent < 11)
        try await expired.publish(id: new(), body: "", replyTo: nil, attachment: Attachment(data: jpeg, poster: jpeg, width: 40, height: 30))
        let clip = try await bob.posts(.person(annID)).first!
        try await expired.deleteAccount()
        let left = try await bob.posts(.person(annID)), trace = try await fetch(bob.link(clip.media!)).1
        check("deleting an account removes posts and files", left.isEmpty && trace >= 400)
        do { try await client().signIn(email: "ann@example.com", password: "correct horse ann"); check("a deleted account cannot sign in", false) } catch { check("a deleted account cannot sign in", error as? CommunityError == .wrongPassword) }
        await bob.signOut()
        await refused("posting after signing out") { try await bob.publish(id: new(), body: "x", replyTo: nil, attachment: nil) }
    }
}
