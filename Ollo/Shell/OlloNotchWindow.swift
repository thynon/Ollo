import AppKit

final class OlloNotchWindow: NSPanel {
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
    ignoresMouseEvents = true
    hasShadow = false
    level = .mainMenu + 3
    collectionBehavior = [.fullScreenAuxiliary, .canJoinAllSpaces, .ignoresCycle, .stationary]
    isReleasedWhenClosed = false
    animationBehavior = .none
  }

  /// Enabled only while expanded so interactive Q&A text fields can receive typing
  /// without activating the app or stealing focus when collapsed/hovering.
  var allowsKeyInput = false

  override var canBecomeKey: Bool { allowsKeyInput }
  override var canBecomeMain: Bool { false }

  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
    frameRect
  }
}
