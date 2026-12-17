import AppKit
import Combine
import SwiftUI

@MainActor
final class OlloAppDelegate: NSObject, NSApplicationDelegate {
  private var notchWindow: OlloNotchWindow?
  private var notchModel: OlloNotchModel?
  private var pointerMonitor: OlloPointerMonitor?
  private var statusItem: NSStatusItem?
  private var statusVisibilityCancellable: AnyCancellable?
  private var sizeSettingsCancellable: AnyCancellable?
  private var musicActiveCancellable: AnyCancellable?
  private var fileActionStyleCancellable: AnyCancellable?

  private var isRunningUnitTests: Bool {
    NSClassFromString("XCTestCase") != nil
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.setActivationPolicy(.accessory)
    configureMainMenu()
    installStatusItem()
    showNotch(on: NSScreen.olloPreferredScreen)

    if !isRunningUnitTests {
      OlloAgentStore.shared.start()
      OlloMusicStore.shared.start()
      OlloCalendarStore.shared.start()
      OlloDeskTimerStore.shared.onEnabledChanged = { enabled in
        OlloDeskTimerWindowController.shared.syncVisibility(enabled: enabled)
      }
      OlloDeskTimerWindowController.shared.syncVisibility(
        enabled: OlloDeskTimerStore.shared.isEnabled
      )
    }

    NotificationCenter.default.addObserver(
      self,
      selector: #selector(screenConfigurationDidChange),
      name: NSApplication.didChangeScreenParametersNotification,
      object: nil
    )
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(applicationDidBecomeActive),
      name: NSApplication.didBecomeActiveNotification,
      object: nil
    )

    sizeSettingsCancellable = OlloNotchSizeSettings.shared.$preferences
      .dropFirst()
      .sink { [weak self] preferences in
        self?.applyLiveSizePreferences(preferences)
      }
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    false
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    OlloSettingsWindowController.shared.showWindow()
    return false
  }

  func applicationWillTerminate(_ notification: Notification) {
    OlloAgentStore.shared.stop()
    OlloMusicStore.shared.stop()
    OlloCalendarStore.shared.stop()
    OlloDeskTimerWindowController.shared.hide()
    musicActiveCancellable?.cancel()
    musicActiveCancellable = nil
    fileActionStyleCancellable?.cancel()
    fileActionStyleCancellable = nil
    sizeSettingsCancellable?.cancel()
    sizeSettingsCancellable = nil
    pointerMonitor?.stop()
    notchModel?.stopTracking()
    statusVisibilityCancellable = nil
    statusItem.map(NSStatusBar.system.removeStatusItem)
    NotificationCenter.default.removeObserver(self)
  }

  @objc private func screenConfigurationDidChange() {
    showNotch(on: NSScreen.olloPreferredScreen)
    OlloDeskTimerWindowController.shared.reposition()
  }

  @objc private func applicationDidBecomeActive() {
    if !isRunningUnitTests {
      OlloAgentStore.shared.refreshAccessibilityStatus()
      OlloCalendarStore.shared.refreshAuthorizationStatus()
    }
  }

  private func applyLiveSizePreferences(_ preferences: OlloNotchSizePreferences) {
    guard let screen = NSScreen.olloPreferredScreen, let notchModel else { return }
    let geometry = OlloNotchGeometry(
      screen: screen,
      preferences: preferences
    )
    notchModel.updateScreenGeometry(geometry, preserveState: true)
    notchWindow?.setFrame(geometry.windowFrame, display: true)
    notchModel.updatePointer(NSEvent.mouseLocation)
  }

  @objc private func showSettings() {
    OlloSettingsWindowController.shared.showWindow()
  }

  private func configureMainMenu() {
    let menu = NSMenu()
    let applicationMenu = NSMenu(title: "Ollo")
    applicationMenu.addItem(
      withTitle: "设置…",
      action: #selector(showSettings),
      keyEquivalent: ","
    ).target = self
    applicationMenu.addItem(.separator())
    applicationMenu.addItem(
      withTitle: "退出 ollo",
      action: #selector(NSApplication.terminate(_:)),
      keyEquivalent: "q"
    ).target = NSApp
    menu.addItem(withTitle: "Ollo", action: nil, keyEquivalent: "").submenu = applicationMenu

    let windowMenu = NSMenu(title: "窗口")
    windowMenu.addItem(
      withTitle: "关闭窗口",
      action: #selector(NSWindow.performClose(_:)),
      keyEquivalent: "w"
    )
    windowMenu.addItem(
      withTitle: "最小化",
      action: #selector(NSWindow.performMiniaturize(_:)),
      keyEquivalent: "m"
    )
    menu.addItem(withTitle: "窗口", action: nil, keyEquivalent: "").submenu = windowMenu

    NSApp.windowsMenu = windowMenu
    NSApp.mainMenu = menu
  }

  private func showNotch(on screen: NSScreen?) {
    guard let screen else { return }
    let preferences = OlloNotchSizeSettings.shared.preferences

    if let notchModel {
      let geometry = OlloNotchGeometry(screen: screen, preferences: preferences)
      notchModel.updateScreenGeometry(geometry)
      notchWindow?.setFrame(geometry.windowFrame, display: true)
      notchWindow?.orderFrontRegardless()
      notchModel.updatePointer(NSEvent.mouseLocation)
      return
    }

    let geometry = OlloNotchGeometry(screen: screen, preferences: preferences)
    let model = OlloNotchModel(geometry: geometry)
    let window = OlloNotchWindow(frame: geometry.windowFrame)
    window.contentView = NSHostingView(
      rootView: OlloNotchView(model: model)
    )

    model.onMouseEventAcceptanceChanged = { [weak window] acceptsMouseEvents in
      window?.ignoresMouseEvents = !acceptsMouseEvents
    }
    model.shouldPreventAutoCollapse = {
      OlloAgentStore.shared.isEditingTextInput
        || OlloAgentStore.shared.shouldKeepExpandedForApproval
        || OlloFileTrayStore.shared.shouldPreventAutoCollapse
        || OlloHomeTaskStore.shared.isAddingTask
        || OlloCalendarStore.shared.isCreatingEvent
    }
    model.onStateChanged = { [weak window] state in
      window?.allowsKeyInput = (state == .expanded)
      if state != .expanded {
        OlloAgentStore.shared.noteNotchCollapsed()
        OlloFileTrayStore.shared.noteNotchCollapsed()
        OlloHomeTaskStore.shared.noteNotchCollapsed()
        OlloCalendarStore.shared.noteNotchCollapsed()
      }
    }
    OlloAgentStore.shared.onNewPendingInteraction = { [weak self] _ in
      guard let self, let model = self.notchModel else { return }
      OlloAgentStore.shared.selectSession(nil)
      model.presentAgentInteraction()
    }
    OlloFileTrayStore.shared.onWillPresentSystemSheet = { [weak self] in
      self?.notchModel?.collapseImmediately()
    }

    self.notchModel = model
    notchWindow = window

    musicActiveCancellable = OlloMusicStore.shared.$hasActiveMusic
      .combineLatest(OlloInteractionSettings.shared.$showsCollapsedPlayer)
      .map { active, visible in active && visible }
      .removeDuplicates()
      .sink { [weak model] active in
        model?.setHasActiveMusic(active)
      }

    let fileStore = OlloFileTrayStore.shared
    model.setFilesFloatingPanelEnabled(
      fileStore.actionStyle == .floatingPanel
        && (!fileStore.items.isEmpty || !fileStore.convertingURLs.isEmpty)
    )
    fileActionStyleCancellable = Publishers.CombineLatest3(
      fileStore.$actionStyle,
      fileStore.$items.map(\.isEmpty),
      fileStore.$convertingURLs.map(\.isEmpty)
    )
    .map { style, itemsEmpty, convertingEmpty in
      style == .floatingPanel && (!itemsEmpty || !convertingEmpty)
    }
    .removeDuplicates()
    .sink { [weak model] enabled in
      model?.setFilesFloatingPanelEnabled(enabled)
    }

    let monitor = OlloPointerMonitor(model: model)
    pointerMonitor = monitor
    monitor.start()

    window.orderFrontRegardless()
    model.updatePointer(NSEvent.mouseLocation)
  }

  private func installStatusItem() {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    item.button?.image = NSImage(
      systemSymbolName: "capsule.fill",
      accessibilityDescription: "ollo"
    )
    item.button?.toolTip = "ollo"

    let menu = NSMenu()
    let settingsItem = menu.addItem(
      withTitle: "设置…",
      action: #selector(showSettings),
      keyEquivalent: ","
    )
    settingsItem.target = self
    menu.addItem(.separator())

    let quitItem = menu.addItem(
      withTitle: "退出 ollo",
      action: #selector(NSApplication.terminate(_:)),
      keyEquivalent: "q"
    )
    quitItem.target = NSApp

    item.menu = menu
    statusItem = item
    statusVisibilityCancellable = OlloInteractionSettings.shared.$showsStatusItem
      .sink { [weak item] visible in item?.isVisible = visible }
  }
}

extension NSScreen {
  static var olloPreferredScreen: NSScreen? {
    NSScreen.screens.first(where: { $0.hasCameraHousing })
      ?? NSScreen.screens.first(where: { screen in
        guard
          let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
            as? NSNumber
        else {
          return false
        }
        return CGDisplayIsBuiltin(number.uint32Value) != 0
      })
      ?? NSScreen.main
      ?? NSScreen.screens.first
  }

  fileprivate var hasCameraHousing: Bool {
    guard safeAreaInsets.top > 0,
      let left = auxiliaryTopLeftArea,
      let right = auxiliaryTopRightArea
    else { return false }
    return right.minX > left.maxX
  }
}
