import AppKit
import SwiftUI

// MARK: - Appearance & Size Customization Settings

private enum OlloPreviewStateOption: String, CaseIterable, Identifiable {
  case collapsed
  case hovering
  case expanded

  var id: String { rawValue }

  var title: String {
    switch self {
    case .collapsed: "收起态"
    case .hovering: "悬停态"
    case .expanded: "展开态"
    }
  }

  var notchState: OlloNotchState {
    switch self {
    case .collapsed: .collapsed
    case .hovering: .hovering
    case .expanded: .expanded
    }
  }
}

private struct OlloSizePreset: Identifiable {
  let id: String
  let label: String
  let width: CGFloat
  let height: CGFloat
}

private enum OlloNotchResizeHandle {
  case left
  case right
  case bottom
  case corner
}

struct OlloAppearanceSettingsView: View {
  @ObservedObject var sizeSettings: OlloNotchSizeSettings = .shared
  @State private var selectedState: OlloPreviewStateOption = .expanded
  @State private var hoveredOption: OlloPreviewStateOption?
  @State private var showsSafeGuides = false
  @State private var isDraggingNotch = false
  @State private var dragStartSize: CGSize?
  @State private var previewNavFeature: OlloNotchFeature = .home
  @State private var isHoveringStage = false
  @State private var lockedAspectRatio: CGFloat =
    OlloNotchSizePreferences.defaultExpandedWidth / OlloNotchSizePreferences.defaultExpandedHeight
  @Namespace private var modeSwitcherNamespace
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var isDark: Bool { colorScheme == .dark }
  private var panelBackground: Color { isDark ? Color(white: 0.155) : Color.white }
  private var geometry: OlloNotchGeometry {
    currentOlloGeometry(preferences: sizeSettings.preferences)
  }
  private var activeSize: CGSize { geometry.size(for: selectedState.notchState) }

  private var collapsedPresets: [OlloSizePreset] {
    let base = geometry.defaultCollapsedSize
    let minW = base.width.rounded()
    let minH = base.height.rounded()
    return [
      OlloSizePreset(id: "hw", label: "贴合硬件", width: minW, height: minH),
      OlloSizePreset(
        id: "subtle",
        label: "舒展微宽",
        width: min(geometry.collapsedWidthRange.upperBound, max(minW + 32, 300)).rounded(),
        height: min(geometry.collapsedHeightRange.upperBound, max(minH + 2, 34)).rounded()
      ),
      OlloSizePreset(
        id: "capsule",
        label: "灵动胶囊",
        width: min(geometry.collapsedWidthRange.upperBound, max(minW + 72, 340)).rounded(),
        height: min(geometry.collapsedHeightRange.upperBound, max(minH + 6, 38)).rounded()
      ),
    ]
  }

  private var expandedPresets: [OlloSizePreset] {
    let wRange = geometry.expandedWidthRange
    let hRange = geometry.expandedHeightRange
    return [
      OlloSizePreset(
        id: "compact",
        label: "紧凑",
        width: clamp(560, to: wRange),
        height: clamp(210, to: hRange)
      ),
      OlloSizePreset(
        id: "standard",
        label: "标准",
        width: clamp(OlloNotchSizePreferences.defaultExpandedWidth, to: wRange),
        height: clamp(OlloNotchSizePreferences.defaultExpandedHeight, to: hRange)
      ),
      OlloSizePreset(
        id: "wide",
        label: "宽幕",
        width: clamp(840, to: wRange),
        height: clamp(300, to: hRange)
      ),
    ]
  }

  var body: some View {
    OlloSettingsPageContainer(
      title: "外观与尺寸",
      trailingBadge: formatOlloSize(activeSize)
    ) {
      previewStage

      activeStateEditorSection

      threeStateOverviewSection
    }
    .onAppear {
      let exp = geometry.expandedSize
      if exp.height > 0 {
        lockedAspectRatio = exp.width / exp.height
      }
    }
  }

  // MARK: - Interactive Preview Stage

  private var previewStage: some View {
    let outerShape = RoundedRectangle(cornerRadius: 20, style: .continuous)
    let bezelOuterShape = UnevenRoundedRectangle(
      topLeadingRadius: 26,
      bottomLeadingRadius: 0,
      bottomTrailingRadius: 0,
      topTrailingRadius: 26,
      style: .continuous
    )
    let screenInnerShape = UnevenRoundedRectangle(
      topLeadingRadius: 18,
      bottomLeadingRadius: 0,
      bottomTrailingRadius: 0,
      topTrailingRadius: 18,
      style: .continuous
    )
    let stageHeight: CGFloat = 322
    let bezelTopInset: CGFloat = 40
    let bezelHorizontalInset: CGFloat = 24
    let bezelThickness: CGFloat = 9

    return ZStack(alignment: .bottom) {
      GeometryReader { proxy in
        let stageW = proxy.size.width
        let stageH = proxy.size.height
        let bezelW = max(140, stageW - bezelHorizontalInset * 2)
        let bezelH = max(90, stageH - bezelTopInset)
        let screenW = max(120, bezelW - bezelThickness * 2)
        let screenH = max(80, bezelH - bezelThickness)

        let refMaxW = max(geometry.expandedSize.width, 840)
        let refMaxH = max(geometry.expandedSize.height, 300)
        let widthScale = (screenW - 44) / max(1, refMaxW)
        let reservedVertical: CGFloat = selectedState == .expanded ? 120 : 68
        let heightScale = max(0.34, (screenH - reservedVertical) / max(1, refMaxH))
        let scale = min(0.76, min(widthScale, heightScale))

        let state = selectedState.notchState
        let rawSize = geometry.size(for: state)
        let previewW = max(64, rawSize.width * scale)
        let previewH = max(18, (rawSize.height - OlloNotchGeometry.topBleed) * scale)
        let topR = geometry.topRadius(for: state) * scale
        let bottomR = geometry.bottomRadius(for: state) * scale

        ZStack(alignment: .top) {
          stageBackdrop
            .frame(width: stageW, height: stageH)

          // MacBook bezel & screen backdrop
          ZStack(alignment: .top) {
            bezelOuterShape
              .fill(Color.black)
              .frame(width: bezelW, height: bezelH)

            ZStack(alignment: .top) {
              screenBackdrop
              if selectedState != .expanded { previewMenuBarHint }
            }
            .frame(width: screenW, height: screenH)
            .clipShape(screenInnerShape)
            .padding(.top, bezelThickness)
          }
          .frame(width: bezelW, height: bezelH, alignment: .top)
          .mask(
            LinearGradient(
              stops: [
                .init(color: .black, location: 0.0),
                .init(color: .black, location: 0.68),
                .init(color: .black.opacity(0.62), location: 0.84),
                .init(color: .black.opacity(0.18), location: 0.94),
                .init(color: .clear, location: 1.0),
              ],
              startPoint: .top,
              endPoint: .bottom
            )
          )
          .padding(.top, bezelTopInset)

          // Floating Stage HUD (top-left & top-right)
          HStack {
            Button {
              withAnimation(.easeOut(duration: 0.18)) {
                showsSafeGuides.toggle()
              }
            } label: {
              HStack(spacing: 5) {
                Image(systemName: "viewfinder")
                  .font(.system(size: 10.5, weight: .semibold))
                Text("安全区参考线")
                  .font(.system(size: 11, weight: .medium))
              }
              .foregroundStyle(Color.white.opacity(0.94))
              .padding(.horizontal, 10)
              .padding(.vertical, 4.5)
              .background(
                Capsule(style: .continuous)
                  .fill(
                    showsSafeGuides
                      ? Color(red: 0.14, green: 0.56, blue: 0.99).opacity(0.84)
                      : Color.black.opacity(0.46)
                  )
              )
              .overlay {
                Capsule(style: .continuous)
                  .strokeBorder(Color.white.opacity(showsSafeGuides ? 0.34 : 0.16), lineWidth: 0.75)
              }
            }
            .buttonStyle(.plain)

            Spacer(minLength: 8)

            Text(screenReferenceText)
              .font(.system(size: 10.5, weight: .medium, design: .monospaced))
              .foregroundStyle(Color.white.opacity(0.90))
              .padding(.horizontal, 10)
              .padding(.vertical, 4.5)
              .background(
                Capsule(style: .continuous)
                  .fill(Color.black.opacity(0.46))
              )
              .overlay {
                Capsule(style: .continuous)
                  .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75)
              }
          }
          .padding(.horizontal, 12)
          .padding(.top, 10)

          // Interactive Notch + Floating Bottom Dock + Dimension Callout
          VStack(spacing: 8) {
            VStack(spacing: max(4, OlloNotchGeometry.bottomFunctionDockSpacing * scale)) {
              interactiveNotchShell(
                state: state,
                previewW: previewW,
                previewH: previewH,
                topR: topR,
                bottomR: bottomR,
                scale: scale
              )

              if state == .expanded {
                expandedPreviewBottomDock(scale: scale)
                  .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .top)))
              }
            }

            dimensionCalloutPill(for: rawSize)
          }
          .padding(.top, bezelTopInset + bezelThickness)
          .animation(
            (reduceMotion || isDraggingNotch)
              ? nil
              : .spring(response: 0.34, dampingFraction: 0.78),
            value: selectedState
          )
          .animation(
            (reduceMotion || isDraggingNotch)
              ? nil
              : .spring(response: 0.28, dampingFraction: 0.82),
            value: sizeSettings.preferences
          )
        }
        .frame(width: stageW, height: stageH, alignment: .top)
      }
      .frame(height: stageHeight)
      .clipShape(outerShape)
      .overlay {
        outerShape.strokeBorder(
          LinearGradient(
            colors: isDark
              ? [Color.white.opacity(0.18), Color.white.opacity(0.07)]
              : [Color.white.opacity(0.85), Color.white.opacity(0.35)],
            startPoint: .top,
            endPoint: .bottom
          ),
          lineWidth: 1
        )
        .allowsHitTesting(false)
      }
      .onHover { hovering in
        isHoveringStage = hovering
      }

      bottomModeSwitcher
    }
  }

  private var screenReferenceText: String {
    let sw = Int(geometry.screenFrame.width.rounded())
    let sh = Int(geometry.screenFrame.height.rounded())
    if let cam = geometry.cameraFrame {
      return "\(sw) × \(sh) · 硬件刘海 \(Int(cam.width.rounded()))×\(Int(cam.height.rounded()))"
    }
    return "\(sw) × \(sh) · 标准屏"
  }

  private var previewMenuBarHint: some View {
    HStack {
      HStack(spacing: 8) {
        Text("")
        Text("Ollo").fontWeight(.semibold)
        Text("文件").opacity(0.65)
        Text("显示").opacity(0.65)
      }
      Spacer()
      HStack(spacing: 8) {
        Text("100%")
        Text("Ollo 实时同步")
      }
    }
    .font(.system(size: 9.5, weight: .medium))
    .foregroundStyle(isDark ? Color.white.opacity(0.45) : Color.black.opacity(0.42))
    .padding(.horizontal, 14)
    .frame(height: 20)
    .allowsHitTesting(false)
  }

  private func interactiveNotchShell(
    state: OlloNotchState,
    previewW: CGFloat,
    previewH: CGFloat,
    topR: CGFloat,
    bottomR: CGFloat,
    scale: CGFloat
  ) -> some View {
    let notchShape = OlloNotchShape(topRadius: topR, bottomRadius: bottomR)
    let canDrag = selectedState != .hovering
    let showHandles = canDrag && (isHoveringStage || isDraggingNotch)
    let showCameraGhost = showsSafeGuides || (isDraggingNotch && selectedState == .collapsed)

    return ZStack(alignment: .top) {
      ZStack(alignment: .top) {
        notchShape.fill(Color.black)

        if state == .expanded {
          expandedPreviewContent(scale: scale)
            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))

          notchShape
            .stroke(Color.white.opacity(0.13), lineWidth: 1)
            .mask(
              VStack(spacing: 0) {
                Color.clear.frame(height: 2.5)
                Color.black
              }
            )
        }

        if showCameraGhost, let camera = geometry.cameraFrame {
          let camW = camera.width * scale
          let camH = camera.height * scale
          UnevenRoundedRectangle(
            topLeadingRadius: 0,
            bottomLeadingRadius: 6,
            bottomTrailingRadius: 6,
            topTrailingRadius: 0,
            style: .continuous
          )
          .fill(Color.red.opacity(0.18))
          .overlay {
            UnevenRoundedRectangle(
              topLeadingRadius: 0,
              bottomLeadingRadius: 6,
              bottomTrailingRadius: 6,
              topTrailingRadius: 0,
              style: .continuous
            )
            .stroke(
              Color.red.opacity(0.78),
              style: StrokeStyle(lineWidth: 1, dash: [3, 2])
            )
          }
          .overlay {
            HStack(spacing: 3) {
              Circle().fill(Color.red).frame(width: 4, height: 4)
              Text("摄像头禁区")
                .font(.system(size: 7.5, weight: .semibold))
                .foregroundStyle(Color.red.opacity(0.92))
            }
          }
          .frame(width: camW, height: camH)
          .allowsHitTesting(false)
        }
      }
      .frame(width: previewW, height: previewH)
      .clipShape(notchShape)
      .shadow(
        color: .black.opacity(state == .expanded ? 0.44 : 0.30),
        radius: state == .expanded ? 11 : 6,
        y: state == .expanded ? 5 : 2
      )

      // Direct-manipulation drag handles
      if canDrag {
        // Left edge handle
        resizeEdgeHandle(axis: .left, scale: scale, visible: showHandles)
          .frame(width: 14, height: max(14, previewH * 0.62))
          .position(x: 0, y: previewH * 0.5)

        // Right edge handle
        resizeEdgeHandle(axis: .right, scale: scale, visible: showHandles)
          .frame(width: 14, height: max(14, previewH * 0.62))
          .position(x: previewW, y: previewH * 0.5)

        // Bottom edge handle
        resizeEdgeHandle(axis: .bottom, scale: scale, visible: showHandles)
          .frame(width: max(24, previewW * 0.42), height: 14)
          .position(x: previewW * 0.5, y: previewH)

        // Bottom-right corner handle
        resizeCornerHandle(scale: scale, visible: showHandles)
          .position(x: previewW - 2, y: previewH - 2)
      }
    }
    .frame(width: previewW, height: previewH)
  }

  private func expandedPreviewContent(scale: CGFloat) -> some View {
    let contentMetrics = geometry.expandedMetrics.mainContentRegion.size
    return VStack(spacing: 6) {
      HStack(spacing: 0) {
        Spacer(minLength: 8)

        OlloLottieIconView(
          icon: .settings,
          playTrigger: 0,
          color: Color(white: 0.72),
          size: max(10, 14 * scale),
          reduceMotion: reduceMotion
        )
        .frame(width: max(16, 22 * scale), height: max(14, 20 * scale))
      }
      .padding(.horizontal, max(10, 14 * scale))
      .padding(.top, max(4, 6 * scale))

      HStack(spacing: 6) {
        VStack(alignment: .leading, spacing: 2) {
          Text("\(previewNavFeature.title)内容区")
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(Color.white.opacity(0.82))
            .lineLimit(1)
          Spacer(minLength: 0)
          Text(
            "安全区 · \(Int(contentMetrics.width.rounded())) × \(Int(contentMetrics.height.rounded())) pt"
          )
          .font(.system(size: 8.5, weight: .medium, design: .monospaced))
          .foregroundStyle(Color.white.opacity(0.45))
          .lineLimit(1)
        }
        .padding(7)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
          RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(Color.white.opacity(0.055))
            .overlay {
              RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
            }
        )

        VStack(alignment: .leading, spacing: 4) {
          Text("动态卡片")
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(Color.white.opacity(0.82))
            .lineLimit(1)
          Spacer(minLength: 0)
          HStack(alignment: .bottom, spacing: 3) {
            ForEach([0.45, 0.82, 0.60, 0.96, 0.54], id: \.self) { ratio in
              RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(
                  ratio > 0.9
                    ? Color(red: 0.28, green: 0.68, blue: 1.0).opacity(0.62)
                    : Color.white.opacity(0.18)
                )
                .frame(height: max(6, 20 * ratio))
            }
          }
        }
        .padding(7)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
          RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(Color.white.opacity(0.055))
            .overlay {
              RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
            }
        )
      }
      .padding(6)
      .background(
        RoundedRectangle(cornerRadius: 9, style: .continuous)
          .fill(showsSafeGuides ? Color.blue.opacity(0.09) : Color.white.opacity(0.025))
          .overlay {
            if showsSafeGuides {
              RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(
                  Color(red: 0.38, green: 0.65, blue: 0.98).opacity(0.70),
                  style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                )
            }
          }
      )
      .padding(.horizontal, max(10, 14 * scale))
      .padding(.bottom, max(6, 8 * scale))
    }
  }

  private func expandedPreviewBottomDock(scale: CGFloat) -> some View {
    let factor = max(0.6, scale)
    return OlloBottomFunctionDock(
      isOpen: true,
      selectedFeature: previewNavFeature,
      targetDockWidth: OlloNotchGeometry.bottomFunctionDockWidth,
      kinematics: OlloLiquidDockKinematics(progress: 1, reduceMotion: reduceMotion),
      reduceMotion: reduceMotion,
      onSelect: { previewNavFeature = $0 }
    )
    .scaleEffect(factor)
    .frame(
      width: OlloNotchGeometry.bottomFunctionDockWidth * factor,
      height: OlloNotchGeometry.bottomFunctionDockHeight * factor
    )
  }

  private func resizeEdgeHandle(
    axis: OlloNotchResizeHandle,
    scale: CGFloat,
    visible: Bool
  ) -> some View {
    let isHorizontal = axis == .left || axis == .right
    return ZStack {
      Color.clear.contentShape(Rectangle())
      Capsule(style: .continuous)
        .fill(
          isDraggingNotch
            ? Color(red: 0.28, green: 0.68, blue: 1.0)
            : Color.white.opacity(0.88)
        )
        .frame(
          width: isHorizontal ? 3.5 : 30,
          height: isHorizontal ? 18 : 3.5
        )
        .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
    }
    .opacity(visible ? 1 : 0)
    .animation(.easeOut(duration: 0.16), value: visible)
    .modifier(
      OlloHoverCursorModifier(cursor: isHorizontal ? .resizeLeftRight : .resizeUpDown) { _ in }
    )
    .gesture(resizeGesture(handle: axis, scale: scale))
  }

  private func resizeCornerHandle(scale: CGFloat, visible: Bool) -> some View {
    ZStack {
      Color.clear
        .frame(width: 16, height: 16)
        .contentShape(Rectangle())
      Circle()
        .fill(Color(red: 0.28, green: 0.68, blue: 1.0))
        .overlay {
          Circle().strokeBorder(Color.white, lineWidth: 1.5)
        }
        .frame(width: 8, height: 8)
        .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
    }
    .opacity(visible ? 1 : 0)
    .animation(.easeOut(duration: 0.16), value: visible)
    .gesture(resizeGesture(handle: .corner, scale: scale))
  }

  private func resizeGesture(
    handle: OlloNotchResizeHandle,
    scale: CGFloat
  ) -> some Gesture {
    DragGesture(minimumDistance: 1, coordinateSpace: .global)
      .onChanged { value in
        guard selectedState != .hovering else { return }
        if dragStartSize == nil {
          dragStartSize = geometry.size(for: selectedState.notchState)
          isDraggingNotch = true
        }
        guard let start = dragStartSize else { return }
        let safeScale = max(0.25, scale)
        let dx = value.translation.width / safeScale
        let dy = value.translation.height / safeScale

        var nextW = start.width
        var nextH = start.height

        switch handle {
        case .right:
          nextW = start.width + dx * 2
        case .left:
          nextW = start.width - dx * 2
        case .bottom:
          nextH = start.height + dy
        case .corner:
          nextW = start.width + dx * 2
          nextH = start.height + dy
        }

        applyDraggedSize(
          width: nextW,
          height: nextH,
          primaryAxis: handle == .bottom ? .height : .width,
          allowAspectSync: handle != .corner
        )
      }
      .onEnded { _ in
        dragStartSize = nil
        isDraggingNotch = false
      }
  }

  private enum ResizeAxis { case width, height }

  private func applyDraggedSize(
    width: CGFloat,
    height: CGFloat,
    primaryAxis: ResizeAxis,
    allowAspectSync: Bool
  ) {
    switch selectedState {
    case .collapsed:
      let wRange = geometry.collapsedWidthRange
      let hRange = geometry.collapsedHeightRange
      let snappedW = snap(clamp(width.rounded(), to: wRange), to: geometry.defaultCollapsedSize.width, threshold: 5)
      let snappedH = snap(clamp(height.rounded(), to: hRange), to: geometry.defaultCollapsedSize.height, threshold: 3)
      sizeSettings.setCollapsedSize(
        width: snappedW,
        height: snappedH,
        hardwareSize: geometry.defaultCollapsedSize
      )

    case .expanded:
      let wRange = geometry.expandedWidthRange
      let hRange = geometry.expandedHeightRange
      var w = snap(clamp(width.rounded(), to: wRange), to: OlloNotchSizePreferences.defaultExpandedWidth, threshold: 6)
      var h = snap(clamp(height.rounded(), to: hRange), to: OlloNotchSizePreferences.defaultExpandedHeight, threshold: 5)
      if sizeSettings.locksExpandedAspectRatio && allowAspectSync && lockedAspectRatio > 0 {
        if primaryAxis == .width {
          h = clamp((w / lockedAspectRatio).rounded(), to: hRange)
        } else {
          w = clamp((h * lockedAspectRatio).rounded(), to: wRange)
        }
      }
      sizeSettings.setExpandedSize(width: w, height: h)

    case .hovering:
      break
    }
  }

  private func dimensionCalloutPill(for size: CGSize) -> some View {
    let pct = (size.width / max(1, geometry.screenFrame.width)) * 100
    return HStack(spacing: 7) {
      Text("W \(Int(size.width.rounded())) pt")
      Text("×").opacity(0.45)
      Text("H \(Int(size.height.rounded())) pt")
      Text("·").opacity(0.45)
      Text(String(format: "%.1f%% 屏宽", pct))
    }
    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
    .foregroundStyle(Color.white.opacity(0.95))
    .padding(.horizontal, 10)
    .padding(.vertical, 3.5)
    .background(
      Capsule(style: .continuous)
        .fill(
          isDraggingNotch
            ? Color(red: 0.14, green: 0.56, blue: 0.99).opacity(0.90)
            : Color.black.opacity(0.64)
        )
    )
    .overlay {
      Capsule(style: .continuous)
        .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75)
    }
    .scaleEffect(isDraggingNotch ? 1.04 : 1.0)
    .animation(.easeOut(duration: 0.16), value: isDraggingNotch)
    .allowsHitTesting(false)
  }

  // MARK: - Active State Customizer Card

  private var activeStateEditorSection: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text(editorSectionTitle)
          .font(.system(size: 13, weight: .semibold))
          .accessibilityAddTraits(.isHeader)
        Spacer()
        Text(editorRangeNote)
          .font(.system(size: 11.5))
          .foregroundStyle(.tertiary)
        Button("恢复当前默认") {
          resetCurrentState()
        }
        .buttonStyle(.plain)
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(isCurrentStateDefault ? Color.secondary.opacity(0.45) : Color.accentColor)
        .disabled(isCurrentStateDefault)
        .padding(.leading, 4)
      }
      .padding(.horizontal, 2)

      OlloSettingsGroupedCard {
        if selectedState == .hovering {
          hoverGrowthEditorContent
        } else {
          dualAxisEditorContent
        }
      }
    }
  }

  private var editorSectionTitle: String {
    switch selectedState {
    case .collapsed: "收起态尺寸调节"
    case .hovering: "悬停态扩展调节"
    case .expanded: "展开态尺寸调节"
    }
  }

  private var editorRangeNote: String {
    switch selectedState {
    case .collapsed:
      let w = geometry.collapsedWidthRange
      let h = geometry.collapsedHeightRange
      return "范围 \(Int(w.lowerBound.rounded()))–\(Int(w.upperBound.rounded())) × \(Int(h.lowerBound.rounded()))–\(Int(h.upperBound.rounded())) pt"
    case .hovering:
      return "基于收起态自动外扩"
    case .expanded:
      let w = geometry.expandedWidthRange
      let h = geometry.expandedHeightRange
      return "范围 \(Int(w.lowerBound.rounded()))–\(Int(w.upperBound.rounded())) × \(Int(h.lowerBound.rounded()))–\(Int(h.upperBound.rounded())) pt"
    }
  }

  private var isCurrentStateDefault: Bool {
    switch selectedState {
    case .collapsed: sizeSettings.preferences.isCollapsedDefault
    case .hovering: sizeSettings.preferences.isHoveringDefault
    case .expanded: sizeSettings.preferences.isExpandedDefault
    }
  }

  private func resetCurrentState() {
    withAnimation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.82)) {
      switch selectedState {
      case .collapsed:
        sizeSettings.resetCollapsed()
      case .hovering:
        sizeSettings.resetHovering()
      case .expanded:
        sizeSettings.resetExpanded()
        lockedAspectRatio =
          OlloNotchSizePreferences.defaultExpandedWidth
          / OlloNotchSizePreferences.defaultExpandedHeight
      }
    }
  }

  private var hoverGrowthEditorContent: some View {
    OlloPrecisionDimensionRow(
      symbol: "cursorarrow.motionlines",
      tint: .indigo,
      title: "悬停扩展增量",
      value: Binding(
        get: { geometry.hoverGrowth },
        set: { sizeSettings.setHoverGrowth($0) }
      ),
      range: OlloNotchSizePreferences.minHoverGrowth...OlloNotchSizePreferences.maxHoverGrowth,
      defaultValue: OlloNotchSizePreferences.defaultHoverGrowth,
      step: 1,
      snapThreshold: 1
    )
  }

  @ViewBuilder
  private var dualAxisEditorContent: some View {
    let isExpanded = selectedState == .expanded
    let presets = isExpanded ? expandedPresets : collapsedPresets
    let currentSize = isExpanded ? geometry.expandedSize : geometry.restingSize
    let wRange = isExpanded ? geometry.expandedWidthRange : geometry.collapsedWidthRange
    let hRange = isExpanded ? geometry.expandedHeightRange : geometry.collapsedHeightRange
    let defaultW =
      isExpanded
      ? OlloNotchSizePreferences.defaultExpandedWidth : geometry.defaultCollapsedSize.width
    let defaultH =
      isExpanded
      ? OlloNotchSizePreferences.defaultExpandedHeight : geometry.defaultCollapsedSize.height

    // Presets bar
    HStack(spacing: 12) {
      Text("快速预设")
        .font(.system(size: 13, weight: .semibold))
      Spacer(minLength: 8)
      HStack(spacing: 3) {
        ForEach(presets) { preset in
          let isSelected =
            abs(currentSize.width - preset.width) < 1 && abs(currentSize.height - preset.height) < 1
          Button {
            withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.82)) {
              if isExpanded {
                sizeSettings.setExpandedSize(width: preset.width, height: preset.height)
                if preset.height > 0 {
                  lockedAspectRatio = preset.width / preset.height
                }
              } else {
                sizeSettings.setCollapsedSize(
                  width: preset.width,
                  height: preset.height,
                  hardwareSize: geometry.defaultCollapsedSize
                )
              }
            }
          } label: {
            HStack(spacing: 4) {
              Text(preset.label)
                .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
              Text("\(Int(preset.width))×\(Int(preset.height))")
                .font(.system(size: 10, design: .monospaced))
                .opacity(0.65)
            }
            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background {
              if isSelected {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                  .fill(isDark ? Color.white.opacity(0.14) : Color.white)
                  .shadow(color: .black.opacity(isDark ? 0.30 : 0.10), radius: 2, y: 1)
              }
            }
          }
          .buttonStyle(.plain)
        }
      }
      .padding(3)
      .background(
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .fill(Color.primary.opacity(isDark ? 0.06 : 0.045))
      )
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 12)

    OlloSettingsRowDivider(leadingInset: 16)

    // Width slider
    OlloPrecisionDimensionRow(
      symbol: "arrow.left.and.right",
      tint: .blue,
      title: "宽度",
      value: Binding(
        get: { currentSize.width },
        set: { newW in
          if isExpanded {
            let clampedW = clamp(newW.rounded(), to: wRange)
            let nextH: CGFloat =
              sizeSettings.locksExpandedAspectRatio && lockedAspectRatio > 0
              ? clamp((clampedW / lockedAspectRatio).rounded(), to: hRange)
              : currentSize.height
            sizeSettings.setExpandedSize(width: clampedW, height: nextH)
          } else {
            sizeSettings.setCollapsedSize(
              width: clamp(newW.rounded(), to: wRange),
              height: currentSize.height,
              hardwareSize: geometry.defaultCollapsedSize
            )
          }
        }
      ),
      range: wRange,
      defaultValue: defaultW,
      step: 4,
      snapThreshold: 5
    )

    OlloSettingsRowDivider(leadingInset: 16)

    // Height slider
    OlloPrecisionDimensionRow(
      symbol: "arrow.up.and.down",
      tint: .purple,
      title: "高度",
      value: Binding(
        get: { currentSize.height },
        set: { newH in
          if isExpanded {
            let clampedH = clamp(newH.rounded(), to: hRange)
            let nextW: CGFloat =
              sizeSettings.locksExpandedAspectRatio && lockedAspectRatio > 0
              ? clamp((clampedH * lockedAspectRatio).rounded(), to: wRange)
              : currentSize.width
            sizeSettings.setExpandedSize(width: nextW, height: clampedH)
          } else {
            sizeSettings.setCollapsedSize(
              width: currentSize.width,
              height: clamp(newH.rounded(), to: hRange),
              hardwareSize: geometry.defaultCollapsedSize
            )
          }
        }
      ),
      range: hRange,
      defaultValue: defaultH,
      step: 2,
      snapThreshold: 4
    )

    OlloSettingsRowDivider(leadingInset: 16)

    // Contextual footer row
    if isExpanded {
      HStack(spacing: 12) {
        ZStack {
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color.teal.opacity(isDark ? 0.18 : 0.12))
          Image(systemName: sizeSettings.locksExpandedAspectRatio ? "lock.fill" : "lock.open")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.teal)
        }
        .frame(width: 28, height: 28)

        VStack(alignment: .leading, spacing: 2) {
          Text("锁定宽高比例")
            .font(.system(size: 13.5, weight: .semibold))
          Text(
            String(
              format: "%.2f:1",
              currentSize.width / max(1, currentSize.height)
            )
          )
          .font(.system(size: 11))
          .foregroundStyle(.secondary)
        }

        Spacer(minLength: 8)

        Toggle(
          "锁定宽高比例",
          isOn: Binding(
            get: { sizeSettings.locksExpandedAspectRatio },
            set: { locked in
              if locked, currentSize.height > 0 {
                lockedAspectRatio = currentSize.width / currentSize.height
              }
              sizeSettings.locksExpandedAspectRatio = locked
            }
          )
        )
        .labelsHidden()
        .toggleStyle(.switch)
        .controlSize(.small)
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 12)
    } else {
      HStack(spacing: 12) {
        ZStack {
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color.green.opacity(isDark ? 0.18 : 0.12))
          Image(systemName: "checkmark.shield.fill")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.green)
        }
        .frame(width: 28, height: 28)

        VStack(alignment: .leading, spacing: 2) {
          Text("硬件摄像头安全下限保护")
            .font(.system(size: 13.5, weight: .semibold))
          Text(
            "\(formatOlloSize(geometry.hardwareRestingSize))"
          )
          .font(.system(size: 11))
          .foregroundStyle(.secondary)
        }

        Spacer(minLength: 8)

        Text("已保护")
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(.green)
          .padding(.horizontal, 9)
          .padding(.vertical, 4)
          .background(
            Capsule(style: .continuous)
              .fill(Color.green.opacity(isDark ? 0.18 : 0.12))
          )
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 12)
    }
  }

  // MARK: - 3-State Live Overview Cards

  private var threeStateOverviewSection: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("三态尺寸总览")
          .font(.system(size: 13, weight: .semibold))
          .accessibilityAddTraits(.isHeader)
        Spacer()
        Button("全部恢复默认") {
          withAnimation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.82)) {
            sizeSettings.resetAll()
            lockedAspectRatio =
              OlloNotchSizePreferences.defaultExpandedWidth
              / OlloNotchSizePreferences.defaultExpandedHeight
          }
        }
        .buttonStyle(.plain)
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(
          sizeSettings.preferences.hasAnyCustomization
            ? Color.accentColor : Color.secondary.opacity(0.45)
        )
        .disabled(!sizeSettings.preferences.hasAnyCustomization)
        .padding(.leading, 4)
      }
      .padding(.horizontal, 2)

      HStack(spacing: 10) {
        summaryCard(
          option: .collapsed,
          tag: sizeSettings.preferences.isCollapsedDefault ? "贴合硬件" : "自定义",
          value: formatOlloSize(geometry.restingSize),
          subtitle: "硬件下限 \(formatOlloSize(geometry.defaultCollapsedSize))"
        )

        summaryCard(
          option: .hovering,
          tag: sizeSettings.preferences.isHoveringDefault
            ? "自动派生" : "+\(Int(geometry.hoverGrowth.rounded())) pt",
          value: formatOlloSize(geometry.hoveringSize),
          subtitle: "宽高 +\(Int(geometry.hoverGrowth.rounded())) pt"
        )

        summaryCard(
          option: .expanded,
          tag: expandedPresetTag,
          value: formatOlloSize(geometry.expandedSize),
          subtitle: String(
            format: "占屏宽 %.1f%% · %.2f:1",
            (geometry.expandedSize.width / max(1, geometry.screenFrame.width)) * 100,
            geometry.expandedSize.width / max(1, geometry.expandedSize.height)
          )
        )
      }
    }
  }

  private var expandedPresetTag: String {
    let exp = geometry.expandedSize
    if let preset = expandedPresets.first(where: {
      abs($0.width - exp.width) < 1 && abs($0.height - exp.height) < 1
    }) {
      return preset.label
    }
    return "自定义"
  }

  private func summaryCard(
    option: OlloPreviewStateOption,
    tag: String,
    value: String,
    subtitle: String
  ) -> some View {
    let isActive = selectedState == option
    let cardFill =
      isActive
      ? Color.accentColor.opacity(isDark ? 0.16 : 0.09)
      : (isDark ? Color.white.opacity(0.045) : Color(white: 0.975))
    let border =
      isActive
      ? Color.accentColor.opacity(0.85)
      : Color.primary.opacity(isDark ? 0.09 : 0.07)

    return Button {
      withAnimation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.82)) {
        selectedState = option
      }
    } label: {
      VStack(alignment: .leading, spacing: 6) {
        HStack {
          Text(option.title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.primary)
          Spacer(minLength: 4)
          Text(tag)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
              Capsule(style: .continuous)
                .fill(Color.primary.opacity(isDark ? 0.09 : 0.06))
            )
        }

        Text(value)
          .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
          .foregroundStyle(.primary)
          .lineLimit(1)

        Text(subtitle)
          .font(.system(size: 10.5))
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      .padding(.horizontal, 13)
      .padding(.vertical, 11)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        RoundedRectangle(cornerRadius: 14, style: .continuous)
          .fill(cardFill)
      )
      .overlay {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
          .strokeBorder(border, lineWidth: isActive ? 1.25 : 1)
      }
    }
    .buttonStyle(.plain)
  }

  // MARK: - Stage Backdrops & Bottom Switcher

  private var stageBackdrop: some View {
    ZStack {
      LinearGradient(
        stops: isDark
          ? [
            .init(color: Color(red: 0.22, green: 0.30, blue: 0.40), location: 0.0),
            .init(color: Color(red: 0.17, green: 0.23, blue: 0.32), location: 0.45),
            .init(color: Color(red: 0.12, green: 0.16, blue: 0.24), location: 1.0),
          ]
          : [
            .init(color: Color(red: 0.78, green: 0.86, blue: 0.94), location: 0.0),
            .init(color: Color(red: 0.66, green: 0.77, blue: 0.88), location: 0.38),
            .init(color: Color(red: 0.48, green: 0.59, blue: 0.71), location: 0.78),
            .init(color: Color(red: 0.37, green: 0.46, blue: 0.57), location: 1.0),
          ],
        startPoint: .top,
        endPoint: .bottom
      )
      RadialGradient(
        colors: [
          Color.white.opacity(isDark ? 0.06 : 0.22),
          Color.clear,
        ],
        center: .top,
        startRadius: 20,
        endRadius: 340
      )
    }
  }

  private var screenBackdrop: some View {
    LinearGradient(
      colors: isDark
        ? [
          Color(red: 0.19, green: 0.28, blue: 0.38),
          Color(red: 0.11, green: 0.17, blue: 0.26),
        ]
        : [
          Color(red: 0.88, green: 0.94, blue: 0.99),
          Color(red: 0.58, green: 0.72, blue: 0.86),
        ],
      startPoint: .top,
      endPoint: .bottom
    )
  }

  private var bottomModeSwitcher: some View {
    let flare: CGFloat = 15
    return HStack(spacing: 4) {
      ForEach(OlloPreviewStateOption.allCases) { option in
        let isSelected = selectedState == option
        let isHovered = hoveredOption == option
        Button {
          withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
            selectedState = option
          }
        } label: {
          Text(option.title)
            .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
            .foregroundStyle(
              isSelected
                ? Color.white
                : (isHovered ? Color.primary.opacity(0.85) : Color.secondary)
            )
            .frame(minWidth: 68)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background {
              if isSelected {
                Capsule(style: .continuous)
                  .fill(
                    LinearGradient(
                      colors: [
                        Color(red: 0.26, green: 0.67, blue: 1.0),
                        Color(red: 0.14, green: 0.56, blue: 0.99),
                      ],
                      startPoint: .top,
                      endPoint: .bottom
                    )
                  )
                  .shadow(
                    color: Color(red: 0.18, green: 0.58, blue: 1.0).opacity(isDark ? 0.42 : 0.45),
                    radius: 7,
                    y: 2
                  )
                  .matchedGeometryEffect(id: "OlloActiveModePill", in: modeSwitcherNamespace)
              }
            }
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
          if hovering {
            hoveredOption = option
          } else if hoveredOption == option {
            hoveredOption = nil
          }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
      }
    }
    .padding(.horizontal, flare + 10)
    .padding(.top, 9)
    .padding(.bottom, 6)
    .background(
      OlloBottomDockTabShape(topCornerRadius: 18, bottomFlareRadius: flare)
        .fill(panelBackground)
    )
    .accessibilityIdentifier("OlloPreviewStatePicker")
  }

  private func clamp(_ value: CGFloat, to range: ClosedRange<CGFloat>) -> CGFloat {
    min(range.upperBound, max(range.lowerBound, value))
  }

  private func snap(_ value: CGFloat, to target: CGFloat, threshold: CGFloat) -> CGFloat {
    abs(value - target) <= threshold ? target : value
  }
}

// MARK: - Precision Dimension Slider + Stepper Control

private struct OlloPrecisionDimensionRow: View {
  let symbol: String
  let tint: Color
  let title: String
  @Binding var value: CGFloat
  let range: ClosedRange<CGFloat>
  let defaultValue: CGFloat
  let step: CGFloat
  let snapThreshold: CGFloat

  @State private var draftText: String = ""
  @FocusState private var isEditingNumber: Bool
  @Environment(\.colorScheme) private var colorScheme
  private var isDark: Bool { colorScheme == .dark }

  private var delta: Int {
    Int((value - defaultValue).rounded())
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 12) {
        ZStack {
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(tint.opacity(isDark ? 0.18 : 0.12))
          Image(systemName: symbol)
            .font(.system(size: 13.5, weight: .semibold))
            .foregroundStyle(tint)
        }
        .frame(width: 28, height: 28)

        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 6) {
            Text(title)
              .font(.system(size: 13.5, weight: .semibold))
            if delta != 0 {
              Text(delta > 0 ? "+\(delta) pt" : "\(delta) pt")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(
                  Capsule(style: .continuous)
                    .fill(Color.accentColor.opacity(isDark ? 0.18 : 0.12))
                )
            }
          }
        }

        Spacer(minLength: 8)

        stepperInput
      }

      OlloDetentSlider(
        value: $value,
        range: range,
        defaultValue: defaultValue,
        snapThreshold: snapThreshold
      )
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 13)
    .onAppear {
      draftText = "\(Int(value.rounded()))"
    }
    .onChange(of: value) { _, newValue in
      if !isEditingNumber {
        draftText = "\(Int(newValue.rounded()))"
      }
    }
  }

  private var stepperInput: some View {
    HStack(spacing: 0) {
      Button {
        value = max(range.lowerBound, (value - step).rounded())
      } label: {
        Image(systemName: "minus")
          .font(.system(size: 10, weight: .bold))
          .foregroundStyle(.secondary)
          .frame(width: 24, height: 24)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)

      TextField("", text: $draftText)
        .textFieldStyle(.plain)
        .multilineTextAlignment(.center)
        .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
        .frame(width: 42)
        .focused($isEditingNumber)
        .onSubmit { commitDraft() }
        .onChange(of: isEditingNumber) { _, focused in
          if !focused { commitDraft() }
        }

      Text("pt")
        .font(.system(size: 10.5, design: .monospaced))
        .foregroundStyle(.tertiary)
        .padding(.trailing, 4)

      Button {
        value = min(range.upperBound, (value + step).rounded())
      } label: {
        Image(systemName: "plus")
          .font(.system(size: 10, weight: .bold))
          .foregroundStyle(.secondary)
          .frame(width: 24, height: 24)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
    }
    .padding(2)
    .background(
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .fill(Color.primary.opacity(isDark ? 0.07 : 0.048))
    )
    .overlay {
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .strokeBorder(
          isEditingNumber ? Color.accentColor.opacity(0.55) : Color.clear,
          lineWidth: 1
        )
    }
  }

  private func commitDraft() {
    if let parsed = Double(draftText.trimmingCharacters(in: .whitespaces)) {
      let clamped = min(range.upperBound, max(range.lowerBound, CGFloat(parsed).rounded()))
      value = clamped
      draftText = "\(Int(clamped))"
    } else {
      draftText = "\(Int(value.rounded()))"
    }
  }
}

private struct OlloDetentSlider: View {
  @Binding var value: CGFloat
  let range: ClosedRange<CGFloat>
  let defaultValue: CGFloat
  let snapThreshold: CGFloat

  @State private var isDragging = false
  @Environment(\.colorScheme) private var colorScheme
  private var isDark: Bool { colorScheme == .dark }

  var body: some View {
    VStack(spacing: 4) {
      GeometryReader { proxy in
        let trackWidth = max(1, proxy.size.width)
        let span = max(1, range.upperBound - range.lowerBound)
        let progress = min(1, max(0, (value - range.lowerBound) / span))
        let defaultProgress = min(1, max(0, (defaultValue - range.lowerBound) / span))
        let thumbX = progress * trackWidth
        let detentX = defaultProgress * trackWidth

        ZStack(alignment: .leading) {
          // Track background
          Capsule(style: .continuous)
            .fill(Color.primary.opacity(isDark ? 0.13 : 0.09))
            .frame(height: 5)

          // Active fill
          Capsule(style: .continuous)
            .fill(
              LinearGradient(
                colors: [
                  Color(red: 0.26, green: 0.67, blue: 1.0),
                  Color(red: 0.14, green: 0.56, blue: 0.99),
                ],
                startPoint: .leading,
                endPoint: .trailing
              )
            )
            .frame(width: max(5, thumbX), height: 5)

          // Default detent tick mark
          Capsule(style: .continuous)
            .fill(Color.secondary.opacity(0.55))
            .frame(width: 2, height: 11)
            .position(x: detentX, y: proxy.size.height * 0.5)

          // Thumb
          Circle()
            .fill(isDark ? Color(white: 0.96) : Color.white)
            .overlay {
              Circle()
                .strokeBorder(Color.black.opacity(isDark ? 0.22 : 0.10), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(isDark ? 0.45 : 0.20), radius: 3, y: 1.5)
            .frame(width: 17, height: 17)
            .scaleEffect(isDragging ? 1.12 : 1.0)
            .animation(.easeOut(duration: 0.12), value: isDragging)
            .position(x: min(max(8.5, thumbX), trackWidth - 8.5), y: proxy.size.height * 0.5)
        }
        .contentShape(Rectangle())
        .gesture(
          DragGesture(minimumDistance: 0)
            .onChanged { gesture in
              isDragging = true
              let ratio = min(1, max(0, gesture.location.x / trackWidth))
              let raw = range.lowerBound + ratio * span
              let rounded = raw.rounded()
              let snapped = abs(rounded - defaultValue) <= snapThreshold ? defaultValue : rounded
              value = min(range.upperBound, max(range.lowerBound, snapped))
            }
            .onEnded { _ in
              isDragging = false
            }
        )
      }
      .frame(height: 20)

      HStack {
        Text("\(Int(range.lowerBound.rounded()))")
        Spacer()
        Text("默认 \(Int(defaultValue.rounded()))")
          .foregroundStyle(.secondary)
        Spacer()
        Text("\(Int(range.upperBound.rounded()))")
      }
      .font(.system(size: 10, design: .monospaced))
      .foregroundStyle(.tertiary)
    }
  }
}
