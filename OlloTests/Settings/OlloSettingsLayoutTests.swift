import AppKit
import XCTest

@testable import Ollo

@MainActor
final class OlloSettingsLayoutTests: XCTestCase {
  func testSidebarMetricsWidthSnappingAndLabelOpacity() {
    XCTAssertEqual(OlloSettingsSidebarMetrics.compactWidth, 64)
    XCTAssertEqual(OlloSettingsSidebarMetrics.expandedWidth, 176)
    XCTAssertEqual(OlloSettingsSidebarMetrics.snapThreshold, 120)

    XCTAssertTrue(
      OlloSettingsSidebarMetrics.shouldCollapse(
        baseWidth: OlloSettingsSidebarMetrics.expandedWidth,
        predictedTranslation: -70
      )
    )
    XCTAssertFalse(
      OlloSettingsSidebarMetrics.shouldCollapse(
        baseWidth: OlloSettingsSidebarMetrics.compactWidth,
        predictedTranslation: 70
      )
    )

    XCTAssertEqual(OlloSettingsSidebarMetrics.expandProgress(for: 64), 0, accuracy: 0.001)
    XCTAssertEqual(OlloSettingsSidebarMetrics.expandProgress(for: 120), 0.5, accuracy: 0.001)
    XCTAssertEqual(OlloSettingsSidebarMetrics.expandProgress(for: 176), 1, accuracy: 0.001)

    XCTAssertEqual(OlloSettingsSidebarMetrics.labelOpacity(for: 64), 0)
    XCTAssertEqual(OlloSettingsSidebarMetrics.labelOpacity(for: 84), 0)
    XCTAssertEqual(OlloSettingsSidebarMetrics.labelOpacity(for: 112), 0.5, accuracy: 0.001)
    XCTAssertEqual(OlloSettingsSidebarMetrics.labelOpacity(for: 140), 1)
    XCTAssertEqual(OlloSettingsSidebarMetrics.labelOpacity(for: 176), 1)

    let overPulledNarrow = OlloSettingsSidebarMetrics.draggedWidth(baseWidth: 64, translation: -200)
    XCTAssertGreaterThanOrEqual(overPulledNarrow, OlloSettingsSidebarMetrics.compactWidth - 6)
    let overPulledWide = OlloSettingsSidebarMetrics.draggedWidth(baseWidth: 176, translation: 300)
    XCTAssertLessThanOrEqual(overPulledWide, OlloSettingsSidebarMetrics.expandedWidth + 14)
  }

  func testSlackStringPhysicsBowsDuringDropAndSettlesAtTarget() {
    let startY = OlloSettingsSidebarMetrics.railRowCenterY(index: 0)
    let targetY = OlloSettingsSidebarMetrics.railRowCenterY(index: 3)
    var physics = OlloSidebarStringPhysics(initialY: startY)

    XCTAssertEqual(physics.sag, 0, accuracy: 0.0001)
    XCTAssertEqual(physics.controlX, OlloSidebarStringPhysics.anchorX, accuracy: 0.0001)

    physics.setTarget(Double(targetY), animate: true)
    XCTAssertGreaterThan(physics.sag, 0)
    XCTAssertLessThanOrEqual(physics.sag, OlloSidebarStringPhysics.defaultSlack)

    var maxSag: CGFloat = 0
    var settled = false
    for _ in 0..<240 {
      if physics.advance(by: 0.016) {
        settled = true
        break
      }
      maxSag = max(maxSag, physics.sag)
    }

    XCTAssertTrue(settled)
    XCTAssertGreaterThan(maxSag, 0)
    XCTAssertLessThanOrEqual(maxSag, OlloSidebarStringPhysics.defaultSlack)
    XCTAssertEqual(physics.y, Double(targetY), accuracy: 0.001)
    XCTAssertEqual(physics.velocity, 0, accuracy: 0.001)
    XCTAssertEqual(physics.sag, 0, accuracy: 0.001)
  }

  func testSlackStringSnapRespectsReducedMotion() {
    let animator = OlloSidebarStringAnimator(initialY: 18)
    animator.move(to: 138, animate: true, reduceMotion: true)
    XCTAssertEqual(animator.physics.y, 138, accuracy: 0.001)
    XCTAssertEqual(animator.physics.velocity, 0, accuracy: 0.001)
    XCTAssertEqual(animator.physics.sag, 0, accuracy: 0.001)
    XCTAssertEqual(animator.selection.y, 138, accuracy: 0.001)
    XCTAssertEqual(animator.selection.scaleX, 1, accuracy: 0.001)
    XCTAssertEqual(animator.selection.scaleY, 1, accuracy: 0.001)
  }

  func testSelectionJellyPhysicsStretchesDuringGlideSquishesOnLandingAndSettles() {
    let startY = OlloSettingsSidebarMetrics.railRowCenterY(index: 0)
    let targetY = OlloSettingsSidebarMetrics.railRowCenterY(index: 4)
    var selection = OlloSidebarSelectionPhysics(initialY: startY)
    selection.setTarget(Double(targetY), animate: true)

    var maxScaleY: CGFloat = 1
    var minScaleY: CGFloat = 1
    var minScaleX: CGFloat = 1
    var maxBlur: CGFloat = 0
    var settled = false

    for _ in 0..<240 {
      if selection.advance(by: 0.016) {
        settled = true
        break
      }
      maxScaleY = max(maxScaleY, selection.scaleY)
      minScaleY = min(minScaleY, selection.scaleY)
      minScaleX = min(minScaleX, selection.scaleX)
      maxBlur = max(maxBlur, selection.motionBlurRadius)
    }

    XCTAssertTrue(settled)
    XCTAssertGreaterThan(maxScaleY, 1.04)
    XCTAssertLessThan(minScaleX, 0.99)
    XCTAssertLessThan(minScaleY, 1.0)
    XCTAssertGreaterThan(maxBlur, 0.5)
    XCTAssertEqual(selection.y, Double(targetY), accuracy: 0.001)
    XCTAssertEqual(selection.scaleX, 1.0, accuracy: 0.001)
    XCTAssertEqual(selection.scaleY, 1.0, accuracy: 0.001)
    XCTAssertEqual(selection.motionBlurRadius, 0, accuracy: 0.001)
  }

  func testPageSlideOffsetFollowsSectionDirectionAndReducedMotion() {
    XCTAssertEqual(
      OlloSettingsSection.allCases,
      [
        .general, .appearance, .home, .media, .files, .timer,
        .integrations, .sound, .permissions, .about,
      ]
    )
    XCTAssertEqual(
      OlloSettingsSection.allCases.map(\.title),
      ["通用", "外观与尺寸", "主页", "音乐", "文件托盘", "桌面倒计时", "Agent 接入", "提示音", "权限", "关于"]
    )
    XCTAssertEqual(
      OlloSettingsSidebarMetrics.pageSlideOffset(
        for: .appearance, selected: .home, reduceMotion: false),
      -OlloSettingsSidebarMetrics.pageSlideDistance
    )
    XCTAssertEqual(
      OlloSettingsSidebarMetrics.pageSlideOffset(
        for: .home, selected: .appearance, reduceMotion: false),
      OlloSettingsSidebarMetrics.pageSlideDistance
    )
    XCTAssertEqual(
      OlloSettingsSidebarMetrics.pageSlideOffset(
        for: .appearance, selected: .integrations, reduceMotion: false),
      -OlloSettingsSidebarMetrics.pageSlideDistance
    )
    XCTAssertEqual(
      OlloSettingsSidebarMetrics.pageSlideOffset(
        for: .appearance, selected: .appearance, reduceMotion: false),
      0
    )
    XCTAssertEqual(
      OlloSettingsSidebarMetrics.pageSlideOffset(
        for: .home, selected: .appearance, reduceMotion: true),
      0
    )
  }

  func testTooltipDirectionTracksSectionOrder() {
    XCTAssertEqual(
      OlloSidebarTooltipController.direction(from: .general, to: .about),
      1
    )
    XCTAssertEqual(
      OlloSidebarTooltipController.direction(from: .about, to: .general),
      -1
    )
    XCTAssertEqual(
      OlloSidebarTooltipController.direction(from: .appearance, to: .appearance),
      0
    )
    XCTAssertEqual(
      OlloSidebarTooltipController.direction(from: nil, to: .appearance),
      0
    )
  }

  func testOverlayScrollerPillRectExpandsOnHover() {
    let bounds = NSRect(x: 0, y: 0, width: 13, height: 240)
    let knob = NSRect(x: 0, y: 20, width: 13, height: 80)

    let resting = OlloOverlayScroller.pillRect(for: knob, bounds: bounds, isHovering: false)
    let hovered = OlloOverlayScroller.pillRect(for: knob, bounds: bounds, isHovering: true)

    XCTAssertEqual(resting.width, 4.5, accuracy: 0.001)
    XCTAssertEqual(hovered.width, 6.5, accuracy: 0.001)
    XCTAssertEqual(resting.maxX, bounds.maxX - 3.5, accuracy: 0.001)
    XCTAssertEqual(hovered.maxX, bounds.maxX - 3.5, accuracy: 0.001)
  }

  func testNavigationDefaultsToGeneralSection() {
    let navigation = OlloSettingsNavigation()
    XCTAssertEqual(navigation.section, .general)
  }

  func testExpandedMetricsRespectCameraExclusionAndTwoPointRegionSpacing() throws {
    let geometry = OlloNotchGeometry(
      screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
      safeAreaTop: 32,
      leftAuxiliaryArea: CGRect(x: 0, y: 950, width: 663.5, height: 32),
      rightAuxiliaryArea: CGRect(x: 848.5, y: 950, width: 663.5, height: 32),
      menuBarHeight: 33,
      backingScaleFactor: 2
    )
    let metrics = geometry.expandedMetrics
    let camera = try XCTUnwrap(metrics.cameraHousingForbiddenRegion)
    let inset = OlloNotchMetrics.contentBoundaryInset
    let spacing = OlloNotchMetrics.regionSpacing
    XCTAssertEqual(spacing, 2)
    XCTAssertEqual(inset, 5)

    // Yellow content boundary sits uniformly 5 pt inside all 4 visible black walls
    XCTAssertEqual(
      metrics.contentBoundaryFrame.minX - (metrics.shellBounds.minX + geometry.expandedTopRadius),
      inset, accuracy: 0.001)
    XCTAssertEqual(
      (metrics.shellBounds.maxX - geometry.expandedTopRadius) - metrics.contentBoundaryFrame.maxX,
      inset, accuracy: 0.001)
    XCTAssertEqual(
      metrics.contentBoundaryFrame.minY - metrics.shellBounds.minY,
      inset, accuracy: 0.001)
    XCTAssertEqual(
      metrics.shellBounds.maxY - metrics.contentBoundaryFrame.maxY,
      inset, accuracy: 0.001)

    // Left and right function zones never overlap camera and maintain exact 2 pt gaps on all sides
    XCTAssertFalse(metrics.leftSafeRegion.intersects(camera))
    XCTAssertFalse(metrics.rightSafeRegion.intersects(camera))
    XCTAssertEqual(metrics.leftSafeRegion.minX - metrics.contentBoundaryFrame.minX, spacing, accuracy: 0.001)
    XCTAssertEqual(camera.minX - metrics.leftSafeRegion.maxX, spacing, accuracy: 0.001)
    XCTAssertEqual(metrics.rightSafeRegion.minX - camera.maxX, spacing, accuracy: 0.001)
    XCTAssertEqual(metrics.contentBoundaryFrame.maxX - metrics.rightSafeRegion.maxX, spacing, accuracy: 0.001)
    XCTAssertEqual(metrics.leftSafeRegion.minY - metrics.contentBoundaryFrame.minY, spacing, accuracy: 0.001)
    XCTAssertEqual(metrics.leftSafeRegion.maxY, camera.maxY, accuracy: 0.001)
    XCTAssertEqual(metrics.leftSafeRegion.width, metrics.rightSafeRegion.width, accuracy: 0.001)

    // Main content region sits uniformly 2 pt from yellow boundaries and top row (green/red/cyan)
    XCTAssertFalse(metrics.mainContentRegion.intersects(camera))
    XCTAssertFalse(metrics.mainContentRegion.intersects(metrics.leftSafeRegion))
    XCTAssertFalse(metrics.mainContentRegion.intersects(metrics.rightSafeRegion))
    XCTAssertEqual(metrics.mainContentRegion.minX - metrics.contentBoundaryFrame.minX, spacing, accuracy: 0.001)
    XCTAssertEqual(metrics.contentBoundaryFrame.maxX - metrics.mainContentRegion.maxX, spacing, accuracy: 0.001)
    XCTAssertEqual(metrics.mainContentRegion.minY - camera.maxY, spacing, accuracy: 0.001)
    XCTAssertEqual(metrics.mainContentRegion.minY - metrics.leftSafeRegion.maxY, spacing, accuracy: 0.001)
    XCTAssertEqual(metrics.contentBoundaryFrame.maxY - metrics.mainContentRegion.maxY, spacing, accuracy: 0.001)

    // Detached bottom function dock sits centered below the shell within the backing window canvas
    XCTAssertEqual(metrics.bottomFunctionDockRegion.midX, metrics.shellBounds.midX, accuracy: 0.001)
    XCTAssertEqual(
      metrics.bottomFunctionDockRegion.minY - metrics.shellBounds.maxY,
      OlloNotchGeometry.bottomFunctionDockSpacing,
      accuracy: 0.001
    )
    XCTAssertEqual(
      metrics.bottomFunctionDockRegion.height,
      OlloNotchGeometry.bottomFunctionDockHeight,
      accuracy: 0.001
    )
    XCTAssertLessThanOrEqual(metrics.bottomFunctionDockRegion.maxY, geometry.windowFrame.height)
  }
}
