import XCTest

final class FlowTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launchArguments = ["-demo"]
        app.launchEnvironment["GOOGLE"] = name.contains("Moderator") ? "mia@example.com" : "ada@example.com"
        if name.contains("LayerTools") { app.launchEnvironment["STALL"] = "1" }   // the phone is busy just when a new title wants the keyboard
        if name.contains("Welcome") {
            app.launchArguments.append("-welcome"); app.launch()
            XCTAssertTrue(app.buttons["google"].waitForExistence(timeout: 60)); sleep(1); shot("welcome")
            app.buttons["google"].tap()
        } else { app.launch() }
        let began = Date(), ready = app.buttons["Export"].waitForExistence(timeout: 240)   // a cold test machine once needed more than 90 s
        print("FLOW opened \(ready) after \(Int(Date().timeIntervalSince(began))) s")
        if !ready { shot("did not open") }
        XCTAssertTrue(ready)
        sleep(2)
    }
    override func tearDown() { XCUIDevice.shared.orientation = .portrait }
    private func shot(_ name: String) {
        // The whole screen, redrawn upright: the app's own screenshot comes out cropped when the phone is on its side.
        let raw = XCUIScreen.main.screenshot().image, format = UIGraphicsImageRendererFormat()
        format.scale = raw.scale
        let a = XCTAttachment(image: UIGraphicsImageRenderer(size: raw.size, format: format).image { _ in raw.draw(at: .zero) })
        a.name = name; a.lifetime = .keepAlways; add(a)
    }
    /// Looks at the pixels: the demo's background must be on screen, not black.
    private func pictureShows(tries: Int = 12, down: CGFloat = 0.2) -> Bool {
        let picture = app.descendants(matching: .any)["preview"].firstMatch
        for n in 1...tries {
            let f = picture.frame, format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let raw = XCUIScreen.main.screenshot().image
            let dot = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1), format: format).image { _ in raw.draw(at: CGPoint(x: -f.midX, y: -(f.minY + f.height * down))) }
            var px = [UInt8](repeating: 0, count: 4)
            let c = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            if let cg = dot.cgImage { c?.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1)) }
            print("FLOW picture \(px[0]) \(px[1]) \(px[2]) in \(f)")
            if Int(px[0]) + Int(px[1]) + Int(px[2]) > 120 { return true }
            if n < tries { sleep(1) }
        }
        return false
    }
    /// The app's log has "close tapped" when it got the tap, so a lost one can be told from a broken button.
    private func closeProject() {
        app.buttons["Close project"].tap()
        if !app.buttons["New project"].waitForExistence(timeout: 5), app.buttons["Close project"].exists { print("FLOW a tap was lost"); app.buttons["Close project"].tap() }
    }
    /// Opens the editor from home. The app's log has "open asked" when it got the tap.
    private func openEditor(_ button: String) {
        app.buttons[button].tap()
        if !app.buttons["Export"].waitForExistence(timeout: 8), app.buttons[button].exists { print("FLOW a tap was lost"); app.buttons[button].tap() }
        XCTAssertTrue(app.buttons["Export"].waitForExistence(timeout: 8))
    }
    private func layout(_ name: String) {
        if app.buttons["Close panel"].exists { app.buttons["Close panel"].tap(); sleep(1) }
        if app.buttons["Back to layers"].exists { app.buttons["Back to layers"].tap(); sleep(1) }   // Layer Stack shows the selected layer's bar instead
        app.buttons["Workspace"].tap()
        let b = app.buttons["layout-\(name)"]
        XCTAssertTrue(b.waitForExistence(timeout: 5)); b.tap()
        app.swipeDown(velocity: .fast)
        if b.waitForExistence(timeout: 1) { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap() }
        XCTAssertTrue(app.buttons["Export"].waitForExistence(timeout: 5))
        sleep(1)
    }

    func testEveryWorkspaceShowsTheSameProject() {
        for name in ["Quick Cut", "Layer Stack", "Beat Edit", "Node Lab", "Hybrid"] {
            layout(name)
            let clip = app.descendants(matching: .any)["clip-Clip"].firstMatch
            XCTAssertTrue(clip.exists, "\(name) lost a clip")
            if clip.isHittable, !clip.isSelected { clip.tap() }
            sleep(1); shot("layout \(name)")
            switch name {
            case "Quick Cut":
                XCTAssertTrue(app.buttons["tool-Split"].exists, "the bar turns to the chosen clip")
                tool("Speed"); shot("cut speed"); app.buttons["Close panel"].tap(); sleep(1)
                app.buttons["Full view"].tap(); sleep(1); shot("cut full view"); XCTAssertFalse(app.buttons["Export"].exists); app.buttons["Leave full view"].tap(); sleep(1)
                app.buttons["Mute clips"].tap(); sleep(1); XCTAssertTrue(app.buttons["Undo"].isEnabled); app.buttons["Undo"].tap(); app.buttons["Back to layers"].tap(); sleep(1); shot("cut nothing chosen")
                tool("Stickers"); shot("cut stickers"); app.buttons["Close panel"].tap(); sleep(1); app.buttons["tool-Edit"].tap(); sleep(1); XCTAssertTrue(app.buttons["tool-Split"].exists, "Edit takes the clip under the playhead")
            case "Beat Edit":
                app.descendants(matching: .any)["clip-Title"].firstMatch.tap(); sleep(1); XCTAssertTrue(app.buttons["Keyframe"].exists, "a chosen layer brings the button"); app.buttons["Curves"].tap(); sleep(1); shot("beat curve")
                app.buttons["Bounce"].tap(); sleep(1); app.buttons["Swing out"].tap(); sleep(1); shot("beat bounce"); XCTAssertTrue(app.buttons["Swing out"].isSelected)
                XCTAssertTrue(app.buttons["Undo"].isEnabled); app.buttons["Undo"].tap(); app.buttons["Close panel"].tap(); sleep(1)
                tool("Move"); shot("beat dials"); tool("Effects"); shot("beat effects"); app.buttons["Close panel"].tap(); sleep(1)
                app.buttons["Grid"].tap(); app.buttons["Beat marker"].tap(); sleep(1); shot("beat grid and marker"); app.buttons["Undo"].tap(); app.buttons["Grid"].tap()
            case "Node Lab":
                app.buttons["node-Title"].tap(); sleep(1); shot("lab properties"); tool("Move"); shot("lab transform"); app.buttons["tool-Move"].tap(); sleep(1)
                app.buttons["Node canvas"].tap(); sleep(1); shot("lab nodes"); app.buttons["Node canvas"].tap(); sleep(1)
                app.buttons["open menu"].tap(); sleep(1); shot("lab add"); XCTAssertTrue(app.buttons["Close menu"].exists); app.buttons["Close menu"].tap(); sleep(1)
                XCTAssertTrue(clip.exists, "without a chosen layer the rows are back")
            default: break
            }
        }
    }

    func testPlayScrubSplitUndo() {
        layout("Quick Cut")
        app.buttons["Play"].tap(); sleep(1)
        XCTAssertTrue(app.buttons["Pause"].exists); shot("playing")
        let line = app.descendants(matching: .any)["timeline"].firstMatch
        line.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.9)).press(forDuration: 0.05, thenDragTo: line.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
        XCTAssertTrue(app.buttons["Play"].waitForExistence(timeout: 3), "scrubbing must leave playback stopped")
        moment("Go to start")
        for _ in 0..<3 { moment("Forward one frame") }
        app.descendants(matching: .any)["clip-Clip"].firstMatch.tap()
        let clips = app.descendants(matching: .any).matching(identifier: "clip-Clip"), before = clips.count
        tool("Split")
        XCTAssertGreaterThan(clips.count, before); shot("split")
        app.buttons["Undo"].tap(); sleep(1)
        XCTAssertEqual(clips.count, before)
        // A clip that changes rows on the way must stay under the finger, and the timeline must still move afterwards.
        func scroll(_ by: CGFloat) { let from = line.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)); from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: by, dy: 0))); sleep(1) }
        scroll(-140)
        let ring = app.descendants(matching: .any)["clip-Ring"].firstMatch
        ring.tap(); sleep(1)
        let at = ring.frame.minX, hold = ring.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        hold.press(forDuration: 0.05, thenDragTo: hold.withOffset(CGVector(dx: 165, dy: 0))); sleep(1); shot("clip moved past its neighbours")
        XCTAssertGreaterThan(ring.frame.minX - at, 130, "the clip follows the finger")
        let put = ring.frame.minX
        scroll(60)
        XCTAssertGreaterThan(ring.frame.minX - put, 40, "the timeline still moves")
        app.buttons["Undo"].tap(); sleep(1)
        app.descendants(matching: .any)["clip-Title"].firstMatch.tap()
        app.buttons["Keyframe"].tap(); XCTAssertTrue(app.buttons["Undo"].isEnabled, "the diamond must add a key")
        app.buttons["Undo"].tap(); moment("Beat marker"); app.buttons["Undo"].tap()
        moment("Fit timeline"); sleep(1); shot("fit")
        // The same bar as buttons, in the workspace that is mixed by hand.
        layout("Hybrid")
        for b in ["Forward one frame", "Back one frame", "Beat marker", "Undo", "Fit timeline", "Go to start"] { XCTAssertTrue(app.buttons[b].isHittable, b); app.buttons[b].tap() }
    }
    /// Quick Cut keeps these behind the clock.
    private func moment(_ name: String) {
        app.buttons["Timeline options"].tap()
        let b = app.buttons[name].firstMatch
        XCTAssertTrue(b.waitForExistence(timeout: 3), name); b.tap(); usleep(600_000)
    }

    func testPanels() {
        layout("Quick Cut")
        app.descendants(matching: .any)["clip-Title"].firstMatch.tap()
        for t in ["Move", "Effects", "Looks", "Style", "Color", "Border and shadow", "Blend", "Link", "Edit"] {
            tool(t); shot("panel \(t)")
        }
        let clips = app.descendants(matching: .any).matching(identifier: "clip-Clip")
        clips.firstMatch.tap(); sleep(1); tool("Edit"); shot("panel Edit for a clip")
        for name in ["Cutout", "Extract audio", "Bring forward"] { XCTAssertTrue(app.buttons[name].exists, name) }
        let before = clips.count
        let copy = app.buttons.matching(identifier: "Duplicate").allElementsBoundByIndex.first { $0.isHittable }   // the tool bar has one too, out of sight
        XCTAssertNotNil(copy); copy?.tap()
        for _ in 0..<6 { XCTAssertTrue(pictureShows(tries: 1, down: 0.6), "an edit must not blank the preview") }
        shot("clip duplicated")
        XCTAssertGreaterThan(clips.count, before, "the copy shows in the timeline")
        app.buttons["Undo"].tap(); sleep(1)
        XCTAssertEqual(clips.count, before)
        // The font library shows the title's own words.
        app.descendants(matching: .any)["clip-Title"].firstMatch.tap(); sleep(1); tool("Style"); reach("All fonts")
        XCTAssertTrue(app.buttons["Import font"].waitForExistence(timeout: 5)); sleep(1); shot("font library")
        app.buttons["Sans"].tap(); sleep(1); shot("fonts by kind"); XCTAssertTrue(app.buttons["font-Futura"].exists); XCTAssertFalse(app.buttons["font-Georgia"].exists)
        app.buttons["font-Futura"].tap(); sleep(2); shot("font chosen")
        XCTAssertFalse(app.buttons["Import font"].exists, "choosing a font closes the library")
        reach("All fonts"); app.buttons["Recent"].tap(); sleep(1); XCTAssertTrue(app.buttons["font-Futura"].isSelected, "the title uses it now")
        app.buttons["Close"].tap(); sleep(1); app.buttons["Undo"].tap()
        // The title's effects go onto the clip.
        tool("Effects")
        XCTAssertTrue(app.buttons["Type Hue A"].exists); app.buttons["fold-Gradient Fill"].tap(); sleep(1); shot("effect folded"); XCTAssertFalse(app.buttons["Type Hue A"].exists)
        reach("Copy effects"); clips.firstMatch.tap(); sleep(1)   // the panel stays open for the next layer
        XCTAssertTrue(app.buttons["Paste to every clip"].exists); reach("Paste effects"); shot("effects pasted")
        XCTAssertTrue(app.buttons["Undo"].isEnabled)
        tool("Looks"); reach("filter-Mono"); XCTAssertTrue(app.buttons["filter-Mono"].isSelected); shot("filter chosen")
        app.buttons["filter-Mono"].tap(); sleep(1); XCTAssertFalse(app.buttons["filter-Mono"].isSelected, "a second tap takes it off")
    }
    /// Scrolls the panel until the button can be tapped.
    private func reach(_ name: String) {
        let b = app.buttons[name], panel = app.descendants(matching: .any)["panel"].firstMatch
        for _ in 0..<5 where !b.isHittable { panel.swipeUp() }
        XCTAssertTrue(b.isHittable, name); b.tap(); sleep(1)
    }
    private func tool(_ t: String) {
        let b = app.buttons["tool-\(t)"], bar = app.descendants(matching: .any)["tool bar"].firstMatch
        if !b.exists, app.buttons["Close panel"].exists { app.buttons["Close panel"].tap(); sleep(1) }   // a panel takes the bar's place
        guard b.waitForExistence(timeout: 2) else { XCTFail(t); return }
        if bar.exists, bar.frame.height < 100 {   // by hand and not with a swipe, which runs on and passes the button
            for _ in 0..<8 where b.frame.maxX > bar.frame.maxX || b.frame.minX < bar.frame.minX {
                let by = min(max(bar.frame.midX - b.frame.midX, -bar.frame.width * 0.6), bar.frame.width * 0.6), from = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).withOffset(CGVector(dx: -by / 2, dy: 0))
                from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: by, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.2)
            }
        } else if bar.exists { for _ in 0..<4 where b.frame.maxY > bar.frame.maxY { bar.swipeUp(velocity: .slow) } }
        XCTAssertTrue(b.isHittable, t); b.tap(); sleep(1)
    }
    private func turn(_ o: UIDeviceOrientation) { XCUIDevice.shared.orientation = o; sleep(2) }

    /// Runs on a phone and on a tablet.
    func testSidewaysAndTyping() {
        layout("Beat Edit"); shot("upright beat edit")
        turn(.landscapeLeft); shot("sideways beat edit"); XCTAssertTrue(pictureShows())
        XCTAssertTrue(app.buttons["Camera rig"].isHittable, "the tools must not vanish on its side")
        turn(.portrait); layout("Layer Stack"); turn(.landscapeLeft); shot("sideways layer stack")
        turn(.portrait); layout("Quick Cut")
        let title = app.descendants(matching: .any)["clip-Title"].firstMatch
        title.tap(); sleep(1)
        if !title.isSelected { print("FLOW a tap was lost"); title.tap(); sleep(1) }   // the log says whether the app or the machine stood still
        tool("Style")
        let field = app.descendants(matching: .any)["text field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3)); field.tap(); sleep(1); field.typeText("X"); sleep(1); shot("typing")
        XCTAssertTrue(field.isHittable, "the keyboard must not cover what is typed")
        XCTAssertTrue((field.value as? String ?? "").hasSuffix("X"), "typing goes on after the words")
        app.buttons["Close panel"].tap(); sleep(1); app.buttons["Undo"].tap()
        turn(.landscapeLeft); shot("sideways quick cut")
        XCTAssertTrue(pictureShows(), "turning right after an undo must not lose the picture")
        XCTAssertFalse(app.buttons["Close panel"].exists, "no button that does nothing")
        // The clip's row can be scrolled out of sight on its side, so it is chosen upright.
        turn(.portrait); XCTAssertTrue(pictureShows())
        if app.buttons["Close panel"].exists { app.buttons["Close panel"].tap(); sleep(1) }
        let clip = app.descendants(matching: .any)["clip-Clip"].firstMatch
        clip.tap(); XCTAssertTrue(clip.isSelected)
        turn(.landscapeLeft); tool("Edit"); app.buttons["Cutout"].tap()
        XCTAssertTrue(app.buttons["render"].waitForExistence(timeout: 5)); sleep(1); shot("sideways cutout")
        XCTAssertTrue(app.buttons["render"].isHittable, "Render must be in reach on its side"); app.buttons["Done"].tap()
        closeProject(); XCTAssertTrue(app.buttons["New project"].waitForExistence(timeout: 5)); sleep(4); shot("sideways home")
        app.buttons["Community"].tap(); sleep(2); shot("sideways community")
    }

    func testLayerToolsAddPanelAndEffectLibrary() {
        layout("Layer Stack")
        XCTAssertTrue(app.buttons["open menu"].exists); XCTAssertFalse(app.buttons["add-Shape"].exists, "the menu waits behind the plus"); shot("stack")
        app.buttons["open menu"].tap(); sleep(1); XCTAssertTrue(app.buttons["Hexagon"].exists); shot("stack add shape")
        for k in ["Media", "Audio", "Stickers", "Object", "Library"] { app.buttons["add-\(k)"].tap(); sleep(k == "Media" ? 4 : 1); shot("stack add \(k)") }
        app.buttons["add-Shape"].tap(); app.buttons["Close menu"].tap(); sleep(1); XCTAssertTrue(app.buttons["open menu"].exists)
        func clip(_ name: String) { app.descendants(matching: .any)["clip-\(name)"].firstMatch.tap(); sleep(1) }
        clip("Title"); XCTAssertTrue(app.buttons["tile-Effects"].exists, "a tap on a layer opens its tools"); XCTAssertFalse(app.buttons["open menu"].exists); shot("stack layer")
        app.buttons["tile-Effects"].swipeLeft(); sleep(1); shot("stack layer page 2"); app.buttons["tile-Link"].swipeRight(); sleep(1)
        app.buttons["tile-Move"].tap(); sleep(1); shot("stack move"); app.buttons["Graph"].tap(); sleep(1); shot("stack graph")
        app.buttons["All tools"].tap(); app.buttons["All tools"].tap(); sleep(1)
        app.buttons["tile-Border and shadow"].tap(); sleep(1); app.switches["switch-Outline"].switches.firstMatch.tap(); sleep(1); shot("stack border"); XCTAssertTrue(app.buttons["Undo"].isEnabled)
        app.buttons["Undo"].tap(); app.buttons["All tools"].tap(); sleep(1); app.buttons["tile-Color"].tap(); sleep(1); shot("stack color"); app.buttons["All tools"].tap(); sleep(1)
        app.buttons["Zoom the view"].tap(); app.descendants(matching: .any)["preview"].firstMatch.pinch(withScale: 1.5, velocity: 1.5); sleep(1)
        XCTAssertTrue(app.buttons["Reset view"].exists, "with the magnifier on, two fingers zoom the view"); app.buttons["Reset view"].tap(); app.buttons["Zoom the view"].tap()
        app.descendants(matching: .any)["timeline"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.25)).tap(); sleep(1)
        XCTAssertFalse(app.buttons["tile-Effects"].exists, "a tap beside the clips closes the tools"); XCTAssertTrue(app.buttons["open menu"].exists)
        app.buttons["eye-Ring"].tap(); sleep(1); XCTAssertEqual(app.buttons["eye-Ring"].label, "Show Ring"); app.buttons["Undo"].tap()
        clip("Clip"); XCTAssertTrue(app.buttons["tile-AI cutout"].exists); shot("stack clip"); app.buttons["Back to layers"].tap(); sleep(1); clip("Title")
        app.buttons["tile-Effects"].tap(); app.buttons["Add effect"].tap()
        XCTAssertTrue(app.buttons["effect-Shake"].waitForExistence(timeout: 5)); sleep(3); shot("effect library")
        for id in ["effect-Shake", "effect-Vignette", "effect-Wave", "Recent", "Close"] { print("FLOW hittable \(id): \(app.buttons[id].isHittable)") }
        // a real touch at the tile's middle, which is what a finger does
        app.buttons["effect-Shake"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        for _ in 0..<15 where app.buttons["effect-Shake"].exists { sleep(1) }
        XCTAssertFalse(app.buttons["effect-Shake"].exists, "choosing an effect closes the library")
        XCTAssertTrue(app.buttons["Undo"].isEnabled)
        app.buttons["Back to layers"].tap(); sleep(1); app.buttons["open menu"].tap(); sleep(1); app.buttons["Hexagon"].tap(); sleep(1); shot("stack shape")
        XCTAssertTrue(app.descendants(matching: .any)["clip-Hexagon"].firstMatch.exists)
        // Pull the new shape's corner away from the middle: 140 units each way on a canvas 1080 high.
        let picture = app.descendants(matching: .any)["preview"].firstMatch
        print("FLOW preview \(picture.exists) \(picture.frame)")
        if picture.exists {
            let u = picture.frame.height / 1080, mid = picture.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            mid.withOffset(CGVector(dx: 140 * u, dy: 140 * u)).press(forDuration: 0.05, thenDragTo: mid.withOffset(CGVector(dx: 330 * u, dy: 330 * u))); sleep(1); shot("resized by its corner")
            picture.pinch(withScale: 1.5, velocity: 1.5); sleep(1); shot("resized by a pinch")
            XCTAssertFalse(app.buttons["Reset view"].exists, "two fingers size the selected layer, not the view")
        }
        // A new title is ready to type, and the first words replace the ones it came with.
        app.buttons["Back to layers"].tap(); sleep(1); app.buttons["open menu"].tap(); sleep(1); app.buttons["add-Text"].tap()
        let field = app.descendants(matching: .any)["text field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5)); XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 15), "the keyboard opens by itself"); sleep(1)
        field.typeText("Hi"); sleep(1); shot("new title")
        XCTAssertEqual(field.value as? String, "Hi")
    }

    func testCutoutScreen() {
        layout("Quick Cut")
        app.descendants(matching: .any)["clip-Clip"].firstMatch.tap()
        sleep(1); tool("Edit"); app.buttons["Cutout"].tap()
        XCTAssertTrue(app.buttons["render"].waitForExistence(timeout: 5)); sleep(1)
        shot("cutout before")
        app.descendants(matching: .any)["cutout image"].firstMatch.pinch(withScale: 2.5, velocity: 2); sleep(1); shot("cutout zoomed")
        XCTAssertTrue(app.buttons["Reset view"].exists, "two fingers zoom in"); XCTAssertFalse(app.buttons["Undo stroke"].isEnabled, "and leave no paint behind")
        app.buttons["Reset view"].firstMatch.tap(); sleep(1)
        app.buttons["render"].tap(); sleep(6); shot("cutout after")
        if app.buttons["stop"].exists {
            XCUIDevice.shared.press(.home); sleep(2); app.activate()
            XCTAssertTrue(app.buttons["stop"].waitForExistence(timeout: 15), "the render carries on after coming back")
        }
        if app.buttons["stop"].exists { app.buttons["stop"].tap(); sleep(1) }
        app.buttons["Play clip"].tap()
        XCTAssertTrue(app.buttons["Pause clip"].waitForExistence(timeout: 5)); shot("cutout playing")
        // The clip is short: on a slow machine it may end before a finger could stop it.
        XCTAssertTrue(app.buttons["Play clip"].waitForExistence(timeout: 20), "the button is ready to play again")
        app.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["Export"].waitForExistence(timeout: 5))
    }

    func testExport() {
        app.buttons["Export"].tap(); XCTAssertTrue(app.buttons["export start"].waitForExistence(timeout: 8)); sleep(1); shot("export options")
        app.buttons["export start"].tap()
        let done = app.descendants(matching: .any)["export done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 120)); sleep(2); shot("export done")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '1920 × 1080'")).firstMatch.exists, "the finished size is shown")
        app.buttons["Close export"].tap()
        let stay = app.alerts.buttons["Keep open"]
        XCTAssertTrue(stay.waitForExistence(timeout: 5), "an unsaved video is not thrown away in one tap"); stay.tap(); sleep(1)
        XCTAssertTrue(done.exists)
        app.buttons["Close export"].tap(); XCTAssertTrue(app.alerts.buttons["Close"].waitForExistence(timeout: 5)); app.alerts.buttons["Close"].tap()
        sleep(2); XCTAssertFalse(done.exists)
    }

    func testWelcomeSignInSavesAndSignOut() {
        closeProject()
        XCTAssertTrue(app.buttons["Storage"].waitForExistence(timeout: 8)); app.buttons["Storage"].tap()
        let saved = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'All projects saved'")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 60), "the project saves without being asked"); shot("account")
        app.buttons["Sign out"].firstMatch.tap(); XCTAssertTrue(app.alerts.buttons["Sign out"].waitForExistence(timeout: 5)); app.alerts.buttons["Sign out"].tap()
        XCTAssertTrue(app.buttons["google"].waitForExistence(timeout: 30)); sleep(1)
        app.buttons["google"].firstMatch.tap()
        XCTAssertTrue(app.buttons["project-Demo"].waitForExistence(timeout: 60), "signing in again brings the project back"); sleep(3); shot("projects are back")
    }

    func testHomeNewProjectAndStorage() {
        closeProject()
        XCTAssertTrue(app.buttons["New project"].waitForExistence(timeout: 5)); sleep(5); shot("home")
        XCTAssertTrue(app.buttons["project-Demo"].exists, "a closed project must be in the list")
        openEditor("project-Demo"); XCTAssertTrue(app.descendants(matching: .any)["clip-Title"].firstMatch.waitForExistence(timeout: 5))
        closeProject(); XCTAssertTrue(app.buttons["New project"].waitForExistence(timeout: 5))
        app.buttons["Storage"].tap(); sleep(1); shot("storage"); app.swipeDown(velocity: .fast); sleep(1)
        openEditor("start-Vertical"); sleep(1); shot("vertical")
        closeProject(); XCTAssertTrue(app.buttons["New project"].waitForExistence(timeout: 5)); sleep(1)
        app.buttons["New project"].tap(); sleep(1); shot("new project")
        app.buttons["Create"].tap()
        XCTAssertTrue(app.buttons["Export"].waitForExistence(timeout: 5)); shot("empty editor")
    }

    func testImportAlightMotionProjectAndPreset() {
        closeProject()
        XCTAssertTrue(app.buttons["Import"].waitForExistence(timeout: 8)); sleep(1); app.buttons["Import"].tap()
        let open = app.buttons["open import"]
        XCTAssertTrue(open.waitForExistence(timeout: 15)); sleep(1); shot("import report")
        XCTAssertTrue(app.buttons["find clips"].exists, "the clip the file only names is asked for")
        open.tap()
        XCTAssertTrue(app.buttons["Export"].waitForExistence(timeout: 10)); sleep(2); shot("imported project")
        layout("Layer Stack")
        let square = app.descendants(matching: .any)["clip-Square"].firstMatch
        XCTAssertTrue(square.waitForExistence(timeout: 5)); square.tap(); sleep(1)
        app.buttons["tile-Looks"].tap()
        XCTAssertTrue(app.buttons["import preset"].waitForExistence(timeout: 5)); app.buttons["import preset"].tap()
        let save = app.buttons["save presets"]
        XCTAssertTrue(save.waitForExistence(timeout: 15)); XCTAssertFalse(open.exists, "inside a project only presets are offered")
        save.tap(); sleep(1); shot("preset saved")
        app.buttons["Done"].firstMatch.tap(); sleep(1); app.descendants(matching: .any)["panel"].firstMatch.swipeUp(); sleep(1); shot("imported presets")
    }

    private func openCommunity() {
        closeProject()
        XCTAssertTrue(app.buttons["Community"].waitForExistence(timeout: 5)); sleep(1)
        app.buttons["Community"].tap()
        XCTAssertTrue(app.buttons["enter"].waitForExistence(timeout: 10)); shot("community sign in"); app.buttons["enter"].tap()
    }
    private func fill(_ id: String, _ text: String) {
        let f = app.textFields[id]
        XCTAssertTrue(f.waitForExistence(timeout: 8)); f.tap(); f.typeText(text)
    }
    private func seen(_ text: String) -> Bool { app.staticTexts[text].firstMatch.waitForExistence(timeout: 8) }

    func testCommunityJoinPostAndReply() {
        openCommunity()
        fill("handle", "Ada Lee"); fill("display name", "Ada\n")
        app.buttons["agree"].tap(); shot("community profile setup"); app.buttons["Join"].tap()
        XCTAssertTrue(app.buttons["New post"].waitForExistence(timeout: 10)); sleep(2); shot("community feed")
        let heart = app.buttons["like-p4"].firstMatch
        heart.tap(); sleep(1); XCTAssertEqual(heart.value as? String, "3")
        app.buttons["New post"].tap()
        let box = app.descendants(matching: .any)["post text"].firstMatch
        XCTAssertTrue(box.waitForExistence(timeout: 5)); box.tap(); box.typeText("My first edit in Milo"); shot("community new post")
        app.buttons["Post"].tap(); XCTAssertTrue(seen("My first edit in Milo")); sleep(1); shot("community posted")
        app.buttons["author-nova"].firstMatch.tap(); XCTAssertTrue(app.buttons["Follow"].waitForExistence(timeout: 8)); app.buttons["Follow"].tap(); sleep(1); shot("community person")
        app.buttons["replies-p4"].firstMatch.tap(); XCTAssertTrue(app.buttons["write reply"].waitForExistence(timeout: 8)); app.buttons["write reply"].tap()
        XCTAssertTrue(box.waitForExistence(timeout: 5)); box.tap(); box.typeText("Love this"); app.buttons["Post"].tap()
        XCTAssertTrue(seen("Love this")); sleep(1); shot("community thread")
    }

    func testCommunityModerator() {
        openCommunity()
        XCTAssertTrue(app.buttons["Reports"].waitForExistence(timeout: 10)); app.buttons["Reports"].tap()
        XCTAssertTrue(app.buttons["remove-p3"].waitForExistence(timeout: 8)); shot("community reports")
        app.buttons["remove-p3"].tap(); XCTAssertTrue(seen("No reports"))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["Your profile"].waitForExistence(timeout: 5)); app.buttons["Your profile"].tap()
        XCTAssertTrue(app.buttons["Edit profile"].waitForExistence(timeout: 8)); shot("community your profile")
        app.buttons["profile menu"].tap(); app.buttons["Sign out of the community"].tap()
        XCTAssertTrue(app.buttons["enter"].waitForExistence(timeout: 8))
    }
}
