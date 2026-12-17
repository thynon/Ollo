import AppKit
import Combine

enum OlloNotchFeature: String, CaseIterable, Identifiable {
  case home
  case calendar
  case files
  case agent

  var id: String { rawValue }

  var title: String {
    switch self {
    case .home: "主页"
    case .calendar: "日历"
    case .files: "文件"
    case .agent: "Agent"
    }
  }

  var lottieIcon: OlloLottieIconName? {
    switch self {
    case .home: .home
    case .calendar: nil
    case .files: .file
    case .agent: .agent
    }
  }

  var sfSymbolName: String {
    switch self {
    case .home: "house"
    case .calendar: "calendar"
    case .files: "tray"
    case .agent: "sparkles"
    }
  }
}

@MainActor
final class OlloNotchModel: ObservableObject {
  @Published private(set) var state: OlloNotchState = .collapsed {
    didSet {
      if oldValue != state {
        onStateChanged?(state)
      }
    }
  }
  @Published private(set) var selectedFeature: OlloNotchFeature = .home
  @Published private(set) var isPointerInside = false
  @Published private(set) var hasActiveMusic = false
  @Published private(set) var isExternalFileDrag = false
  @Published private(set) var isFilesFloatingPanelEnabled = false
  private(set) var acceptsMouseEvents = false {
    didSet {
      if oldValue != acceptsMouseEvents {
        onMouseEventAcceptanceChanged?(acceptsMouseEvents)
      }
    }
  }
  @Published private(set) var geometry: OlloNotchGeometry

  var isHovering: Bool { state == .hovering }
  var isExpanded: Bool { state == .expanded }
  var hasActiveFilesFloatingPanel: Bool {
    state == .expanded
      && !isExternalFileDrag
      && selectedFeature == .files
      && isFilesFloatingPanelEnabled
  }

  var onMouseEventAcceptanceChanged: ((Bool) -> Void)?
  var onStateChanged: ((OlloNotchState) -> Void)?
  var shouldPreventAutoCollapse: (() -> Bool)?

  private let interaction: OlloInteractionSettings
  private let pointerLocation: () -> CGPoint
  private var closeTask: Task<Void, Never>?
  private var externalDragEndTask: Task<Void, Never>?

  init(
    geometry: OlloNotchGeometry,
    interaction: OlloInteractionSettings? = nil,
    pointerLocation: @escaping () -> CGPoint = { NSEvent.mouseLocation }
  ) {
    self.geometry = geometry
    self.interaction = interaction ?? .shared
    self.pointerLocation = pointerLocation
  }

  deinit {
    closeTask?.cancel()
    externalDragEndTask?.cancel()
  }

  func updateScreenGeometry(_ geometry: OlloNotchGeometry, preserveState: Bool = false) {
    guard self.geometry != geometry else { return }
    self.geometry = geometry
    guard !preserveState else { return }
    cancelCloseTask()
    collapseImmediately()
  }

  func setHasActiveMusic(_ active: Bool) {
    guard hasActiveMusic != active else { return }
    hasActiveMusic = active
  }

  func setFilesFloatingPanelEnabled(_ enabled: Bool) {
    guard isFilesFloatingPanelEnabled != enabled else { return }
    isFilesFloatingPanelEnabled = enabled
    if state == .expanded {
      let point = pointerLocation()
      isPointerInside = containsActivePointer(point, in: .expanded)
      updateMouseEventAcceptance(at: point)
    }
  }

  func updatePointer(_ point: CGPoint) {
    if isExternalFileDrag {
      return
    }
    let isInside = containsActivePointer(point, in: state)
    if state == .collapsed && !isInside && !isPointerInside && !acceptsMouseEvents {
      return
    }
    if isPointerInside != isInside {
      isPointerInside = isInside
    }

    if isInside {
      cancelCloseTask()
      if state == .collapsed {
        state = .hovering
      }
    } else if state != .collapsed {
      scheduleCollapse()
    }
    updateMouseEventAcceptance(at: point)
  }

  func handlePrimaryClick(at point: CGPoint) {
    if containsActivePointer(point, in: state) {
      cancelCloseTask()
      isPointerInside = true
      if state != .expanded {
        if let feature = interaction.openingFeature { selectedFeature = feature }
        state = .expanded
      }
      updateMouseEventAcceptance(at: point)
    } else if state == .expanded {
      collapseImmediately()
    }
  }

  func handleOutsideClick(at point: CGPoint) {
    guard state == .expanded else { return }
    if !containsActivePointer(point, in: .expanded) {
      collapseImmediately()
    }
  }

  func selectFeature(_ feature: OlloNotchFeature) {
    guard selectedFeature != feature else { return }
    selectedFeature = feature
    if state == .expanded {
      let point = pointerLocation()
      isPointerInside = containsActivePointer(point, in: .expanded)
      updateMouseEventAcceptance(at: point)
    }
  }

  /// Auto-expands the notch straight onto the Agent tab when an approval or question arrives.
  func presentAgentInteraction() {
    cancelCloseTask()
    cancelExternalDragEndTask()
    isExternalFileDrag = false
    selectedFeature = .agent
    state = .expanded
    let point = pointerLocation()
    isPointerInside = geometry.containsPointer(point, in: .expanded)
    updateMouseEventAcceptance(at: point)
  }

  /// Auto-expands into the 3-card file drop target overlay when external files are dragged near the notch.
  func beginExternalFileDrag(at point: CGPoint) {
    guard interaction.expandsOnFileDrag else { return }
    cancelCloseTask()
    cancelExternalDragEndTask()
    isExternalFileDrag = true
    isPointerInside = true
    if state != .expanded {
      state = .expanded
    }
    acceptsMouseEvents = true
  }

  func updateExternalFileDrag(at point: CGPoint) {
    guard isExternalFileDrag else { return }
    cancelExternalDragEndTask()
    if !geometry.containsExternalDragActiveRegion(point) {
      endExternalFileDrag(shouldCollapse: true)
    }
  }

  /// Brief grace after mouse-up so SwiftUI `.onDrop` runs first before collapsing an abandoned drag.
  func scheduleExternalFileDragEnd() {
    guard isExternalFileDrag, externalDragEndTask == nil else { return }
    externalDragEndTask = Task { [weak self] in
      do {
        try await Task.sleep(for: .milliseconds(140))
      } catch {
        return
      }
      guard let self else { return }
      self.externalDragEndTask = nil
      if self.isExternalFileDrag {
        self.endExternalFileDrag(shouldCollapse: true)
      }
    }
  }

  func noteExternalFileDropAccepted() {
    cancelExternalDragEndTask()
  }

  func completeExternalFileDrop(_ outcome: OlloExternalFileDropOutcome) {
    cancelExternalDragEndTask()
    switch outcome {
    case .addedToTray, .sentViaAirDrop:
      endExternalFileDrag(shouldCollapse: true)
    case .openedConverter:
      cancelCloseTask()
      isExternalFileDrag = false
      selectedFeature = .files
      state = .expanded
      isPointerInside = true
      acceptsMouseEvents = true
    }
  }

  func endExternalFileDrag(shouldCollapse: Bool) {
    cancelExternalDragEndTask()
    isExternalFileDrag = false
    if shouldCollapse {
      collapseImmediately()
    }
  }

  func collapseImmediately() {
    cancelCloseTask()
    cancelExternalDragEndTask()
    isExternalFileDrag = false
    state = .collapsed
    isPointerInside = false
    acceptsMouseEvents = false
  }

  func stopTracking() {
    cancelCloseTask()
    cancelExternalDragEndTask()
  }

  private func cancelCloseTask() {
    closeTask?.cancel()
    closeTask = nil
  }

  private func cancelExternalDragEndTask() {
    externalDragEndTask?.cancel()
    externalDragEndTask = nil
  }

  private func updateMouseEventAcceptance(at point: CGPoint) {
    if isExternalFileDrag {
      acceptsMouseEvents = true
      return
    }
    let isInCameraBand = geometry.cameraFrame.map { point.x >= $0.minX && point.x <= $0.maxX } == true
    let hoveringOverMenuBar = point.y >= geometry.menuBarBottom && !isInCameraBand
    acceptsMouseEvents = isPointerInside && (
      state == .expanded || (state == .hovering && !hoveringOverMenuBar)
    )
  }

  private func scheduleCollapse() {
    guard closeTask == nil else { return }
    if state == .expanded && shouldPreventAutoCollapse?() == true { return }
    let delayMs = state == .expanded ? interaction.collapseDelay : 100
    closeTask = Task { [weak self, pointerLocation] in
      do {
        try await Task.sleep(for: .milliseconds(delayMs))
      } catch {
        return
      }

      guard let self else { return }
      self.closeTask = nil
      if self.state == .expanded && self.shouldPreventAutoCollapse?() == true { return }
      if !self.containsActivePointer(pointerLocation(), in: self.state) {
        self.collapseImmediately()
      }
    }
  }

  func containsActivePointer(_ point: CGPoint, in targetState: OlloNotchState) -> Bool {
    geometry.containsPointer(
      point,
      in: targetState,
      hasActiveMusic: hasActiveMusic,
      includesFilesFloatingPanel: targetState == .expanded && hasActiveFilesFloatingPanel
    )
  }
}
