#if DEBUG
import CoreImage
import Foundation

/// The community server, in memory, for screenshots and tests. Not in release builds. Tools/livecheck.swift tests the real rules.
final class FakeCommunity: URLProtocol {
    typealias Row = [String: Any]
    static let host = "community.test"
    private static let lock = NSLock()
    nonisolated(unsafe) static var offline = false
    nonisolated(unsafe) static var files: [String: Data] = [:]
    nonisolated(unsafe) private static var accounts: [String: String] = [:]   // email: id
    nonisolated(unsafe) private static var profiles: [String: Row] = [:]
    nonisolated(unsafe) private static var posts: [Row] = []
    nonisolated(unsafe) private static var pairs: [String: Set<String>] = [:]   // "likes": ["post|person"]
    nonisolated(unsafe) private static var reports: [Row] = []
    nonisolated(unsafe) private static var clock = Date()

    static func client() -> CommunityClient {
        URLProtocol.registerClass(FakeCommunity.self)
        seed()
        return CommunityClient(base: URL(string: "https://\(host)")!, key: "test", session: nil) { _ in }
    }

    private static func seed() {
        offline = false; files = [:]; accounts = [:]; profiles = [:]; posts = []; pairs = [:]; reports = []
        for (id, name, bio, mod) in [("nova", "Nova", "Velocity edits and too much glow.", false), ("kai", "Kai", "Learning null rigs.", false), ("mia", "Mia", "Looks after this place.", true)] {
            accounts["\(id)@example.com"] = id
            profiles[id] = ["id": id, "handle": id, "name": name, "bio": bio, "moderator": mod, "banned": false]
        }
        clock = Date().addingTimeInterval(-7200)
        func post(_ id: String, _ author: String, _ body: String, _ reply: String? = nil, frame: Int? = nil) {
            var row: Row = ["id": id, "body": body]
            if let reply { row["reply_to"] = reply }
            if let frame, let jpeg = CIContext().jpegRepresentation(of: Demo.frame(frame, CGSize(width: 960, height: 540)), colorSpace: CGColorSpaceCreateDeviceRGB()) {
                files["\(author)/\(id).jpg"] = jpeg
                row.merge(["media": "\(author)/\(id).jpg", "media_type": "image", "width": 960, "height": 540]) { $1 }
            }
            add(row, author, after: 900)
        }
        post("p1", "kai", "How do you keep a parented title from drifting when the null rotates?")
        post("p2", "nova", "Put the title's anchor on the null first, then rotate.", "p1")
        post("p3", "kai", "BUY FOLLOWERS CHEAP!!!")
        post("p4", "nova", "First pass on the walk cycle. Mirror Tile hides the edges when it zooms.", frame: 60)
        pairs = ["likes": ["p4|kai", "p4|mia", "p1|nova"], "follows": ["nova|kai"], "blocks": []]
        reports = [["id": "r1", "post": "p3", "reporter": "nova", "reason": "Spam", "handled": false]]
        clock = Date()
    }
    private static func add(_ row: Row, _ author: String, after: Double) {
        clock = max(clock.addingTimeInterval(after), after > 1 ? .distantPast : Date())
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        posts.append(["reply_to": NSNull(), "media": NSNull(), "media_type": NSNull(), "width": NSNull(), "height": NSNull()]
            .merging(row) { $1 }.merging(["author": author, "created_at": f.string(from: clock), "at": clock.timeIntervalSince1970]) { $1 })
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == host }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        if Self.offline { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return }
        Self.lock.lock()
        let (code, body) = answer()
        Self.lock.unlock()
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    private var sent: Data {
        guard let s = request.httpBodyStream else { return request.httpBody ?? Data() }
        s.open(); defer { s.close() }
        var d = Data(), b = [UInt8](repeating: 0, count: 65536)
        while true { let n = s.read(&b, maxLength: b.count); if n <= 0 { break }; d.append(contentsOf: b[0..<n]) }
        return d
    }
    private func json(_ o: Any) -> Data { try! JSONSerialization.data(withJSONObject: o) }
    private func session(_ id: String) -> (Int, Data) { (200, json(["access_token": id, "refresh_token": id, "expires_in": 3600, "user": ["id": id]])) }
    private func problem(_ code: Int, _ error: String, _ text: String = "") -> (Int, Data) { (code, json(["error_code": error, "message": text])) }

    private static func visible(_ who: String, to me: String) -> Bool {
        who == me || profiles[me]?["moderator"] as? Bool == true
            || !(profiles[who]?["banned"] as? Bool == true || pairs["blocks"]!.contains("\(who)|\(me)") || pairs["blocks"]!.contains("\(me)|\(who)"))
    }
    private static func has(_ table: String, _ a: String, _ b: String) -> Bool { pairs[table]!.contains("\(a)|\(b)") }

    private func rows(_ table: String, _ me: String) -> [Row] {
        switch table {
        case "feed":
            let seen = Self.posts.filter { Self.visible($0["author"] as! String, to: me) }
            return seen.map { p in
                let id = p["id"] as! String, author = p["author"] as! String, a = Self.profiles[author]!
                return p.merging(["handle": a["handle"]!, "name": a["name"]!, "likes": Self.pairs["likes"]!.filter { $0.hasPrefix(id + "|") }.count,
                                  "replies": seen.filter { $0["reply_to"] as? String == id }.count, "liked": Self.has("likes", id, me), "following": Self.has("follows", author, me)]) { $1 }
            }
        case "people":
            return Self.profiles.values.filter { Self.visible($0["id"] as! String, to: me) || Self.has("blocks", $0["id"] as! String, me) }.map { p in
                let id = p["id"] as! String
                return p.merging(["followers": Self.pairs["follows"]!.filter { $0.hasPrefix(id + "|") }.count, "following": Self.pairs["follows"]!.filter { $0.hasSuffix("|" + id) }.count,
                                  "followed": Self.has("follows", id, me), "blocked": Self.has("blocks", id, me)]) { $1 }
            }
        case "reports": return Self.profiles[me]?["moderator"] as? Bool == true ? Self.reports : []
        default: return []
        }
    }

    private static func fits(_ row: Row, _ column: String, _ rule: String) -> Bool {
        let parts = rule.split(separator: ".", maxSplits: 1).map(String.init), x = row[column]
        switch parts[0] {
        case "eq": return x as? String == parts[1]
        case "is": return parts[1] == "null" ? x is NSNull : x as? Bool == (parts[1] == "true")
        case "gt": return x as? String ?? "" > parts[1]
        case "lt": return x as? String ?? "" < parts[1]
        default: return true
        }
    }

    private func answer() -> (Int, Data) {
        let url = request.url!, method = request.httpMethod!, path = url.pathComponents.dropFirst().joined(separator: "/"), last = url.lastPathComponent
        let query = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        let raw = sent, body = (try? JSONSerialization.jsonObject(with: raw)) as? Row ?? [:]
        if path.hasPrefix("storage/v1/object/public/media/") { return Self.files[String(path.dropFirst(31))].map { (200, $0) } ?? (400, Data()) }
        if path == "auth/v1/token" {
            if let old = body["refresh_token"] as? String { return session(old) }
            // As the real server does: the token and the request must agree on the nonce.
            guard query["grant_type"] == "id_token", let c = (body["id_token"] as? String).flatMap(Google.claims), let email = c.email,
                  c.nonce == (body["nonce"] as? String).map(Google.hash) else { return problem(400, "bad_id_token", "Nonces mismatch") }
            let id = Self.accounts[email] ?? UUID().uuidString.lowercased()
            Self.accounts[email] = id
            return session(id)
        }
        guard let me = request.value(forHTTPHeaderField: "Authorization")?.dropFirst(7).description, Self.accounts.values.contains(me) else { return (401, json([:])) }
        if path == "auth/v1/logout" { return (204, Data()) }
        if path == "storage/v1/object/list/media" { return (200, json(Self.files.keys.filter { $0.hasPrefix(me + "/") }.map { ["name": String($0.dropFirst(me.count + 1))] })) }
        if path == "storage/v1/object/media" { (body["prefixes"] as! [String]).forEach { Self.files[$0] = nil }; return (200, json([])) }
        if path.hasPrefix("storage/v1/object/media/") { Self.files[String(path.dropFirst(24))] = raw; return (200, json([:])) }

        let refused = problem(403, "", "row-level security"), moderator = Self.profiles[me]?["moderator"] as? Bool == true, writes = Self.profiles[me]?["banned"] as? Bool == false
        switch (method, last) {
        case ("GET", _):
            var found = rows(last, me).filter { row in query.allSatisfy { ["order", "limit", "select"].contains($0.key) || Self.fits(row, $0.key, $0.value) } }
            if let order = query["order"]?.split(separator: ".").map(String.init) {
                found.sort { a, b in let x = a[order[0]] as? String ?? "", y = b[order[0]] as? String ?? ""; return order.last == "desc" ? x > y : x < y }
            }
            return (200, json(Array(found.prefix(Int(query["limit"] ?? "") ?? 1000))))
        case ("POST", "profiles"):
            if body["handle"] as? String == "milo" { return problem(400, "", "new row for relation \"profiles\" violates check constraint \"profiles_handle_check\"") }
            if Self.profiles.values.contains(where: { $0["handle"] as? String == body["handle"] as? String }) { return problem(409, "", "duplicate key value violates unique constraint \"profiles_handle_key\"") }
            Self.profiles[me] = ["bio": "", "moderator": false, "banned": false].merging(body) { $1 }
        case ("PATCH", "profiles"): Self.profiles[me]?.merge(body) { $1 }
        case ("POST", "posts"):
            guard writes else { return refused }
            if Self.posts.contains(where: { $0["id"] as? String == body["id"] as? String }) { return (409, json([:])) }
            Self.add(body, me, after: 0.01)
        case ("DELETE", "posts"):
            let id = String(query["id"]!.dropFirst(3))
            Self.posts.removeAll { ($0["id"] as? String == id || $0["reply_to"] as? String == id) && ($0["author"] as? String == me || moderator || $0["reply_to"] as? String == id) }
            Self.reports.removeAll { $0["post"] as? String == id }
        case ("POST", "likes"), ("POST", "follows"), ("POST", "blocks"):
            guard writes || last == "blocks" else { return refused }
            Self.pairs[last]!.insert("\(body.values.first!)|\(me)")
        case ("DELETE", "likes"), ("DELETE", "follows"), ("DELETE", "blocks"):
            let id = query.values.map { String($0.dropFirst(3)) }.first { $0 != me }!
            Self.pairs[last]!.remove("\(id)|\(me)")
        case ("POST", "reports"): Self.reports.append(body.merging(["id": UUID().uuidString, "reporter": me, "handled": false]) { $1 })
        case ("PATCH", "reports"): for i in Self.reports.indices where Self.fits(Self.reports[i], "post", query["post"]!) { Self.reports[i]["handled"] = true }
        case ("POST", "ban"):
            guard moderator else { return refused }
            Self.profiles[body["person"] as! String]?["banned"] = body["banned"]
        case ("POST", "delete_account"):
            Self.accounts = Self.accounts.filter { $0.value != me }
            Self.profiles[me] = nil
            Self.posts.removeAll { $0["author"] as? String == me }
        default: return (404, json([:]))
        }
        return (201, Data())
    }
}
#endif
