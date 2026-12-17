import SwiftUI
import XCTest

@testable import Ollo

final class OlloLiquidDockTests: XCTestCase {
  func testCollapsedProgressHidesTwinBlobCompletelyInsideMinimalNotch() {
    let k = OlloLiquidDockKinematics(progress: 0)
    XCTAssertEqual(k.phase, .hidden)
    XCTAssertEqual(k.metaballOpacity, 0, accuracy: 0.0001)
    XCTAssertEqual(k.vectorCapsuleOpacity, 0, accuracy: 0.0001)
    XCTAssertEqual(k.contentOpacity, 0, accuracy: 0.0001)
    XCTAssertEqual(k.shadowOpacity, 0, accuracy: 0.0001)
    XCTAssertEqual(k.blurRadius, 0, accuracy: 0.0001)
    XCTAssertEqual(k.contentBlurRadius, 0, accuracy: 0.0001)
    XCTAssertNil(k.bridgeRect(targetWidth: 160))

    // Must fit behind even a 24 pt non-notched menu bar without peeking below y = 0.
    XCTAssertGreaterThan(k.gap, -24)
    XCTAssertLessThanOrEqual(k.gap + k.dockHeight, 0)
  }

  func testDesign2TwinBlobPeelHasContinuousFlowElasticBounceAndZeroAlphaDipHandoff() {
    let targetWidth: CGFloat = 158
    var sawPeeling = false
    var sawBridging = false
    var sawSettling = false
    var maxGap: CGFloat = 0
    var maxWidth: CGFloat = 0
    var maxPullHeight: CGFloat = 0
    var minCushionHeight: CGFloat = .greatestFiniteMagnitude
    var bridgeWidths: [CGFloat] = []

    for step in 0...200 {
      let progress = CGFloat(step) / 200.0
      let k = OlloLiquidDockKinematics(progress: progress)
      let width = k.dockWidth(targetWidth: targetWidth)

      maxGap = max(maxGap, k.gap)
      maxWidth = max(maxWidth, width)

      if let bridge = k.bridgeRect(targetWidth: targetWidth) {
        bridgeWidths.append(bridge.width)
      }

      switch k.phase {
      case .peeling:
        sawPeeling = true
        XCTAssertGreaterThanOrEqual(width, 84)
      case .bridging:
        sawBridging = true
        maxPullHeight = max(maxPullHeight, k.dockHeight)
        XCTAssertGreaterThan(k.blurRadius, 4)
      case .settling:
        sawSettling = true
        minCushionHeight = min(minCushionHeight, k.dockHeight)
      case .hidden, .settled:
        break
      }

      // Guarantee zero translucent gray dip during the metaball -> crisp vector handoff (`p >= 0.08`).
      if progress >= 0.08 {
        XCTAssertEqual(max(k.metaballOpacity, k.vectorCapsuleOpacity), 1.0, accuracy: 0.001)
      }
    }

    XCTAssertTrue(sawPeeling)
    XCTAssertTrue(sawBridging)
    XCTAssertTrue(sawSettling)
    // Elastic easeOutBack vertical overshoot + subtle horizontal bloom overshoot.
    XCTAssertGreaterThan(maxGap, OlloNotchGeometry.bottomFunctionDockSpacing)
    XCTAssertGreaterThan(maxWidth, targetWidth)
    // Area-preserving pull while bridged and cushion squish on arrival.
    XCTAssertGreaterThan(maxPullHeight, OlloNotchGeometry.bottomFunctionDockHeight)
    XCTAssertLessThan(minCushionHeight, OlloNotchGeometry.bottomFunctionDockHeight)
    // Wide bridge tapers monotonically before snapping free.
    XCTAssertGreaterThan(bridgeWidths.count, 10)
    XCTAssertGreaterThan(bridgeWidths.first ?? 0, 50)
    for idx in 1..<bridgeWidths.count {
      XCTAssertLessThanOrEqual(bridgeWidths[idx], bridgeWidths[idx - 1] + 0.001)
    }

    // Settled expanded state uses razor-sharp vector pill with metaball fully unmounted.
    let settled = OlloLiquidDockKinematics(progress: 1.0)
    XCTAssertEqual(settled.phase, .settled)
    XCTAssertEqual(settled.gap, OlloNotchGeometry.bottomFunctionDockSpacing, accuracy: 0.0001)
    XCTAssertEqual(settled.dockWidth(targetWidth: targetWidth), targetWidth, accuracy: 0.0001)
    XCTAssertEqual(settled.dockHeight, OlloNotchGeometry.bottomFunctionDockHeight, accuracy: 0.0001)
    XCTAssertEqual(settled.metaballOpacity, 0.0, accuracy: 0.0001)
    XCTAssertEqual(settled.blurRadius, 0.0, accuracy: 0.0001)
    XCTAssertEqual(settled.contentBlurRadius, 0.0, accuracy: 0.0001)
    XCTAssertEqual(settled.vectorCapsuleOpacity, 1.0, accuracy: 0.0001)
    XCTAssertEqual(settled.contentOpacity, 1.0, accuracy: 0.0001)
    XCTAssertNil(settled.bridgeRect(targetWidth: targetWidth))

    // Dock tab content smoothly unblurs while emerging before settling razor-sharp.
    let midReveal = OlloLiquidDockKinematics(progress: 0.60)
    XCTAssertGreaterThan(midReveal.contentBlurRadius, 2.5)
    XCTAssertLessThan(midReveal.contentBlurRadius, OlloLiquidDockKinematics.maxContentBlurRadius)

    // Sequential close invariant: dock retracts and absorbs first, then the main shell folds up.
    XCTAssertGreaterThan(OlloLiquidDockTiming.closeShellDelay, 0)
    XCTAssertLessThan(OlloLiquidDockTiming.closeShellDelay, OlloLiquidDockTiming.closeDuration)
  }

  func testReduceMotionDisablesMetaballAndJellyDeformation() {
    for progress in [CGFloat(0), CGFloat(0.30), CGFloat(0.65), CGFloat(1.0)] {
      let k = OlloLiquidDockKinematics(progress: progress, reduceMotion: true)
      XCTAssertEqual(k.phase, .hidden)
      XCTAssertEqual(k.metaballOpacity, 0, accuracy: 0.0001)
      XCTAssertEqual(k.blurRadius, 0, accuracy: 0.0001)
      XCTAssertEqual(k.contentBlurRadius, 0, accuracy: 0.0001)
      XCTAssertNil(k.bridgeRect(targetWidth: 160))
      XCTAssertEqual(k.dockWidth(targetWidth: 160), 160, accuracy: 0.0001)
      XCTAssertEqual(k.dockHeight, OlloNotchGeometry.bottomFunctionDockHeight, accuracy: 0.0001)
      XCTAssertEqual(k.gap, OlloNotchGeometry.bottomFunctionDockSpacing, accuracy: 0.0001)
    }
  }
}
