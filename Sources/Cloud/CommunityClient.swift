import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking   // Tools/livecheck.swift runs this same file on Linux against a real server
#endif

enum CommunityError: LocalizedError, Equatable {
    case offline, signedOut, wrongPassword, emailTaken, weakPassword, confirmEmail, handleTaken, handleReserved, nameRefused, refused, tooBig, notReady, server(Int, String)
    var errorDescription: String? {
        switch self {
        case .offline: "You are offline. Try again when you are back."
        case .signedOut: "You were signed out. Sign in again."
        case .wrongPassword: "That email and password do not match."
        case .emailTaken: "There is already an account with that email. Sign in instead."
        case .weakPassword: "Pick a longer password, at least 8 characters."
        case .confirmEmail: "Open the link we sent to your email, then sign in."
        case .handleTaken: "That username is taken."
        case .handleReserved: "That username is reserved for Milo Motion. Pick another one."
        case .nameRefused: "That name can't be used. Try 1 to 40 ordinary letters, numbers or emoji."
        case .refused: "You can't do that. The post may be gone, your account may be suspended, or you have shared a lot today."
        case .tooBig: "That file is over 50 MB. Try a shorter clip."
        case .notReady: "Google sign-in is not turned on for the community yet."
        case .server(let code, let text): text.isEmpty ? "The community server had a problem (\(code)). Try again." : text
        }
    }
}

struct Session: Codable, Equatable, Sendable { var access, refresh: String; var expires: Date; var user: String }

struct Person: Codable, Identifiable, Equatable, Sendable {
    var id, handle, name, bio: String
    var moderator, banned: Bool
    var followers, following: Int
    var followed, blocked: Bool
}

struct Post: Codable, Identifiable, Equatable, Sendable {
    var id, author: String
    var reply_to: String?
    var body: String
    var media, media_type: String?
    var width, height: Int?
    var created_at: String   // kept as sent: it is the paging cursor
    var at: Double
    var handle, name: String
    var likes, replies: Int
    var liked, following: Bool
}

struct Report: Codable, Identifiable, Equatable, Sendable { var id, post, reason: String }

struct Attachment: Sendable { var data: Data; var poster: Data?; var width, height: Int; var isVideo: Bool { poster != nil } }

/// Talks to a Supabase project. The key is meant to be public; the database decides what each person may do.
actor CommunityClient {
    enum Feed: Equatable, Sendable { case everyone, following, person(String), replies(String) }
    static let page = 30

    nonisolated let base: URL
    private let key: String
    private let net: URLSession
    private let store: @Sendable (Session?) -> Void
    private(set) var session: Session?
    private var renewing: Task<Session, Error>?

    init(base: URL, key: String, session: Session?, net: URLSession = .shared, store: @escaping @Sendable (Session?) -> Void) {
        self.base = base; self.key = key; self.session = session; self.net = net; self.store = store
    }

    private func set(_ s: Session?) { session = s; store(s) }
    private func me() throws -> String { guard let session else { throw CommunityError.signedOut }; return session.user }

    // MARK: Account

    /// The server checks Google's signature itself, so a made-up token gets nobody in.
    func signIn(google token: String, nonce: String?) async throws {
        var body = ["provider": "google", "id_token": token]
        body["nonce"] = nonce
        set(try await grant("auth/v1/token", ["grant_type": "id_token"], body))
    }
    #if DEBUG || canImport(FoundationNetworking)
    // Only for Tools/livecheck.swift, whose practice server has no Google. The app itself has no passwords.
    func signUp(email: String, password: String) async throws { set(try await grant("auth/v1/signup", [:], ["email": email, "password": password])) }
    func signIn(email: String, password: String) async throws { set(try await grant("auth/v1/token", ["grant_type": "password"], ["email": email, "password": password])) }
    #endif
    func signOut() async {
        _ = try? await call("POST", "auth/v1/logout", ["scope": "local"])
        set(nil)
    }

    private func grant(_ path: String, _ query: [String: String], _ body: [String: String]) async throws -> Session {
        let (data, code) = try await send(request("POST", path, query, try JSONEncoder().encode(body), "application/json"))
        struct Reply: Decodable { struct User: Decodable { var id: String }; var access_token, refresh_token: String?; var expires_in: Double?; var user: User? }
        guard code == 200 else { throw Self.problem(code, data) }
        guard let r = try? JSONDecoder().decode(Reply.self, from: data), let a = r.access_token, let f = r.refresh_token, let u = r.user else { throw CommunityError.confirmEmail }
        return Session(access: a, refresh: f, expires: Date().addingTimeInterval((r.expires_in ?? 3600) - 60), user: u.id)
    }

    /// Renews once for everyone waiting: the server only accepts each refresh token one time.
    private func access(rejected: String? = nil) async throws -> String {
        guard let session else { throw CommunityError.signedOut }
        if session.access != rejected, session.expires > Date() { return session.access }
        if renewing == nil {
            renewing = Task {
                defer { renewing = nil }
                do {
                    let fresh = try await grant("auth/v1/token", ["grant_type": "refresh_token"], ["refresh_token": session.refresh])
                    guard self.session == session else { throw CommunityError.signedOut }   // signed out meanwhile
                    set(fresh)
                    return fresh
                } catch let e as CommunityError {
                    if case .offline = e { throw e }
                    if case .server(let code, _) = e, code == 429 || code >= 500 { throw e }
                    if self.session == session { set(nil) }
                    throw CommunityError.signedOut
                }
            }
        }
        return try await renewing!.value.access
    }

    func deleteAccount() async throws {
        let folder = try me()
        struct Item: Decodable { var name: String }
        var before: [String] = []
        while true {
            let data = try await call("POST", "storage/v1/object/list/media", json: ["prefix": folder, "limit": 100])
            let names = try JSONDecoder().decode([Item].self, from: data).map { "\(folder)/\($0.name)" }
            if names.isEmpty { break }
            // The server can say yes and still keep them. Asking for ever would never end.
            guard names != before else { throw CommunityError.server(0, "Your pictures and videos could not be removed, so your account is still there. Try again later.") }
            before = names
            try await removeFiles(names)
        }
        _ = try await call("POST", "rest/v1/rpc/delete_account", json: [:])
        set(nil)
    }

    // MARK: People

    func myself() async throws -> Person? { try await person(try me()) }
    func person(_ id: String) async throws -> Person? { try await get("people", ["id": "eq.\(id)"]).first }
    func blocked() async throws -> [Person] { try await get("people", ["blocked": "is.true", "order": "handle"]) }

    func makeProfile(handle: String, name: String) async throws { _ = try await call("POST", "rest/v1/profiles", json: ["id": try me(), "handle": handle, "name": name]) }
    func editProfile(name: String, bio: String) async throws { _ = try await call("PATCH", "rest/v1/profiles", ["id": "eq.\(try me())"], json: ["name": name, "bio": bio]) }

    func follow(_ id: String, _ on: Bool) async throws { try await toggle("follows", "followee", id, mine: "follower", on) }
    func block(_ id: String, _ on: Bool) async throws { try await toggle("blocks", "blocked", id, mine: "blocker", on) }
    func like(_ id: String, _ on: Bool) async throws { try await toggle("likes", "post", id, mine: "person", on) }

    private func toggle(_ table: String, _ column: String, _ id: String, mine: String, _ on: Bool) async throws {
        if on { _ = try await call("POST", "rest/v1/\(table)", json: [column: id], accept: [409]) }
        else { _ = try await call("DELETE", "rest/v1/\(table)", [column: "eq.\(id)", mine: "eq.\(try me())"]) }
    }

    // MARK: Posts

    func posts(_ feed: Feed, after: Post? = nil) async throws -> [Post] {
        var q = ["order": "created_at.desc", "limit": "\(Self.page)"]
        switch feed {
        case .everyone: q["reply_to"] = "is.null"
        case .following: q["reply_to"] = "is.null"; q["following"] = "is.true"
        case .person(let id): q["author"] = "eq.\(id)"
        case .replies(let id): q["reply_to"] = "eq.\(id)"; q["order"] = "created_at.asc"
        }
        if let after { q["created_at"] = (q["order"] == "created_at.asc" ? "gt." : "lt.") + after.created_at }
        return try await get("feed", q)
    }
    func post(_ id: String) async throws -> Post? { try await get("feed", ["id": "eq.\(id)"]).first }

    /// `id` is made by the writer once, so sending again after a lost reply cannot post twice.
    func publish(id: String, body: String, replyTo: String?, attachment: Attachment?) async throws {
        var row: [String: Any] = ["id": id, "body": body]
        if let replyTo { row["reply_to"] = replyTo }
        if let a = attachment {
            guard a.data.count <= 50 * 1024 * 1024 else { throw CommunityError.tooBig }
            let path = "\(try me())/\(id).\(a.isVideo ? "mp4" : "jpg")"
            try await upload(path, a.data, a.isVideo ? "video/mp4" : "image/jpeg")
            if let poster = a.poster { try await upload(path + ".jpg", poster, "image/jpeg") }
            row["media"] = path; row["media_type"] = a.isVideo ? "video" : "image"; row["width"] = a.width; row["height"] = a.height
        }
        _ = try await call("POST", "rest/v1/posts", json: row, accept: [409])
    }

    /// Files go first: if this stops halfway the post is still there to delete again.
    func delete(_ p: Post) async throws {
        if let m = p.media { try await removeFiles(p.media_type == "video" ? [m, m + ".jpg"] : [m]) }
        _ = try await call("DELETE", "rest/v1/posts", ["id": "eq.\(p.id)"])
    }

    nonisolated func link(_ path: String) -> URL { base.appendingPathComponent("storage/v1/object/public/media/\(path)") }
    /// Short caching, so a removed picture really disappears within minutes.
    func upload(_ path: String, _ data: Data, _ type: String) async throws { _ = try await call("POST", "storage/v1/object/media/\(path)", body: data, type: type, headers: ["cache-control": "max-age=300"], accept: [409]) }
    private func removeFiles(_ paths: [String]) async throws { _ = try await call("DELETE", "storage/v1/object/media", json: ["prefixes": paths]) }

    // MARK: Safety

    func report(_ post: String, _ reason: String) async throws { _ = try await call("POST", "rest/v1/reports", json: ["post": post, "reason": reason], accept: [409]) }
    func reports() async throws -> [Report] { try await get("reports", ["handled": "is.false", "select": "id,post,reason", "order": "created_at", "limit": "100"]) }
    func close(reportsOn post: String) async throws { _ = try await call("PATCH", "rest/v1/reports", ["post": "eq.\(post)"], json: ["handled": true]) }
    func ban(_ id: String, _ on: Bool) async throws { _ = try await call("POST", "rest/v1/rpc/ban", json: ["person": id, "banned": on]) }

    // MARK: Requests

    private func get<T: Decodable>(_ table: String, _ query: [String: String]) async throws -> [T] {
        try JSONDecoder().decode([T].self, from: try await call("GET", "rest/v1/\(table)", query))
    }

    private func request(_ method: String, _ path: String, _ query: [String: String], _ body: Data?, _ type: String?) -> URLRequest {
        var c = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            c.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")   // time zones
        }
        var r = URLRequest(url: c.url!)
        r.httpMethod = method
        r.httpBody = body
        r.setValue(key, forHTTPHeaderField: "apikey")
        if let type { r.setValue(type, forHTTPHeaderField: "Content-Type") }
        return r
    }

    private func send(_ r: URLRequest) async throws -> (Data, Int) {
        do {
            let (d, resp) = try await net.data(for: r)
            return (d, (resp as? HTTPURLResponse)?.statusCode ?? 0)
        } catch let e as URLError where e.code != .cancelled { throw CommunityError.offline }
    }

    @discardableResult
    func call(_ method: String, _ path: String, _ query: [String: String] = [:], json: [String: Any]? = nil, body: Data? = nil, type: String? = nil, headers: [String: String] = [:], accept: Set<Int> = []) async throws -> Data {
        var r = request(method, path, query, try json.map { try JSONSerialization.data(withJSONObject: $0) } ?? body, json == nil ? type : "application/json")
        headers.forEach { r.setValue($1, forHTTPHeaderField: $0) }
        var rejected: String?
        for attempt in 0..<4 {
            let bearer = try await access(rejected: rejected)
            r.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
            let (data, code) = try await send(r)
            if (200..<300).contains(code) || accept.contains(code) { return data }
            let problem = Self.problem(code, data)
            if accept.contains(409), problem == .server(409, "Duplicate") { return data }   // storage answers 400 with 409 inside
            if code == 401, rejected == nil { rejected = bearer; continue }
            if code == 401 { set(nil); throw CommunityError.signedOut }
            guard method == "GET", code == 429 || code >= 500, attempt < 3 else { throw problem }
            try await Task.sleep(nanoseconds: UInt64(pow(2, Double(attempt)) * 500_000_000))
        }
        throw CommunityError.server(0, "")
    }

    private static func problem(_ code: Int, _ data: Data) -> CommunityError {
        struct Reply: Decodable { var message, msg, error, error_code, statusCode: String? }
        let r = try? JSONDecoder().decode(Reply.self, from: data), text = r?.message ?? r?.msg ?? ""
        switch r?.error_code {
        case "invalid_credentials": return .wrongPassword
        case "user_already_exists", "email_exists": return .emailTaken
        case "weak_password": return .weakPassword
        case "email_not_confirmed": return .confirmEmail
        case "provider_disabled": return .notReady
        default: break
        }
        if text.contains("audience in id_token") { return .notReady }
        if r?.statusCode == "409" { return .server(409, "Duplicate") }
        if text.contains("profiles_handle_key") { return .handleTaken }
        if text.contains("profiles_handle_check") || text.contains("handle_reserved") { return .handleReserved }
        if text.contains("profiles_name_check") || text.contains("name_plain") { return .nameRefused }
        if text.contains("check constraint") { return .server(code, "") }   // database wording is not for people
        if r?.statusCode == "413" || code == 413 { return .tooBig }
        if code == 403 || r?.statusCode == "403" || text.contains("row-level security") { return .refused }
        return .server(code, text)
    }
}
