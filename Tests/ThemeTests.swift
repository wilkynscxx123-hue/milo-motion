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

    /// Reading text needs 4.5 to 1.
    func testTextIsReadableOnEverySurface() {
        func light(_ c: Color) -> Double {
            let v = c.rgba, f = { (x: Double) in x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
            return 0.2126 * f(v.r) + 0.7152 * f(v.g) + 0.0722 * f(v.b)
        }
        func contrast(_ a: Color, _ b: Color) -> Double { let x = light(a), y = light(b); return (max(x, y) + 0.05) / (min(x, y) + 0.05) }
        for (name, text) in [("paper", Color.paper), ("soft", .soft), ("muted", .muted), ("danger", .danger), ("sand", .sand), ("good", .good)] {
            for (on, surface) in [("ink", Color.ink), ("panel", .panel), ("raised", .raised)] { XCTAssertGreaterThan(contrast(text, surface), 4.5, "\(name) on \(on)") }
        }
        XCTAssertGreaterThan(contrast(.ink, .coral), 4.5)
        for k in [LayerKind.video, .text, .shape, .audio, .adjustment, .null, .group] { XCTAssertGreaterThan(contrast(.ink, k.tint), 4.5, "\(k)") }
    }
}
