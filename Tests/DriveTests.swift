import XCTest
@testable import MiloMotion

/// A small in-memory Drive.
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

    static func reset() { items = [:]; uploads = [:]; log = []; valid = "good"; refreshes = 0; failures = []; refuseRefresh = false; offline = false; slowRefresh = false }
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
        if url.host == "oauth2.googleapis.com" {
            Self.refreshes += 1
            if Self.slowRefresh { Thread.sleep(forTimeInterval: 0.4) }
            if Self.refuseRefresh { return (400, [:], json(["error": "invalid_grant"])) }
            Self.valid = "fresh\(Self.refreshes)"
            return (200, [:], json(["access_token": Self.valid, "expires_in": 3600]))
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

@MainActor final class DriveTests: XCTestCase {
    override func setUp() async throws { FakeDrive.reset(); for k in ["drive.trash", "t.links"] { UserDefaults.standard.removeObject(forKey: k) } }
    private func client(_ access: String = "good") -> DriveClient {
        DriveClient(clientID: "test", token: DriveToken(access: access, refresh: "r", expires: Date().addingTimeInterval(999)), session: FakeDrive.session, pause: 0.01) { _ in }
    }
    private func sync(_ lib: Library, _ c: DriveClient? = nil) -> DriveSync { DriveSync(lib, client: c ?? client(), linksKey: "t.links") }
    private func library() throws -> Library { Library(folder: try temp(), spare: try temp()) }
    private var stored: [FakeDrive.Item] { FakeDrive.items.values.filter { $0.props["project"] != nil } }

    func testDecisions() {
        let old = Date(timeIntervalSince1970: 1), new = Date(timeIntervalSince1970: 2), k = DriveSync.Link(file: "f", md5: "a", synced: old)
        XCTAssertEqual(DriveSync.decide(local: old, remote: "a", link: k), .nothing)
        XCTAssertEqual(DriveSync.decide(local: new, remote: "a", link: k), .push)
        XCTAssertEqual(DriveSync.decide(local: old, remote: "b", link: k), .pull)
        XCTAssertEqual(DriveSync.decide(local: new, remote: "b", link: k), .conflict)
        XCTAssertEqual(DriveSync.decide(local: old, remote: nil, link: k), .push)
        XCTAssertEqual(DriveSync.decide(local: nil, remote: "b", link: k), .pull)
    }

    func testExpiredTokenIsRenewedOnceForEveryone() async throws {
        let c = client("stale")
        async let a = c.list(), b = c.list(), d = c.list()
        _ = try await (a, b, d)
        XCTAssertEqual(FakeDrive.refreshes, 1)
    }

    func testRevokedSignInSaysSo() async throws {
        FakeDrive.refuseRefresh = true
        let lib = try library(), p = Project()
        try lib.create(p)
        let s = sync(lib, client("stale"))
        await s.sync()
        XCTAssertFalse(s.connected); XCTAssertEqual(s.state, .failed(DriveError.signedOut.localizedDescription))
        XCTAssertEqual(lib.projects.count, 1)
    }

    func testDisconnectingDuringARenewalStaysDisconnected() async throws {
        final class Box: @unchecked Sendable { var kept: DriveToken?; var saves = 0 }
        let box = Box(), token = DriveToken(access: "stale", refresh: "r", expires: Date().addingTimeInterval(999))
        box.kept = token
        FakeDrive.slowRefresh = true
        let c = DriveClient(clientID: "test", token: token, session: FakeDrive.session, pause: 0.01) { box.kept = $0; box.saves += 1 }
        let s = sync(try library(), c), running = Task { await s.sync() }
        for _ in 0..<200 where FakeDrive.refreshes == 0 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(FakeDrive.refreshes, 1)
        s.disconnect()
        await running.value
        XCTAssertNil(box.kept, "the renewed sign-in must not come back"); XCTAssertEqual(box.saves, 1)
        XCTAssertEqual(s.state, .off); XCTAssertFalse(s.connected)
    }

    func testMediaNamesCannotLeaveTheirFolder() {
        let home = Files.media("clip.mov").deletingLastPathComponent().standardizedFileURL.path
        for bad in ["../Projects/x.json", "../../secret", "/etc/hosts", "..", ".", "", "/", ".hidden", "a/../../b"] {
            let u = Files.media(bad).standardizedFileURL
            XCTAssertEqual(u.deletingLastPathComponent().path, home, bad); XCTAssertFalse(u.lastPathComponent.hasPrefix("."), bad)
        }
        XCTAssertEqual(Files.media("ab12.mov").lastPathComponent, "ab12.mov")
    }

    func testBusyServerIsRetried() async throws {
        FakeDrive.failures = [503, 429, 500]
        _ = try await client().list()
        XCTAssertEqual(FakeDrive.log.count, 4)
    }

    func testOfflineKeepsWorkAndRecovers() async throws {
        let lib = try library(); try lib.create(Project())
        let s = sync(lib)
        FakeDrive.offline = true; await s.sync(); XCTAssertEqual(s.state, .offline)
        FakeDrive.offline = false; await s.sync(); XCTAssertEqual(s.state, .idle)
        XCTAssertEqual(stored.count, 1); XCTAssertEqual(lib.used, 0, "projects in Drive leave the built-in limit alone")
    }

    func testProjectAndClipReachAnotherDeviceAndConflictsKeepBoth() async throws {
        // 9 MB, so the clip needs more than one part.
        let clip = try temp().appending(path: "c.mov"), bytes = Data((0..<9_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try bytes.write(to: clip)
        let name = try Files.importMedia(clip)
        var p = Project(), l = Layer(name: "v", kind: .video); l.media = name; p.layers = [l]; p.name = "Trip"
        let one = try library(); try one.create(p)
        let a = sync(one); await a.sync(); XCTAssertEqual(a.state, .idle)
        XCTAssertEqual(FakeDrive.items.values.first { $0.name == name }?.data, bytes)

        // Second device: no project, no clip.
        try FileManager.default.removeItem(at: Files.media(name))
        UserDefaults.standard.removeObject(forKey: "t.links")
        let two = try library(), b = sync(two); await b.sync(); XCTAssertEqual(b.state, .idle)
        XCTAssertEqual(two.projects.first?.layers, p.layers); XCTAssertEqual(try Data(contentsOf: Files.media(name)), bytes)

        // Both sides edit.
        var mine = two.projects[0]; mine.beats = [1]; mine.updated = Date().addingTimeInterval(5); try two.save(mine)
        var theirs = p; theirs.beats = [2]; theirs.updated = Date().addingTimeInterval(9)
        FakeDrive.items[stored[0].id]!.data = try JSONEncoder().encode(theirs)
        await b.sync(); XCTAssertEqual(b.state, .idle)
        XCTAssertEqual(Set(two.projects.map(\.beats)), [[1], [2]])
        await b.sync(); XCTAssertEqual(two.projects.count, 2, "a settled conflict stays settled"); XCTAssertEqual(stored.count, 2)

        // Deleting stays deleted.
        b.delete(two.projects.first { $0.beats == [2] }!)
        await b.sync(); while case .syncing = b.state { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(two.projects.count, 1); XCTAssertEqual(stored.count, 1)
        try FileManager.default.removeItem(at: Files.media(name))
    }
}
