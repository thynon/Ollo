import AppKit
import Combine
import XCTest

@testable import Ollo

@MainActor
final class OlloNotchModelTests: XCTestCase {
  private let geometry = OlloNotchGeometry(
    screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
    safeAreaTop: 32,
    leftAuxiliaryArea: CGRect(x: 0, y: 950, width: 663.5, height: 32),
    rightAuxiliaryArea: CGRect(x: 848.5, y: 950, width: 663.5, height: 32),
    menuBarHeight: 33,
    backingScaleFactor: 2
  )

  func testFeatureSwitchKeepsShellAndDockInTheSamePointerCorridor() {
    let dock = geometry.bottomFunctionDockFrame
    var point = CGPoint(x: dock.minX + 1, y: dock.midY)
    let model = OlloNotchModel(geometry: geometry, pointerLocation: { point })
    model.handlePrimaryClick(at: CGPoint(x: 756, y: 960))
    model.setFilesFloatingPanelEnabled(true)
    let tabs = OlloNotchFeature.allCases
    for feature in tabs + tabs.reversed() {
      point.x = feature == .agent ? dock.maxX - 1 : dock.minX + 1
      model.selectFeature(feature)
      let rowWidth = tabs.reduce(CGFloat.zero) {
        $0 + OlloFunctionDockLayout.itemWidth($1, selected: feature)
      } + 2 * OlloFunctionDockLayout.inset + CGFloat(tabs.count - 1) * OlloFunctionDockLayout.spacing
      XCTAssertEqual(rowWidth, dock.width)
      XCTAssertEqual(model.geometry.expandedMetrics.bottomFunctionDockRegion.width, rowWidth)
      XCTAssertEqual(model.geometry.hitFrame(for: .expanded), geometry.hitFrame(for: .expanded))
      XCTAssertEqual(model.geometry.bottomFunctionDockFrame, dock)
      XCTAssertEqual(model.hasActiveFilesFloatingPanel, feature == .files)
      XCTAssertTrue(model.isExpanded)
      XCTAssertTrue(model.acceptsMouseEvents)
    }
  }

  func testPointerEnteringTheCollapsedSurfaceStartsHover() {
    let model = OlloNotchModel(geometry: geometry)
    XCTAssertFalse(model.acceptsMouseEvents)
    model.updatePointer(CGPoint(x: 756, y: 960))

    XCTAssertTrue(model.isHovering)
    XCTAssertEqual(model.state, .hovering)
  }

  func testHoverOverMenuBarBesideCameraPassesClicksThrough() {
    let model = OlloNotchModel(geometry: geometry)
    model.updatePointer(CGPoint(x: 756, y: 960))
    model.updatePointer(CGPoint(x: 660, y: 960))
    XCTAssertTrue(model.isHovering)
    XCTAssertFalse(model.acceptsMouseEvents)
  }

  func testClickingDuringHoverExpandsNotch() {
    let model = OlloNotchModel(geometry: geometry)
    let point = CGPoint(x: 756, y: 960)
    model.updatePointer(point)
    model.handlePrimaryClick(at: point)

    XCTAssertTrue(model.isExpanded)
    XCTAssertEqual(model.state, .expanded)
  }

  func testOutsideClickCollapsesExpandedNotchImmediately() {
    let model = OlloNotchModel(geometry: geometry)
    let inside = CGPoint(x: 756, y: 960)
    model.updatePointer(inside)
    model.handlePrimaryClick(at: inside)
    XCTAssertEqual(model.state, .expanded)

    model.handleOutsideClick(at: CGPoint(x: 100, y: 100))
    XCTAssertEqual(model.state, .collapsed)
  }

  func testMovingAndClickingInExpandedBottomDockKeepsNotchOpenAndPassesSideClicksThrough() {
    let model = OlloNotchModel(geometry: geometry)
    let expandedFrame = geometry.hitFrame(for: .expanded)
    let dockFrame = geometry.bottomFunctionDockFrame

    let topPoint = CGPoint(x: expandedFrame.midX, y: 960)
    model.updatePointer(topPoint)
    model.handlePrimaryClick(at: topPoint)
    XCTAssertEqual(model.state, .expanded)

    // Crossing the gap between the notch shell and the detached bottom dock keeps mouse acceptance on.
    let bridgePoint = CGPoint(
      x: dockFrame.midX,
      y: dockFrame.maxY + OlloNotchGeometry.bottomFunctionDockSpacing / 2
    )
    model.updatePointer(bridgePoint)
    XCTAssertTrue(model.isPointerInside)
    XCTAssertTrue(model.acceptsMouseEvents)
    XCTAssertEqual(model.state, .expanded)

    // Hovering and clicking inside the bottom dock stays expanded and interactive.
    let dockPoint = CGPoint(x: dockFrame.midX, y: dockFrame.midY)
    model.updatePointer(dockPoint)
    XCTAssertTrue(model.isPointerInside)
    XCTAssertTrue(model.acceptsMouseEvents)
    model.handlePrimaryClick(at: dockPoint)
    XCTAssertEqual(model.state, .expanded)

    // Moving to empty desktop space beside the centered dock drops mouse acceptance and outside-click collapses.
    let sideDesktopPoint = CGPoint(x: expandedFrame.minX + 12, y: dockFrame.midY)
    model.updatePointer(sideDesktopPoint)
    XCTAssertFalse(model.isPointerInside)
    XCTAssertFalse(model.acceptsMouseEvents)
    model.handleOutsideClick(at: sideDesktopPoint)
    XCTAssertEqual(model.state, .collapsed)
  }

  func testMovingInsideExpandedSurfaceDoesNotCollapse() {
    let model = OlloNotchModel(geometry: geometry)
    model.updatePointer(CGPoint(x: 756, y: 960))
    model.updatePointer(CGPoint(x: 660, y: 945))

    XCTAssertTrue(model.isHovering)
  }

  func testPointerOutsideSurfaceCollapsesAfterShortDelay() async throws {
    let model = OlloNotchModel(geometry: geometry) { CGPoint(x: 100, y: 100) }
    model.updatePointer(CGPoint(x: 756, y: 960))
    model.updatePointer(CGPoint(x: 100, y: 100))

    XCTAssertTrue(model.isHovering)
    try await Task.sleep(for: .milliseconds(160))
    XCTAssertFalse(model.isHovering)
    XCTAssertEqual(model.state, .collapsed)
  }

  func testReturningBeforeCloseDelayCancelsCollapse() async throws {
    let model = OlloNotchModel(geometry: geometry)
    model.updatePointer(CGPoint(x: 756, y: 960))
    model.updatePointer(CGPoint(x: 100, y: 100))
    try await Task.sleep(for: .milliseconds(30))
    model.updatePointer(CGPoint(x: 756, y: 960))
    try await Task.sleep(for: .milliseconds(120))

    XCTAssertTrue(model.isHovering)
  }

  func testSelectingFeatureUpdatesSelectedFeature() {
    let model = OlloNotchModel(geometry: geometry)
    XCTAssertEqual(model.selectedFeature, .home)

    model.selectFeature(.calendar)
    XCTAssertEqual(model.selectedFeature, .calendar)

    model.selectFeature(.files)
    XCTAssertEqual(model.selectedFeature, .files)

    model.selectFeature(.agent)
    XCTAssertEqual(model.selectedFeature, .agent)
  }

  func testPresentAgentInteractionExpandsDirectlyToAgentTabAndRespectsAutoCollapseLock() async throws {
    var lockAutoCollapse = true
    let model = OlloNotchModel(geometry: geometry) { CGPoint(x: 100, y: 100) }
    model.shouldPreventAutoCollapse = { lockAutoCollapse }

    model.presentAgentInteraction()
    XCTAssertEqual(model.state, .expanded)
    XCTAssertEqual(model.selectedFeature, .agent)

    // Pointer outside should NOT auto-collapse while locked for approval
    model.updatePointer(CGPoint(x: 100, y: 100))
    try await Task.sleep(for: .milliseconds(250))
    XCTAssertEqual(model.state, .expanded)

    // Explicit outside click still collapses immediately
    model.handleOutsideClick(at: CGPoint(x: 100, y: 100))
    XCTAssertEqual(model.state, .collapsed)

    // Unlocked auto-collapse works normally
    lockAutoCollapse = false
    model.presentAgentInteraction()
    model.updatePointer(CGPoint(x: 100, y: 100))
    try await Task.sleep(for: .milliseconds(260))
    XCTAssertEqual(model.state, .collapsed)
  }

  func testCollapsedOutsidePointerMovesDoNotEmitObjectWillChange() {
    let model = OlloNotchModel(geometry: geometry)
    var changeCount = 0
    let cancellable = model.objectWillChange.sink { _ in
      changeCount += 1
    }
    defer { cancellable.cancel() }

    for x in stride(from: 10, through: 500, by: 20) {
      model.updatePointer(CGPoint(x: x, y: 100))
    }
    XCTAssertEqual(changeCount, 0)
  }
}
