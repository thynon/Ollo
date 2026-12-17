import AppKit
import XCTest

@testable import Ollo

final class OlloNotchGeometryTests: XCTestCase {
  private let builtInScreenFrame = CGRect(x: 0, y: 0, width: 1512, height: 982)
  private let topSafeArea: CGFloat = 32
  private let cameraLeft: CGFloat = 663.5
  private let cameraRight: CGFloat = 848.5

  func testCameraHousingDefinesRestingShellAndTopAlignment() throws {
    let geometry = builtInGeometry()
    let camera = try XCTUnwrap(geometry.cameraFrame)

    XCTAssertEqual(camera.minX, cameraLeft, accuracy: 0.5)
    XCTAssertEqual(camera.maxX, cameraRight, accuracy: 0.5)
    XCTAssertEqual(camera.width, 185, accuracy: 0.5)
    XCTAssertEqual(camera.height, topSafeArea, accuracy: 0.5)
    XCTAssertEqual(geometry.topRadius, 6, accuracy: 0.01)
    XCTAssertEqual(geometry.restingBottomRadius, 10.5, accuracy: 0.01)
    XCTAssertEqual(geometry.hardwareRestingSize, CGSize(width: 196, height: 32))
    XCTAssertEqual(geometry.defaultCollapsedSize, CGSize(width: 196, height: 32))
    XCTAssertEqual(geometry.restingSize, CGSize(width: 196, height: 32))
    XCTAssertEqual(geometry.size(for: .collapsed), CGSize(width: 196, height: 32))

    let restingFrame = geometry.hitFrame(for: .collapsed)
    XCTAssertEqual(restingFrame.midX, camera.midX)
    XCTAssertEqual(restingFrame.maxY, builtInScreenFrame.maxY)
    XCTAssertEqual(geometry.windowFrame.origin.x, floor(geometry.windowFrame.origin.x))
    XCTAssertEqual(geometry.windowFrame.width, floor(geometry.windowFrame.width))
    XCTAssertEqual(geometry.windowFrame.midX, camera.midX)
    XCTAssertEqual(geometry.windowFrame.maxY, builtInScreenFrame.maxY)
    XCTAssertGreaterThanOrEqual(geometry.windowFrame.width, geometry.expandedSize.width)
    XCTAssertGreaterThanOrEqual(geometry.windowFrame.height, geometry.expandedSize.height)
  }

  func testHoverAndExpandedKeepTopEdgeAligned() {
    let geometry = builtInGeometry()

    let restingFrame = geometry.hitFrame(for: .collapsed)
    let hoveringFrame = geometry.hitFrame(for: .hovering)
    let expandedFrame = geometry.hitFrame(for: .expanded)

    XCTAssertEqual(geometry.hoveringSize, CGSize(width: 204, height: 40))
    XCTAssertEqual(geometry.expandedSize, CGSize(width: 600, height: 250))
    XCTAssertEqual(hoveringFrame.midX, restingFrame.midX)
    XCTAssertEqual(hoveringFrame.maxY, restingFrame.maxY)
    XCTAssertEqual(expandedFrame.midX, restingFrame.midX)
    XCTAssertEqual(expandedFrame.maxY, restingFrame.maxY)
    XCTAssertEqual(restingFrame.height, 32)
    XCTAssertEqual(hoveringFrame.height, 40)
    XCTAssertEqual(expandedFrame.height, geometry.expandedSize.height)
  }

  func testTallerCutoutScalesCornerRadiiProportionally() {
    let airGeometry = OlloNotchGeometry(
      screenFrame: CGRect(x: 0, y: 0, width: 1470, height: 956),
      safeAreaTop: 38,
      leftAuxiliaryArea: CGRect(x: 0, y: 918, width: 642, height: 38),
      rightAuxiliaryArea: CGRect(x: 828, y: 918, width: 642, height: 38),
      menuBarHeight: 38,
      backingScaleFactor: 2
    )

    XCTAssertGreaterThan(airGeometry.topRadius, 6)
    XCTAssertGreaterThan(airGeometry.restingBottomRadius, 10.5)
    XCTAssertEqual(airGeometry.windowFrame.midX, 735)
  }

  func testOrdinaryDisplayUsesMenuBarHeightWhenThereIsNoCameraHousing() {
    let geometry = OlloNotchGeometry(
      screenFrame: CGRect(x: -1920, y: 200, width: 1920, height: 1080),
      safeAreaTop: 0,
      leftAuxiliaryArea: nil,
      rightAuxiliaryArea: nil,
      menuBarHeight: 24,
      backingScaleFactor: 1
    )

    let restingFrame = geometry.hitFrame(for: .collapsed)
    XCTAssertNil(geometry.cameraFrame)
    XCTAssertEqual(geometry.restingSize, CGSize(width: 150, height: 24))
    XCTAssertEqual(restingFrame.midX, -960)
    XCTAssertEqual(geometry.windowFrame.midX, -960)
    XCTAssertEqual(restingFrame.maxY, 1280)
  }

  func testPointerAtTopScreenEdgeTriggersHoverAndClickHitTest() {
    let geometry = builtInGeometry()
    let topEdgePoint = CGPoint(x: geometry.hitFrame(for: .collapsed).midX, y: builtInScreenFrame.maxY)
    XCTAssertTrue(geometry.containsPointer(topEdgePoint, in: .collapsed))
    XCTAssertTrue(geometry.containsPointer(topEdgePoint, in: .hovering))
    XCTAssertTrue(geometry.containsPointer(topEdgePoint, in: .expanded))
  }

  func testExpandedBottomFunctionDockGeometryAndPointerHitTesting() {
    let geometry = builtInGeometry()
    let expandedFrame = geometry.hitFrame(for: .expanded)
    let dockFrame = geometry.bottomFunctionDockFrame

    XCTAssertEqual(dockFrame.midX, expandedFrame.midX, accuracy: 0.001)
    XCTAssertEqual(
      expandedFrame.minY - dockFrame.maxY,
      OlloNotchGeometry.bottomFunctionDockSpacing,
      accuracy: 0.001
    )
    XCTAssertEqual(dockFrame.height, OlloNotchGeometry.bottomFunctionDockHeight, accuracy: 0.001)
    XCTAssertGreaterThanOrEqual(dockFrame.minY, geometry.windowFrame.minY)
    XCTAssertGreaterThanOrEqual(
      geometry.windowFrame.height,
      geometry.expandedSize.height + OlloNotchGeometry.bottomFunctionDockFootprint
    )

    let insideDock = CGPoint(x: dockFrame.midX, y: dockFrame.midY)
    let insideBridge = CGPoint(
      x: dockFrame.midX,
      y: dockFrame.maxY + OlloNotchGeometry.bottomFunctionDockSpacing / 2
    )
    let besideDockLeft = CGPoint(x: expandedFrame.minX + 10, y: dockFrame.midY)
    let besideDockRight = CGPoint(x: expandedFrame.maxX - 10, y: dockFrame.midY)
    let belowDock = CGPoint(x: dockFrame.midX, y: dockFrame.minY - 6)

    XCTAssertTrue(geometry.containsPointer(insideDock, in: .expanded))
    XCTAssertTrue(geometry.containsPointer(insideBridge, in: .expanded))
    XCTAssertFalse(geometry.containsPointer(besideDockLeft, in: .expanded))
    XCTAssertFalse(geometry.containsPointer(besideDockRight, in: .expanded))
    XCTAssertFalse(geometry.containsPointer(belowDock, in: .expanded))

    // Dock hit area only exists when expanded.
    XCTAssertFalse(geometry.containsPointer(insideDock, in: .collapsed))
    XCTAssertFalse(geometry.containsPointer(insideDock, in: .hovering))
  }

  func testCustomSizePreferencesClampToHardwareFloorAndResizeExpandedShell() {
    let customPrefs = OlloNotchSizePreferences(
      collapsedWidth: 120, // Below hardware floor (196) — must clamp up
      collapsedHeight: 20, // Below hardware floor (32) — must clamp up
      expandedWidth: 820,
      expandedHeight: 310,
      hoverGrowth: 12
    )
    let geometry = builtInGeometry(preferences: customPrefs)

    XCTAssertEqual(geometry.restingSize, CGSize(width: 196, height: 32))
    XCTAssertEqual(geometry.hoveringSize, CGSize(width: 208, height: 44))
    XCTAssertEqual(geometry.expandedSize, CGSize(width: 820, height: 310))
    XCTAssertGreaterThanOrEqual(geometry.windowFrame.width, 820)
    XCTAssertGreaterThanOrEqual(geometry.windowFrame.height, 310)

    let widenedPrefs = OlloNotchSizePreferences(
      collapsedWidth: 300,
      collapsedHeight: 36,
      expandedWidth: 560,
      expandedHeight: 210,
      hoverGrowth: 10
    )
    let widened = builtInGeometry(preferences: widenedPrefs)
    XCTAssertEqual(widened.restingSize, CGSize(width: 300, height: 36))
    XCTAssertEqual(widened.hoveringSize, CGSize(width: 310, height: 46))
    XCTAssertEqual(widened.expandedSize, CGSize(width: 560, height: 210))
  }

  @MainActor
  func testNotchSizeSettingsPersistsAndResetsCleanly() {
    let suiteName = "app.ollo.tests.size.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let settings = OlloNotchSizeSettings(userDefaults: defaults)
    XCTAssertFalse(settings.preferences.hasAnyCustomization)

    settings.setCollapsedSize(width: 236, height: 34, hardwareSize: CGSize(width: 196, height: 32))
    settings.setExpandedSize(width: 840, height: 300)
    settings.setHoverGrowth(14)
    XCTAssertTrue(settings.preferences.hasAnyCustomization)

    let reloaded = OlloNotchSizeSettings(userDefaults: defaults)
    XCTAssertEqual(reloaded.preferences.collapsedWidth, 236)
    XCTAssertEqual(reloaded.preferences.collapsedHeight, 34)
    XCTAssertEqual(reloaded.preferences.expandedWidth, 840)
    XCTAssertEqual(reloaded.preferences.expandedHeight, 300)
    XCTAssertEqual(reloaded.preferences.hoverGrowth, 14)

    reloaded.resetAll()
    XCTAssertEqual(reloaded.preferences, .default)
  }

  private func builtInGeometry(
    preferences: OlloNotchSizePreferences = .default
  ) -> OlloNotchGeometry {
    OlloNotchGeometry(
      screenFrame: builtInScreenFrame,
      safeAreaTop: topSafeArea,
      leftAuxiliaryArea: CGRect(x: 0, y: 950, width: cameraLeft, height: 32),
      rightAuxiliaryArea: CGRect(x: cameraRight, y: 950, width: 663.5, height: 32),
      menuBarHeight: 33,
      backingScaleFactor: 2,
      preferences: preferences
    )
  }
}
