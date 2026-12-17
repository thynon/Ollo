import SwiftUI
import XCTest

@testable import Ollo

@MainActor
final class OlloDeskTimerTests: XCTestCase {
  private var suiteName: String!
  private var defaults: UserDefaults!

  override func setUp() {
    super.setUp()
    suiteName = "OlloDeskTimerTests.\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: suiteName)!
  }

  override func tearDown() {
    if let suiteName {
      defaults?.removePersistentDomain(forName: suiteName)
    }
    super.tearDown()
  }

  func testDragDeltaMapsMonotonicallyWithinBounds() {
    XCTAssertEqual(OlloDeskTimerStore.minutes(forDragDelta: -20), 1)
    XCTAssertEqual(OlloDeskTimerStore.minutes(forDragDelta: 0), 1)
    XCTAssertEqual(OlloDeskTimerStore.minutes(forDragDelta: 85), 18)
    XCTAssertEqual(
      OlloDeskTimerStore.minutes(forDragDelta: OlloDeskTimerStore.maxStretchDelta), 120)
    XCTAssertEqual(OlloDeskTimerStore.minutes(forDragDelta: 999), 120)

    var previous = 1
    for dx in stride(from: CGFloat(0), through: OlloDeskTimerStore.maxStretchDelta, by: 5) {
      let mins = OlloDeskTimerStore.minutes(forDragDelta: dx)
      XCTAssertGreaterThanOrEqual(mins, previous)
      previous = mins
    }
  }

  func testAddToggleCompleteRemoveAndPersistTimers() {
    let now = Date()
    let store = OlloDeskTimerStore(userDefaults: defaults)
    XCTAssertTrue(store.isEnabled)

    // Empty title creates compact circular countdown ring
    let compact = store.addTimer(title: "   ", kind: .reminder, minutes: 4, now: now)
    XCTAssertTrue(compact.isCompactCircle)
    XCTAssertEqual(compact.remainingMinutes(at: now), 4)
    XCTAssertEqual(compact.remainingFraction(at: now), 1.0, accuracy: 0.001)

    // Halfway through 4-minute timer
    let halfway = now.addingTimeInterval(120)
    XCTAssertEqual(compact.remainingMinutes(at: halfway), 2)
    XCTAssertEqual(compact.remainingFraction(at: halfway), 0.5, accuracy: 0.001)
    XCTAssertFalse(compact.isFinished(at: halfway))

    // Titled task creates horizontal capsule pill
    let task = store.addTimer(title: "Promo DeskMinder", kind: .task, minutes: 18, now: now)
    XCTAssertFalse(task.isCompactCircle)
    XCTAssertEqual(task.title, "Promo DeskMinder")
    XCTAssertEqual(task.formattedRemainingLabel(at: now), "18 min")

    // Reload preserves active items
    let reloaded = OlloDeskTimerStore(userDefaults: defaults)
    XCTAssertEqual(reloaded.items.count, 2)

    // Toggle completion & remove
    reloaded.toggleCompleted(id: task.id)
    XCTAssertTrue(reloaded.items.first(where: { $0.id == task.id })?.isCompleted == true)
    reloaded.removeTimer(id: compact.id)
    XCTAssertEqual(reloaded.items.count, 1)
  }

  func testStretchTracksTheGripAndAddsProgressiveResistanceOnlyBeyondTwoHours() {
    let limit = OlloDeskTimerStore.maxStretchDelta
    XCTAssertEqual(OlloTimerStretchKinematics.width(forDragDelta: -40), 0)
    for drag in stride(from: CGFloat.zero, through: limit, by: 1) {
      XCTAssertEqual(OlloTimerStretchKinematics.width(forDragDelta: drag), drag)
    }
    var previousWidth = limit
    var previousStep: CGFloat = 1
    for drag in stride(from: limit + 1, through: limit + 500, by: 1) {
      let width = OlloTimerStretchKinematics.width(forDragDelta: drag)
      XCTAssertGreaterThan(width, previousWidth)
      XCTAssertLessThan(width - previousWidth, previousStep)
      XCTAssertLessThan(width, limit + 10)
      previousStep = width - previousWidth
      previousWidth = width
    }
  }

  func testInkStartsSoftlyAndThinsProgressivelyWithoutOvershooting() {
    let limit = OlloDeskTimerStore.maxStretchDelta
    let tension = OlloTimerStretchKinematics.tension(forWidth:)
    XCTAssertEqual(tension(-10), 0)
    XCTAssertEqual(tension(0), 0)
    XCTAssertLessThan(tension(44), 0.2)
    XCTAssertTrue((0.5...0.7).contains(tension(limit / 2)))
    XCTAssertEqual(tension(limit), 1)
    XCTAssertEqual(tension(limit + 10), 1)
    for dx in stride(from: CGFloat.zero, to: limit, by: 1) {
      XCTAssertGreaterThan(tension(dx + 1), tension(dx))
    }
  }

  func testPeelStaysConnectedUntilTheNeckBreaksThenRetracts() {
    var previous: CGFloat = 36
    for step in 0...100 {
      let k = OlloTimerPeelKinematics(
        progress: CGFloat(step) / 100, pillHeight: 36, targetWidth: 148, gap: 8, reduceMotion: false
      )
      XCTAssertLessThanOrEqual(k.neckThickness, previous)
      previous = k.neckThickness
      let bridge = OlloTimerInkBridge(neck: k.neckThickness, recoil: k.recoil)
      let rect = CGRect(x: 0, y: 0, width: k.separationDistance, height: 36)
      let path = bridge.path(in: rect)
      if step > 0 {
        XCTAssertEqual(path.contains(CGPoint(x: rect.midX, y: 18)), step < 69)
      }
      if step == 73 {
        XCTAssertFalse(path.isEmpty)
        XCTAssertGreaterThan(k.separationDistance, 36)
      }
      if step == 100 {
        XCTAssertTrue(path.isEmpty)
        XCTAssertEqual(k.separationDistance, 44)
        XCTAssertEqual(k.capsuleWidth, 148)
        XCTAssertEqual(k.contentOpacity, 1)
      }
    }
  }

  func testReducedMotionUsesFinalGeometryWithoutLiquidBridge() {
    let k = OlloTimerPeelKinematics(
      progress: 0.5, pillHeight: 36, targetWidth: 148, gap: 8, reduceMotion: true
    )
    XCTAssertEqual(k.separationDistance, 44)
    XCTAssertEqual(k.capsuleWidth, 148)
    XCTAssertEqual(k.neckThickness, 0)
    XCTAssertEqual(k.recoil, 0)
    XCTAssertEqual(k.contentOpacity, 0.5)
  }

  func testStretchKeepsAFullHeightLabelAndGripAndASubstantialLiquidCenter() {
    for (base, label) in [(148.0, 123.0), (126.0, 84.0)] {
      for width: CGFloat in [0, 18, 44, 110, 220, 230] {
        let rect = CGRect(x: 11, y: 7, width: base + width, height: 36)
        let tension = OlloTimerStretchKinematics.tension(forWidth: width)
        let path = OlloElasticStretchCapsule(tension: tension, labelWidth: label).path(in: rect)
        XCTAssertEqual(path.boundingRect, rect)
        XCTAssertTrue(path.contains(CGPoint(x: rect.minX + label, y: rect.minY + 0.5)))
        XCTAssertTrue(path.contains(CGPoint(x: rect.maxX - 18, y: rect.minY + 0.5)))
        var hasWaist = false
        for x in stride(from: rect.minX + label, through: rect.maxX - 18, by: 1) {
          for sign: CGFloat in [-1, 1] {
            XCTAssertTrue(path.contains(CGPoint(x: x, y: rect.midY + sign * 10.7)))
            if width <= 44 {
              XCTAssertTrue(path.contains(CGPoint(x: x, y: rect.midY + sign * 16.5)))
            }
          }
          if !path.contains(CGPoint(x: x, y: rect.minY + 6)) { hasWaist = true }
        }
        if width >= 220 { XCTAssertTrue(hasWaist) }
      }
    }
  }

  func testQuickReversalLimitsPinchToTheAvailableSpan() {
    let ink = OlloElasticStretchCapsule(tension: 1, labelWidth: 123)
    let rect = CGRect(x: 0, y: 0, width: 154, height: 36)
    let path = ink.path(in: rect)
    XCTAssertTrue(path.contains(CGPoint(x: 128, y: 1)))
    let compact = CGRect(x: 0, y: 0, width: 100, height: 36)
    XCTAssertEqual(ink.path(in: compact), Capsule().path(in: compact))
    XCTAssertTrue(ink.path(in: .zero).isEmpty)
  }

  func testDockTouchesTheBezelAndPeelsAwayOnEveryEdge() {
    for edge in [OlloDeskTimerDockEdge.left, .right, .bottom] {
      for clearance: CGFloat in [edge.isSide ? -12 : 0, 6, 15] {
        let contact = OlloTimerDockContact(edge: edge, clearance: clearance)
        let rect = CGRect(origin: CGPoint(x: 25, y: 10), size: contact.size)
        let path = OlloSideBlobEdgeShape(contact: contact).path(in: rect)
        XCTAssertTrue(path.contains(CGPoint(x: rect.midX, y: rect.midY)))
        switch edge {
        case .left: XCTAssertEqual(path.boundingRect.minX, rect.minX - contact.gap, accuracy: 0.001)
        case .right:
          XCTAssertEqual(path.boundingRect.maxX, rect.maxX + contact.gap, accuracy: 0.001)
        case .bottom:
          XCTAssertEqual(path.boundingRect.maxY, rect.maxY + contact.gap, accuracy: 0.001)
        case .floating: XCTFail()
        }
      }
      let broken = OlloTimerDockContact(edge: edge, clearance: 19, recoil: 1)
      let rect = CGRect(origin: .zero, size: broken.size)
      let path = OlloSideBlobEdgeShape(contact: broken).path(in: rect)
      let gapCenter = CGPoint(
        x: edge == .left ? -9.5 : (edge == .right ? rect.maxX + 9.5 : rect.midX),
        y: edge == .bottom ? rect.maxY + 9.5 : rect.midY
      )
      XCTAssertFalse(path.contains(gapCenter))
    }
  }

  func testSnapHysteresisAndReleaseOnOffsetDisplay() {
    let frame = CGRect(x: -1440, y: 150, width: 1440, height: 870)
    let point = CGPoint(x: -41, y: 640)
    XCTAssertEqual(
      OlloTimerDockMotion.target(for: point, in: frame, previousEdge: .floating).edge, .floating)
    let held = OlloTimerDockMotion.target(for: point, in: frame, previousEdge: .right)
    XCTAssertEqual(held.edge, .right)
    XCTAssertLessThan(held.center.x, -30)
    let released = OlloTimerDockMotion.settled(at: held.center, edge: held.edge, in: frame)
    XCTAssertEqual(released.center, CGPoint(x: -18, y: 640))
    let motion = OlloTimerDockMotion(at: released, in: frame)
    let (window, layout) = OlloTimerBarLayout.frameAndLayout(
      for: motion, in: frame, dragging: false)
    XCTAssertEqual(window.maxX, frame.maxX)
    XCTAssertEqual(window.minX + layout.center.x, released.center.x)
    XCTAssertEqual(window.maxY - layout.center.y, released.center.y)
    XCTAssertTrue(layout.expandsLeft)
    XCTAssertEqual(layout.contact.size, CGSize(width: 36, height: 44))
    let bottom = OlloTimerDockMotion.target(
      for: CGPoint(x: -800, y: 170), in: frame, previousEdge: .floating)
    XCTAssertEqual(bottom.edge, .bottom)
    XCTAssertEqual(bottom.center.y, frame.minY + 18)
  }

  func testFlickSamplesContactRuptureAndSettlesAtDifferentRefreshRates() {
    let frame = CGRect(x: 0, y: 0, width: 1440, height: 880)
    for hz in [60.0, 120.0] {
      for edge in [OlloDeskTimerDockEdge.left, .right, .bottom] {
        let point = CGPoint(x: 740, y: 420)
        let dock = OlloTimerDockMotion.settled(at: point, edge: edge, in: frame)
        let free = OlloTimerDockMotion.settled(at: point, edge: .floating, in: frame)
        var motion = OlloTimerDockMotion(at: dock, in: frame)
        var sawNeck = false
        var sawRecoil = false
        for _ in 0..<Int(hz) {
          if motion.advance(toward: free, in: frame, elapsed: 1 / hz) { break }
          sawNeck = sawNeck || (motion.contact.gap > 4 && motion.contact.recoil == 0)
          sawRecoil = sawRecoil || motion.contact.recoil > 0
        }
        XCTAssertTrue(sawNeck)
        XCTAssertTrue(sawRecoil)
        XCTAssertEqual(motion.contact.edge, .floating)
        XCTAssertEqual(motion.center, free.center)
        var sawApproach = false
        for _ in 0..<Int(hz) {
          if motion.advance(toward: dock, in: frame, elapsed: 1 / hz) { break }
          sawApproach = sawApproach || (motion.contact.edge == edge && motion.contact.gap >= 3)
        }
        XCTAssertTrue(sawApproach)
        XCTAssertEqual(motion.center, dock.center)
        XCTAssertEqual(motion.contact.edge, edge)
        XCTAssertEqual(motion.contact.gap, 0, accuracy: 0.001)
      }
    }
  }

  func testDraggingAlongAnEdgeDoesNotPullTheNewlyAttachedDialOffIt() {
    let frame = CGRect(x: 0, y: 0, width: 1024, height: 740)
    let initial = CGPoint(x: 987, y: 240)
    let start = OlloTimerDockMotion.target(for: initial, in: frame, previousEdge: .floating)
    let slide = OlloTimerDockMotion.target(
      for: CGPoint(x: initial.x, y: 500), in: frame, previousEdge: start.edge,
      contactGap: start.edge.clearance(at: initial, in: frame)
    )
    XCTAssertEqual(start.edge, .right)
    XCTAssertEqual(slide.center.x, start.center.x)
    XCTAssertEqual(slide.center.y, 500)
  }

  func testCornerAndInterruptedDetachAlwaysStopTheDisplayLink() {
    let frame = CGRect(x: 0, y: 0, width: 1024, height: 740)
    let side = OlloTimerDockMotion.settled(at: .zero, edge: .left, in: frame)
    let bottom = OlloTimerDockMotion.settled(at: .zero, edge: .bottom, in: frame)
    let reversed = OlloTimerDockMotion.settled(
      at: CGPoint(x: 40, y: 42), edge: .floating, in: frame)
    var motion = OlloTimerDockMotion(at: side, in: frame)
    for target in [bottom, side, reversed, bottom] {
      var finished = false
      for _ in 0..<60 {
        finished = motion.advance(toward: target, in: frame, elapsed: 1.0 / 60)
        if finished { break }
      }
      XCTAssertTrue(finished)
      XCTAssertEqual(motion.contact.edge, target.edge)
      XCTAssertEqual(motion.center, target.center)
    }
  }

  func testTransparentHostDoesNotClaimSpaceBehindTheControls() {
    var layout = OlloTimerBarLayout(
      center: CGPoint(x: 500, y: 80), contact: OlloTimerDockContact(), expandsLeft: false,
      isDragging: false
    )
    let closed = layout.interactiveRect(stripWidth: 0)
    XCTAssertTrue(closed.contains(layout.center))
    XCTAssertFalse(closed.contains(CGPoint(x: 575, y: 80)))
    let right = layout.interactiveRect(stripWidth: 156)
    XCTAssertTrue(right.contains(CGPoint(x: 672, y: 80)))
    XCTAssertFalse(right.contains(CGPoint(x: 600, y: 30)))
    layout.expandsLeft = true
    let left = layout.interactiveRect(stripWidth: 156)
    XCTAssertTrue(left.contains(CGPoint(x: 328, y: 80)))
    XCTAssertFalse(left.contains(CGPoint(x: 672, y: 80)))
  }

  func testDiagonalFlickFromFractionalScreenCoordinatesClearsTheLastNeck() {
    let bounds = CGRect(x: 0.3, y: -30.4, width: 1280, height: 768)
    let destination = OlloTimerDockMotion.settled(
      at: CGPoint(x: 810.4, y: 415.8), edge: .floating, in: bounds
    )
    for edge in [OlloDeskTimerDockEdge.left, .right, .bottom] {
      let dock = OlloTimerDockMotion.settled(
        at: CGPoint(x: 453.6, y: 135.9), edge: edge, in: bounds)
      var motion = OlloTimerDockMotion(at: dock, in: bounds)
      var sampledThinNeck = false
      for _ in 0..<90 {
        if motion.advance(toward: destination, in: bounds, elapsed: 1.0 / 90) { break }
        if motion.contact.recoil == 0 && motion.contact.gap > 14.9 { sampledThinNeck = true }
      }
      XCTAssertTrue(sampledThinNeck)
      XCTAssertEqual(motion.center, destination.center)
      XCTAssertEqual(motion.contact.edge, .floating)
    }
  }
}
