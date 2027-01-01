import XCTest
@testable import MiloMotion

@MainActor final class DriveTests: XCTestCase {
    override func setUp() async throws { FakeDrive.reset(); for k in ["drive.trash", "t.links", "t.phone"] { UserDefaults.standard.removeObject(forKey: k) } }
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

    private func door(_ lib: Library, _ key: String = "t.phone", presets: Presets? = nil, delay: Double = 99) -> DriveSync { DriveSync(lib, linksKey: key, google: FakeDrive.door, presets: presets, delay: delay, pause: 0.01) }
    private func until(_ what: String, _ f: () -> Bool) async throws {
        for _ in 0..<500 where !f() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(f(), what)
    }

    func testDeletingTheAppLosesNothing() async throws {
        let clip = try temp().appending(path: "c.mov"), bytes = Data("pretend clip".utf8); try bytes.write(to: clip)
        let name = try Files.importMedia(clip); defer { try? FileManager.default.removeItem(at: Files.media(name)) }
        let disk = UserDefaults(suiteName: "t.presets")!; disk.removePersistentDomain(forName: "t.presets")
        let looks = Presets(disk); looks.looks = [Look(name: "Mine")]; looks.favorites = ["Shake"]
        let phone = try library(), s = door(phone, presets: looks, delay: 0.05)
        XCTAssertTrue(s.welcome)
        let entered = await s.signIn(); XCTAssertTrue(entered); XCTAssertFalse(s.welcome); XCTAssertEqual(s.account?.email, "ada@example.com")
        await s.settle()
        // Nobody presses anything: making and changing a project is enough.
        var p = Project(), l = Layer(name: "v", kind: .video); l.media = name; p.layers = [l]; p.name = "Trip"
        try phone.create(p)
        try await until("a new project saves by itself") { self.stored.count == 1 && s.waiting == 0 }
        p.beats = [1, 2]; p.updated = Date().addingTimeInterval(1); try phone.save(p)
        try await until("so does a change") { (try? Project.read(self.stored[0].data))?.beats == [1, 2] }
        await s.settle()

        // The app is deleted: no projects, clips, looks or settings left.
        try FileManager.default.removeItem(at: Files.media(name)); UserDefaults.standard.removeObject(forKey: "t.phone"); disk.removePersistentDomain(forName: "t.presets")
        let fresh = try library(), again = Presets(disk), t = door(fresh, presets: again)
        XCTAssertTrue(t.welcome); XCTAssertTrue(fresh.projects.isEmpty); XCTAssertTrue(again.looks.isEmpty)
        await t.signIn(); await t.settle()
        XCTAssertEqual(t.state, .idle); XCTAssertEqual(fresh.projects.map(\.name), ["Trip"]); XCTAssertEqual(fresh.projects.first?.beats, [1, 2])
        XCTAssertEqual(try Data(contentsOf: Files.media(name)), bytes)
        XCTAssertEqual(again.looks.map(\.name), ["Mine"]); XCTAssertEqual(again.favorites, ["Shake"]); XCTAssertFalse(again.dirty)
    }

    func testSigningOutSavesFirstAndTakesTheProjectsAway() async throws {
        let lib = try library(), s = door(lib)
        await s.signIn(); await s.settle()
        try lib.create(Project())
        FakeDrive.offline = true
        let refused = await s.signOut(); XCTAssertFalse(refused); XCTAssertEqual(lib.projects.count, 1, "nothing may leave before it is saved"); XCTAssertNotNil(s.account)
        FakeDrive.offline = false
        let left = await s.signOut(); XCTAssertTrue(left); XCTAssertTrue(lib.projects.isEmpty); XCTAssertEqual(stored.count, 1); XCTAssertNil(s.account); XCTAssertTrue(s.welcome)
        await s.signIn(); await s.settle()
        XCTAssertEqual(lib.projects.count, 1, "and they come back")
    }

    func testFontsAreSavedWithProjectsAndComeBack() async throws {
        for bad in ["", "../x", "a/b", ".hidden", "a b"] { XCTAssertNil(Typeface.file(bad), bad) }
        let bytes = try strangeFont("Crchivo"), font = try XCTUnwrap(Typeface.install(bytes)), file = try XCTUnwrap(Typeface.file(font))
        func saved() -> [FakeDrive.Item] { FakeDrive.items.values.filter { $0.props["kind"] == "font" } }
        let lib = try library(), s = door(lib)
        await s.signIn(); await s.settle()
        var p = Project(), l = Layer(name: "Title", kind: .text); l.font = font; p.layers = [l, Layer(name: "Plain", kind: .text)]
        try lib.create(p); await s.settle()
        XCTAssertEqual(saved().map(\.data), [bytes], "only the font that is not on every phone")

        let left = await s.signOut(); XCTAssertTrue(left)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        await s.signIn(); await s.settle()
        XCTAssertEqual(lib.projects.count, 1); XCTAssertEqual(try Data(contentsOf: file), bytes, "kept for the next start")
        XCTAssertEqual(UIFont(name: font, size: 12)?.fontName, font)

        // A project that was saved before fonts were: nothing in it changed, but its font still goes along, once.
        for i in saved() { FakeDrive.items[i.id] = nil }
        await s.sync(); await s.sync()
        XCTAssertEqual(saved().map(\.data), [bytes]); XCTAssertEqual(stored.count, 1); XCTAssertEqual(s.state, .idle)
    }

    func testAnotherAccountCannotTakeOverADevice() async throws {
        let lib = try library(), s = door(lib)
        await s.signIn(); await s.settle(); try lib.create(Project()); await s.sync()
        FakeDrive.refuseRefresh = true; FakeDrive.valid = "other"; await s.sync()
        XCTAssertFalse(s.connected); XCTAssertEqual(lib.used, 0, "a sign-in that ran out must not fill the built-in storage")
        FakeDrive.refuseRefresh = false; FakeDrive.who = "eve@example.com"
        let eve = await s.signIn(); XCTAssertFalse(eve); XCTAssertFalse(s.connected); XCTAssertEqual(s.account?.email, "ada@example.com")
        FakeDrive.who = "ada@example.com"
        let ada = await s.signIn(); XCTAssertTrue(ada); await s.settle(); XCTAssertEqual(s.state, .idle); XCTAssertEqual(lib.projects.count, 1)
    }

    func testUntrustworthyAnswersFromGoogleAreRefused() async throws {
        for (what, twist) in [("another app", { $0["aud"] = "other" }), ("an old answer", { $0["nonce"] = "replayed" }), ("another issuer", { $0["iss"] = "https://evil.example" })] as [(String, (inout [String: Any]) -> Void)] {
            FakeDrive.twist = twist
            let s = door(try library()), ok = await s.signIn()
            XCTAssertFalse(ok, what); XCTAssertNil(s.account, what); XCTAssertEqual(s.state, .failed(DriveError.badReply.localizedDescription), what)
        }
        FakeDrive.reset(); FakeDrive.granted = "openid"
        let s = door(try library()), ok = await s.signIn()
        XCTAssertFalse(ok); XCTAssertEqual(s.state, .failed(DriveError.noPermission.localizedDescription))
    }

    func testDeletingWhileItUploadsStaysDeleted() async throws {
        let lib = try library(), p = Project(); try lib.create(p)
        let s = sync(lib)
        FakeDrive.during = { what in
            guard what == "PUT upload.test" else { return }
            FakeDrive.during = nil
            DispatchQueue.main.sync { MainActor.assumeIsolated { s.delete(p) } }
        }
        await s.settle(); await s.settle()
        XCTAssertTrue(lib.projects.isEmpty); XCTAssertTrue(stored.isEmpty, "neither here nor in Drive"); XCTAssertEqual(s.state, .idle)
    }

    func testEditingWhileANewerVersionArrivesKeepsBoth() async throws {
        let lib = try library(); var p = Project(); try lib.create(p)
        let s = sync(lib); await s.settle()
        var theirs = p; theirs.beats = [2]; theirs.updated = Date().addingTimeInterval(9); FakeDrive.items[stored[0].id]!.data = try JSONEncoder().encode(theirs)
        p.beats = [1]; p.updated = Date().addingTimeInterval(5); let mine = p
        FakeDrive.during = { what in
            guard what.hasSuffix(" media") else { return }
            FakeDrive.during = nil
            DispatchQueue.main.sync { MainActor.assumeIsolated { try! lib.save(mine) } }
        }
        await s.settle()
        XCTAssertEqual(Set(lib.projects.map(\.beats)), [[1], [2]])
    }

    func testOneBrokenFileDoesNotStopTheOthers() async throws {
        FakeDrive.items["bad"] = .init(id: "bad", name: "bad.milo", props: ["milo": "1", "kind": "project", "project": UUID().uuidString], data: Data("nonsense".utf8))
        let lib = try library(); for _ in 0..<4 { try lib.create(Project()) }
        let s = sync(lib); await s.sync()
        XCTAssertEqual(stored.count, 5); XCTAssertEqual(s.waiting, 0)
        if case .failed = s.state {} else { XCTFail("the broken one is still reported") }
        XCTAssertNotNil(FakeDrive.items["bad"], "and left alone")
    }

    func testCommunityProofIsRenewedWhenItIsGone() async throws {
        let s = door(try library())
        let first = try await s.identity(); XCTAssertNotNil(first.nonce); XCTAssertEqual(Google.claims(first.token)?.nonce, first.nonce.map(Google.hash))
        let later = try await client("stale").identity(); XCTAssertNil(later.nonce); XCTAssertEqual(Google.claims(later.token)?.email, "ada@example.com")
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
