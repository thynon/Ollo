import AppKit
import CoreGraphics
import SwiftUI

/// Pure geometry helper for docking the `540 × 110 pt` floating drag helper directly
/// underneath System Settings with `24 pt` of top transparent overflow space for the
/// upward-stretching blue arrow.
enum OlloAccessibilityGuideLayout {
  static let cardWidth: CGFloat = 540
  static let cardHeight: CGFloat = 110
  static let arrowOverflowHeight: CGFloat = 24
  static let panelSize = NSSize(width: cardWidth, height: cardHeight + arrowOverflowHeight)
  static let gapBelowSystemSettings: CGFloat = 14

  /// Converts a top-left-origin CoreGraphics window rect for System Settings into the
  /// AppKit bottom-left-origin frame origin for the floating helper panel.
  static func panelOrigin(
    systemSettingsCGFrame: CGRect?,
    primaryScreenMaxY: CGFloat,
    visibleFrame: CGRect,
    panelSize: NSSize = Self.panelSize
  ) -> CGPoint {
    let rawX: CGFloat
    let rawY: CGFloat

    if let cgFrame = systemSettingsCGFrame, cgFrame.width > 200, cgFrame.height > 200 {
      // Flip CoreGraphics top-left Y into AppKit bottom-left Y.
      let appKitBottomY = primaryScreenMaxY - cgFrame.maxY
      // Align right edge to System Settings right content area so `<` slightly overlaps sidebar edge
      // and the blue arrow + app icon sit directly beneath the Accessibility table.
      let desiredX = cgFrame.maxX - panelSize.width - 12
      // Visible card top sits `gapBelowSystemSettings` below System Settings' bottom edge.
      // Because the panel has `arrowOverflowHeight` transparent space above the visible card,
      // shift the panel origin up by `arrowOverflowHeight` so the visible card lands exactly right.
      let desiredCardBottomY = appKitBottomY - gapBelowSystemSettings - cardHeight
      rawX = desiredX
      rawY = desiredCardBottomY
    } else {
      rawX = visibleFrame.maxX - panelSize.width - 28
      rawY = visibleFrame.minY + max(48, (visibleFrame.height - panelSize.height) * 0.22)
    }

    let minX = visibleFrame.minX + 12
    let maxX = max(minX, visibleFrame.maxX - panelSize.width - 12)
    let minY = visibleFrame.minY + 12
    let maxY = max(minY, visibleFrame.maxY - panelSize.height - 12)

    return CGPoint(
      x: min(max(rawX, minX), maxX).rounded(),
      y: min(max(rawY, minY), maxY).rounded()
    )
  }

  /// Finds the primary visible window frame (in CoreGraphics top-left coordinates) of macOS System Settings.
  static func systemSettingsWindowCGFrame() -> CGRect? {
    let running = NSRunningApplication.runningApplications(
      withBundleIdentifier: "com.apple.systempreferences"
    )
    guard let pid = running.first?.processIdentifier else { return nil }
    guard
      let list = CGWindowListCopyWindowInfo(
        [.optionOnScreenOnly, .excludeDesktopElements],
        kCGNullWindowID
      ) as? [[String: Any]]
    else { return nil }

    var bestRect: CGRect?
    for info in list {
      guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
        ownerPID == pid,
        let layer = info[kCGWindowLayer as String] as? Int,
        layer == 0,
        let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
        let rect = CGRect(dictionaryRepresentation: boundsDict),
        rect.width >= 300,
        rect.height >= 260
      else { continue }

      if let current = bestRect {
        if rect.width * rect.height > current.width * current.height {
          bestRect = rect
        }
      } else {
        bestRect = rect
      }
    }
    return bestRect
  }
}

@MainActor
private final class OlloAccessibilityGuideModel: ObservableObject {
  @Published var isVisible = false
  @Published var isDragging = false
  @Published var hidesArrow = false
  @Published var arrowBounceTrigger = 0

  func resetForEntrance() {
    isVisible = false
    isDragging = false
    hidesArrow = false
  }
}

/// Floating drag helper panel replicating the polished macOS onboarding helper:
/// - Docks right below System Settings with `24 pt` transparent top overflow so the
///   white-outlined blue arrow can stretch past the card's top border on click.
/// - Diagonal fly-in entrance, hollowed-out slot during drag, `0.16s` fade-out on drop,
///   and automatic return to Ollo Settings once Accessibility is granted.
@MainActor
final class OlloAccessibilityGuidePanelController: NSObject, NSWindowDelegate {
  static let shared = OlloAccessibilityGuidePanelController()

  private var panel: NSPanel?
  private let model = OlloAccessibilityGuideModel()
  private var pollTask: Task<Void, Never>?
  private var dockFollowUpTask: Task<Void, Never>?
  private var dismissTask: Task<Void, Never>?
  private weak var observedStore: OlloAgentStore?

  func show(store: OlloAgentStore, relativeTo anchorWindow: NSWindow? = nil) {
    observedStore = store
    dismissTask?.cancel()
    dismissTask = nil
    dockFollowUpTask?.cancel()
    dockFollowUpTask = nil

    store.refreshAccessibilityStatus()
    guard !store.isAccessibilityTrusted else {
      store.isAwaitingAccessibilityGuide = false
      return
    }
    store.isAwaitingAccessibilityGuide = true

    let targetPanel: NSPanel
    if let existing = panel {
      targetPanel = existing
    } else {
      let created = makePanel(store: store)
      panel = created
      targetPanel = created
    }

    model.resetForEntrance()
    positionPanel(targetPanel, relativeTo: anchorWindow, animated: false)
    targetPanel.alphaValue = 1
    targetPanel.orderFrontRegardless()

    // Trigger diagonal fly-in + scale + fade animation on next runloop tick.
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      withAnimation(.timingCurve(0.16, 1.0, 0.3, 1.0, duration: 0.70)) {
        self.model.isVisible = true
      }
    }

    // System Settings may take ~0.3-0.7s to finish opening; gently re-dock under it once visible.
    dockFollowUpTask = Task { [weak self, weak anchorWindow] in
      for delayMs in [320, 750] {
        try? await Task.sleep(for: .milliseconds(delayMs))
        guard !Task.isCancelled, let self, let panel = self.panel, panel.isVisible else { return }
        if OlloAccessibilityGuideLayout.systemSettingsWindowCGFrame() != nil {
          self.positionPanel(panel, relativeTo: anchorWindow, animated: true)
          break
        }
      }
    }

    startPolling(store: store, continueAfterHidden: false)
  }

  /// User clicked `<` to return to Ollo Settings.
  func returnToSettings() {
    observedStore?.isAwaitingAccessibilityGuide = false
    fadeOutAndHide(keepPollingForGrant: false) {
      OlloSettingsWindowController.shared.showWindow(section: .permissions)
    }
  }

  /// User dropped `Ollo.app` onto System Settings: immediately hide arrow, smoothly fade out helper,
  /// and keep polling briefly so Settings automatically updates to `已完成 ✓` and returns to front.
  func handleSuccessfulDrop() {
    model.hidesArrow = true
    fadeOutAndHide(keepPollingForGrant: true)
  }

  func close() {
    stopPolling()
    dockFollowUpTask?.cancel()
    dockFollowUpTask = nil
    dismissTask?.cancel()
    dismissTask = nil
    observedStore?.isAwaitingAccessibilityGuide = false
    panel?.orderOut(nil)
  }

  func windowWillClose(_ notification: Notification) {
    stopPolling()
    dockFollowUpTask?.cancel()
    dockFollowUpTask = nil
  }

  private func fadeOutAndHide(
    keepPollingForGrant: Bool,
    completion: (() -> Void)? = nil
  ) {
    dockFollowUpTask?.cancel()
    dockFollowUpTask = nil
    dismissTask?.cancel()

    guard let panel, panel.isVisible else {
      if !keepPollingForGrant { stopPolling() }
      completion?()
      return
    }

    NSAnimationContext.runAnimationGroup { context in
      context.duration = 0.16
      context.timingFunction = CAMediaTimingFunction(name: .easeOut)
      panel.animator().alphaValue = 0
    } completionHandler: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self else { return }
        panel.orderOut(nil)
        panel.alphaValue = 1
        self.model.isVisible = false
        self.model.isDragging = false
        if keepPollingForGrant, let store = self.observedStore {
          self.startPolling(store: store, continueAfterHidden: true)
        } else {
          self.stopPolling()
        }
        completion?()
      }
    }
  }

  private func makePanel(store: OlloAgentStore) -> NSPanel {
    let size = OlloAccessibilityGuideLayout.panelSize
    let panel = NSPanel(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    panel.isOpaque = false
    panel.backgroundColor = .clear
    // Draw shadow on the inner card so the top 24 pt transparent overflow zone stays spotless.
    panel.hasShadow = false
    panel.level = .floating
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.isFloatingPanel = true
    panel.becomesKeyOnlyIfNeeded = true
    panel.isMovableByWindowBackground = false
    panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    panel.identifier = NSUserInterfaceItemIdentifier("OlloAccessibilityGuidePanel")
    panel.delegate = self

    let hostingView = NSHostingView(
      rootView: OlloAccessibilityGuideHelperView(
        store: store,
        model: model,
        onBack: { [weak self] in self?.returnToSettings() },
        onSuccessfulDrop: { [weak self] in self?.handleSuccessfulDrop() }
      )
    )
    hostingView.sizingOptions = []
    hostingView.frame = NSRect(origin: .zero, size: size)
    panel.contentView = hostingView
    return panel
  }

  private func positionPanel(_ panel: NSPanel, relativeTo anchorWindow: NSWindow?, animated: Bool) {
    let primaryMaxY = NSScreen.screens.first?.frame.maxY ?? NSScreen.main?.frame.maxY ?? 982
    let settingsCGFrame = OlloAccessibilityGuideLayout.systemSettingsWindowCGFrame()
    let targetScreen =
      screenContaining(cgRect: settingsCGFrame, primaryMaxY: primaryMaxY)
      ?? anchorWindow?.screen
      ?? NSScreen.main
      ?? NSScreen.screens.first
    guard let visibleFrame = targetScreen?.visibleFrame else {
      panel.center()
      return
    }

    let origin = OlloAccessibilityGuideLayout.panelOrigin(
      systemSettingsCGFrame: settingsCGFrame,
      primaryScreenMaxY: primaryMaxY,
      visibleFrame: visibleFrame,
      panelSize: panel.frame.size
    )
    let targetFrame = NSRect(origin: origin, size: panel.frame.size)
    if animated {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.28
        context.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.3, 1.0)
        panel.animator().setFrame(targetFrame, display: true)
      }
    } else {
      panel.setFrame(targetFrame, display: true)
    }
  }

  private func screenContaining(cgRect: CGRect?, primaryMaxY: CGFloat) -> NSScreen? {
    guard let cgRect else { return nil }
    let center = CGPoint(x: cgRect.midX, y: primaryMaxY - cgRect.midY)
    return NSScreen.screens.first(where: { $0.frame.contains(center) })
  }

  private func startPolling(store: OlloAgentStore, continueAfterHidden: Bool) {
    pollTask?.cancel()
    let maxIterations = continueAfterHidden ? 75 : 600
    pollTask = Task { [weak self, weak store] in
      for _ in 0..<maxIterations {
        try? await Task.sleep(for: .milliseconds(600))
        guard !Task.isCancelled, let self, let store else { return }
        if !continueAfterHidden && self.panel?.isVisible != true {
          return
        }
        let wasTrusted = store.isAccessibilityTrusted
        store.refreshAccessibilityStatus()
        if !wasTrusted && store.isAccessibilityTrusted {
          store.isAwaitingAccessibilityGuide = false
          store.runDiagnosticScanNow()
          self.fadeOutAndHide(keepPollingForGrant: false) {
            OlloSettingsWindowController.shared.showWindow(section: .permissions)
          }
          return
        }
      }
      await MainActor.run { [weak self] in
        self?.observedStore?.isAwaitingAccessibilityGuide = false
      }
    }
  }

  private func stopPolling() {
    pollTask?.cancel()
    pollTask = nil
  }
}

// MARK: - Floating Helper SwiftUI Content

private struct OlloAccessibilityGuideHelperView: View {
  @ObservedObject var store: OlloAgentStore
  @ObservedObject var model: OlloAccessibilityGuideModel
  let onBack: () -> Void
  let onSuccessfulDrop: () -> Void

  @State private var isBackHovered = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private let cardShape = RoundedRectangle(cornerRadius: 17, style: .continuous)

  var body: some View {
    ZStack(alignment: .bottomLeading) {
      // Dark translucent floating card (`540 × 110 pt`), leaving 24 pt transparent overflow above.
      cardShape
        .fill(Color(red: 0.169, green: 0.176, blue: 0.184).opacity(0.96))
        .overlay {
          cardShape.strokeBorder(Color.white.opacity(0.13), lineWidth: 1)
        }
        .shadow(color: Color.black.opacity(0.45), radius: 14, x: 0, y: 8)
        .frame(
          width: OlloAccessibilityGuideLayout.cardWidth,
          height: OlloAccessibilityGuideLayout.cardHeight
        )

      HStack(spacing: 0) {
        // Left back column (`56 pt` wide, full card height clickable).
        Button(action: onBack) {
          Image(systemName: "chevron.left")
            .font(.system(size: 14.5, weight: .regular))
            .foregroundStyle(Color.white.opacity(isBackHovered ? 0.96 : 0.72))
            .frame(width: 56, height: OlloAccessibilityGuideLayout.cardHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isBackHovered = $0 }
        .help("返回 Ollo 设置")

        // Right instruction + draggable app slot.
        VStack(alignment: .leading, spacing: 9) {
          HStack(alignment: .center, spacing: 10) {
            ZStack(alignment: .bottom) {
              if !model.hidesArrow {
                OlloElasticBlueArrowView(
                  bounceTrigger: model.arrowBounceTrigger,
                  reduceMotion: reduceMotion
                )
              }
            }
            .frame(width: 24, height: 26, alignment: .bottom)
            .padding(.leading, 11)

            instructionText
              .lineLimit(1)
              .truncationMode(.tail)
          }

          OlloDraggableAppBundleCard(
            bundleURL: store.currentAppBundleURL,
            isSlotHollowed: model.isDragging,
            onTapHint: {
              model.arrowBounceTrigger += 1
            },
            onDoubleClick: {
              store.revealCurrentAppInFinder()
            },
            onDraggingChanged: { dragging in
              withAnimation(.easeOut(duration: 0.12)) {
                model.isDragging = dragging
              }
            },
            onDropResult: { accepted in
              if accepted {
                onSuccessfulDrop()
              } else {
                withAnimation(.easeOut(duration: 0.15)) {
                  model.isDragging = false
                }
              }
            }
          )
          .frame(maxWidth: .infinity)
          .frame(height: 42)
        }
        .padding(.top, 12)
        .padding(.bottom, 16)
        .padding(.trailing, 18)
      }
      .frame(
        width: OlloAccessibilityGuideLayout.cardWidth,
        height: OlloAccessibilityGuideLayout.cardHeight,
        alignment: .topLeading
      )
    }
    .frame(
      width: OlloAccessibilityGuideLayout.panelSize.width,
      height: OlloAccessibilityGuideLayout.panelSize.height,
      alignment: .bottomLeading
    )
    .offset(
      x: (model.isVisible || reduceMotion) ? 0 : -92,
      y: (model.isVisible || reduceMotion) ? 0 : -32
    )
    .scaleEffect((model.isVisible || reduceMotion) ? 1.0 : 0.90, anchor: .topLeading)
    .opacity(model.isVisible ? 1.0 : 0.0)
  }

  private var instructionText: Text {
    let appName = store.currentAppBundleURL.lastPathComponent
    return Text("拖动 ")
      .font(.system(size: 13, weight: .regular))
      .foregroundStyle(Color(white: 0.62))
      + Text(appName)
      .font(.system(size: 13, weight: .semibold))
      .foregroundStyle(Color(white: 0.95))
      + Text(" 到上方列表中以允许 ")
      .font(.system(size: 13, weight: .regular))
      .foregroundStyle(Color(white: 0.62))
      + Text("辅助功能")
      .font(.system(size: 13, weight: .semibold))
      .foregroundStyle(Color(white: 0.95))
  }
}

// MARK: - White-Outlined Blue Sticker Arrow with Elastic Stretch Bounce

private struct OlloArrowBounceFrame {
  var scaleX: CGFloat = 1.0
  var scaleY: CGFloat = 1.0
}

private struct OlloElasticBlueArrowView: View {
  let bounceTrigger: Int
  let reduceMotion: Bool

  var body: some View {
    if reduceMotion {
      arrowGraphic
    } else {
      arrowGraphic
        .keyframeAnimator(
          initialValue: OlloArrowBounceFrame(),
          trigger: bounceTrigger
        ) { content, value in
          content.scaleEffect(x: value.scaleX, y: value.scaleY, anchor: .bottom)
        } keyframes: { _ in
          KeyframeTrack(\.scaleY) {
            CubicKeyframe(1.81, duration: 0.18)
            CubicKeyframe(0.85, duration: 0.28)
            CubicKeyframe(1.08, duration: 0.22)
            CubicKeyframe(1.00, duration: 0.16)
          }
          KeyframeTrack(\.scaleX) {
            CubicKeyframe(1.22, duration: 0.18)
            CubicKeyframe(0.95, duration: 0.28)
            CubicKeyframe(1.03, duration: 0.22)
            CubicKeyframe(1.00, duration: 0.16)
          }
        }
    }
  }

  private var arrowGraphic: some View {
    ZStack {
      // Crisp 1.8 pt white outer sticker outline behind the blue fill.
      OlloStickerUpArrowShape()
        .stroke(Color.white, style: StrokeStyle(lineWidth: 3.6, lineCap: .round, lineJoin: .round))
      OlloStickerUpArrowShape()
        .fill(Color(red: 0.0, green: 0.533, blue: 1.0))
    }
    .frame(width: 22, height: 26)
    .shadow(color: Color.black.opacity(0.28), radius: 3, x: 0, y: 1.5)
  }
}

private struct OlloStickerUpArrowShape: Shape {
  func path(in rect: CGRect) -> Path {
    let w = rect.width
    let h = rect.height
    var path = Path()
    // Tip at top center, bold winged arrowhead, stout shaft to bottom.
    path.move(to: CGPoint(x: w * 0.50, y: h * 0.06))
    path.addLine(to: CGPoint(x: w * 0.92, y: h * 0.48))
    path.addLine(to: CGPoint(x: w * 0.67, y: h * 0.48))
    path.addLine(to: CGPoint(x: w * 0.67, y: h * 0.94))
    path.addLine(to: CGPoint(x: w * 0.33, y: h * 0.94))
    path.addLine(to: CGPoint(x: w * 0.33, y: h * 0.48))
    path.addLine(to: CGPoint(x: w * 0.08, y: h * 0.48))
    path.closeSubpath()
    return path
  }
}

// MARK: - Native AppKit Draggable App Slot (Hollows Out While Dragging)

struct OlloDraggableAppBundleCard: NSViewRepresentable {
  let bundleURL: URL
  let isSlotHollowed: Bool
  let onTapHint: () -> Void
  let onDoubleClick: () -> Void
  let onDraggingChanged: (Bool) -> Void
  let onDropResult: (Bool) -> Void

  func makeNSView(context: Context) -> OlloDraggableAppBundleNSView {
    let view = OlloDraggableAppBundleNSView(
      bundleURL: bundleURL,
      onTapHint: onTapHint,
      onDoubleClick: onDoubleClick,
      onDraggingChanged: onDraggingChanged,
      onDropResult: onDropResult
    )
    view.setSlotHollowed(isSlotHollowed)
    return view
  }

  func updateNSView(_ nsView: OlloDraggableAppBundleNSView, context: Context) {
    nsView.bundleURL = bundleURL
    nsView.onTapHint = onTapHint
    nsView.onDoubleClick = onDoubleClick
    nsView.onDraggingChanged = onDraggingChanged
    nsView.onDropResult = onDropResult
    nsView.setSlotHollowed(isSlotHollowed)
  }

  func sizeThatFits(
    _ proposal: ProposedViewSize,
    nsView: OlloDraggableAppBundleNSView,
    context: Context
  ) -> CGSize? {
    CGSize(width: proposal.width ?? 458, height: proposal.height ?? 42)
  }
}

final class OlloDraggableAppBundleNSView: NSView, NSDraggingSource {
  var bundleURL: URL {
    didSet {
      guard oldValue != bundleURL else { return }
      refreshBundleMetadata()
    }
  }
  var onTapHint: () -> Void
  var onDoubleClick: () -> Void
  var onDraggingChanged: (Bool) -> Void
  var onDropResult: (Bool) -> Void

  private let iconView = NSImageView()
  private let nameLabel = NSTextField(labelWithString: "")

  private var mouseDownPoint: NSPoint?
  private var didStartDrag = false
  private var isClosedHandPushed = false
  private var isHovered = false
  private var isHollowed = false
  private var trackingAreaRef: NSTrackingArea?

  init(
    bundleURL: URL,
    onTapHint: @escaping () -> Void = {},
    onDoubleClick: @escaping () -> Void = {},
    onDraggingChanged: @escaping (Bool) -> Void = { _ in },
    onDropResult: @escaping (Bool) -> Void = { _ in }
  ) {
    self.bundleURL = bundleURL
    self.onTapHint = onTapHint
    self.onDoubleClick = onDoubleClick
    self.onDraggingChanged = onDraggingChanged
    self.onDropResult = onDropResult
    super.init(frame: .zero)
    wantsLayer = true
    setupSubviews()
    refreshBundleMetadata()
    applySlotStyling()
  }

  required init?(coder: NSCoder) { nil }

  deinit {
    if isClosedHandPushed {
      NSCursor.pop()
    }
  }

  override var intrinsicContentSize: NSSize {
    NSSize(width: NSView.noIntrinsicMetric, height: 42)
  }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
    true
  }

  override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool {
    true
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let existing = trackingAreaRef {
      removeTrackingArea(existing)
    }
    let area = NSTrackingArea(
      rect: bounds,
      options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
      owner: self,
      userInfo: nil
    )
    addTrackingArea(area)
    trackingAreaRef = area
  }

  override func resetCursorRects() {
    addCursorRect(bounds, cursor: .openHand)
  }

  override func mouseEntered(with event: NSEvent) {
    isHovered = true
    applySlotStyling()
  }

  override func mouseExited(with event: NSEvent) {
    isHovered = false
    applySlotStyling()
  }

  override func mouseDown(with event: NSEvent) {
    NSApp.preventWindowOrdering()
    mouseDownPoint = convert(event.locationInWindow, from: nil)
    didStartDrag = false
    if !isClosedHandPushed {
      NSCursor.closedHand.push()
      isClosedHandPushed = true
    }
  }

  override func mouseDragged(with event: NSEvent) {
    guard !didStartDrag, let start = mouseDownPoint else { return }
    let current = convert(event.locationInWindow, from: nil)
    let distance = hypot(current.x - start.x, current.y - start.y)
    guard distance >= 3 else { return }

    didStartDrag = true
    popClosedHandIfNeeded()

    let item = Self.makeDraggingItem(for: bundleURL, originInView: iconView.frame.origin)
    beginDraggingSession(with: [item], event: event, source: self)
  }

  override func mouseUp(with event: NSEvent) {
    popClosedHandIfNeeded()
    if !didStartDrag {
      if event.clickCount == 2 {
        onDoubleClick()
      } else {
        // Clicking without dragging triggers the upward blue arrow elastic stretch hint.
        onTapHint()
      }
    }
    mouseDownPoint = nil
    didStartDrag = false
  }

  func draggingSession(
    _ session: NSDraggingSession,
    sourceOperationMaskFor context: NSDraggingContext
  ) -> NSDragOperation {
    context == .outsideApplication ? [.copy, .link, .generic] : .copy
  }

  func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
    setSlotHollowed(true)
    onDraggingChanged(true)
  }

  func draggingSession(
    _ session: NSDraggingSession,
    endedAt screenPoint: NSPoint,
    operation: NSDragOperation
  ) {
    let accepted = !operation.isEmpty
    if !accepted {
      setSlotHollowed(false)
    }
    onDraggingChanged(false)
    onDropResult(accepted)
  }

  func setSlotHollowed(_ hollowed: Bool) {
    guard isHollowed != hollowed else { return }
    isHollowed = hollowed
    iconView.alphaValue = hollowed ? 0 : 1
    nameLabel.alphaValue = hollowed ? 0 : 1
    applySlotStyling()
  }

  static func makeDraggingItem(for bundleURL: URL, originInView: NSPoint = .zero) -> NSDraggingItem {
    let icon = NSWorkspace.shared.icon(forFile: bundleURL.path)
    icon.size = NSSize(width: 56, height: 56)
    let item = NSDraggingItem(pasteboardWriter: bundleURL as NSURL)
    item.setDraggingFrame(NSRect(origin: originInView, size: icon.size), contents: icon)
    return item
  }

  private func popClosedHandIfNeeded() {
    guard isClosedHandPushed else { return }
    NSCursor.pop()
    isClosedHandPushed = false
  }

  private func setupSubviews() {
    iconView.imageScaling = .scaleProportionallyUpOrDown
    iconView.translatesAutoresizingMaskIntoConstraints = false

    nameLabel.font = .systemFont(ofSize: 13.5, weight: .medium)
    nameLabel.textColor = NSColor(white: 0.92, alpha: 1.0)
    nameLabel.usesSingleLineMode = true
    nameLabel.lineBreakMode = .byTruncatingTail
    nameLabel.cell?.truncatesLastVisibleLine = true
    nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    nameLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
    nameLabel.translatesAutoresizingMaskIntoConstraints = false

    addSubview(iconView)
    addSubview(nameLabel)

    NSLayoutConstraint.activate([
      // Center of iconView sits at x = 10 + 13 = 23 pt, directly below the blue arrow tip.
      iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
      iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
      iconView.widthAnchor.constraint(equalToConstant: 26),
      iconView.heightAnchor.constraint(equalToConstant: 26),

      nameLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 10),
      nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
      nameLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
  }

  private func refreshBundleMetadata() {
    let icon = NSWorkspace.shared.icon(forFile: bundleURL.path)
    icon.size = NSSize(width: 26, height: 26)
    iconView.image = icon
    nameLabel.stringValue = bundleURL.lastPathComponent
    toolTip = "按住并拖动 \(bundleURL.lastPathComponent) 到上方「系统设置 → 辅助功能」列表；双击在访达中定位"
  }

  private func applySlotStyling() {
    guard let layer else { return }
    layer.cornerRadius = 10
    layer.borderWidth = 1
    if isHollowed {
      layer.backgroundColor = NSColor(red: 0.135, green: 0.142, blue: 0.150, alpha: 0.88).cgColor
      layer.borderColor = NSColor.white.withAlphaComponent(0.09).cgColor
    } else if isHovered {
      layer.backgroundColor = NSColor(red: 0.210, green: 0.218, blue: 0.228, alpha: 0.96).cgColor
      layer.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
    } else {
      layer.backgroundColor = NSColor(red: 0.165, green: 0.175, blue: 0.182, alpha: 0.95).cgColor
      layer.borderColor = NSColor.white.withAlphaComponent(0.11).cgColor
    }
  }
}
