import AppKit
import SwiftUI

@MainActor
final class OlloSettingsWindowController: NSWindowController {
  static let shared = OlloSettingsWindowController()
  private let navigation = OlloSettingsNavigation()

  init() {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 820, height: 600),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered,
      defer: false
    )
    window.title = ""
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    let toolbar = NSToolbar(identifier: "OlloSettingsToolbar")
    toolbar.showsBaselineSeparator = false
    window.toolbar = toolbar
    window.toolbarStyle = .unifiedCompact
    window.setFrame(NSRect(x: 0, y: 0, width: 820, height: 600), display: false)
    window.backgroundColor = .windowBackgroundColor
    window.isMovableByWindowBackground = true
    window.isReleasedWhenClosed = false
    window.collectionBehavior.insert(.moveToActiveSpace)
    window.contentMinSize = NSSize(width: 820, height: 600)
    window.identifier = NSUserInterfaceItemIdentifier("OlloSettingsWindow")

    let zoomFrame = window.standardWindowButton(.zoomButton)?.frame
    let leadingOffset = (zoomFrame.flatMap { $0.maxX > 0 ? $0.maxX + 10 : nil }) ?? 76
    let measuredTitlebarHeight = window.frame.height - window.contentLayoutRect.height
    let titlebarHeight = measuredTitlebarHeight > 0 ? measuredTitlebarHeight : 38

    let hostingView = NSHostingView(
      rootView: OlloSettingsView(
        navigation: navigation,
        sidebarToggleLeadingOffset: leadingOffset,
        titlebarHeight: titlebarHeight
      )
    )
    hostingView.sizingOptions = []
    window.contentView = hostingView
    super.init(window: window)
  }

  required init?(coder: NSCoder) { nil }

  func showWindow(section: OlloSettingsSection? = nil) {
    if let section { navigation.section = section }
    guard let window else { return }
    if window.isMiniaturized { window.deminiaturize(nil) }
    if !window.isVisible { window.center() }
    presentWindow(window)
    Task { @MainActor [weak self] in
      guard let self, let window = self.window, window.isVisible else { return }
      self.presentWindow(window)
    }
  }

  private func presentWindow(_ window: NSWindow) {
    NSRunningApplication.current.activate(options: [.activateAllWindows])
    NSApp.activate(ignoringOtherApps: true)
    window.orderFrontRegardless()
    window.makeKeyAndOrderFront(nil)
  }
}
