import AppKit
import SwiftUI

/// Transparent AppKit interaction overlay for each tray tile that provides:
/// - Single/multi-file native `NSDraggingSource` drag-out to Finder & other apps
/// - Single-click selection toggle & double-click open
/// - Native right-click context menu matching macOS styling without activating the app
struct OlloFileTrayTileInteractionOverlay: NSViewRepresentable {
  let item: OlloFileTrayItem
  let dragURLsProvider: () -> [URL]
  let previewImageProvider: (URL) -> NSImage
  let onToggleSelect: () -> Void
  let onCopy: () -> Void
  let onOpen: () -> Void
  let onRevealInFinder: () -> Void
  let onRename: () -> Void
  let onRemove: () -> Void
  let onAirDrop: () -> Void
  let onDraggingChanged: (Bool) -> Void
  let onMenuVisibilityChanged: (Bool) -> Void

  func makeNSView(context: Context) -> OlloFileTrayInteractionNSView {
    let view = OlloFileTrayInteractionNSView()
    applyCallbacks(to: view)
    return view
  }

  func updateNSView(_ nsView: OlloFileTrayInteractionNSView, context: Context) {
    applyCallbacks(to: nsView)
  }

  private func applyCallbacks(to view: OlloFileTrayInteractionNSView) {
    view.dragURLsProvider = dragURLsProvider
    view.previewImageProvider = previewImageProvider
    view.onToggleSelect = onToggleSelect
    view.onCopy = onCopy
    view.onOpen = onOpen
    view.onRevealInFinder = onRevealInFinder
    view.onRename = onRename
    view.onRemove = onRemove
    view.onAirDrop = onAirDrop
    view.onDraggingChanged = onDraggingChanged
    view.onMenuVisibilityChanged = onMenuVisibilityChanged
  }
}

final class OlloFileTrayInteractionNSView: NSView, NSDraggingSource, NSMenuDelegate {
  var dragURLsProvider: () -> [URL] = { [] }
  var previewImageProvider: (URL) -> NSImage = { NSWorkspace.shared.icon(forFile: $0.path) }
  var onToggleSelect: () -> Void = {}
  var onCopy: () -> Void = {}
  var onOpen: () -> Void = {}
  var onRevealInFinder: () -> Void = {}
  var onRename: () -> Void = {}
  var onRemove: () -> Void = {}
  var onAirDrop: () -> Void = {}
  var onDraggingChanged: (Bool) -> Void = { _ in }
  var onMenuVisibilityChanged: (Bool) -> Void = { _ in }

  private var mouseDownPoint: NSPoint?
  private var didStartDrag = false

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
    true
  }

  override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool {
    true
  }

  override func mouseDown(with event: NSEvent) {
    NSApp.preventWindowOrdering()
    mouseDownPoint = convert(event.locationInWindow, from: nil)
    didStartDrag = false
  }

  override func mouseDragged(with event: NSEvent) {
    guard !didStartDrag, let start = mouseDownPoint else { return }
    let current = convert(event.locationInWindow, from: nil)
    guard hypot(current.x - start.x, current.y - start.y) >= 4 else { return }

    let urls = dragURLsProvider()
    guard !urls.isEmpty else { return }
    didStartDrag = true

    let draggingItems: [NSDraggingItem] = urls.enumerated().map { index, url in
      let dragItem = NSDraggingItem(pasteboardWriter: url as NSURL)
      let preview = previewImageProvider(url)
      let size = NSSize(width: 56, height: 46)
      let offset = CGFloat(min(index, 4)) * 4
      let origin = NSPoint(
        x: (bounds.width - size.width) * 0.5 + offset,
        y: (bounds.height - size.height) * 0.5 - offset
      )
      dragItem.setDraggingFrame(NSRect(origin: origin, size: size), contents: preview)
      return dragItem
    }

    beginDraggingSession(with: draggingItems, event: event, source: self)
  }

  override func mouseUp(with event: NSEvent) {
    if !didStartDrag {
      if event.clickCount >= 2 {
        onOpen()
      } else {
        onToggleSelect()
      }
    }
    mouseDownPoint = nil
    didStartDrag = false
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    let menu = NSMenu()
    menu.delegate = self

    let copyItem = NSMenuItem(title: "拷贝", action: #selector(handleCopy), keyEquivalent: "c")
    copyItem.keyEquivalentModifierMask = [.command]
    copyItem.target = self
    menu.addItem(copyItem)

    let openItem = NSMenuItem(title: "打开", action: #selector(handleOpen), keyEquivalent: "")
    openItem.target = self
    menu.addItem(openItem)

    let revealItem = NSMenuItem(title: "在 Finder 中显示", action: #selector(handleReveal), keyEquivalent: "")
    revealItem.target = self
    menu.addItem(revealItem)

    menu.addItem(.separator())

    let renameItem = NSMenuItem(title: "重命名", action: #selector(handleRename), keyEquivalent: "")
    renameItem.target = self
    menu.addItem(renameItem)

    let removeItem = NSMenuItem(title: "从托盘移除", action: #selector(handleRemove), keyEquivalent: "")
    removeItem.target = self
    menu.addItem(removeItem)

    let airDropItem = NSMenuItem(title: "使用隔空投送发送", action: #selector(handleAirDrop), keyEquivalent: "")
    airDropItem.target = self
    menu.addItem(airDropItem)

    return menu
  }

  // MARK: - NSMenuDelegate

  func menuWillOpen(_ menu: NSMenu) {
    onMenuVisibilityChanged(true)
  }

  func menuDidClose(_ menu: NSMenu) {
    onMenuVisibilityChanged(false)
  }

  // MARK: - NSDraggingSource

  func draggingSession(
    _ session: NSDraggingSession,
    sourceOperationMaskFor context: NSDraggingContext
  ) -> NSDragOperation {
    context == .outsideApplication ? [.copy, .move, .link, .generic] : [.copy, .move]
  }

  func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
    onDraggingChanged(true)
  }

  func draggingSession(
    _ session: NSDraggingSession,
    endedAt screenPoint: NSPoint,
    operation: NSDragOperation
  ) {
    onDraggingChanged(false)
  }

  // MARK: - Menu Actions

  @objc private func handleCopy() { onCopy() }
  @objc private func handleOpen() { onOpen() }
  @objc private func handleReveal() { onRevealInFinder() }
  @objc private func handleRename() { onRename() }
  @objc private func handleRemove() { onRemove() }
  @objc private func handleAirDrop() { onAirDrop() }
}
