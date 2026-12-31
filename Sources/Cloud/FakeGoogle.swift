#if DEBUG
import CryptoKit
import Foundation

/// Google in memory: signing in, and a small Drive. For tests and screenshots, not in release builds.
final class FakeDrive: URLProtocol {
    struct Item { var id, name: String; var props: [String: String]; var data: Data; var md5: String { "\(data.hashValue)" } }
    nonisolated(unsafe) static var items: [String: Item] = [:]
    nonisolated(unsafe) static var uploads: [String: (id: String?, meta: [String: Any], data: Data)] = [:]
    nonisolated(unsafe) static var log: [String] = []
    nonisolated(unsafe) static var valid = "good"
    nonisolated(unsafe) static var refreshes = 0
    nonisolated(unsafe) static var failures: [Int] = []
    nonisolated(unsafe) static var refuseRefresh = false
    nonisolated(unsafe) static var offline = false
    nonisolated(unsafe) static var slowRefresh = false
    nonisolated(unsafe) static var during: ((String) -> Void)?   // something else happening while Drive is busy
    nonisolated(unsafe) static var who = "ada@example.com"
    nonisolated(unsafe) static var granted = "openid " + Google.drive
    nonisolated(unsafe) static var twist: (inout [String: Any]) -> Void = { _ in }   // spoils the proof of who signed in
    nonisolated(unsafe) private static var asked: [String: String] = [:]

    static func token(_ who: String, nonce: String? = nil, app: String = "test.apps.googleusercontent.com") -> String {
        var c: [String: Any] = ["iss": "https://accounts.google.com", "aud": app, "sub": "id-" + who, "email": who, "name": who.prefix(while: { $0 != "@" }).capitalized, "exp": Date().timeIntervalSince1970 + 3600]
        c["nonce"] = nonce
        twist(&c)
        return "e30." + (try! JSONSerialization.data(withJSONObject: c)).urlSafe + ".x"
    }
    /// Stands in for Google's web page: signs `who` in at once.
    @MainActor static var door: Google.Door {
        Google.Door(clientID: "test.apps.googleusercontent.com", session: session, keeps: false) { url, scheme in
            asked = Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value!) })
            return URL(string: "\(scheme):/oauth?state=\(asked["state"]!)&code=once")!
        }
    }

    static func reset() { items = [:]; uploads = [:]; log = []; valid = "good"; refreshes = 0; failures = []; refuseRefresh = false; offline = false; slowRefresh = false; who = "ada@example.com"; granted = "openid " + Google.drive; twist = { _ in }; during = nil }
    static var session: URLSession { let c = URLSessionConfiguration.ephemeral; c.protocolClasses = [FakeDrive.self]; c.httpMaximumConnectionsPerHost = 1; return URLSession(configuration: c) }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        if Self.offline { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return }
        let (code, headers, body) = answer()
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: headers)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    private func json(_ o: Any) -> Data { try! JSONSerialization.data(withJSONObject: o) }
    private func show(_ i: Item) -> [String: Any] { ["id": i.id, "name": i.name, "md5Checksum": i.md5, "appProperties": i.props] }
    private var sent: Data {
        guard let s = request.httpBodyStream else { return request.httpBody ?? Data() }
        s.open(); defer { s.close() }
        var d = Data(), b = [UInt8](repeating: 0, count: 65536)
        while true { let n = s.read(&b, maxLength: b.count); if n <= 0 { break }; d.append(contentsOf: b[0..<n]) }
        return d
    }

    private func answer() -> (Int, [String: String], Data) {
        let url = request.url!, method = request.httpMethod!, last = url.lastPathComponent
        Self.log.append("\(method) \(url.path)")
        Self.during?("\(method) \(url.host ?? "")\(url.query?.contains("alt=media") == true ? " media" : "")")
        if url.host == "oauth2.googleapis.com" {
            var form = URLComponents(); form.percentEncodedQuery = String(decoding: sent, as: UTF8.self)
            let f = Dictionary(uniqueKeysWithValues: (form.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            if f["grant_type"] == "authorization_code" {
                guard f["code"] == "once", Data(SHA256.hash(data: Data(f["code_verifier"]!.utf8))).urlSafe == Self.asked["code_challenge"] else { return (400, [:], json(["error": "invalid_grant"])) }
                return (200, [:], json(["access_token": Self.valid, "refresh_token": "r", "expires_in": 3600, "scope": Self.granted, "id_token": Self.token(Self.who, nonce: Self.asked["nonce"])]))
            }
            Self.refreshes += 1
            if Self.slowRefresh { Thread.sleep(forTimeInterval: 0.4) }
            if Self.refuseRefresh { return (400, [:], json(["error": "invalid_grant"])) }
            Self.valid = "fresh\(Self.refreshes)"
            return (200, [:], json(["access_token": Self.valid, "expires_in": 3600, "id_token": Self.token(Self.who)]))
        }
        guard request.value(forHTTPHeaderField: "Authorization") == "Bearer \(Self.valid)" else { return (401, [:], Data()) }
        if !Self.failures.isEmpty { return (Self.failures.removeFirst(), [:], json(["error": ["message": "busy"]])) }
        if url.host == "upload.test" {
            var u = Self.uploads[last]!
            u.data += sent
            Self.uploads[last] = u
            let total = Int(request.value(forHTTPHeaderField: "Content-Range")!.split(separator: "/").last!)!
            if u.data.count < total { return (308, ["Range": "bytes=0-\(u.data.count - 1)"], Data()) }
            let id = u.id ?? UUID().uuidString, i = Item(id: id, name: u.meta["name"] as! String, props: u.meta["appProperties"] as! [String: String], data: u.data)
            Self.items[id] = i
            return (200, [:], json(show(i)))
        }
        if url.path.hasPrefix("/upload") {
            let key = UUID().uuidString
            Self.uploads[key] = (method == "PATCH" ? last : nil, try! JSONSerialization.jsonObject(with: sent) as! [String: Any], Data())
            return (200, ["Location": "https://upload.test/\(key)"], Data())
        }
        if method == "POST" {
            let m = try! JSONSerialization.jsonObject(with: sent) as! [String: Any], i = Item(id: UUID().uuidString, name: m["name"] as! String, props: m["appProperties"] as! [String: String], data: Data())
            Self.items[i.id] = i
            return (200, [:], json(show(i)))
        }
        if last == "files" { return (200, [:], json(["files": Self.items.values.map(show)])) }
        guard let i = Self.items[last] else { return (404, [:], Data()) }
        if method == "PATCH" { Self.items[last] = nil; return (200, [:], json(show(i))) }
        guard url.query?.contains("alt=media") == true else { return (200, [:], json(show(i))) }
        if let r = request.value(forHTTPHeaderField: "Range") {
            let p = r.dropFirst(6).split(separator: "-").map { Int($0)! }
            return p[0] >= i.data.count ? (416, [:], Data()) : (206, [:], i.data[p[0]...min(p[1], i.data.count - 1)])
        }
        return (200, [:], i.data)
    }
}
#endif
