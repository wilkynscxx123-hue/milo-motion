import XCTest

final class FlowTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launchArguments = ["-demo"]
        app.launch()
        let ready = app.buttons["Export"].waitForExistence(timeout: 90)
        if !ready { shot("did not open") }
        XCTAssertTrue(ready)
        sleep(2)
    }
    private func shot(_ name: String) { let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a) }
    private func layout(_ name: String) {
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
        }
    }

    func testPlayScrubSplitUndo() {
        layout("Quick Cut")
        app.buttons["Play"].tap(); sleep(1)
        XCTAssertTrue(app.buttons["Pause"].exists); shot("playing")
        let line = app.descendants(matching: .any)["timeline"].firstMatch
        line.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.9)).press(forDuration: 0.05, thenDragTo: line.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
        XCTAssertTrue(app.buttons["Play"].waitForExistence(timeout: 3), "scrubbing must leave playback stopped")
        app.buttons["Go to start"].tap()
        for _ in 0..<15 { app.buttons["Forward one frame"].tap() }
        app.descendants(matching: .any)["clip-Clip"].firstMatch.tap()
        let clips = app.descendants(matching: .any).matching(identifier: "clip-Clip"), before = clips.count
        app.buttons["Split at playhead"].tap(); sleep(1)
        XCTAssertGreaterThan(clips.count, before); shot("split")
        app.buttons["Undo"].tap(); sleep(1)
        XCTAssertEqual(clips.count, before)
        // The key button, beat marker and fit moved into the transport bar.
        app.descendants(matching: .any)["clip-Title"].firstMatch.tap()
        app.buttons["Keyframe"].tap(); XCTAssertTrue(app.buttons["Undo"].isEnabled, "the diamond must add a key")
        app.buttons["Undo"].tap(); app.buttons["Beat marker"].tap(); app.buttons["Undo"].tap()
        app.buttons["Fit timeline"].tap(); sleep(1); shot("fit")
    }

    func testPanels() {
        layout("Quick Cut")
        app.descendants(matching: .any)["clip-Title"].firstMatch.tap()
        for t in ["Move", "Effects", "Looks", "Style", "Blend", "Link", "Edit", "Add"] {
            let b = app.buttons["tool-\(t)"]
            guard b.waitForExistence(timeout: 2) else { XCTFail(t); continue }
            let bar = app.buttons["tool-Add"].frame, y = bar.midY / app.frame.height
            let strip = app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: y)), other = app.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: y))
            for _ in 0..<8 where b.frame.maxX > app.frame.width { strip.press(forDuration: 0.05, thenDragTo: other) }
            for _ in 0..<8 where t != "Add" && b.frame.minX < bar.maxX { other.press(forDuration: 0.05, thenDragTo: strip) }
            b.tap(); sleep(1); shot("panel \(t)")
        }
    }

    func testLayerToolsAddPanelAndEffectLibrary() {
        layout("Layer Stack")
        app.descendants(matching: .any)["clip-Title"].firstMatch.tap(); sleep(1); shot("layer tools")
        app.buttons["tile-Effects"].tap(); app.buttons["Add effect"].tap()
        XCTAssertTrue(app.buttons["effect-Shake"].waitForExistence(timeout: 5)); sleep(3); shot("effect library")
        for id in ["effect-Shake", "effect-Vignette", "effect-Wave", "Recent", "Close"] { print("FLOW hittable \(id): \(app.buttons[id].isHittable)") }
        // a real touch at the tile's middle, which is what a finger does
        app.buttons["effect-Shake"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        for _ in 0..<15 where app.buttons["effect-Shake"].exists { sleep(1) }
        XCTAssertFalse(app.buttons["effect-Shake"].exists, "choosing an effect closes the library")
        XCTAssertTrue(app.buttons["Undo"].isEnabled)
        app.buttons["Add layer"].tap(); sleep(1); shot("add media")
        app.buttons["Shapes"].firstMatch.tap(); sleep(1); shot("add shapes"); app.buttons["Hexagon"].tap(); sleep(1)
        XCTAssertTrue(app.descendants(matching: .any)["clip-Hexagon"].firstMatch.exists)
    }

    func testCutoutScreen() {
        layout("Quick Cut")
        app.descendants(matching: .any)["clip-Clip"].firstMatch.tap()
        app.buttons["tool-Edit"].tap(); app.buttons["Cutout"].tap()
        XCTAssertTrue(app.buttons["render"].waitForExistence(timeout: 5)); sleep(1)
        shot("cutout before"); app.buttons["render"].tap(); sleep(6); shot("cutout after")
        app.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["Export"].waitForExistence(timeout: 5))
    }

    func testExport() {
        app.buttons["Export"].tap(); shot("export options")
        app.buttons["export start"].tap()
        let done = app.descendants(matching: .any)["export done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 120)); shot("export done")
    }

    func testHomeNewProjectAndStorage() {
        app.buttons["Close project"].tap()
        XCTAssertTrue(app.buttons["New project"].waitForExistence(timeout: 5)); sleep(5); shot("home")
        XCTAssertTrue(app.buttons["project-Demo"].exists, "a closed project must be in the list")
        app.buttons["project-Demo"].tap(); XCTAssertTrue(app.descendants(matching: .any)["clip-Title"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["Close project"].tap(); XCTAssertTrue(app.buttons["New project"].waitForExistence(timeout: 5))
        app.buttons["Storage"].tap(); sleep(1); shot("storage"); app.swipeDown(velocity: .fast); sleep(1)
        app.buttons["New project"].tap(); sleep(1); shot("new project")
        app.buttons["Create"].tap()
        XCTAssertTrue(app.buttons["Export"].waitForExistence(timeout: 5)); shot("empty editor")
    }
}
