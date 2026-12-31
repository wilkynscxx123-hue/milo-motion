import AuthenticationServices
import CryptoKit
import Foundation
import Network
import Observation
import Security
import UIKit

enum DriveError: LocalizedError, Equatable {
    case notConnected, signedOut, cancelled, badClient, full, offline, server(Int, String)
    var errorDescription: String? {
        switch self {
        case .notConnected: "Google Drive is not connected."
        case .signedOut: "Google ended the sign-in. Connect again; your projects are still on this device."
        case .cancelled: "Sign-in was cancelled."
        case .badClient: "That does not look like an iOS client ID. It ends in .apps.googleusercontent.com."
        case .full: "Your Google Drive is full. Free some space there and sync again."
        case .offline: "You are offline. Changes are kept here and sync when you are back."
        case .server(let code, let text): "Google Drive answered with an error (\(code)). \(text)"
        }
    }
}

struct DriveToken: Codable, Equatable { var access: String; var refresh: String; var expires: Date }

enum Keychain {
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

    func exchange(code: String, verifier: String, redirect: String) async throws {
        set(try await grant(["grant_type": "authorization_code", "code": code, "code_verifier": verifier, "redirect_uri": redirect], keep: nil))
    }

    private func grant(_ fields: [String: String], keep refresh: String?) async throws -> DriveToken {
        var r = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var form = URLComponents()
        form.queryItems = fields.merging(["client_id": clientID]) { $1 }.map { URLQueryItem(name: $0, value: $1) }
        r.httpBody = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        let (data, response) = try await send(r)
        struct Reply: Decodable { var access_token: String?; var refresh_token: String?; var expires_in: Double?; var error: String? }
        let reply = try? JSONDecoder().decode(Reply.self, from: data)
        if reply?.error == "invalid_grant" { set(nil); throw DriveError.signedOut }
        guard response.statusCode == 200, let reply, let access = reply.access_token, let renew = reply.refresh_token ?? refresh else {
            throw DriveError.server(response.statusCode, reply?.error ?? "")
        }
        return DriveToken(access: access, refresh: renew, expires: Date().addingTimeInterval((reply.expires_in ?? 3600) - 60))
    }

    private func access(rejected: String? = nil) async throws -> String {
        guard let token else { throw DriveError.notConnected }
        if token.access != rejected, token.expires > Date() { return token.access }
        if renewing == nil {
            renewing = Task { try await grant(["grant_type": "refresh_token", "refresh_token": token.refresh], keep: token.refresh) }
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

/// Keeps projects on this device and in the user's Drive the same.
@MainActor @Observable
final class DriveSync {
    struct Link: Codable, Equatable { var file: String; var md5: String; var synced: Date }
    enum Step: Equatable { case nothing, push, pull, conflict }
    enum State: Equatable { case off, idle, syncing(String), offline, failed(String) }

    private(set) var state = State.off
    private(set) var lastSync: Date?
    var clientID: String { didSet { UserDefaults.standard.set(clientID, forKey: "drive.client") } }

    private let library: Library
    private var links: [UUID: Link] { didSet { UserDefaults.standard.set(try? JSONEncoder().encode(links), forKey: linksKey); library.inDrive = connected ? Set(links.keys) : [] } }
    private var trash: [String] { didSet { UserDefaults.standard.set(trash, forKey: "drive.trash") } }
    private let linksKey: String
    private var client: DriveClient?
    private var again = false
    private let monitor = NWPathMonitor()
    private let web = WebSignIn()
    private(set) var connected = false
    /// The project open in the editor; pulling over it would fight the user's edits.
    var editing: UUID?

    init(_ library: Library, client: DriveClient? = nil, linksKey: String = "drive.links") {
        self.library = library
        self.linksKey = linksKey
        clientID = UserDefaults.standard.string(forKey: "drive.client") ?? ""
        links = UserDefaults.standard.data(forKey: linksKey).flatMap { try? JSONDecoder().decode([UUID: Link].self, from: $0) } ?? [:]
        trash = UserDefaults.standard.stringArray(forKey: "drive.trash") ?? []
        if let client { use(client) } else if !clientID.isEmpty, let token: DriveToken = Keychain.load("milo.drive") { use(DriveClient(clientID: clientID, token: token, session: .unsaved) { Keychain.save("milo.drive", $0) }) }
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
        library.inDrive = Set(links.keys)
    }

    func connect() async {
        let id = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id.hasSuffix(".apps.googleusercontent.com") else { state = .failed(DriveError.badClient.localizedDescription); return }
        clientID = id
        do {
            let scheme = id.split(separator: ".").reversed().joined(separator: "."), redirect = scheme + ":/oauth"
            let verifier = Self.random(), check = Self.random()
            var url = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
            url.queryItems = ["client_id": id, "redirect_uri": redirect, "response_type": "code", "scope": "https://www.googleapis.com/auth/drive.file",
                              "code_challenge": Data(SHA256.hash(data: Data(verifier.utf8))).urlSafe, "code_challenge_method": "S256", "state": check]
                .map { URLQueryItem(name: $0, value: $1) }
            let reply = try await web.open(url.url!, scheme: scheme)
            let items = URLComponents(url: reply, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func item(_ n: String) -> String? { items.first { $0.name == n }?.value }
            guard item("state") == check, let code = item("code") else { throw DriveError.cancelled }
            let c = DriveClient(clientID: id, token: nil, session: .unsaved) { Keychain.save("milo.drive", $0) }
            try await c.exchange(code: code, verifier: verifier, redirect: redirect)
            use(c)
            await sync()
        } catch { state = .failed(error.localizedDescription) }
    }

    /// Leaves every file where it is, on both sides.
    func disconnect() {
        Keychain.save("milo.drive", nil as DriveToken?)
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
            library.retryUnsaved()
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

        func push(_ p: Project, over file: DriveClient.File?) async throws {
            state = .syncing("Saving \(p.name)")
            // Media first: a project never appears in Drive before the clips it needs.
            for name in Set(p.layers.compactMap(\.media)) where !media.contains(name) && FileManager.default.fileExists(atPath: Files.media(name).path) {
                _ = try await client.put(Files.media(name), name: name, type: "application/octet-stream", properties: ["kind": "media"], folder: folder, replacing: nil)
                media.insert(name)
            }
            // Someone else may have saved while the clips were uploading.
            if let file, try await client.checksum(file.id) != file.md5Checksum { again = true; return }
            let temp = URL.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: temp) }
            try JSONEncoder().encode(p).write(to: temp)
            let saved = try await client.put(temp, name: p.name + ".milo", type: "application/json", properties: ["kind": "project", "project": p.id.uuidString], folder: folder, replacing: file?.id)
            links[p.id] = Link(file: saved.id, md5: saved.md5Checksum ?? "", synced: p.updated)
        }
        func fetch(_ f: DriveClient.File) async throws -> Project {
            state = .syncing("Getting \(f.name)")
            let p = try JSONDecoder().decode(Project.self, from: try await client.download(f.id))
            for name in Set(p.layers.compactMap(\.media)) where !FileManager.default.fileExists(atPath: Files.media(name).path) {
                // File names come from the document, so refuse anything that could leave the media folder.
                guard name == (name as NSString).lastPathComponent, !name.hasPrefix("."), let id = mediaIDs[name] else { continue }
                try await client.download(id, to: Files.media(name))
            }
            return p
        }

        for id in Set(library.projects.map(\.id)).union(remote.keys) {
            let local = library.projects.first { $0.id == id }, file = remote[id]
            switch Self.decide(local: local?.updated, remote: file.map { $0.md5Checksum ?? "" }, link: links[id]) {
            case .nothing: break
            case .push: try await push(local!, over: file)
            case .pull:
                guard id != editing else { continue }
                let p = try await fetch(file!)
                links[id] = Link(file: file!.id, md5: file!.md5Checksum ?? "", synced: p.updated)
                try library.save(p)
            case .conflict:
                // Both sides changed. Keep both: Drive's version becomes a separate copy.
                var theirs = try await fetch(file!)
                if let local, local.layers != theirs.layers || local.beats != theirs.beats {
                    theirs.id = UUID()
                    theirs.name += " (from Drive)"
                    try await push(theirs, over: nil)
                    try library.save(theirs)
                }
                try await push(local!, over: file)
            }
        }
    }

    private static func random() -> String {
        var b = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, 32, &b)
        return Data(b).urlSafe
    }
}

private extension Data {
    var urlSafe: String { base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "") }
}

@MainActor
private final class WebSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    func open(_ url: URL, scheme: String) async throws -> URL {
        try await withCheckedThrowingContinuation { c in
            let s = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { reply, error in
                if let reply { c.resume(returning: reply) }
                else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin { c.resume(throwing: DriveError.cancelled) }
                else { c.resume(throwing: error ?? DriveError.cancelled) }
            }
            s.presentationContextProvider = self
            session = s
            s.start()
        }
    }
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
    }
}
