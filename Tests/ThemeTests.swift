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

    func testFaderDragsAreRelativeAndStayInRange() {
        XCTAssertEqual(Fader.moved(20, by: 0.1, in: -100...100), 40, accuracy: 1e-9)
        XCTAssertEqual(Fader.moved(90, by: 0.5, in: -100...100), 100)
        XCTAssertEqual(Fader.moved(500, by: -0.5, in: 0...100), 50, accuracy: 1e-9)   // a typed value beyond the slider comes back from its end
        XCTAssertEqual(Fader.moved(3, by: 0.26, in: 0...10, step: 1), 6)
    }

    @MainActor func testFloatingLightsFillTheScreenAndLeaveBeforeTheyEnd() {
        for size in [CGSize(width: 402, height: 874), CGSize(width: 874, height: 402), CGSize(width: 820, height: 1180)] {
            let sky = FloatingLights.Sky(frame: CGRect(origin: .zero, size: size))
            sky.layoutIfNeeded()
            let live = sky.cells.reduce(0) { $0 + Double($1.birthRate * $1.lifetime) }
            XCTAssertTrue((30...180).contains(live), "\(live) lights at \(size)")
            for c in sky.cells {
                XCTAssertNotNil(c.contents)
                XCTAssertGreaterThan(Double(c.lifetime) * Double(c.velocity - c.velocityRange), size.height + FloatingLights.Sky.margin * 2 - 1, "none may vanish in view")
            }
        }
    }

    func testNumbersSayOnlyWhatMatters() {
        for (v, s) in [(0, "0"), (-0.001, "0"), (100, "100"), (300, "300"), (0.25, "0.25"), (0.5, "0.5"), (12.5, "12.5"), (-7, "-7"), (10, "10"), (99.96, "100"), (1200.4, "1200")] as [(Double, String)] { XCTAssertEqual(short(v), s) }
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
        func light(_ c: Color) -> Double {
            let v = c.rgba, f = { (x: Double) in x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
            return 0.2126 * f(v.r) + 0.7152 * f(v.g) + 0.0722 * f(v.b)
        }
        func contrast(_ a: Color, _ b: Color) -> Double { let x = light(a), y = light(b); return (max(x, y) + 0.05) / (min(x, y) + 0.05) }
        for (name, text) in [("paper", Color.paper), ("accent", .accent), ("soft", .soft), ("muted", .muted), ("danger", .danger), ("sand", .sand), ("good", .good)] {
            for (on, surface) in [("ink", Color.ink), ("panel", .panel), ("raised", .raised)] { XCTAssertGreaterThan(contrast(text, surface), 4.5, "\(name) on \(on)") }
        }
        XCTAssertGreaterThan(contrast(.ink, .accent), 4.5)
        for k in [LayerKind.video, .text, .shape, .audio, .adjustment, .null, .group] { XCTAssertGreaterThan(contrast(.ink, k.tint), 4.5, "\(k)") }
    }
}
