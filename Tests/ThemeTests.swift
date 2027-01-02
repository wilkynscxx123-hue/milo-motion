import SwiftUI
import XCTest
@testable import MiloMotion

final class ThemeTests: XCTestCase {
    func testTheTypefaceIsBundledAndItsWidthAndWeightReallyChange() {
        let normal = UIFont.archivo(20, 420, width: 100)
        XCTAssertEqual(normal.familyName, "Archivo", "iOS silently falls back when a font is missing")
        func width(_ f: UIFont, _ s: String = "Timeline") -> CGFloat { (s as NSString).size(withAttributes: [.font: f]).width }
        XCTAssertGreaterThan(width(.archivo(20, 420, width: 122)), width(normal) * 1.08)
        XCTAssertLessThan(width(.archivo(20, 420, width: 80)), width(normal) * 0.95)
        XCTAssertGreaterThan(width(.archivo(20, 800, width: 100)), width(normal) * 1.02)
        XCTAssertEqual(width(normal, "1111"), width(normal, "8888"), accuracy: 0.01, "the timecode must not wobble")
    }

    func testPickersShowWhatAnImportedProjectUses() {
        XCTAssertEqual(choices([24, 30, 60], 30), [24, 30, 60]); XCTAssertEqual(choices([24, 30, 60], 50), [24, 30, 50, 60])
    }

    func testFaderDragsAreRelativeAndStayInRange() {
        XCTAssertEqual(Fader.moved(20, by: 0.1, in: -100...100), 40, accuracy: 1e-9)
        XCTAssertEqual(Fader.moved(90, by: 0.5, in: -100...100), 100)
        XCTAssertEqual(Fader.moved(500, by: -0.5, in: 0...100), 50, accuracy: 1e-9)   // a typed value beyond the slider comes back from its end
        XCTAssertEqual(Fader.moved(3, by: 0.26, in: 0...10, step: 1), 6)
    }

    @MainActor func testFloatingLightsAreThereFromTheStartAndLeaveOutOfSight() throws {
        for size in [CGSize(width: 402, height: 874), CGSize(width: 874, height: 402), CGSize(width: 820, height: 1180)] {
            let sky = FloatingLights.Sky(frame: CGRect(origin: .zero, size: size))
            sky.layoutIfNeeded()
            let lights = sky.layer.sublayers ?? []
            XCTAssertEqual(lights.count, Mote.all.count)
            for half in 0..<2 {   // spread out, not still on their way in
                let part = CGRect(x: 0, y: size.height / 2 * Double(half), width: size.width, height: size.height / 2)
                XCTAssertGreaterThan(lights.filter { part.contains($0.position) }.count, 8, "half \(half) of \(size)")
            }
            for l in lights {
                XCTAssertNotNil(l.contents)
                XCTAssertLessThan(l.bounds.height / 2, FloatingLights.Sky.margin, "must be out of sight where it starts and ends")
                let up = try XCTUnwrap(l.animation(forKey: "up") as? CABasicAnimation)
                XCTAssertGreaterThan(up.duration, 40, "drifts")
                XCTAssertEqual(up.repeatCount, .infinity)
            }
            sky.moving = false
            XCTAssertTrue((sky.layer.sublayers ?? []).allSatisfy { $0.animationKeys() == nil }, "Reduce Motion and Low Power Mode leave them standing")
        }
    }

    func testNumbersSayOnlyWhatMatters() {
        for (v, s) in [(0, "0"), (-0.001, "0"), (100, "100"), (300, "300"), (0.25, "0.25"), (0.5, "0.5"), (12.5, "12.5"), (-7, "-7"), (10, "10"), (99.96, "100"), (1200.4, "1200")] as [(Double, String)] { XCTAssertEqual(short(v), s) }
    }

    func testSideDragsStretchAlongTheirLine() {
        let p = CGPoint(x: 100, y: 100), a = CGPoint(x: 140, y: 100)
        func pull(_ x: Double, _ y: Double) -> Double { Preview.stretched(50, around: p, from: a, to: CGPoint(x: x, y: y)) }
        XCTAssertEqual(pull(180, 100), 100, accuracy: 1e-9); XCTAssertEqual(pull(180, 160), 100, accuracy: 1e-9, "going sideways changes nothing"); XCTAssertEqual(pull(60, 100), 1, "never turns inside out")
    }

    func testCornerDragsResizeAndTurn() {
        let p = CGPoint(x: 100, y: 100), a = CGPoint(x: 140, y: 100)
        func pull(_ x: Double, _ y: Double, turn: Double = 0) -> (scale: Double, turn: Double) { Preview.resized(50, turn, around: p, from: a, to: CGPoint(x: x, y: y)) }
        XCTAssertEqual(pull(180, 100).scale, 100, accuracy: 1e-9); XCTAssertEqual(pull(180, 100).turn, 0)
        XCTAssertEqual(pull(180, 102).turn, 0, "a slightly crooked pull stays straight")
        XCTAssertEqual(pull(101, 140).turn, 90, "right angles catch"); XCTAssertEqual(pull(128, 128).turn, 45, accuracy: 1e-6)
        XCTAssertEqual(pull(100, 100).scale, 1, "never flips or vanishes"); XCTAssertEqual(pull(1e6, 100).scale, 2000)
        XCTAssertEqual(pull(128, 128, turn: 20).turn, 65, accuracy: 1e-6)
    }

    /// Reading text needs 4.5 to 1.
    func testTextIsReadableOnEverySurface() {
        for style in [UIUserInterfaceStyle.dark, .light] { readable(style) }
    }
    private func readable(_ style: UIUserInterfaceStyle) {
        func light(_ c: Color) -> Double {
            let v = c.rgba(style), f = { (x: Double) in x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
            return 0.2126 * f(v.r) + 0.7152 * f(v.g) + 0.0722 * f(v.b)
        }
        func contrast(_ a: Color, _ b: Color) -> Double { let x = light(a), y = light(b); return (max(x, y) + 0.05) / (min(x, y) + 0.05) }
        for (name, text) in [("paper", Color.paper), ("accent", .accent), ("soft", .soft), ("muted", .muted), ("danger", .danger), ("sand", .sand), ("good", .good)] {
            for (on, surface) in [("ink", Color.ink), ("panel", .panel), ("raised", .raised)] { XCTAssertGreaterThan(contrast(text, surface), 4.5, "\(name) on \(on) \(style.rawValue)") }
        }
        XCTAssertGreaterThan(contrast(.ink, .accent), 4.5)
        for k in [LayerKind.video, .image, .text, .shape, .audio, .adjustment, .null, .group] { XCTAssertGreaterThan(contrast(.coal, k.tint), 4.5, "\(k)"); XCTAssertGreaterThan(contrast(.coal, k.bright), 4.5, "\(k)"); XCTAssertGreaterThan(contrast(.white, k.deep), 4.5, "\(k)") }
    }
}
