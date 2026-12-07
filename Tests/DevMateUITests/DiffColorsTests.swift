import AppKit
@testable import DevMateUI
import XCTest

final class DiffColorsTests: XCTestCase {
    private func resolve(_ color: NSColor, _ name: NSAppearance.Name) -> NSColor {
        var resolved = color
        NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.sRGB) ?? color
        }
        return resolved
    }

    private func isRed(_ color: NSColor) -> Bool {
        let hue = color.hueComponent
        return (hue < 0.04 || hue > 0.96) && color.saturationComponent > 0.4
    }

    func testRemovedColoursAreRedInBothAppearances() {
        let colours = [DiffColors.removedTextColor, DiffColors.removedFillColor, DiffColors.removedWordHighlightColor]
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            for colour in colours {
                XCTAssertTrue(isRed(resolve(colour, name)), "\(colour) is not red in \(name.rawValue)")
            }
            XCTAssertTrue(isRed(resolve(.systemRed, name)))
        }
    }

    func testRemovedTextIsDarkerThanSystemRedInLightMode() {
        let text = resolve(DiffColors.removedTextColor, .aqua)
        let base = resolve(.systemRed, .aqua)
        XCTAssertLessThan(text.brightnessComponent, base.brightnessComponent)
    }

    func testFillsAreTranslucentAndStrongerInDark() {
        let light = resolve(DiffColors.removedFillColor, .aqua).alphaComponent
        let dark = resolve(DiffColors.removedFillColor, .darkAqua).alphaComponent
        XCTAssertGreaterThan(light, 0.05)
        XCTAssertGreaterThan(dark, light)
    }
}
