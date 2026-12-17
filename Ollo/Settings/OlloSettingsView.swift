import AppKit
import QuartzCore
import SwiftUI

enum OlloSettingsSection: String, CaseIterable, Identifiable {
  case general, appearance
  case home, media, files, timer, integrations, sound
  case permissions, about

  var id: String { rawValue }

  var groupTitle: String? {
    switch self {
    case .general: "灵动岛"
    case .home: "功能"
    case .permissions: "系统"
    default: nil
    }
  }

  var title: String {
    switch self {
    case .general: "通用"
    case .appearance: "外观与尺寸"
    case .home: "主页"
    case .media: "音乐"
    case .files: "文件托盘"
    case .timer: "桌面倒计时"
    case .integrations: "Agent 接入"
    case .sound: "提示音"
    case .permissions: "权限"
    case .about: "关于"
    }
  }

  var symbol: String {
    switch self {
    case .general: "gearshape"
    case .appearance: "slider.horizontal.3"
    case .home: "house"
    case .media: "music.note"
    case .files: "tray"
    case .timer: "timer"
    case .integrations: "sparkles"
    case .sound: "speaker.wave.2"
    case .permissions: "lock.shield"
    case .about: "info.circle"
    }
  }
}

@MainActor
final class OlloSettingsNavigation: ObservableObject {
  @Published var section: OlloSettingsSection = .general
}

enum OlloSettingsSidebarMetrics {
  static let compactWidth: CGFloat = 64
  static let expandedWidth: CGFloat = 176
  static let snapThreshold: CGFloat = (compactWidth + expandedWidth) / 2
  static let rowHeight: CGFloat = 34
  static let rowSpacing: CGFloat = 4
  static let topInset: CGFloat = 10
  static let railVerticalPadding: CGFloat = 0
  static let groupHeight: CGFloat = 20
  static let railCanvasWidth: CGFloat = 24
  static let tooltipHeight: CGFloat = 28

  // Motion tokens adapted from the slack-string vertical nav spec
  static let tabColorDuration: Double = 0.25
  static let pressScale: CGFloat = 0.97
  static let pressDuration: Double = 0.15
  static let pageSlideDuration: Double = 0.26
  static let pageSlideDistance: CGFloat = 10
  static let pageBlurRadius: CGFloat = 5
  static let selectionSwitchBlurRadius: CGFloat = 2.6

  static func railRowCenterY(index: Int) -> CGFloat {
    let headings = OlloSettingsSection.allCases.prefix(index + 1).compactMap(\.groupTitle).count
    return railVerticalPadding + CGFloat(index) * (rowHeight + rowSpacing) + rowHeight / 2
      + CGFloat(headings) * groupHeight
  }

  static func railTotalHeight(itemCount: Int) -> CGFloat {
    guard itemCount > 0 else { return 0 }
    return railRowCenterY(index: itemCount - 1) + rowHeight / 2 + railVerticalPadding
  }

  static func rowCenterY(index: Int, titlebarHeight: CGFloat) -> CGFloat {
    titlebarHeight + topInset + railRowCenterY(index: index)
  }

  static func draggedWidth(baseWidth: CGFloat, translation: CGFloat) -> CGFloat {
    let raw = baseWidth + translation
    if raw < compactWidth {
      return max(compactWidth - 6, compactWidth - (compactWidth - raw) * 0.12)
    }
    if raw > expandedWidth {
      return min(expandedWidth + 14, expandedWidth + (raw - expandedWidth) * 0.12)
    }
    return raw
  }

  static func shouldCollapse(baseWidth: CGFloat, predictedTranslation: CGFloat) -> Bool {
    (baseWidth + predictedTranslation) < snapThreshold
  }

  static func expandProgress(for width: CGFloat) -> CGFloat {
    let span = max(1, expandedWidth - compactWidth)
    return min(1, max(0, (width - compactWidth) / span))
  }

  static func labelOpacity(for width: CGFloat) -> Double {
    let fadeStart: CGFloat = 84
    let fadeEnd: CGFloat = 140
    return Double(min(1, max(0, (width - fadeStart) / (fadeEnd - fadeStart))))
  }

  static func pageSlideOffset(
    for section: OlloSettingsSection,
    selected: OlloSettingsSection,
    reduceMotion: Bool
  ) -> CGFloat {
    guard !reduceMotion,
      let sectionIndex = OlloSettingsSection.allCases.firstIndex(of: section),
      let selectedIndex = OlloSettingsSection.allCases.firstIndex(of: selected)
    else {
      return 0
    }
    if sectionIndex < selectedIndex { return -pageSlideDistance }
    if sectionIndex > selectedIndex { return pageSlideDistance }
    return 0
  }
}

struct OlloSidebarStringPhysics: Equatable {
  static let defaultStiffness: Double = 170
  static let defaultDamping: Double = 11
  static let defaultSlack: CGFloat = 14
  static let anchorX: CGFloat = 6
  static let knotRadius: CGFloat = 3
  static let maxDeltaTime: Double = 0.032
  static let fallbackDeltaTime: Double = 0.016
  static let positionTolerance: Double = 0.1
  static let velocityTolerance: Double = 1.0

  var y: Double
  var velocity: Double = 0
  var target: Double
  let stiffness: Double
  let damping: Double
  let slack: CGFloat

  init(
    initialY: CGFloat,
    stiffness: Double = Self.defaultStiffness,
    damping: Double = Self.defaultDamping,
    slack: CGFloat = Self.defaultSlack
  ) {
    self.y = Double(initialY)
    self.target = Double(initialY)
    self.stiffness = stiffness
    self.damping = damping
    self.slack = slack
  }

  var sag: CGFloat {
    min(
      slack,
      CGFloat(abs(velocity)) * 0.03 + min(slack * 0.5, CGFloat(abs(target - y)) * 0.08)
    )
  }

  var controlX: CGFloat {
    Self.anchorX + sag
  }

  var isSettled: Bool {
    abs(target - y) < Self.positionTolerance && abs(velocity) < Self.velocityTolerance
  }

  mutating func snap(to newTarget: Double) {
    target = newTarget
    y = newTarget
    velocity = 0
  }

  mutating func setTarget(_ newTarget: Double, animate: Bool) {
    if animate {
      target = newTarget
    } else {
      snap(to: newTarget)
    }
  }

  @discardableResult
  mutating func advance(by rawDeltaTime: Double) -> Bool {
    let dt = rawDeltaTime > 0 ? min(Self.maxDeltaTime, rawDeltaTime) : Self.fallbackDeltaTime
    velocity += ((target - y) * stiffness - velocity * damping) * dt
    y += velocity * dt
    if isSettled {
      y = target
      velocity = 0
      return true
    }
    return false
  }

  func stringPath() -> Path {
    let x = controlX
    let endY = CGFloat(y)
    var path = Path()
    path.move(to: CGPoint(x: Self.anchorX, y: 0))
    path.addCurve(
      to: CGPoint(x: Self.anchorX, y: endY),
      control1: CGPoint(x: x, y: endY * 0.35),
      control2: CGPoint(x: x, y: endY * 0.75)
    )
    return path
  }
}

/// Spring-driven jelly glide physics for the persistent sidebar selection backdrop.
/// Stretches subtly along the travel axis while gliding and cushions with a soft squish on arrival.
struct OlloSidebarSelectionPhysics: Equatable {
  static let defaultStiffness: Double = 320
  static let defaultDamping: Double = 22.5
  static let jellyStiffness: Double = 460
  static let jellyDamping: Double = 22
  static let maxStretch: Double = 0.14
  static let maxSquish: Double = 0.055
  static let maxMotionBlur: CGFloat = 2.4
  static let maxDeltaTime: Double = 0.032
  static let fallbackDeltaTime: Double = 0.016
  static let positionTolerance: Double = 0.08
  static let velocityTolerance: Double = 0.8
  static let jellyTolerance: Double = 0.0015

  var y: Double
  var velocity: Double = 0
  var target: Double
  var jelly: Double = 0
  var jellyVelocity: Double = 0
  let stiffness: Double
  let damping: Double

  init(
    initialY: CGFloat,
    stiffness: Double = Self.defaultStiffness,
    damping: Double = Self.defaultDamping
  ) {
    self.y = Double(initialY)
    self.target = Double(initialY)
    self.stiffness = stiffness
    self.damping = damping
  }

  var scaleY: CGFloat {
    CGFloat(1.0 + jelly)
  }

  var scaleX: CGFloat {
    // Area-preserving horizontal counter-scale for subtle jelly feel
    CGFloat(1.0 - jelly * 0.42)
  }

  var motionBlurRadius: CGFloat {
    min(Self.maxMotionBlur, CGFloat(abs(velocity)) * 0.0024)
  }

  var isSettled: Bool {
    abs(target - y) < Self.positionTolerance
      && abs(velocity) < Self.velocityTolerance
      && abs(jelly) < Self.jellyTolerance
      && abs(jellyVelocity) < 0.05
  }

  mutating func snap(to newTarget: Double) {
    target = newTarget
    y = newTarget
    velocity = 0
    jelly = 0
    jellyVelocity = 0
  }

  mutating func setTarget(_ newTarget: Double, animate: Bool) {
    if animate {
      target = newTarget
    } else {
      snap(to: newTarget)
    }
  }

  @discardableResult
  mutating func advance(by rawDeltaTime: Double) -> Bool {
    let dt = rawDeltaTime > 0 ? min(Self.maxDeltaTime, rawDeltaTime) : Self.fallbackDeltaTime
    let displacement = target - y
    let accel = displacement * stiffness - velocity * damping
    velocity += accel * dt
    y += velocity * dt

    let speedStretch = min(Self.maxStretch, abs(velocity) * 0.00018)
    let isBraking = (velocity * accel) < 0
    let brakingSquish: Double = isBraking
      ? min(Self.maxSquish, abs(accel) * 0.0000045)
      : 0
    let targetJelly = max(-Self.maxSquish, min(Self.maxStretch, speedStretch - brakingSquish))

    let jellyAccel = (targetJelly - jelly) * Self.jellyStiffness - jellyVelocity * Self.jellyDamping
    jellyVelocity += jellyAccel * dt
    jelly += jellyVelocity * dt

    if isSettled {
      y = target
      velocity = 0
      jelly = 0
      jellyVelocity = 0
      return true
    }
    return false
  }
}

@MainActor
final class OlloSidebarStringAnimator: ObservableObject {
  @Published private(set) var physics: OlloSidebarStringPhysics
  @Published private(set) var selection: OlloSidebarSelectionPhysics
  private var timer: Timer?
  private var lastTick: CFTimeInterval = 0

  init(initialY: CGFloat) {
    self.physics = OlloSidebarStringPhysics(initialY: initialY)
    self.selection = OlloSidebarSelectionPhysics(initialY: initialY)
  }

  deinit {
    timer?.invalidate()
  }

  func move(to targetY: CGFloat, animate: Bool, reduceMotion: Bool) {
    let nextTarget = Double(targetY)
    if !animate || reduceMotion {
      stop()
      physics.snap(to: nextTarget)
      selection.snap(to: nextTarget)
      return
    }
    physics.setTarget(nextTarget, animate: true)
    selection.setTarget(nextTarget, animate: true)
    if physics.isSettled && selection.isSettled {
      stop()
      physics.snap(to: nextTarget)
      selection.snap(to: nextTarget)
      return
    }
    startLoop()
  }

  func stop() {
    timer?.invalidate()
    timer = nil
  }

  private func startLoop() {
    guard timer == nil else { return }
    lastTick = CACurrentMediaTime()
    let loopTimer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.stepFrame()
      }
    }
    RunLoop.main.add(loopTimer, forMode: .common)
    timer = loopTimer
  }

  private func stepFrame() {
    let now = CACurrentMediaTime()
    let dt = now - lastTick
    lastTick = now
    let stringSettled = physics.advance(by: dt)
    let selectionSettled = selection.advance(by: dt)
    if stringSettled && selectionSettled {
      stop()
    }
  }
}

/// Architectural monochrome slack-string rail on the left edge of the sidebar.
private struct OlloSidebarStringView: View {
  let physics: OlloSidebarStringPhysics
  let railHeight: CGFloat
  let trackColor: Color
  let filamentColor: Color
  let isDark: Bool

  var body: some View {
    Canvas { context, _ in
      let anchorX = OlloSidebarStringPhysics.anchorX
      let knotY = CGFloat(physics.y)

      // 1. Subtle tapered hairline rail track
      var track = Path()
      track.move(to: CGPoint(x: anchorX, y: 0))
      track.addLine(to: CGPoint(x: anchorX, y: railHeight))
      context.stroke(
        track,
        with: .linearGradient(
          Gradient(stops: [
            .init(color: trackColor.opacity(0.35), location: 0.0),
            .init(color: trackColor, location: 0.12),
            .init(color: trackColor, location: 0.88),
            .init(color: trackColor.opacity(0.35), location: 1.0),
          ]),
          startPoint: CGPoint(x: anchorX, y: 0),
          endPoint: CGPoint(x: anchorX, y: railHeight)
        ),
        style: StrokeStyle(lineWidth: 1, lineCap: .round)
      )

      // 2. Monochrome slack string
      context.stroke(
        physics.stringPath(),
        with: .linearGradient(
          Gradient(colors: [
            filamentColor.opacity(0.30),
            filamentColor,
          ]),
          startPoint: CGPoint(x: anchorX, y: 0),
          endPoint: CGPoint(x: anchorX, y: max(1, knotY))
        ),
        style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
      )

      // 3. Soft neutral halo around the knot
      let haloR: CGFloat = 5.5
      let haloRect = CGRect(
        x: anchorX - haloR,
        y: knotY - haloR,
        width: haloR * 2,
        height: haloR * 2
      )
      context.fill(
        Path(ellipseIn: haloRect),
        with: .radialGradient(
          Gradient(colors: [
            filamentColor.opacity(isDark ? 0.20 : 0.15),
            filamentColor.opacity(0.0),
          ]),
          center: CGPoint(x: anchorX, y: knotY),
          startRadius: 1,
          endRadius: haloR
        )
      )

      // 4. Crisp monochrome bead knot
      let r = OlloSidebarStringPhysics.knotRadius
      let knotRect = CGRect(
        x: anchorX - r,
        y: knotY - r,
        width: r * 2,
        height: r * 2
      )
      context.fill(Path(ellipseIn: knotRect), with: .color(filamentColor))
    }
    .frame(width: OlloSettingsSidebarMetrics.railCanvasWidth, height: railHeight)
    .allowsHitTesting(false)
  }
}

/// Pure monochrome outline SF Symbol icon matching the clean minimalist macOS settings aesthetic.
private struct OlloSidebarGlyphIcon: View {
  let section: OlloSettingsSection
  let isSelected: Bool
  let isHovered: Bool
  let isCompact: Bool
  let reduceMotion: Bool

  var body: some View {
    let iconSize: CGFloat = isCompact ? 15 : 14.5
    let glyphColor: Color =
      isSelected
      ? Color.primary
      : (isHovered ? Color.primary.opacity(0.88) : Color.secondary)

    Image(systemName: section.symbol)
      .symbolRenderingMode(.monochrome)
      .font(.system(size: iconSize, weight: isSelected ? .medium : .regular))
      .foregroundStyle(glyphColor)
      .frame(width: 22, height: 22)
      .scaleEffect(reduceMotion ? 1 : (isHovered && !isSelected ? 1.06 : 1.0))
      .animation(
        reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.76),
        value: isHovered
      )
  }
}

/// Clean elevated soft-gray rounded-rectangle selection backdrop matching modern minimalist macOS
/// settings sidebars, with subtle surface sheen and smooth kinetic blur during transitions.
private struct OlloSidebarSelectionBackdrop: View {
  let isDark: Bool

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
    shape
      .fill(
        LinearGradient(
          colors: isDark
            ? [Color.white.opacity(0.125), Color.white.opacity(0.095)]
            : [Color.black.opacity(0.085), Color.black.opacity(0.065)],
          startPoint: .top,
          endPoint: .bottom
        )
      )
      .overlay {
        shape.strokeBorder(
          Color.primary.opacity(isDark ? 0.08 : 0.06),
          lineWidth: 0.5
        )
      }
  }
}

private struct OlloSidebarTabButtonStyle: ButtonStyle {
  let reduceMotion: Bool

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .scaleEffect(
        reduceMotion
          ? 1
          : (configuration.isPressed ? OlloSettingsSidebarMetrics.pressScale : 1),
        anchor: .center
      )
      .animation(
        reduceMotion
          ? nil
          : .timingCurve(
            0.22, 1.0, 0.36, 1.0, duration: OlloSettingsSidebarMetrics.pressDuration),
        value: configuration.isPressed
      )
  }
}

@MainActor
final class OlloSidebarTooltipController: ObservableObject {
  @Published private(set) var visibleSection: OlloSettingsSection?
  @Published private(set) var direction: CGFloat = 0

  let delayDuration: Duration
  let skipDelayDuration: Duration
  private let gapGraceDuration: Duration

  private var isWarm = false
  private var pendingShowTask: Task<Void, Never>?
  private var pendingHideTask: Task<Void, Never>?
  private var cooldownTask: Task<Void, Never>?

  init(
    delayDuration: Duration = .milliseconds(300),
    skipDelayDuration: Duration = .milliseconds(400),
    gapGraceDuration: Duration = .milliseconds(40)
  ) {
    self.delayDuration = delayDuration
    self.skipDelayDuration = skipDelayDuration
    self.gapGraceDuration = gapGraceDuration
  }

  deinit {
    pendingShowTask?.cancel()
    pendingHideTask?.cancel()
    cooldownTask?.cancel()
  }

  static func direction(from previous: OlloSettingsSection?, to next: OlloSettingsSection) -> CGFloat
  {
    guard let previous,
      let prevIdx = OlloSettingsSection.allCases.firstIndex(of: previous),
      let nextIdx = OlloSettingsSection.allCases.firstIndex(of: next),
      prevIdx != nextIdx
    else {
      return 0
    }
    return nextIdx > prevIdx ? 1 : -1
  }

  func hoverChanged(section: OlloSettingsSection, isHovering: Bool, isEnabled: Bool) {
    guard isEnabled else {
      hideImmediately(resetWarm: true)
      return
    }

    if isHovering {
      pendingShowTask?.cancel()
      pendingHideTask?.cancel()
      cooldownTask?.cancel()

      if let current = visibleSection {
        direction = Self.direction(from: current, to: section)
        visibleSection = section
      } else if isWarm {
        direction = 0
        visibleSection = section
      } else {
        let delay = delayDuration
        pendingShowTask = Task { [weak self] in
          try? await Task.sleep(for: delay)
          guard !Task.isCancelled, let self else { return }
          self.direction = 0
          self.isWarm = true
          self.visibleSection = section
        }
      }
    } else {
      pendingShowTask?.cancel()
      guard visibleSection == section else { return }
      pendingHideTask?.cancel()
      let grace = gapGraceDuration
      let skipDelay = skipDelayDuration
      pendingHideTask = Task { [weak self] in
        try? await Task.sleep(for: grace)
        guard !Task.isCancelled, let self, self.visibleSection == section else { return }
        self.visibleSection = nil
        self.isWarm = true
        self.cooldownTask?.cancel()
        self.cooldownTask = Task { [weak self] in
          try? await Task.sleep(for: skipDelay)
          guard !Task.isCancelled, let self, self.visibleSection == nil else { return }
          self.isWarm = false
        }
      }
    }
  }

  func hideImmediately(resetWarm: Bool = false) {
    pendingShowTask?.cancel()
    pendingHideTask?.cancel()
    visibleSection = nil
    if resetWarm {
      cooldownTask?.cancel()
      isWarm = false
    }
  }
}

private struct OlloTooltipRollBlurModifier: ViewModifier {
  let yOffset: CGFloat
  let opacity: Double
  let blurRadius: CGFloat

  func body(content: Content) -> some View {
    content
      .offset(y: yOffset)
      .opacity(opacity)
      .blur(radius: blurRadius)
  }
}

struct OlloHoverCursorModifier: ViewModifier {
  let cursor: NSCursor
  let onHoverChanged: (Bool) -> Void
  @State private var isCursorPushed = false

  func body(content: Content) -> some View {
    content
      .onHover { hovering in
        onHoverChanged(hovering)
        if hovering, !isCursorPushed {
          cursor.push()
          isCursorPushed = true
        } else if !hovering, isCursorPushed {
          NSCursor.pop()
          isCursorPushed = false
        }
      }
      .onDisappear {
        if isCursorPushed {
          NSCursor.pop()
          isCursorPushed = false
        }
      }
  }
}

struct OlloSettingsView: View {
  @ObservedObject var navigation: OlloSettingsNavigation
  var sidebarToggleLeadingOffset: CGFloat = 76
  var titlebarHeight: CGFloat = 38

  @AppStorage("OlloSettings.isSidebarCompact") private var isSidebarCompact = false
  @State private var hoveredSection: OlloSettingsSection?
  @State private var previousSection: OlloSettingsSection?
  @State private var selectionBlurPulse: CGFloat = 0
  @State private var blurResetTask: Task<Void, Never>?
  @State private var isToggleHovered = false
  @State private var isFooterToggleHovered = false
  @State private var isDividerHovered = false
  @State private var dragWidth: CGFloat?
  @State private var dragBaseWidth: CGFloat?
  @StateObject private var tooltipController = OlloSidebarTooltipController()
  @StateObject private var stringAnimator: OlloSidebarStringAnimator
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  init(
    navigation: OlloSettingsNavigation,
    sidebarToggleLeadingOffset: CGFloat = 76,
    titlebarHeight: CGFloat = 38
  ) {
    self.navigation = navigation
    self.sidebarToggleLeadingOffset = sidebarToggleLeadingOffset
    self.titlebarHeight = titlebarHeight
    let initialIndex = OlloSettingsSection.allCases.firstIndex(of: navigation.section) ?? 0
    let initialY = OlloSettingsSidebarMetrics.railRowCenterY(index: initialIndex)
    _stringAnimator = StateObject(wrappedValue: OlloSidebarStringAnimator(initialY: initialY))
  }

  private var selectedSection: OlloSettingsSection { navigation.section }
  private var isDark: Bool { colorScheme == .dark }
  private var shellBackground: Color { isDark ? Color(white: 0.11) : Color(white: 0.962) }
  private var panelBackground: Color { isDark ? Color(white: 0.155) : Color.white }
  private var panelStroke: Color { Color.primary.opacity(isDark ? 0.09 : 0.06) }
  private var railTrackColor: Color { Color.primary.opacity(isDark ? 0.15 : 0.13) }
  private var railFilamentColor: Color { isDark ? Color.white.opacity(0.86) : Color(white: 0.14) }

  private var sidebarSpring: Animation? {
    reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.80)
  }
  private var tooltipSpring: Animation? {
    reduceMotion ? nil : .interpolatingSpring(stiffness: 260, damping: 24)
  }
  private var tabColorAnimation: Animation? {
    reduceMotion
      ? nil
      : .timingCurve(0.22, 1.0, 0.36, 1.0, duration: OlloSettingsSidebarMetrics.tabColorDuration)
  }
  private var pageSlideAnimation: Animation? {
    reduceMotion
      ? nil
      : .timingCurve(0.22, 1.0, 0.36, 1.0, duration: OlloSettingsSidebarMetrics.pageSlideDuration)
  }

  private var currentSidebarWidth: CGFloat {
    dragWidth
      ?? (isSidebarCompact
        ? OlloSettingsSidebarMetrics.compactWidth : OlloSettingsSidebarMetrics.expandedWidth)
  }

  private var expandProgress: CGFloat {
    OlloSettingsSidebarMetrics.expandProgress(for: currentSidebarWidth)
  }

  private var labelOpacity: Double {
    OlloSettingsSidebarMetrics.labelOpacity(for: currentSidebarWidth)
  }

  private var isDraggingSidebar: Bool { dragWidth != nil }

  var body: some View {
    ZStack(alignment: .topLeading) {
      shellBackground

      HStack(spacing: 0) {
        sidebar
          .zIndex(2)

        mainPanel
          .zIndex(1)
      }

      sidebarToggleButton
        .padding(.leading, sidebarToggleLeadingOffset)
        .frame(height: titlebarHeight, alignment: .center)
        .zIndex(3)

      if isSidebarCompact, !isDraggingSidebar, let section = tooltipController.visibleSection,
        let index = OlloSettingsSection.allCases.firstIndex(of: section)
      {
        let centerY = OlloSettingsSidebarMetrics.rowCenterY(
          index: index, titlebarHeight: titlebarHeight)
        compactTooltipPill(for: section, direction: tooltipController.direction)
          .offset(
            x: OlloSettingsSidebarMetrics.compactWidth + 4,
            y: centerY - OlloSettingsSidebarMetrics.tooltipHeight / 2
          )
          .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .leading)))
          .zIndex(4)
      }
    }
    .animation(tooltipSpring, value: tooltipController.visibleSection)
    .ignoresSafeArea(.all, edges: .top)
    .frame(minWidth: 820, minHeight: 600)
    .onAppear {
      moveString(to: selectedSection, animate: false)
    }
    .onDisappear {
      stringAnimator.stop()
      blurResetTask?.cancel()
      blurResetTask = nil
    }
    .onChange(of: navigation.section) { oldSection, newSection in
      moveString(to: newSection, animate: true)
      triggerSelectionBlurTransition(from: oldSection)
    }
    .onChange(of: isSidebarCompact) { _, compact in
      if !compact {
        tooltipController.hideImmediately(resetWarm: true)
      }
    }
    .onChange(of: isDraggingSidebar) { _, dragging in
      if dragging {
        tooltipController.hideImmediately(resetWarm: true)
      }
    }
  }

  private func selectSection(_ section: OlloSettingsSection) {
    guard section != navigation.section else { return }
    navigation.section = section
  }

  private func triggerSelectionBlurTransition(from oldSection: OlloSettingsSection) {
    guard !reduceMotion else {
      selectionBlurPulse = 0
      previousSection = nil
      return
    }
    previousSection = oldSection
    blurResetTask?.cancel()
    withAnimation(.easeOut(duration: 0.06)) {
      selectionBlurPulse = OlloSettingsSidebarMetrics.selectionSwitchBlurRadius
    }
    blurResetTask = Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(85))
      guard !Task.isCancelled else { return }
      withAnimation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.22)) {
        selectionBlurPulse = 0
      }
      try? await Task.sleep(for: .milliseconds(230))
      guard !Task.isCancelled else { return }
      previousSection = nil
    }
  }

  private func moveString(to section: OlloSettingsSection, animate: Bool) {
    let index = OlloSettingsSection.allCases.firstIndex(of: section) ?? 0
    let targetY = OlloSettingsSidebarMetrics.railRowCenterY(index: index)
    stringAnimator.move(to: targetY, animate: animate, reduceMotion: reduceMotion)
  }

  private func toggleSidebar() {
    withAnimation(sidebarSpring) {
      isSidebarCompact.toggle()
    }
  }

  private var sidebar: some View {
    let sections = OlloSettingsSection.allCases
    let railHeight = OlloSettingsSidebarMetrics.railTotalHeight(itemCount: sections.count)
    let progress = expandProgress
    let railLeading: CGFloat = 7 + progress * 3
    let pillLeading: CGFloat = 21 + progress * 5
    let pillTrailing: CGFloat = 9 + progress * 3
    let pillWidth = max(34, currentSidebarWidth - pillLeading - pillTrailing)
    let iconLeadingInset: CGFloat = 6 + progress * 3
    let isCompactVisual = progress < 0.35

    return VStack(alignment: .leading, spacing: 0) {
      ZStack(alignment: .topLeading) {
        OlloSidebarStringView(
          physics: stringAnimator.physics,
          railHeight: railHeight,
          trackColor: railTrackColor,
          filamentColor: railFilamentColor,
          isDark: isDark
        )
        .offset(x: railLeading)

        OlloSidebarSelectionBackdrop(isDark: isDark)
          .frame(width: pillWidth, height: OlloSettingsSidebarMetrics.rowHeight)
          .scaleEffect(
            x: reduceMotion ? 1 : stringAnimator.selection.scaleX,
            y: reduceMotion ? 1 : stringAnimator.selection.scaleY,
            anchor: .center
          )
          .blur(
            radius: reduceMotion
              ? 0
              : max(stringAnimator.selection.motionBlurRadius, selectionBlurPulse * 0.65)
          )
          .offset(
            x: pillLeading,
            y: CGFloat(stringAnimator.selection.y) - OlloSettingsSidebarMetrics.rowHeight / 2
          )
          .allowsHitTesting(false)

        VStack(alignment: .leading, spacing: OlloSettingsSidebarMetrics.rowSpacing) {
          ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
            let isSelected = selectedSection == section
            let isHovered = hoveredSection == section
            let isTransitioningRow = isSelected || section == previousSection
            let rowBlur: CGFloat = (!reduceMotion && isTransitioningRow) ? selectionBlurPulse : 0
            let labelForeground: Color =
              isSelected
              ? Color.primary
              : (isHovered ? Color.primary.opacity(0.88) : Color.secondary)

            if let title = section.groupTitle {
              ZStack(alignment: .leading) {
                Divider().opacity(1 - labelOpacity)
                Text(title)
                  .font(.system(size: 11, weight: .medium))
                  .foregroundStyle(.tertiary)
                  .fixedSize()
                  .opacity(labelOpacity)
                  .accessibilityAddTraits(.isHeader)
              }
              .frame(width: pillWidth - 14, height: OlloSettingsSidebarMetrics.groupHeight
                - OlloSettingsSidebarMetrics.rowSpacing, alignment: .leading)
              .padding(.leading, pillLeading + 7)
            }

            Button {
              selectSection(section)
            } label: {
              HStack(spacing: 9) {
                OlloSidebarGlyphIcon(
                  section: section,
                  isSelected: isSelected,
                  isHovered: isHovered,
                  isCompact: isCompactVisual,
                  reduceMotion: reduceMotion
                )

                if labelOpacity > 0.01 {
                  Text(section.title)
                    .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(labelForeground)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .offset(x: (1 - labelOpacity) * -8)
                    .blur(radius: reduceMotion ? 0 : CGFloat(1 - labelOpacity) * 2.0)
                    .opacity(labelOpacity)
                    .animation(
                      (reduceMotion || isDraggingSidebar)
                        ? nil
                        : .spring(response: 0.28, dampingFraction: 0.84)
                          .delay(Double(index) * 0.015),
                      value: isSidebarCompact
                    )
                }

                Spacer(minLength: 0)
              }
              .blur(radius: rowBlur)
              .padding(.leading, iconLeadingInset)
              .padding(.trailing, progress * 10)
              .frame(
                width: pillWidth,
                height: OlloSettingsSidebarMetrics.rowHeight,
                alignment: .leading
              )
              .background {
                if isHovered && !isSelected {
                  RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(isDark ? 0.05 : 0.04))
                }
              }
              .animation(tabColorAnimation, value: isSelected)
              .animation(tabColorAnimation, value: isHovered)
              .clipped()
              .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(OlloSidebarTabButtonStyle(reduceMotion: reduceMotion))
            .padding(.leading, pillLeading)
            .accessibilityLabel(section.title)
            .accessibilityIdentifier("OlloSettingsSection.\(section.rawValue)")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .onHover { hovering in
              if hovering {
                hoveredSection = section
              } else if hoveredSection == section {
                hoveredSection = nil
              }
              tooltipController.hoverChanged(
                section: section,
                isHovering: hovering,
                isEnabled: isSidebarCompact && !isDraggingSidebar
              )
            }
          }
        }
        .padding(.top, OlloSettingsSidebarMetrics.railVerticalPadding)
      }

      Spacer(minLength: 12)

      sidebarFooterToggle(
        pillLeading: pillLeading,
        pillWidth: pillWidth,
        progress: progress
      )
    }
    .padding(.top, titlebarHeight + OlloSettingsSidebarMetrics.topInset)
    .padding(.bottom, 12)
    .frame(width: currentSidebarWidth, alignment: .topLeading)
  }

  private func sidebarFooterToggle(
    pillLeading: CGFloat,
    pillWidth: CGFloat,
    progress: CGFloat
  ) -> some View {
    Button {
      toggleSidebar()
    } label: {
      HStack(spacing: 7) {
        Image(systemName: "chevron.left.to.line")
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(isFooterToggleHovered ? .primary : .secondary)
          .rotationEffect(.degrees(Double(1 - progress) * 180))
          .frame(width: 22, height: 22)

        if labelOpacity > 0.01 {
          Text("收起")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(isFooterToggleHovered ? .primary : .secondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .offset(x: (1 - labelOpacity) * -6)
            .opacity(labelOpacity)

          Spacer(minLength: 4)

          Text("⌥⌘S")
            .font(.system(size: 10, weight: .medium, design: .rounded))
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(
              RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(Color.primary.opacity(isDark ? 0.08 : 0.05))
            )
            .opacity(labelOpacity)
        }
      }
      .padding(.leading, 6 + progress * 3)
      .padding(.trailing, progress * 8)
      .frame(width: pillWidth, height: 30, alignment: .leading)
      .background(
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .fill(
            isFooterToggleHovered
              ? Color.primary.opacity(isDark ? 0.08 : 0.055)
              : Color.primary.opacity(isDark ? 0.035 : 0.025)
          )
      )
      .overlay {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .strokeBorder(
            Color.primary.opacity(
              isFooterToggleHovered ? (isDark ? 0.12 : 0.09) : (isDark ? 0.06 : 0.04)
            ),
            lineWidth: 0.65
          )
      }
      .clipped()
      .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
    .buttonStyle(OlloSidebarTabButtonStyle(reduceMotion: reduceMotion))
    .padding(.leading, pillLeading)
    .onHover { hovering in
      withAnimation(.easeOut(duration: 0.14)) {
        isFooterToggleHovered = hovering
      }
    }
    .help(isSidebarCompact ? "展开侧边栏 (⌥⌘S)" : "收起侧边栏 (⌥⌘S)")
    .accessibilityLabel(isSidebarCompact ? "展开侧边栏" : "收起侧边栏")
    .accessibilityIdentifier("OlloSidebarFooterToggleButton")
  }

  private func rollingLabelTransition(direction: CGFloat) -> AnyTransition {
    guard direction != 0 else { return .identity }
    return .asymmetric(
      insertion: .modifier(
        active: OlloTooltipRollBlurModifier(yOffset: 10 * direction, opacity: 0, blurRadius: 4),
        identity: OlloTooltipRollBlurModifier(yOffset: 0, opacity: 1, blurRadius: 0)
      ),
      removal: .modifier(
        active: OlloTooltipRollBlurModifier(yOffset: -10 * direction, opacity: 0, blurRadius: 4),
        identity: OlloTooltipRollBlurModifier(yOffset: 0, opacity: 1, blurRadius: 0)
      )
    )
  }

  private func compactTooltipPill(
    for section: OlloSettingsSection,
    direction: CGFloat
  ) -> some View {
    ZStack {
      Text(section.title)
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(isDark ? Color.white : Color.primary)
        .fixedSize()
        .padding(.horizontal, 10)
        .id(section)
        .transition(rollingLabelTransition(direction: direction))
    }
    .frame(height: OlloSettingsSidebarMetrics.tooltipHeight)
    .background(
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .fill(isDark ? Color(white: 0.21) : Color.white)
    )
    .overlay {
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .strokeBorder(Color.primary.opacity(isDark ? 0.15 : 0.09), lineWidth: 0.75)
    }
    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    .shadow(color: .black.opacity(isDark ? 0.36 : 0.12), radius: 9, y: 3)
    .animation(tooltipSpring, value: section)
    .allowsHitTesting(false)
  }

  @ViewBuilder
  private func pageView(for section: OlloSettingsSection) -> some View {
    switch section {
    case .general:
      OlloGeneralSettingsView(navigation: navigation)
    case .appearance:
      OlloAppearanceSettingsView()
    case .integrations:
      OlloAgentSettingsView()
    case .permissions:
      OlloPermissionsSettingsView()
    case .home:
      OlloHomeSettingsView(navigation: navigation)
    case .media:
      OlloMusicSettingsView(navigation: navigation)
    case .files:
      OlloFilesSettingsView()
    case .timer:
      OlloTimerSettingsView()
    case .sound:
      OlloSoundSettingsView()
    case .about:
      OlloAboutSettingsView()
    }
  }

  private var mainPanel: some View {
    let cornerRadius: CGFloat = 16
    let panelShape = UnevenRoundedRectangle(
      topLeadingRadius: cornerRadius,
      bottomLeadingRadius: cornerRadius,
      bottomTrailingRadius: 0,
      topTrailingRadius: 0,
      style: .continuous
    )
    return ZStack {
      ForEach(OlloSettingsSection.allCases) { section in
        let isSelected = selectedSection == section
        let offsetY = OlloSettingsSidebarMetrics.pageSlideOffset(
          for: section,
          selected: selectedSection,
          reduceMotion: reduceMotion
        )
        // Do not run hidden music previews, diagnostics or permission checks.
        ZStack {
          if isSelected { pageView(for: section).transition(.opacity) }
        }
        .offset(y: offsetY)
        .blur(radius: (isSelected || reduceMotion) ? 0 : OlloSettingsSidebarMetrics.pageBlurRadius)
        .allowsHitTesting(isSelected)
        .accessibilityHidden(!isSelected)
      }
    }
    .animation(pageSlideAnimation, value: selectedSection)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background(panelBackground)
    .overlay {
      panelShape
        .strokeBorder(panelStroke, lineWidth: 0.75)
        .padding(.trailing, -1)
        .mask(
          VStack(spacing: 0) {
            Color.black
            HStack(spacing: 0) {
              Color.black.frame(width: cornerRadius)
              LinearGradient(
                colors: [.black, .clear],
                startPoint: .leading,
                endPoint: .trailing
              )
              .frame(width: cornerRadius * 0.8)
              Color.clear
            }
            .frame(height: 2)
          }
        )
    }
    .clipShape(panelShape)
    .overlay(alignment: .leading) {
      sidebarResizeHandle
    }
    .padding(.top, titlebarHeight)
  }

  private var sidebarResizeHandle: some View {
    ZStack {
      Color.clear
        .frame(width: 10)
        .contentShape(Rectangle())

      Capsule(style: .continuous)
        .fill(Color.primary.opacity(isDraggingSidebar ? 0.34 : (isDividerHovered ? 0.18 : 0)))
        .frame(width: 3, height: isDraggingSidebar ? 44 : 32)
        .animation(.easeOut(duration: 0.15), value: isDividerHovered)
        .animation(.easeOut(duration: 0.15), value: isDraggingSidebar)
    }
    .padding(.vertical, 20)
    .offset(x: -5)
    .modifier(
      OlloHoverCursorModifier(cursor: .resizeLeftRight) { hovering in
        isDividerHovered = hovering
      }
    )
    .onTapGesture(count: 2) {
      toggleSidebar()
    }
    .gesture(
      DragGesture(minimumDistance: 3, coordinateSpace: .global)
        .onChanged { value in
          let base = dragBaseWidth ?? currentSidebarWidth
          if dragBaseWidth == nil {
            dragBaseWidth = base
          }
          dragWidth = OlloSettingsSidebarMetrics.draggedWidth(
            baseWidth: base,
            translation: value.translation.width
          )
        }
        .onEnded { value in
          let base = dragBaseWidth ?? currentSidebarWidth
          let shouldCompact = OlloSettingsSidebarMetrics.shouldCollapse(
            baseWidth: base,
            predictedTranslation: value.predictedEndTranslation.width
          )
          dragBaseWidth = nil
          withAnimation(sidebarSpring) {
            isSidebarCompact = shouldCompact
            dragWidth = nil
          }
        }
    )
  }

  private var sidebarToggleButton: some View {
    Button {
      toggleSidebar()
    } label: {
      Image(systemName: "sidebar.left")
        .font(.system(size: 13.5, weight: .regular))
        .foregroundStyle(isToggleHovered ? .primary : .secondary)
        .symbolEffect(.bounce.byLayer, value: isSidebarCompact)
        .frame(width: 28, height: 24)
        .background(
          RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(isToggleHovered ? Color.primary.opacity(isDark ? 0.08 : 0.055) : .clear)
        )
        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
    .buttonStyle(.plain)
    .keyboardShortcut("s", modifiers: [.command, .option])
    .onHover { hovering in
      withAnimation(.easeOut(duration: 0.12)) {
        isToggleHovered = hovering
      }
    }
    .help(isSidebarCompact ? "展开侧边栏 (⌥⌘S)" : "收起侧边栏 (⌥⌘S)")
    .accessibilityLabel(isSidebarCompact ? "展开侧边栏" : "收起侧边栏")
    .accessibilityIdentifier("OlloSidebarToggleButton")
  }
}

final class OlloOverlayScroller: NSScroller {
  private var isHovering = false
  private var trackingArea: NSTrackingArea?

  override class var isCompatibleWithOverlayScrollers: Bool { true }

  override class func scrollerWidth(
    for controlSize: NSControl.ControlSize,
    scrollerStyle: NSScroller.Style
  ) -> CGFloat {
    13
  }

  static func pillRect(
    for knobRect: NSRect,
    bounds: NSRect,
    isHovering: Bool
  ) -> NSRect {
    let pillWidth: CGFloat = isHovering ? 6.5 : 4.5
    let trailingInset: CGFloat = 3.5
    let verticalInset: CGFloat = 4
    let height = max(pillWidth * 2, knobRect.height - verticalInset * 2)
    return NSRect(
      x: bounds.maxX - trailingInset - pillWidth,
      y: knobRect.minY + verticalInset,
      width: pillWidth,
      height: min(height, max(0, bounds.height - verticalInset * 2))
    )
  }

  static func install(on scrollView: NSScrollView) {
    scrollView.scrollerStyle = .overlay
    scrollView.autohidesScrollers = true
    scrollView.hasVerticalScroller = true
    if !(scrollView.verticalScroller is OlloOverlayScroller) {
      let scroller = OlloOverlayScroller()
      scroller.scrollerStyle = .overlay
      scrollView.verticalScroller = scroller
      scrollView.tile()
      scrollView.reflectScrolledClipView(scrollView.contentView)
    }
  }

  override func draw(_ dirtyRect: NSRect) {
    drawKnob()
  }

  override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}

  override func drawKnob() {
    let knobRect = rect(for: .knob)
    guard knobRect.width > 0, knobRect.height > 0 else { return }
    let pill = Self.pillRect(for: knobRect, bounds: bounds, isHovering: isHovering)
    guard pill.width > 0, pill.height > 0 else { return }
    let alpha: CGFloat = isHovering ? 0.42 : 0.24
    NSColor.labelColor.withAlphaComponent(alpha).setFill()
    NSBezierPath(roundedRect: pill, xRadius: pill.width / 2, yRadius: pill.width / 2).fill()
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let trackingArea {
      removeTrackingArea(trackingArea)
    }
    let area = NSTrackingArea(
      rect: bounds,
      options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self,
      userInfo: nil
    )
    addTrackingArea(area)
    trackingArea = area
  }

  override func mouseEntered(with event: NSEvent) {
    super.mouseEntered(with: event)
    isHovering = true
    needsDisplay = true
  }

  override func mouseExited(with event: NSEvent) {
    super.mouseExited(with: event)
    isHovering = false
    needsDisplay = true
  }
}

private struct OlloScrollbarInstaller: NSViewRepresentable {
  final class AnchorView: NSView {
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      installIfPossible()
    }

    override func viewDidMoveToSuperview() {
      super.viewDidMoveToSuperview()
      installIfPossible()
    }

    func installIfPossible() {
      if let scrollView = enclosingScrollView {
        OlloOverlayScroller.install(on: scrollView)
      }
    }
  }

  func makeNSView(context: Context) -> AnchorView {
    AnchorView(frame: .zero)
  }

  func updateNSView(_ nsView: AnchorView, context: Context) {
    nsView.installIfPossible()
  }
}

extension View {
  func olloScrollbar() -> some View {
    background(OlloScrollbarInstaller().allowsHitTesting(false))
  }
}
