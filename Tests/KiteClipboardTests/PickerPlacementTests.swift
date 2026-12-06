import CoreGraphics
import XCTest
@testable import KiteClipboard

final class PickerPlacementTests: XCTestCase {
    func testPointerFallbackAvoidsDockButKeepsAnInteriorPointer() {
        let visible = CGRect(x: 0, y: 40, width: 800, height: 600)
        let size = CGSize(width: 360, height: 380)
        let interior = PickerPlacement.fallbackFrame(pointer: CGPoint(x: 100, y: 220), visible: visible, size: size)
        XCTAssertEqual(interior.minX, 100)
        let dock = PickerPlacement.fallbackFrame(pointer: CGPoint(x: 100, y: 19), visible: visible, size: size)
        XCTAssertEqual(dock.midX, visible.midX)
        XCTAssertEqual(dock.midY, visible.midY)
    }
    func testDefaultsToBelowTheCaretAndKeepsTheLeftEdgeAligned() {
        let visible = CGRect(x: 0, y: 30, width: 900, height: 650)
        let caret = CGRect(x: 120, y: 460, width: 0, height: 20)
        let frame = PickerPlacement.frame(anchor: caret, visible: visible, size: CGSize(width: 364, height: 200))
        XCTAssertEqual(frame.minX, caret.minX)
        XCTAssertEqual(frame.maxY, caret.minY - 6)
    }

    func testPlacesAboveAtTheBottomAndClampsOnNegativeOriginDisplay() {
        let visible = CGRect(x: -800, y: 30, width: 800, height: 560)
        let caret = CGRect(x: -6, y: 60, width: 0, height: 18)
        let frame = PickerPlacement.frame(anchor: caret, visible: visible, size: CGSize(width: 364, height: 200))
        XCTAssertEqual(frame.minY, caret.maxY + 6)
        XCTAssertEqual(frame.maxX, visible.maxX - 8)
        XCTAssertTrue(visible.contains(frame))
    }

    func testCapsTheMenuToTheVisibleArea() {
        let visible = CGRect(x: 10, y: 10, width: 260, height: 220)
        let caret = CGRect(x: 250, y: 180, width: 0, height: 12)
        let frame = PickerPlacement.frame(anchor: caret, visible: visible, size: CGSize(width: 364, height: 380))
        XCTAssertEqual(frame, visible.insetBy(dx: 8, dy: 8))
    }
}
