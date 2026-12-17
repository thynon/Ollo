import AppKit
import XCTest

@testable import Ollo

@MainActor
final class OlloNotchWindowTests: XCTestCase {
  func testOverlayStaysTransparentAndPassesClicksThrough() {
    let window = OlloNotchWindow(frame: CGRect(x: 650, y: 940, width: 205, height: 44))
    defer { window.close() }

    XCTAssertTrue(window.ignoresMouseEvents)
    XCTAssertFalse(window.isOpaque)
    XCTAssertEqual(window.backgroundColor, .clear)
    XCTAssertFalse(window.hasShadow)
    XCTAssertTrue(window.collectionBehavior.contains(.canJoinAllSpaces))
    XCTAssertTrue(window.collectionBehavior.contains(.fullScreenAuxiliary))
    XCTAssertEqual(window.level, .mainMenu + 3)
  }
}
