import AppKit
import SwiftUI

final class OlloDeskTimerWindow: NSPanel {
  var allowsKeyInput = false

  init(frame: CGRect) {
    super.init(
      contentRect: frame,
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    isFloatingPanel = true
    hidesOnDeactivate = false
    acceptsMouseMovedEvents = true
    isOpaque = false
    backgroundColor = .clear
    isMovable = false
    hasShadow = false
    level = .floating
    collectionBehavior = [.canJoinAllSpaces, .ignoresCycle, .stationary]
    isReleasedWhenClosed = false
    animationBehavior = .none
  }

  override var canBecomeKey: Bool { allowsKeyInput }
  override var canBecomeMain: Bool { false }

  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
    frameRect
  }
}

@MainActor
final class OlloDeskTimerWindowController: ObservableObject {
  static let shared = OlloDeskTimerWindowController()

  private enum Keys {
    static let centerX = "OlloDeskTimer.centerX"
    static let centerY = "OlloDeskTimer.centerY"
    static let dockEdge = "OlloDeskTimer.dockEdge"
  }

  @Published private(set) var dockEdge = UserDefaults.standard.string(forKey: Keys.dockEdge)
    .flatMap(OlloDeskTimerDockEdge.init) ?? .bottom

  private var window: OlloDeskTimerWindow?
  private var motion: OlloTimerDockMotion?
  private var target: OlloTimerDockMotion.Target?
  private var bounds: CGRect = .zero
  private var grabOffset: CGSize?
  private var contactGap: CGFloat?
  private var displayLink: CADisplayLink?
  private var stripWidth: CGFloat = 0
  private var pointerMonitors: [Any] = []

  func syncVisibility(enabled: Bool) {
    if enabled { show() } else { hide() }
  }

  func show() {
    guard let frame = restorePlacement() else { return }
    if let window {
      window.setFrame(frame, display: true)
      window.orderFrontRegardless()
      trackPointer()
      return
    }

    let panel = OlloDeskTimerWindow(frame: frame)
    let rootView = OlloDeskTimerBarView(
      store: OlloDeskTimerStore.shared,
      onKeyInputNeeded: { [weak panel] needsKey in
        panel?.allowsKeyInput = needsKey
        if needsKey { panel?.makeKey() } else { panel?.resignKey() }
      },
      onBarDragChanged: { [weak self] start in self?.drag(from: start) },
      onBarDragEnded: { [weak self] in self?.endDrag() },
      onStripWidthChanged: { [weak self] width in
        self?.stripWidth = width
        self?.updateHitRegion()
      }
    )
    let host = NSHostingView(rootView: rootView)
    host.sizingOptions = []
    panel.contentView = host
    panel.orderFrontRegardless()
    window = panel
    trackPointer()
  }

  func hide() {
    pointerMonitors.forEach(NSEvent.removeMonitor)
    pointerMonitors.removeAll()
    stopMotion()
    window?.orderOut(nil)
  }

  func reposition() {
    guard let window, window.isVisible, let frame = restorePlacement() else { return }
    window.setFrame(frame, display: true)
    updateHitRegion()
  }

  private func trackPointer() {
    if pointerMonitors.isEmpty {
      let local = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
        self?.updateHitRegion()
        return event
      }
      let global = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
        self?.updateHitRegion()
      }
      pointerMonitors = [local, global].compactMap { $0 }
    }
    updateHitRegion()
  }

  private func updateHitRegion() {
    guard let window, grabOffset == nil, NSEvent.pressedMouseButtons == 0 else { return }
    let mouse = window.mouseLocationOutsideOfEventStream
    let local = CGPoint(x: mouse.x, y: window.frame.height - mouse.y)
    let region = OlloDeskTimerStore.shared.layout.interactiveRect(stripWidth: stripWidth)
    let ignore = !region.contains(local)
    if window.ignoresMouseEvents != ignore { window.ignoresMouseEvents = ignore }
  }

  private func drag(from start: CGPoint) {
    guard let window, let motion, let target else { return }
    if grabOffset == nil {
      grabOffset = CGSize(width: motion.center.x - start.x, height: motion.center.y - start.y)
    }
    guard let grabOffset else { return }
    let mouse = NSEvent.mouseLocation
    let point = CGPoint(x: mouse.x + grabOffset.width, y: mouse.y + grabOffset.height)
    let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? window.screen
    let nextBounds = screen.map(Self.dockingBounds) ?? bounds
    let changedScreen = nextBounds != bounds
    let next = OlloTimerDockMotion.target(
      for: point, in: nextBounds, previousEdge: changedScreen ? .floating : target.edge,
      contactGap: contactGap
    )
    if next.edge != target.edge || changedScreen {
      contactGap = next.edge == .floating ? nil : next.edge.clearance(at: point, in: nextBounds)
      NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
    }
    if let contactGap {
      self.contactGap = max(
        next.edge.restingGap, min(contactGap, next.edge.clearance(at: point, in: nextBounds)))
    }
    bounds = nextBounds
    move(to: next, immediately: changedScreen)
  }

  private func endDrag() {
    grabOffset = nil
    contactGap = nil
    guard let target else { return }
    let final = OlloTimerDockMotion.settled(at: target.center, edge: target.edge, in: bounds)
    move(to: final)
    savePlacement(final)
  }

  /// Explicit placement from Settings also works before the timer has been enabled.
  func place(at edge: OlloDeskTimerDockEdge) {
    guard let screen = window?.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
    let area = Self.dockingBounds(screen)
    let center = CGPoint(x: area.midX, y: area.midY)
    savePlacement(OlloTimerDockMotion.settled(at: center, edge: edge, in: area))
    reposition()
  }

  private func savePlacement(_ final: OlloTimerDockMotion.Target) {
    dockEdge = final.edge
    let defaults = UserDefaults.standard
    defaults.set(final.center.x, forKey: Keys.centerX)
    defaults.set(final.center.y, forKey: Keys.centerY)
    defaults.set(final.edge.rawValue, forKey: Keys.dockEdge)
  }

  private func move(to target: OlloTimerDockMotion.Target, immediately: Bool = false) {
    self.target = target
    guard let window else { return }
    let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    if immediately || reduced {
      displayLink?.invalidate()
      displayLink = nil
      let pose =
        reduced
        ? OlloTimerDockMotion.settled(at: target.center, edge: target.edge, in: bounds) : target
      motion = OlloTimerDockMotion(at: pose, in: bounds)
      present()
    } else if displayLink == nil {
      let link = window.displayLink(target: self, selector: #selector(tick(_:)))
      link.add(to: .main, forMode: .common)
      displayLink = link
    }
  }

  @objc private func tick(_ link: CADisplayLink) {
    guard let target else { return }
    let settled =
      motion?.advance(
        toward: target, in: bounds, elapsed: link.targetTimestamp - link.timestamp
      ) ?? true
    present()
    if settled {
      link.invalidate()
      displayLink = nil
    }
  }

  private func present() {
    guard let window, let motion else { return }
    let (frame, layout) = OlloTimerBarLayout.frameAndLayout(
      for: motion, in: bounds, dragging: grabOffset != nil)
    if OlloDeskTimerStore.shared.layout != layout { OlloDeskTimerStore.shared.layout = layout }
    if window.frame != frame { window.setFrame(frame, display: true) }
    updateHitRegion()
  }

  private func stopMotion() {
    displayLink?.invalidate()
    displayLink = nil
    grabOffset = nil
    contactGap = nil
  }

  private static func dockingBounds(_ screen: NSScreen) -> CGRect {
    // Touch the physical side/bottom bezels, keeping the dial below the menu bar and camera.
    var frame = screen.frame
    frame.size.height =
      min(screen.visibleFrame.maxY, frame.maxY - screen.safeAreaInsets.top) - frame.minY
    return frame
  }

  private func restorePlacement() -> CGRect? {
    stopMotion()
    let defaults = UserDefaults.standard
    let edge = dockEdge
    var saved: CGPoint?
    if let x = defaults.object(forKey: Keys.centerX) as? Double,
      let y = defaults.object(forKey: Keys.centerY) as? Double
    {
      saved = CGPoint(x: x, y: y)
    } else if let x = defaults.object(forKey: "OlloDeskTimer.windowOriginX") as? Double,
      let y = defaults.object(forKey: "OlloDeskTimer.windowOriginY") as? Double
    {
      // Convert the previous 780 x 96 host origin to its visible button center once.
      let inset: CGFloat =
        switch edge {
        case .left: 20
        case .right: 760
        case .bottom: 46
        case .floating: 44
        }
      saved = CGPoint(x: x + inset, y: y + (edge == .bottom ? 20 : 48))
    }
    guard
      let screen = saved.flatMap({ point in NSScreen.screens.first { $0.frame.contains(point) } })
        ?? NSScreen.main ?? NSScreen.screens.first
    else { return nil }
    bounds = Self.dockingBounds(screen)
    let center = saved ?? CGPoint(x: bounds.minX + 86, y: bounds.minY)
    let target = OlloTimerDockMotion.settled(at: center, edge: edge, in: bounds)
    let motion = OlloTimerDockMotion(at: target, in: bounds)
    self.motion = motion
    self.target = target
    let (frame, layout) = OlloTimerBarLayout.frameAndLayout(
      for: motion, in: bounds, dragging: false)
    OlloDeskTimerStore.shared.layout = layout
    return frame
  }
}
