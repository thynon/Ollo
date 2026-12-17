import SwiftUI
import XCTest

@testable import Ollo

final class OlloLottieIconTests: XCTestCase {
  func testAllBundledLottieIconsLoadAndDecode() throws {
    for icon in OlloLottieIconName.allCases {
      let animation = try XCTUnwrap(
        OlloLottieIconStore.animation(for: icon),
        "Expected bundled Lottie JSON for \(icon.rawValue)"
      )
      XCTAssertEqual(animation.w, 128, accuracy: 0.001)
      XCTAssertEqual(animation.h, 128, accuracy: 0.001)
      XCTAssertEqual(animation.fr, 60, accuracy: 0.001)
      XCTAssertEqual(animation.op, 36, accuracy: 0.001)
      XCTAssertEqual(animation.duration, 0.6, accuracy: 0.001)
      XCTAssertEqual(animation.restingFrame, 35, accuracy: 0.001)
      XCTAssertFalse(animation.layers.isEmpty)
    }
  }

  func testNotchFeaturesMapToExpectedLottieIcons() {
    XCTAssertEqual(OlloNotchFeature.home.lottieIcon, .home)
    XCTAssertNil(OlloNotchFeature.calendar.lottieIcon)
    XCTAssertEqual(OlloNotchFeature.calendar.sfSymbolName, "calendar")
    XCTAssertEqual(OlloNotchFeature.files.lottieIcon, .file)
    XCTAssertEqual(OlloNotchFeature.agent.lottieIcon, .agent)
  }

  func testSettingsGearRotationInterpolatesAcrossKeyframes() throws {
    let settings = try XCTUnwrap(OlloLottieIconStore.animation(for: .settings))
    let rootGroup = try XCTUnwrap(settings.layers.first?.shapes?.first?.it)
    let gearGroup = try XCTUnwrap(rootGroup.first(where: { $0.nm == "Gear outline" }))
    let transform = try XCTUnwrap(gearGroup.it?.first(where: { $0.ty == "tr" }))
    let rotation = try XCTUnwrap(transform.rTransform)

    XCTAssertEqual(rotation.value(at: 0), 0, accuracy: 0.001)
    XCTAssertEqual(rotation.value(at: 5), -4, accuracy: 0.001)
    XCTAssertGreaterThan(rotation.value(at: 14), 20)
    XCTAssertEqual(rotation.value(at: 35), 60, accuracy: 0.001)
  }

  func testCubicBezierEasingRespectsEndpoints() {
    XCTAssertEqual(OlloLottieEasing.cubicBezierY(forX: 0, x1: 0.22, y1: 0, x2: 0.32, y2: 1), 0, accuracy: 1e-6)
    XCTAssertEqual(OlloLottieEasing.cubicBezierY(forX: 1, x1: 0.22, y1: 0, x2: 0.32, y2: 1), 1, accuracy: 1e-6)
    let mid = OlloLottieEasing.cubicBezierY(forX: 0.5, x1: 0.22, y1: 0, x2: 0.32, y2: 1)
    XCTAssertGreaterThan(mid, 0.5)
    XCTAssertLessThan(mid, 1.0)
  }
}
