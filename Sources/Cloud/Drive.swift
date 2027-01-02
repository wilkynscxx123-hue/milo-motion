import CryptoKit
import Foundation
import Network
import Observation
import Security
import UIKit

enum DriveError: LocalizedError, Equatable {
    case notConnected, signedOut, cancelled, badClient, noPermission, otherAccount(String), badReply, full, offline, server(Int, String)
    var errorDescription: String? {
        switch self {
        case .notConnected: "Sign in with Google first."
        case .signedOut: "Google ended the sign-in. Sign in again; your projects are still on this device."
        case .cancelled: "Sign-in was cancelled."
        case .badClient: "Google sign-in is not set up in this version of Milo Motion."
        case .noPermission: "Milo Motion needs permission to save in your Google Drive. Sign in again and leave that box ticked."
        case .otherAccount(let email): "This device belongs to \(email). Sign out of that account before using another one."
        case .badReply: "Google sent an answer Milo Motion could not trust. Try again."
        case .full: "Your Google Drive is full. Free some space there and sync again."
        case .offline: "You are offline. Changes are kept here and sync when you are back."
        case .server(let code, let text): "Google Drive answered with an error (\(code)). \(text)"
        }
    }
}

struct DriveToken: Codable, Equatable { var access: String; var refresh: String; var expires: Date; var nonce: String? }

enum Keychain {
    /// iOS keeps these after an app is deleted. Whoever installs it again has to sign in again.
    static func forgetAfterReinstall() {
        guard !UserDefaults.standard.bool(forKey: "installed") else { return }
        for s in ["milo.drive", "milo.google", "milo.account", "milo.community"] { SecItemDelete(base(s) as CFDictionary) }
        UserDefaults.standard.set(true, forKey: "installed")
    }
    private static func base(_ service: String) -> [String: Any] { [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "token"] }
    static func load<T: Decodable>(_ service: String) -> T? {
        var out: CFTypeRef?
        let q = base(service).merging([kSecReturnData as String: true]) { $1 }
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return try? JSONDecoder().decode(T.self, from: d)
    }
    static func save<T: Encodable>(_ service: String, _ t: T?) {
        SecItemDelete(base(service) as CFDictionary)
        guard let t, let d = try? JSONEncoder().encode(t) else { return }
        SecItemAdd(base(service).merging([kSecValueData as String: d, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 } as CFDictionary, nil)
    }
}

extension URLSession {
    /// Keeps nothing on disk. The shared session writes answers, and the sign-in sent with them, to an unencrypted cache.
    static let unsaved = URLSession(configuration: .ephemeral)
}

/// Talks to Google: signs requests, renews the token once for everyone who is waiting, retries what is worth retrying.
actor DriveClient {
    struct File: Codable, Equatable {
        var id: String
        var name: String
        var md5Checksum: String?
        var appProperties: [String: String]?
    }

    private let session: URLSession
    private let clientID: String
    private var token: DriveToken?
    private var idToken: String?   // short-lived, so only ever in memory
    private var renewing: Task<DriveToken, Error>?
    private let store: @Sendable (DriveToken?) -> Void
    private let pause: Double

    init(clientID: String, token: DriveToken?, session: URLSession = .shared, pause: Double = 1, store: @escaping @Sendable (DriveToken?) -> Void) {
        self.clientID = clientID
        self.token = token
        self.session = session
        self.pause = pause
        self.store = store
    }

    private var closed = false
    private func set(_ t: DriveToken?) { if !closed { token = t; store(t) } }
    /// Forgets the sign-in for good, even if a renewal is still on its way.
    func close() { set(nil); closed = true }

    // MARK: Token

    private struct Reply: Decodable { var access_token, refresh_token, id_token, scope, error: String?; var expires_in: Double? }

    /// Nothing is kept until the answer proves to be for this app, this attempt and, if `only` is given, that account.
    func exchange(code: String, verifier: String, redirect: String, nonce: String, only: Google.Account?) async throws -> Google.Account {
        var (fresh, reply) = try await grant(["grant_type": "authorization_code", "code": code, "code_verifier": verifier, "redirect_uri": redirect], keep: nil)
        guard let raw = reply.id_token, let c = Google.claims(raw), c.aud == clientID, c.nonce == Google.hash(nonce), ["https://accounts.google.com", "accounts.google.com"].contains(c.iss) else { throw DriveError.badReply }
        if let only, only.id != c.sub { throw DriveError.otherAccount(only.email) }
        guard (reply.scope ?? "").split(separator: " ").contains(Substring(Google.drive)) else { throw DriveError.noPermission }   // Google lets people untick it
        fresh.nonce = nonce
        idToken = raw
        set(fresh)
        return Google.Account(id: c.sub, email: c.email ?? "", name: c.name ?? "")
    }

    func identity() async throws -> Google.Identity {
        func good() -> (String, Google.Claims)? { idToken.flatMap { raw in Google.claims(raw).flatMap { $0.exp > Date().timeIntervalSince1970 + 60 ? (raw, $0) : nil } } }
        if good() == nil { _ = try await access(rejected: token?.access) }   // renewing brings a new one
        guard let (raw, c) = good() else { throw DriveError.signedOut }
        return Google.Identity(token: raw, nonce: c.nonce == nil ? nil : token?.nonce)
    }

    private func grant(_ fields: [String: String], keep refresh: String?) async throws -> (DriveToken, Reply) {
        var r = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var form = URLComponents()
        form.queryItems = fields.merging(["client_id": clientID]) { $1 }.map { URLQueryItem(name: $0, value: $1) }
        r.httpBody = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        let (data, response) = try await send(r)
        let reply = try? JSONDecoder().decode(Reply.self, from: data)
        if reply?.error == "invalid_grant" { set(nil); throw DriveError.signedOut }
        guard response.statusCode == 200, let reply, let access = reply.access_token, let renew = reply.refresh_token ?? refresh else {
            throw DriveError.server(response.statusCode, reply?.error ?? "")
        }
        return (DriveToken(access: access, refresh: renew, expires: Date().addingTimeInterval((reply.expires_in ?? 3600) - 60), nonce: token?.nonce), reply)
    }

    private func access(rejected: String? = nil) async throws -> String {
        guard let token else { throw DriveError.notConnected }
        if token.access != rejected, token.expires > Date() { return token.access }
        if renewing == nil {
            renewing = Task {
                let (fresh, reply) = try await grant(["grant_type": "refresh_token", "refresh_token": token.refresh], keep: token.refresh)
                if let id = reply.id_token { idToken = id }
                return fresh
            }
        }
        let job = renewing!
        defer { renewing = nil }
        let fresh = try await job.value
        if closed { throw DriveError.notConnected }
        set(fresh)
        return fresh.access
    }

    // MARK: Requests

    private func send(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (d, resp) = try await session.data(for: r)
            return (d, resp as! HTTPURLResponse)
        } catch let e as URLError where [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost, .dataNotAllowed].contains(e.code) {
            throw DriveError.offline
        }
    }

    private func call(_ method: String, _ url: String, _ query: [String: String] = [:], body: Data? = nil, type: String? = nil, headers: [String: String] = [:], accept: Set<Int> = []) async throws -> (Data, HTTPURLResponse) {
        var c = URLComponents(string: url)!
        if !query.isEmpty { c.queryItems = (c.queryItems ?? []) + query.map { URLQueryItem(name: $0, value: $1) } }
        var r = URLRequest(url: c.url!)
        r.httpMethod = method
        r.httpBody = body
        if let type { r.setValue(type, forHTTPHeaderField: "Content-Type") }
        headers.forEach { r.setValue($1, forHTTPHeaderField: $0) }
        var rejected: String?
        for attempt in 0..<5 {
            let key = try await access(rejected: rejected)
            r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await send(r)
            let code = response.statusCode, text = String(decoding: data.prefix(2000), as: UTF8.self)
            if (200..<300).contains(code) || accept.contains(code) { return (data, response) }
            if code == 401, rejected == nil { rejected = key; continue }
            if code == 401 { set(nil); throw DriveError.signedOut }
            if text.contains("storageQuotaExceeded") { throw DriveError.full }
            let busy = code == 429 || code >= 500 || (code == 403 && text.lowercased().contains("ratelimit"))
            guard busy, attempt < 4 else {
                struct Reply: Decodable { struct E: Decodable { var message: String? }; var error: E? }
                throw DriveError.server(code, (try? JSONDecoder().decode(Reply.self, from: data))?.error?.message ?? "")
            }
            try await Task.sleep(for: .seconds(pause * pow(2, Double(attempt)) * Double.random(in: 0.8...1.2)))
        }
        throw DriveError.server(0, "")
    }

    // MARK: Files

    private static let api = "https://www.googleapis.com/drive/v3/files", upload = "https://www.googleapis.com/upload/drive/v3/files"
    private static let fields = "id,name,md5Checksum,appProperties"

    func list() async throws -> [File] {
        struct Page: Decodable { var files: [File]; var nextPageToken: String? }
        var out: [File] = [], next: String?
        repeat {
            var q = ["q": "trashed = false and appProperties has { key='milo' and value='1' }", "fields": "nextPageToken,files(\(Self.fields))", "pageSize": "200"]
            if let next { q["pageToken"] = next }
            let page = try JSONDecoder().decode(Page.self, from: try await call("GET", Self.api, q).0)
            out += page.files
            next = page.nextPageToken
        } while next != nil
        return out
    }

    func folder(_ known: [File]) async throws -> String {
        if let f = known.first(where: { $0.appProperties?["kind"] == "folder" }) { return f.id }
        let meta: [String: Any] = ["name": "Milo Motion", "mimeType": "application/vnd.google-apps.folder", "appProperties": ["milo": "1", "kind": "folder"]]
        return try JSONDecoder().decode(File.self, from: try await call("POST", Self.api, ["fields": Self.fields], body: JSONSerialization.data(withJSONObject: meta), type: "application/json").0).id
    }

    func checksum(_ id: String) async throws -> String? {
        try JSONDecoder().decode(File.self, from: try await call("GET", "\(Self.api)/\(id)", ["fields": Self.fields]).0).md5Checksum
    }

    func download(_ id: String) async throws -> Data { try await call("GET", "\(Self.api)/\(id)", ["alt": "media"]).0 }

    /// Large files come down in ranges straight to disk, so a long clip never sits in memory.
    func download(_ id: String, to url: URL) async throws {
        let part = url.appendingPathExtension("part"), chunk = 8 << 20
        FileManager.default.createFile(atPath: part.path, contents: nil)
        let handle = try FileHandle(forWritingTo: part)
        defer { try? handle.close(); try? FileManager.default.removeItem(at: part) }
        var offset = 0
        while true {
            let (data, response) = try await call("GET", "\(Self.api)/\(id)", ["alt": "media"], headers: ["Range": "bytes=\(offset)-\(offset + chunk - 1)"], accept: [416])
            if response.statusCode == 416 { break }
            try handle.write(contentsOf: data)
            offset += data.count
            if response.statusCode == 200 || data.count < chunk { break }
        }
        try handle.synchronize()
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: part, to: url)
    }

    func trash(_ id: String) async throws {
        _ = try await call("PATCH", "\(Self.api)/\(id)", body: Data(#"{"trashed":true}"#.utf8), type: "application/json", accept: [404])
    }

    /// Resumable upload: after a dropped connection it asks how much arrived and carries on from there.
    func put(_ source: URL, name: String, type: String, properties: [String: String], folder: String, replacing id: String?) async throws -> File {
        var meta: [String: Any] = ["name": name, "appProperties": properties.merging(["milo": "1"]) { $1 }]
        if id == nil { meta["parents"] = [folder] }
        let size = try FileManager.default.attributesOfItem(atPath: source.path)[.size] as? Int ?? 0
        let (_, begun) = try await call(id == nil ? "POST" : "PATCH", id.map { "\(Self.upload)/\($0)" } ?? Self.upload, ["uploadType": "resumable", "fields": Self.fields],
                                        body: JSONSerialization.data(withJSONObject: meta), type: "application/json; charset=UTF-8",
                                        headers: ["X-Upload-Content-Type": type, "X-Upload-Content-Length": "\(size)"])
        guard let target = begun.value(forHTTPHeaderField: "Location") else { throw DriveError.server(begun.statusCode, "No upload address") }
        let handle = try FileHandle(forReadingFrom: source)
        defer { try? handle.close() }
        var offset = 0, drops = 0
        while true {
            try handle.seek(toOffset: UInt64(offset))
            let data = try handle.read(upToCount: 8 << 20) ?? Data()
            let range = size == 0 ? "bytes */0" : "bytes \(offset)-\(offset + data.count - 1)/\(size)"
            do {
                let (reply, response) = try await call("PUT", target, body: data, type: type, headers: ["Content-Range": range], accept: [308])
                if response.statusCode != 308 { return try JSONDecoder().decode(File.self, from: reply) }
                offset = Self.received(response)
                drops = 0
            } catch DriveError.offline where drops < 3 {
                drops += 1
                try await Task.sleep(for: .seconds(pause * Double(drops * 2)))
                let (reply, response) = try await call("PUT", target, headers: ["Content-Range": "bytes */\(size)"], accept: [308])
                if response.statusCode != 308 { return try JSONDecoder().decode(File.self, from: reply) }
                offset = Self.received(response)
            }
        }
    }

    private static func received(_ r: HTTPURLResponse) -> Int {
        r.value(forHTTPHeaderField: "Range")?.split(separator: "-").last.flatMap { Int($0) }.map { $0 + 1 } ?? 0
    }
}

/// Who is signed in, and keeping the projects on this device and in that account's Drive the same.
@MainActor @Observable
final class DriveSync {
    struct Link: Codable, Equatable { var file: String; var md5: String; var synced: Date }
    enum Step: Equatable { case nothing, push, pull, conflict }
    enum State: Equatable { case off, idle, syncing(String), offline, failed(String) }

    private(set) var state = State.off
    private(set) var lastSync: Date?
    private(set) var account: Google.Account? { didSet { countDrive() } }
    private var skipped: Bool { didSet { if google.keeps { UserDefaults.standard.set(skipped, forKey: "welcome.skipped") } } }

    private let library: Library
    private var links: [UUID: Link] { didSet { UserDefaults.standard.set(try? JSONEncoder().encode(links), forKey: linksKey); countDrive() } }
    private var trash: [String] { didSet { UserDefaults.standard.set(trash, forKey: "drive.trash") } }
    private let linksKey: String
    private var client: DriveClient?
    private var again = false
    private let monitor = NWPathMonitor()
    private let google: Google.Door
    private let presets: Presets?
    private let delay: Double, pause: Double
    private var timer: Task<Void, Never>?
    private var quiet = false   // a save that came from Drive must not start another sync
    private static let key = "milo.google", who = "milo.account"
    private(set) var connected = false
    /// Saved in the account, even while the sign-in has run out.
    private func countDrive() { library.inDrive = connected || account != nil ? Set(links.keys) : [] }
    /// The project open in the editor; pulling over it would fight the user's edits.
    var editing: UUID?

    init(_ library: Library, client: DriveClient? = nil, linksKey: String = "drive.links", google: Google.Door? = nil, presets: Presets? = nil, delay: Double = 8, pause: Double = 1) {
        let google = google ?? .real
        self.google = google
        self.presets = presets
        self.delay = delay
        self.pause = pause
        self.library = library
        self.linksKey = linksKey
        skipped = google.keeps && UserDefaults.standard.bool(forKey: "welcome.skipped")
        account = google.keeps && client == nil ? Keychain.load(Self.who) : nil
        links = UserDefaults.standard.data(forKey: linksKey).flatMap { try? JSONDecoder().decode([UUID: Link].self, from: $0) } ?? [:]
        trash = UserDefaults.standard.stringArray(forKey: "drive.trash") ?? []
        if let client { use(client) }
        else if account != nil {
            if let token: DriveToken = Keychain.load(Self.key) { use(DriveClient(clientID: google.clientID, token: token, session: google.session) { Keychain.save(Self.key, $0) }) }
            else { state = .failed(DriveError.signedOut.localizedDescription) }
        }
        countDrive()
        library.onSave = { [weak self] in self?.saveSoon() }
        presets?.onChange = { [weak self] in self?.saveSoon() }
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in if online, self?.state == .offline { await self?.sync() } }
        }
        monitor.start(queue: .global(qos: .utility))
    }

    private func use(_ c: DriveClient) {
        client = c
        connected = true
        state = .idle
        countDrive()
    }

    // MARK: Signing in

    /// First start, or after signing out: ask before anything else.
    var welcome: Bool { google.ready && account == nil && !skipped }
    func skip() { skipped = true; state = .off }

    @discardableResult
    func signIn() async -> Bool {
        do { try await enter() }
        catch DriveError.cancelled { return false }
        catch { state = .failed(error.localizedDescription); return false }
        Task { await sync() }   // projects arrive while the person can already look around
        return true
    }

    private func enter() async throws {
        guard google.ready else { throw DriveError.badClient }
        let id = google.clientID, scheme = id.split(separator: ".").reversed().joined(separator: "."), redirect = scheme + ":/oauth"
        let verifier = Google.random(), check = Google.random(), nonce = Google.random()
        var url = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        var ask = ["client_id": id, "redirect_uri": redirect, "response_type": "code", "scope": "openid email profile " + Google.drive,
                   "code_challenge": Data(SHA256.hash(data: Data(verifier.utf8))).urlSafe, "code_challenge_method": "S256", "state": check, "nonce": Google.hash(nonce)]
        if let account { ask["login_hint"] = account.email } else { ask["prompt"] = "select_account" }
        url.queryItems = ask.map { URLQueryItem(name: $0, value: $1) }
        let reply = try await google.open(url.url!, scheme)
        let items = URLComponents(url: reply, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func item(_ n: String) -> String? { items.first { $0.name == n }?.value }
        guard item("state") == check, let code = item("code") else { throw DriveError.cancelled }
        let keeps = google.keeps
        let c = DriveClient(clientID: id, token: nil, session: google.session, pause: pause) { if keeps { Keychain.save(Self.key, $0) } }
        let who = try await c.exchange(code: code, verifier: verifier, redirect: redirect, nonce: nonce, only: account)
        account = who
        if keeps { Keychain.save(Self.who, who) }
        skipped = false
        use(c)
    }

    /// Proof of who is signed in, asking first if nobody is.
    func identity() async throws -> Google.Identity {
        if client == nil { try await enter(); Task { await sync() } }
        guard let client else { throw DriveError.notConnected }
        return try await client.identity()
    }

    /// Projects whose latest version is not in the account yet.
    var waiting: Int { library.projects.filter { p in links[p.id].map { p.updated > $0.synced } ?? true }.count }

    /// Saves everything first, then takes this account's projects off the device. False, with nothing changed, if saving did not work.
    /// `anyway` signs out regardless and leaves every project here.
    func signOut(anyway: Bool = false) async -> Bool {
        if !anyway {
            await settle()
            guard client != nil, state == .idle, waiting == 0 else { return false }
            for p in library.projects where links[p.id] != nil { library.delete(p.id) }
            presets?.clear()
            library.cleanUp(keeping: presets?.fonts ?? [])
        }
        disconnect()
        account = nil
        skipped = false
        if google.keeps { Keychain.save(Self.who, nil as Google.Account?) }
        return true
    }

    /// Syncs, and waits for a sync that was already running.
    func settle() async {
        await sync()
        while case .syncing = state { try? await Task.sleep(for: .milliseconds(100)) }
    }

    /// Keeps the app alive a little longer when it is left with work still to save.
    func finishInBackground() {
        guard connected, waiting > 0 || state != .idle else { return }
        var job = UIBackgroundTaskIdentifier.invalid
        func end() { UIApplication.shared.endBackgroundTask(job); job = .invalid }
        job = UIApplication.shared.beginBackgroundTask { end() }
        Task { await settle(); end() }
    }

    /// Soon after a change, and at most this often while someone keeps editing.
    private func saveSoon() {
        guard connected, !quiet, timer == nil else { return }
        timer = Task { [weak self, delay] in
            try? await Task.sleep(for: .seconds(delay))
            self?.timer = nil
            await self?.sync()
        }
    }
    private func keep(_ p: Project) throws { quiet = true; defer { quiet = false }; try library.save(p) }

    /// Leaves every file where it is, on both sides.
    func disconnect() {
        if google.keeps { Keychain.save(Self.key, nil as DriveToken?) }
        timer?.cancel()
        timer = nil
        if let client { Task { await client.close() } }
        client = nil
        connected = false
        state = .off
        links = [:]
        trash = []
    }

    func delete(_ project: Project) {
        if let link = links.removeValue(forKey: project.id) { trash.append(link.file) }
        library.delete(project.id)
        Task { await sync() }
    }

    nonisolated static func decide(local: Date?, remote: String?, link: Link?) -> Step {
        switch (local, remote, link) {
        case (nil, nil, _): return .nothing
        case (nil, _?, _): return .pull
        case (_?, nil, _): return .push
        case (_?, _?, nil): return .conflict
        case (let l?, let r?, let k?):
            let edited = l > k.synced, moved = r != k.md5
            return edited ? (moved ? .conflict : .push) : (moved ? .pull : .nothing)
        }
    }

    func sync() async {
        guard let client else { return }
        if case .syncing = state { again = true; return }
        state = .syncing("Checking Drive")
        do {
            repeat { again = false; try await pass(client) } while again
            guard self.client === client else { return }   // disconnected meanwhile
            state = .idle
            lastSync = Date()
            quiet = true   // or a project that still does not fit would start the next sync, forever
            library.retryUnsaved()
            quiet = false
        } catch where self.client !== client {   // disconnected meanwhile
        } catch DriveError.offline { state = .offline
        } catch DriveError.signedOut {
            self.client = nil
            connected = false
            state = .failed(DriveError.signedOut.localizedDescription)
        } catch { state = .failed(error.localizedDescription) }
    }

    private func pass(_ client: DriveClient) async throws {
        for id in trash { try await client.trash(id); trash.removeAll { $0 == id } }
        let files = try await client.list(), folder = try await client.folder(files)
        var media = Set(files.filter { $0.appProperties?["kind"] == "media" }.map(\.name))
        let mediaIDs = Dictionary(files.filter { $0.appProperties?["kind"] == "media" }.map { ($0.name, $0.id) }) { a, _ in a }
        let remote = Dictionary(files.compactMap { f in f.appProperties?["project"].flatMap(UUID.init(uuidString:)).map { ($0, f) } }) { a, _ in a }

        /// Sends the fonts Drive does not have yet and gets the ones missing here.
        var fonts = Dictionary(files.filter { $0.appProperties?["kind"] == "font" }.map { ($0.name, $0.id) }) { a, _ in a }
        func share(fontsOf layers: [Layer], and more: [String] = []) async throws {
            for name in Set(layers.filter { $0.kind == .text }.map(\.font) + more) {
                guard let url = Typeface.file(name) else { continue }
                let id = fonts[url.lastPathComponent]
                if FileManager.default.fileExists(atPath: url.path) {
                    if id == nil { fonts[url.lastPathComponent] = try await client.put(url, name: url.lastPathComponent, type: "application/octet-stream", properties: ["kind": "font"], folder: folder, replacing: nil).id }
                } else if let id { _ = Typeface.install(try await client.download(id)) }
            }
        }

        func push(_ p: Project, over file: DriveClient.File?, copy: Bool = false) async throws {
            state = .syncing("Saving \(p.name)")
            // Media first: a project never appears in Drive before the clips it needs.
            for name in Set(p.layers.compactMap(\.media)) where !media.contains(name) && FileManager.default.fileExists(atPath: Files.media(name).path) {
                _ = try await client.put(Files.media(name), name: name, type: "application/octet-stream", properties: ["kind": "media"], folder: folder, replacing: nil)
                media.insert(name)
            }
            try await share(fontsOf: p.layers)
            // Someone else may have saved while the clips were uploading.
            if let file, try await client.checksum(file.id) != file.md5Checksum { again = true; return }
            let temp = URL.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: temp) }
            try JSONEncoder().encode(p).write(to: temp)
            let saved = try await client.put(temp, name: p.name + ".milo", type: "application/json", properties: ["kind": "project", "project": p.id.uuidString], folder: folder, replacing: file?.id)
            // Deleted here while it was on its way: it must not come back.
            guard copy || library.projects.contains(where: { $0.id == p.id }) else { trash.append(saved.id); again = true; return }
            links[p.id] = Link(file: saved.id, md5: saved.md5Checksum ?? "", synced: p.updated)
        }
        func fetch(_ f: DriveClient.File) async throws -> Project {
            state = .syncing("Getting \(f.name)")
            let p = try Project.read(try await client.download(f.id))
            for name in Set(p.layers.compactMap(\.media)) where !FileManager.default.fileExists(atPath: Files.media(name).path) {
                // File names come from the document, so refuse anything that could leave the media folder.
                guard name == (name as NSString).lastPathComponent, !name.hasPrefix("."), let id = mediaIDs[name] else { continue }
                try await client.download(id, to: Files.media(name))
            }
            try await share(fontsOf: p.layers)
            return p
        }

        // One project that cannot be read must not stop the others from being saved.
        var trouble: Error?
        func each(_ f: () async throws -> Void) async throws {
            do { try await f() }
            catch let e as DriveError { if case .server = e { trouble = e } else { throw e } }
            catch let e as CancellationError { throw e }
            catch { trouble = error }
        }
        try await each { try await self.pass(presets: client, files, folder) }
        try await each { try await share(fontsOf: self.library.projects.flatMap(\.layers), and: self.presets?.fonts ?? []) }   // also for projects that were saved without them, and fonts no title uses yet

        for id in Set(library.projects.map(\.id)).union(remote.keys) { try await each {
            let local = library.projects.first { $0.id == id }, file = remote[id]
            if let file, trash.contains(file.id) { again = true; return }   // deleted since the list was made
            switch Self.decide(local: local?.updated, remote: file.map { $0.md5Checksum ?? "" }, link: links[id]) {
            case .nothing: break
            case .push: try await push(local!, over: file)
            case .pull:
                guard id != editing else { return }
                let p = try await fetch(file!)
                // Opened, changed or deleted here while it was coming down.
                guard id != editing, !trash.contains(file!.id), library.projects.first(where: { $0.id == id })?.updated == local?.updated else { again = true; return }
                links[id] = Link(file: file!.id, md5: file!.md5Checksum ?? "", synced: p.updated)
                try keep(p)
            case .conflict:
                // Both sides changed. Keep both: Drive's version becomes a separate copy.
                var theirs = try await fetch(file!)
                if let local, local.layers != theirs.layers || local.beats != theirs.beats {
                    theirs.id = UUID()
                    theirs.name += " (from Drive)"
                    try await push(theirs, over: nil, copy: true)
                    try keep(theirs)
                }
                try await push(local!, over: file)
            }
        } }
        if let trouble { throw trouble }
    }

    /// Saved looks, curves, workspaces and favorite effects travel as one small file.
    private func pass(presets client: DriveClient, _ files: [DriveClient.File], _ folder: String) async throws {
        guard let presets else { return }
        let file = files.first { $0.appProperties?["kind"] == "presets" }, stamp = file?.appProperties?["stamp"]
        if let file, let stamp, stamp != presets.stamp { presets.take(try JSONDecoder().decode(Presets.Kept.self, from: try await client.download(file.id)), stamp) }
        guard presets.dirty else { return }
        let kept = presets.kept, new = UUID().uuidString, temp = URL.temporaryDirectory.appending(path: new)
        defer { try? FileManager.default.removeItem(at: temp) }
        try JSONEncoder().encode(kept).write(to: temp)
        _ = try await client.put(temp, name: "Saved looks and curves", type: "application/json", properties: ["kind": "presets", "stamp": new], folder: folder, replacing: file?.id)
        presets.sent(kept, new)
    }
}
