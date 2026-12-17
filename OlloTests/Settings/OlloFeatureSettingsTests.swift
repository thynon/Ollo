import AppKit
import XCTest

@testable import Ollo

@MainActor
final class OlloFeatureSettingsTests: XCTestCase {
  private func withDefaults(_ test: (UserDefaults) -> Void) throws {
    let suite = "OlloFeatureSettingsTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    test(defaults)
  }

  func testGroupedRailAlignsWithHeadersAndFitsMinimumWindow() {
    typealias Metrics = OlloSettingsSidebarMetrics
    let pages = OlloSettingsSection.allCases
    XCTAssertEqual(pages.compactMap(\.groupTitle), ["灵动岛", "功能", "系统"])
    var y = Metrics.railVerticalPadding
    for (index, section) in pages.enumerated() {
      if section.groupTitle != nil { y += Metrics.groupHeight }
      XCTAssertEqual(Metrics.railRowCenterY(index: index), y + Metrics.rowHeight / 2)
      y += Metrics.rowHeight + Metrics.rowSpacing
    }
    let rail = Metrics.railTotalHeight(itemCount: pages.count)
    XCTAssertEqual(rail, y - Metrics.rowSpacing + Metrics.railVerticalPadding)
    XCTAssertLessThanOrEqual(38 + Metrics.topInset + rail + 12 + Metrics.rowHeight + 12, 600)
  }

  func testDefaultInteractionAndPersistence() throws {
    try withDefaults { defaults in
      let preferences = OlloInteractionSettings(defaults: defaults)
      XCTAssertNil(preferences.openingFeature)
      XCTAssertTrue(preferences.showsStatusItem)
      XCTAssertTrue(preferences.showsCollapsedPlayer)
      XCTAssertTrue(preferences.expandsOnFileDrag)
      XCTAssertEqual(preferences.collapseDelay, 200)
      preferences.openingFeature = .files
      preferences.showsStatusItem = false
      preferences.showsCollapsedPlayer = false
      preferences.expandsOnFileDrag = false
      preferences.collapseDelay = 650
      let saved = OlloInteractionSettings(defaults: defaults)
      XCTAssertEqual(saved.openingFeature, .files)
      XCTAssertFalse(saved.showsStatusItem)
      XCTAssertFalse(saved.showsCollapsedPlayer)
      XCTAssertFalse(saved.expandsOnFileDrag)
      XCTAssertEqual(saved.collapseDelay, 650)
      saved.openingFeature = nil
      XCTAssertNil(OlloInteractionSettings(defaults: defaults).openingFeature)
    }
  }

  func testManualOpeningFeatureNeverOverridesApprovalOrFileDrop() throws {
    try withDefaults { defaults in
      let preferences = OlloInteractionSettings(defaults: defaults)
      let geometry = OlloNotchGeometry(
        screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
        safeAreaTop: 0, leftAuxiliaryArea: nil, rightAuxiliaryArea: nil,
        menuBarHeight: 24, backingScaleFactor: 2)
      let point = CGPoint(x: geometry.hitFrame(for: .collapsed).midX, y: geometry.screenFrame.maxY - 4)
      let model = OlloNotchModel(geometry: geometry, interaction: preferences) { point }
      model.selectFeature(.files)
      model.handlePrimaryClick(at: point)
      XCTAssertEqual(model.selectedFeature, .files)
      preferences.openingFeature = .home
      model.handlePrimaryClick(at: point)
      XCTAssertEqual(model.selectedFeature, .files)
      model.collapseImmediately()
      model.handlePrimaryClick(at: point)
      XCTAssertEqual(model.selectedFeature, .home)
      model.collapseImmediately()
      preferences.expandsOnFileDrag = false
      model.beginExternalFileDrag(at: point)
      XCTAssertFalse(model.isExternalFileDrag)
      XCTAssertFalse(model.isExpanded)
      XCTAssertFalse(model.acceptsMouseEvents)
      preferences.expandsOnFileDrag = true
      model.beginExternalFileDrag(at: point)
      XCTAssertTrue(model.isExternalFileDrag)
      model.completeExternalFileDrop(.openedConverter)
      XCTAssertEqual(model.selectedFeature, .files)
      model.collapseImmediately()
      model.presentAgentInteraction()
      XCTAssertEqual(model.selectedFeature, .agent)
    }
  }

  func testTaskDisplayPreferencesDoNotReorderOrDeleteHistory() throws {
    try withDefaults { defaults in
      let tasks = OlloHomeTaskStore(userDefaults: defaults)
      for title in ["A", "B", "C", "D"] { tasks.addTask(title) }
      tasks.toggleTask(id: tasks.tasks[0].id)
      tasks.toggleTask(id: tasks.tasks[2].id)
      XCTAssertEqual(tasks.visibleTasks.map(\.title), ["D", "C", "B", "A"])
      tasks.pendingFirst = true
      XCTAssertEqual(tasks.visibleTasks.map(\.title), ["C", "A", "D", "B"])
      tasks.showsCompleted = false
      let restored = OlloHomeTaskStore(userDefaults: defaults)
      XCTAssertEqual(restored.visibleTasks.map(\.title), ["C", "A"])
      XCTAssertTrue(restored.pendingFirst)
      XCTAssertEqual(restored.tasks.map(\.title), ["D", "C", "B", "A"])
      XCTAssertEqual(restored.pendingCount, 2)
    }
  }

  func testChimeAndAgentSoundPreferencesAreIndependent() throws {
    try withDefaults { defaults in
      let timer = OlloDeskTimerStore(userDefaults: defaults)
      XCTAssertTrue(timer.playsCompletionChime)
      timer.playsCompletionChime = false
      XCTAssertFalse(OlloDeskTimerStore(userDefaults: defaults).playsCompletionChime)
      XCTAssertTrue(OlloAgentSoundCue.allCases.allSatisfy { $0.isEnabled(in: defaults) })
      defaults.set(false, forKey: OlloAgentSoundCue.approvalPrompt.preferenceKey)
      XCTAssertFalse(OlloAgentSoundCue.approvalPrompt.isEnabled(in: defaults))
      XCTAssertTrue(OlloAgentSoundCue.approvalGranted.isEnabled(in: defaults))
    }
  }
}
