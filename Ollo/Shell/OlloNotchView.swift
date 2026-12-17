import SwiftUI

struct OlloNotchView: View {
  @ObservedObject var model: OlloNotchModel
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var dockProgress: CGFloat = 0
  /// Visual open state of the main notch shell; lags `model.isExpanded` briefly on close so the
  /// detached bottom function dock absorbs back into the notch first before the main shell collapses.
  @State private var shellIsOpen = false
  @State private var collapseSequenceTask: Task<Void, Never>?

  private var isOpen: Bool { model.isExpanded }
  private var showsBottomDock: Bool { isOpen && !model.isExternalFileDrag }
  private var isHovering: Bool { model.isHovering }
  private var isShellExpanded: Bool { shellIsOpen || isOpen }
  private var visualState: OlloNotchState {
    isShellExpanded ? .expanded : model.state
  }

  var body: some View {
    let geometry = model.geometry
    let state = visualState
    let size = geometry.size(for: state, hasActiveMusic: model.hasActiveMusic)
    let topRadius = geometry.topRadius(for: state)
    let bottomRadius = geometry.bottomRadius(for: state)
    let shellHeight = max(0, size.height - OlloNotchGeometry.topBleed)
    let notchShape = OlloNotchShape(topRadius: topRadius, bottomRadius: bottomRadius)

    ZStack(alignment: .top) {
      if geometry.cameraFrame != nil {
        // Keep the physical camera cutout covered even if an in-flight spring retargets mid-collapse.
        OlloNotchShape(
          topRadius: geometry.topRadius,
          bottomRadius: geometry.restingBottomRadius
        )
        .fill(.black)
        .frame(
          width: geometry.hardwareRestingSize.width,
          height: max(0, geometry.hardwareRestingSize.height - OlloNotchGeometry.topBleed)
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
      }

      let maxBridgeHalfWidth = max(
        24,
        geometry.expandedSize.width * 0.5 - geometry.expandedTopRadius
          - geometry.expandedBottomRadius * 1.28
      )

      VStack(spacing: 0) {
        notchShellSurface(
          geometry: geometry,
          size: size,
          shellHeight: shellHeight,
          topRadius: topRadius,
          notchShape: notchShape
        )
        .environment(\.colorScheme, .dark)
        .zIndex(1)

        OlloLiquidBottomDockContainer(
          isOpen: showsBottomDock,
          progress: dockProgress,
          targetDockWidth: geometry.expandedMetrics.bottomFunctionDockRegion.width,
          maxHalfWidth: maxBridgeHalfWidth,
          selectedFeature: model.selectedFeature,
          reduceMotion: reduceMotion,
          onSelect: { feature in
            model.selectFeature(feature)
          }
        )
        .environment(\.colorScheme, .dark)
        .zIndex(2)

        OlloFilesFloatingPanelSlot(
          isFilesTabOpen: showsBottomDock && model.selectedFeature == .files,
          reduceMotion: reduceMotion
        )
        .zIndex(1.5)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .frame(
      width: geometry.windowFrame.width,
      height: geometry.windowFrame.height,
      alignment: .top
    )
    .animation(openCloseAnimation, value: isShellExpanded)
    .animation(openCloseAnimation, value: model.hasActiveMusic)
    .animation(reduceMotion ? .easeInOut(duration: 0.18) : .bouncy.speed(1.2), value: isHovering)
    .onAppear {
      shellIsOpen = isOpen
      dockProgress = showsBottomDock ? 1 : 0
    }
    .onDisappear {
      collapseSequenceTask?.cancel()
      collapseSequenceTask = nil
    }
    .onChange(of: isOpen) { _, open in
      handleExpandedStateChange(open)
    }
    .onChange(of: model.isExternalFileDrag) { _, isDragging in
      guard isOpen else { return }
      withAnimation(liquidDockAnimation(forOpening: !isDragging)) {
        dockProgress = isDragging ? 0 : 1
      }
    }
  }

  private func handleExpandedStateChange(_ open: Bool) {
    collapseSequenceTask?.cancel()
    collapseSequenceTask = nil

    if open {
      shellIsOpen = true
      withAnimation(liquidDockAnimation(forOpening: true)) {
        dockProgress = model.isExternalFileDrag ? 0 : 1
      }
      return
    }

    if reduceMotion || dockProgress <= 0.01 {
      shellIsOpen = false
      withAnimation(liquidDockAnimation(forOpening: false)) {
        dockProgress = 0
      }
      return
    }

    // Step 1: retract and absorb the floating bottom dock into the expanded notch first.
    withAnimation(liquidDockAnimation(forOpening: false)) {
      dockProgress = 0
    }

    // Step 2: once the dock has merged into the notch bottom, collapse the expanded notch shell.
    let delayMs = Int((OlloLiquidDockTiming.closeShellDelay * 1000).rounded())
    collapseSequenceTask = Task { @MainActor in
      do {
        try await Task.sleep(for: .milliseconds(delayMs))
      } catch {
        return
      }
      guard !Task.isCancelled, !model.isExpanded else { return }
      shellIsOpen = false
      collapseSequenceTask = nil
    }
  }

  private func notchShellSurface(
    geometry: OlloNotchGeometry,
    size: CGSize,
    shellHeight: CGFloat,
    topRadius: CGFloat,
    notchShape: OlloNotchShape
  ) -> some View {
    ZStack(alignment: .top) {
      notchShape
        .fill(.black)
        .zIndex(0)

      if isShellExpanded {
        OlloExpandedNotchContentView(
          model: model,
          metrics: geometry.expandedMetrics,
          reduceMotion: reduceMotion
        )
        .transition(expandedPageTransition)
        .zIndex(1)
      } else if model.hasActiveMusic {
        OlloCollapsedMusicView(
          shellHeight: shellHeight,
          topRadius: topRadius,
          reduceMotion: reduceMotion
        )
        .transition(collapsedContentTransition)
        .zIndex(1)
      }

      notchShape
        .stroke(Color.white.opacity(isShellExpanded ? 0.12 : 0), lineWidth: 1)
        .mask(
          VStack(spacing: 0) {
            Color.clear.frame(height: 2.5)
            Color.black
          }
        )
        .allowsHitTesting(false)
        .zIndex(2)
    }
    .frame(width: size.width, height: shellHeight)
    .clipShape(notchShape)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("ollo 刘海")
    .accessibilityValue(accessibilityStateText)
    .accessibilityIdentifier("olloCollapsedNotch")
  }

  private var openCloseAnimation: Animation {
    if reduceMotion { return .easeInOut(duration: 0.18) }
    return .spring(response: isShellExpanded ? 0.30 : 0.32, dampingFraction: 1.0, blendDuration: 0)
  }

  private var expandedPageTransition: AnyTransition {
    if reduceMotion { return .opacity }
    let insertion = AnyTransition.modifier(
      active: OlloNotchBlurTransitionModifier(blurRadius: 16, scale: 0.96, opacity: 0, anchor: .top),
      identity: OlloNotchBlurTransitionModifier(blurRadius: 0, scale: 1, opacity: 1, anchor: .top)
    )
    .animation(.timingCurve(0.16, 1.0, 0.30, 1.0, duration: 0.24))
    let removal = AnyTransition.modifier(
      active: OlloNotchBlurTransitionModifier(blurRadius: 14, scale: 0.96, opacity: 0, anchor: .top),
      identity: OlloNotchBlurTransitionModifier(blurRadius: 0, scale: 1, opacity: 1, anchor: .top)
    )
    .animation(.timingCurve(0.40, 0.0, 1.0, 1.0, duration: OlloLiquidDockTiming.closeContentFadeDuration))
    return .asymmetric(insertion: insertion, removal: removal)
  }

  private var collapsedContentTransition: AnyTransition {
    if reduceMotion { return .opacity }
    let insertion = AnyTransition.modifier(
      active: OlloNotchBlurTransitionModifier(blurRadius: 10, scale: 0.94, opacity: 0, anchor: .top),
      identity: OlloNotchBlurTransitionModifier(blurRadius: 0, scale: 1, opacity: 1, anchor: .top)
    )
    .animation(.timingCurve(0.16, 1.0, 0.30, 1.0, duration: 0.18))
    let removal = AnyTransition.modifier(
      active: OlloNotchBlurTransitionModifier(blurRadius: 10, scale: 0.94, opacity: 0, anchor: .top),
      identity: OlloNotchBlurTransitionModifier(blurRadius: 0, scale: 1, opacity: 1, anchor: .top)
    )
    .animation(.easeIn(duration: 0.10))
    return .asymmetric(insertion: insertion, removal: removal)
  }

  private func liquidDockAnimation(forOpening opening: Bool) -> Animation {
    if reduceMotion { return .easeInOut(duration: 0.18) }
    return opening
      ? .timingCurve(0.22, 0.04, 0.18, 1.0, duration: OlloLiquidDockTiming.openDuration)
        .delay(OlloLiquidDockTiming.openDelay)
      : .timingCurve(0.36, 0.0, 0.22, 1.0, duration: OlloLiquidDockTiming.closeDuration)
  }

  private var accessibilityStateText: String {
    switch model.state {
    case .collapsed:
      return "收起"
    case .hovering:
      return "悬停"
    case .expanded:
      return "展开"
    }
  }
}

/// GPU-interpolated optical defocus transition shared by collapsed and expanded notch surfaces.
private struct OlloNotchBlurTransitionModifier: ViewModifier {
  let blurRadius: CGFloat
  let scale: CGFloat
  let opacity: Double
  let anchor: UnitPoint

  func body(content: Content) -> some View {
    content
      .scaleEffect(scale, anchor: anchor)
      .blur(radius: blurRadius)
      .opacity(opacity)
  }
}

/// Isolated expanded-state view so `OlloAgentStore` updates never invalidate the collapsed notch.
private struct OlloExpandedNotchContentView: View {
  @ObservedObject var model: OlloNotchModel
  @ObservedObject private var agentStore = OlloAgentStore.shared
  let metrics: OlloNotchMetrics
  let reduceMotion: Bool

  var body: some View {
    let rightRect = metrics.localRightSafeRegion
    let contentRect = metrics.localMainContentRegion

    ZStack(alignment: .topLeading) {
      // Content Area (below top bar, 2 pt gap on all 4 sides; placed behind top action bar so
      // Home's ambient album bloom can fade smoothly toward the outer notch walls without clipping)
      Group {
        if model.isExternalFileDrag {
          OlloFileExternalDropView(
            store: OlloFileTrayStore.shared,
            reduceMotion: reduceMotion,
            onDropAccepted: {
              model.noteExternalFileDropAccepted()
            },
            onDropCompleted: { outcome in
              model.completeExternalFileDrop(outcome)
            }
          )
        } else {
          switch model.selectedFeature {
          case .home:
            OlloHomePanelView(
              musicStore: OlloMusicStore.shared,
              taskStore: OlloHomeTaskStore.shared,
              reduceMotion: reduceMotion
            )
          case .calendar:
            OlloCalendarPanelView(store: OlloCalendarStore.shared)
          case .files:
            OlloFilesPanelView(
              store: OlloFileTrayStore.shared,
              reduceMotion: reduceMotion
            )
          case .agent:
            OlloAgentPanelView(store: agentStore)
              .clipped()
          }
        }
      }
      .frame(width: contentRect.width, height: contentRect.height)
      .position(x: contentRect.midX, y: contentRect.midY)
      .accessibilityIdentifier("OlloExpandedContentArea")

      // Right Function Zone
      HStack(spacing: 4) {
        Spacer(minLength: 0)
        if !model.isExternalFileDrag && model.selectedFeature == .files {
          OlloFilesHistoryButton(maxHeight: rightRect.height)
        }
        OlloSettingsIconButton(
          maxHeight: rightRect.height,
          reduceMotion: reduceMotion
        ) {
          OlloSettingsWindowController.shared.showWindow()
        }
      }
      .padding(.horizontal, 2)
      .frame(width: rightRect.width, height: rightRect.height, alignment: .trailing)
      .clipped()
      .position(x: rightRect.midX, y: rightRect.midY)
      .accessibilityIdentifier("OlloExpandedRightFunctionZone")
    }
    .frame(
      width: metrics.shellBounds.width,
      height: metrics.shellBounds.height,
      alignment: .topLeading
    )
  }
}

private struct OlloSettingsIconButton: View {
  let maxHeight: CGFloat
  let reduceMotion: Bool
  let action: () -> Void

  @State private var isHovered = false
  @State private var playTrigger = 0

  var body: some View {
    Button {
      playTrigger += 1
      action()
    } label: {
      OlloLottieIconView(
        icon: .settings,
        playTrigger: playTrigger,
        color: isHovered ? Color.white : Color(white: 0.72),
        size: 16,
        reduceMotion: reduceMotion
      )
      .frame(width: 24, height: min(24, maxHeight))
      .background {
        if isHovered {
          Capsule(style: .continuous)
            .fill(Color.white.opacity(0.08))
        }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovering in
      isHovered = hovering
      if hovering {
        playTrigger += 1
      }
    }
    .help("设置")
    .accessibilityLabel("设置")
    .accessibilityIdentifier("OlloOpenSettingsButton")
  }
}

/// Animatable container driving Design 2's GPU twin-blob metaball peel and vector dock handoff.
private struct OlloLiquidBottomDockContainer: View, Animatable {
  let isOpen: Bool
  var progress: CGFloat
  let targetDockWidth: CGFloat
  let maxHalfWidth: CGFloat
  let selectedFeature: OlloNotchFeature
  let reduceMotion: Bool
  let onSelect: (OlloNotchFeature) -> Void

  var animatableData: CGFloat {
    get { progress }
    set { progress = newValue }
  }

  var body: some View {
    let kinematics = OlloLiquidDockKinematics(progress: progress, reduceMotion: reduceMotion)

    ZStack(alignment: .top) {
      OlloLiquidMetaballCanvas(
        kinematics: kinematics,
        targetDockWidth: targetDockWidth,
        maxHalfWidth: maxHalfWidth
      )

      OlloBottomFunctionDock(
        isOpen: isOpen,
        selectedFeature: selectedFeature,
        targetDockWidth: targetDockWidth,
        kinematics: kinematics,
        reduceMotion: reduceMotion,
        onSelect: onSelect
      )
      .offset(y: kinematics.gap)
    }
    .frame(height: OlloNotchGeometry.bottomFunctionDockFootprint, alignment: .top)
    .allowsHitTesting(isOpen)
    .accessibilityHidden(!isOpen)
  }
}

/// Compact history button in the top-right action zone when viewing the Files tab.
private struct OlloFilesHistoryButton: View {
  @ObservedObject private var fileStore = OlloFileTrayStore.shared
  let maxHeight: CGFloat
  @State private var isHovered = false

  var body: some View {
    Button {
      fileStore.renamingItemID = nil
      fileStore.convertingURLs = []
      fileStore.showsHistory.toggle()
    } label: {
      Image(systemName: "clock.arrow.circlepath")
        .font(.system(size: 13.5, weight: .medium))
        .foregroundStyle(
          fileStore.showsHistory
            ? Color(red: 0.34, green: 0.68, blue: 1.0)
            : (isHovered ? Color.white : Color(white: 0.72))
        )
        .frame(width: 24, height: min(24, maxHeight))
        .background {
          if isHovered || fileStore.showsHistory {
            Capsule(style: .continuous)
              .fill(Color.white.opacity(fileStore.showsHistory ? 0.12 : 0.08))
          }
        }
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { isHovered = $0 }
    .help("最近移除的文件")
    .accessibilityLabel("文件历史记录")
  }
}

/// Isolated amber attention dot so `OlloAgentStore` updates never invalidate the collapsed notch.
private struct OlloAgentAttentionDot: View {
  @ObservedObject private var agentStore = OlloAgentStore.shared

  var body: some View {
    if agentStore.hasPendingInteraction {
      Circle()
        .fill(Color(red: 1.0, green: 0.76, blue: 0.34))
        .frame(width: 5.5, height: 5.5)
    }
  }
}

/// Isolated Files count badges so `OlloFileTrayStore` updates never invalidate the collapsed notch.
private struct OlloFileTrayInlineCountBadge: View {
  @ObservedObject private var fileStore = OlloFileTrayStore.shared

  var body: some View {
    Text(fileStore.items.count > 99 ? "99+" : "\(fileStore.items.count)")
      .accessibilityLabel("\(fileStore.items.count) 个文件")
      .font(.system(size: 10, weight: .semibold).monospacedDigit())
      .foregroundStyle(Color.white.opacity(0.86))
      .padding(.horizontal, 5)
      .frame(minWidth: 16)
      .frame(height: 16)
      .background(Capsule(style: .continuous).fill(Color.white.opacity(0.14)))
  }
}

private struct OlloFileTrayCornerCountBadge: View {
  @ObservedObject private var fileStore = OlloFileTrayStore.shared

  var body: some View {
    if !fileStore.items.isEmpty {
      Text("\(min(fileStore.items.count, 99))")
        .font(.system(size: 8.5, weight: .bold).monospacedDigit())
        .foregroundStyle(.white)
        .padding(.horizontal, 3.5)
        .frame(minWidth: 13)
        .frame(height: 13)
        .background(
          Capsule(style: .continuous)
            .fill(Color(red: 0.08, green: 0.50, blue: 1.0))
        )
    }
  }
}

/// Isolated container mounting the frosted Files quick-action panel below the bottom dock.
private struct OlloFilesFloatingPanelSlot: View {
  @ObservedObject private var fileStore = OlloFileTrayStore.shared
  let isFilesTabOpen: Bool
  let reduceMotion: Bool

  private var isVisible: Bool {
    isFilesTabOpen
      && fileStore.actionStyle == .floatingPanel
      && (!fileStore.items.isEmpty || !fileStore.convertingURLs.isEmpty)
  }

  private var panelTransition: AnyTransition {
    if reduceMotion { return .opacity }
    let insertion = AnyTransition.opacity
      .combined(with: .scale(scale: 0.94, anchor: .top))
      .combined(with: .offset(y: -8))
      .animation(.timingCurve(0.16, 1.0, 0.30, 1.0, duration: 0.24))
    let removal = AnyTransition.opacity
      .combined(with: .scale(scale: 0.95, anchor: .top))
      .combined(with: .offset(y: -6))
      .animation(.easeIn(duration: 0.14))
    return .asymmetric(insertion: insertion, removal: removal)
  }

  var body: some View {
    ZStack(alignment: .top) {
      if isVisible {
        OlloFilesFloatingActionPanel(
          store: fileStore,
          reduceMotion: reduceMotion
        )
        .transition(panelTransition)
      }
    }
    .padding(.top, OlloNotchGeometry.filesFloatingPanelSpacing)
    .frame(height: OlloNotchGeometry.filesFloatingPanelFootprint, alignment: .top)
    .allowsHitTesting(isVisible)
    .accessibilityHidden(!isVisible)
    .animation(
      reduceMotion ? .easeInOut(duration: 0.18) : .timingCurve(0.16, 1.0, 0.30, 1.0, duration: 0.24),
      value: isVisible
    )
  }
}

/// Detached floating capsule dock positioned centered below the expanded notch shell.
struct OlloBottomFunctionDock: View {
  let isOpen: Bool
  let selectedFeature: OlloNotchFeature
  let targetDockWidth: CGFloat
  let kinematics: OlloLiquidDockKinematics
  let reduceMotion: Bool
  let onSelect: (OlloNotchFeature) -> Void

  @State private var hoveredFeature: OlloNotchFeature?
  @State private var playTriggers: [OlloNotchFeature: Int] = [:]
  @Namespace private var tabNamespace

  private var itemHeight: CGFloat {
    OlloNotchGeometry.bottomFunctionDockHeight - OlloFunctionDockLayout.inset * 2
  }

  var body: some View {
    let currentWidth = kinematics.dockWidth(targetWidth: targetDockWidth)
    let currentHeight = kinematics.dockHeight

    ZStack {
      Capsule(style: .continuous)
        .fill(.black)
        .overlay {
          Capsule(style: .continuous)
            .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75)
        }
        .opacity(kinematics.vectorCapsuleOpacity)
        .shadow(color: .black.opacity(0.45 * kinematics.shadowOpacity), radius: 10, y: 4)

      tabContentRow
        .frame(width: targetDockWidth, height: OlloNotchGeometry.bottomFunctionDockHeight)
        .animation(
          reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.88),
          value: selectedFeature
        )
        .scaleEffect(kinematics.contentScale)
        .blur(radius: kinematics.contentBlurRadius)
        .opacity(kinematics.contentOpacity)
        .frame(width: currentWidth, height: currentHeight)
        .clipShape(Capsule(style: .continuous))
    }
    .frame(width: currentWidth, height: currentHeight)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("一级功能区")
    .accessibilityIdentifier("OlloExpandedBottomFunctionZone")
  }

  private var tabContentRow: some View {
    HStack(spacing: OlloFunctionDockLayout.spacing) {
      ForEach(OlloNotchFeature.allCases) { feature in
        dockButton(for: feature)
      }
    }
    .padding(OlloFunctionDockLayout.inset)
    .frame(height: OlloNotchGeometry.bottomFunctionDockHeight)
  }

  private func labelWidth(for feature: OlloNotchFeature) -> CGFloat {
    switch feature {
    case .home: 30
    case .calendar: 30
    case .files: 64
    case .agent: 42
    }
  }

  private func dockButton(for feature: OlloNotchFeature) -> some View {
    let isSelected = selectedFeature == feature
    let isHovered = hoveredFeature == feature
    let iconColor: Color =
      isSelected
      ? Color.white
      : (isHovered ? Color.white.opacity(0.92) : Color(white: 0.68))

    return Button {
      playTriggers[feature, default: 0] += 1
      // Let only the tab row animate. Never pass a spring to the shell or its content.
      onSelect(feature)
    } label: {
      HStack(spacing: 0) {
        if let lottieIcon = feature.lottieIcon {
          OlloLottieIconView(
            icon: lottieIcon,
            playTrigger: playTriggers[feature, default: 0],
            color: iconColor,
            size: 15,
            reduceMotion: reduceMotion
          )
        } else {
          Image(systemName: feature.sfSymbolName)
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(iconColor)
            .frame(width: 15, height: 15)
        }

        // Reveal the label within its own animated slot. An outgoing label must never
        // be drawn over the next icon, even when the spring is reversed mid-flight.
        HStack(spacing: 5) {
          Text(feature.title)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white)
            .lineLimit(1)
          if feature == .files && isOpen { OlloFileTrayInlineCountBadge() }
        }
        .padding(.leading, 5)
        .fixedSize()
        .frame(width: isSelected ? labelWidth(for: feature) : 0, alignment: .leading)
        .clipped()
        .opacity(isSelected ? 1 : 0)
        .accessibilityHidden(!isSelected)
      }
      .frame(width: OlloFunctionDockLayout.itemWidth(feature, selected: selectedFeature))
      .frame(height: itemHeight)
      .overlay(alignment: .topTrailing) {
        if feature == .agent && isOpen {
          OlloAgentAttentionDot()
            .padding(.top, 5)
            .padding(.trailing, isSelected ? 7 : 6)
        } else if feature == .files && !isSelected && isOpen {
          OlloFileTrayCornerCountBadge()
            .padding(.top, 2)
            .padding(.trailing, 2)
        }
      }
      .background {
        if isSelected {
          Capsule(style: .continuous)
            .fill(Color(white: 0.25, opacity: 0.85))
            .overlay {
              Capsule(style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
            }
            .matchedGeometryEffect(id: "OlloPrimaryFunctionPill", in: tabNamespace)
        } else if isHovered {
          Capsule(style: .continuous)
            .fill(Color.white.opacity(0.09))
        }
      }
      .contentShape(Capsule(style: .continuous))
    }
    .buttonStyle(.plain)
    .onHover { hovering in
      if hovering {
        hoveredFeature = feature
      } else if hoveredFeature == feature {
        hoveredFeature = nil
      }
    }
    .help(feature.title)
    .accessibilityLabel(feature.title)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .accessibilityIdentifier("OlloNotchFeature.\(feature.rawValue)")
  }
}
