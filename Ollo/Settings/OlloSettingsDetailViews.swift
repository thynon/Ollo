import AppKit
import SwiftUI

// MARK: - Shared Layout Helpers

struct OlloSettingsPageContainer<Content: View>: View {
  let title: String
  let trailingBadge: String?
  @ViewBuilder let content: Content

  init(
    title: String,
    trailingBadge: String? = nil,
    @ViewBuilder content: () -> Content
  ) {
    self.title = title
    self.trailingBadge = trailingBadge
    self.content = content()
  }

  @Environment(\.colorScheme) private var colorScheme
  private var isDark: Bool { colorScheme == .dark }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        HStack(alignment: .center, spacing: 12) {
          Text(title)
            .font(.system(size: 20, weight: .semibold))
            .accessibilityAddTraits(.isHeader)

          Spacer(minLength: 10)

          if let trailingBadge {
            Text(trailingBadge)
              .font(.system(size: 12, weight: .semibold, design: .monospaced))
              .foregroundStyle(.primary)
              .padding(.horizontal, 9)
              .padding(.vertical, 4)
              .background(
                Capsule(style: .continuous)
                  .fill(Color.primary.opacity(isDark ? 0.08 : 0.055))
              )
          }
        }
        .padding(.top, 6)
        .padding(.bottom, 4)

        content
      }
      .frame(maxWidth: 740, alignment: .leading)
      .padding(.horizontal, 28)
      .padding(.top, 16)
      .padding(.bottom, 28)
      .frame(maxWidth: .infinity)
      .olloScrollbar()
    }
  }
}

struct OlloSettingsSectionHeader: View {
  let title: String
  let trailing: String?

  init(_ title: String, trailing: String? = nil) {
    self.title = title
    self.trailing = trailing
  }

  var body: some View {
    HStack {
      Text(title)
        .font(.system(size: 13, weight: .semibold))
        .accessibilityAddTraits(.isHeader)
      Spacer()
      if let trailing {
        Text(trailing)
          .font(.system(size: 11.5))
          .foregroundStyle(.tertiary)
      }
    }
    .padding(.horizontal, 2)
  }
}

struct OlloSettingsGroupedCard<Content: View>: View {
  @ViewBuilder let content: Content
  @Environment(\.colorScheme) private var colorScheme

  private var isDark: Bool { colorScheme == .dark }
  private var cardFill: Color { isDark ? Color.white.opacity(0.045) : Color(white: 0.975) }
  private var cardStroke: Color { Color.primary.opacity(isDark ? 0.09 : 0.07) }

  var body: some View {
    VStack(spacing: 0) {
      content
    }
    .background(
      RoundedRectangle(cornerRadius: 18, style: .continuous)
        .fill(cardFill)
        .overlay {
          RoundedRectangle(cornerRadius: 18, style: .continuous)
            .strokeBorder(cardStroke, lineWidth: 1)
        }
    )
  }
}

struct OlloSettingsRowDivider: View {
  var leadingInset: CGFloat = 52
  @Environment(\.colorScheme) private var colorScheme
  private var isDark: Bool { colorScheme == .dark }

  var body: some View {
    Divider()
      .padding(.leading, leadingInset)
      .opacity(isDark ? 0.5 : 0.75)
  }
}

struct OlloBottomDockTabShape: Shape {
  var topCornerRadius: CGFloat = 18
  var bottomFlareRadius: CGFloat = 15

  func path(in rect: CGRect) -> Path {
    guard rect.width > 0, rect.height > 0 else { return Path() }
    let flare = min(bottomFlareRadius, rect.width * 0.25, rect.height * 0.45)
    let topRadius = min(
      topCornerRadius,
      max(0, (rect.width - flare * 2) / 2),
      max(0, rect.height - flare)
    )
    let left = rect.minX + flare
    let right = rect.maxX - flare
    let top = rect.minY
    let bottom = rect.maxY

    var path = Path()
    path.move(to: CGPoint(x: rect.minX, y: bottom))
    path.addQuadCurve(
      to: CGPoint(x: left, y: bottom - flare),
      control: CGPoint(x: left, y: bottom)
    )
    path.addLine(to: CGPoint(x: left, y: top + topRadius))
    path.addQuadCurve(
      to: CGPoint(x: left + topRadius, y: top),
      control: CGPoint(x: left, y: top)
    )
    path.addLine(to: CGPoint(x: right - topRadius, y: top))
    path.addQuadCurve(
      to: CGPoint(x: right, y: top + topRadius),
      control: CGPoint(x: right, y: top)
    )
    path.addLine(to: CGPoint(x: right, y: bottom - flare))
    path.addQuadCurve(
      to: CGPoint(x: rect.maxX, y: bottom),
      control: CGPoint(x: right, y: bottom)
    )
    path.closeSubpath()
    return path
  }
}

func currentOlloGeometry(
  preferences: OlloNotchSizePreferences = .default
) -> OlloNotchGeometry {
  if let screen = NSScreen.olloPreferredScreen {
    return OlloNotchGeometry(screen: screen, preferences: preferences)
  }
  return OlloNotchGeometry(
    screenFrame: CGDisplayBounds(CGMainDisplayID()),
    safeAreaTop: 0,
    leftAuxiliaryArea: nil,
    rightAuxiliaryArea: nil,
    menuBarHeight: NSStatusBar.system.thickness,
    backingScaleFactor: 1,
    preferences: preferences
  )
}

func formatOlloSize(_ size: CGSize) -> String {
  "\(Int(size.width.rounded())) × \(Int(size.height.rounded())) pt"
}

struct OlloPermissionsSettingsView: View {
  @ObservedObject var store: OlloAgentStore = .shared
  @ObservedObject var musicStore: OlloMusicStore = .shared
  @ObservedObject var calendar = OlloCalendarStore.shared
  @State private var isLaunchingAccessibilityGuide = false
  @State private var isRequestingAudioPermission = false
  @Environment(\.colorScheme) private var colorScheme

  private var isDark: Bool { colorScheme == .dark }

  private var permissionSummaryBadge: String {
    let grantedCount =
      (store.isAccessibilityTrusted ? 1 : 0)
      + (musicStore.audioCapturePermission == .granted ? 1 : 0)
      + (calendar.authorizationState == .authorized ? 1 : 0)
    return "\(grantedCount) / 3 已授权"
  }

  var body: some View {
    OlloSettingsPageContainer(title: "权限", trailingBadge: permissionSummaryBadge) {
      OlloSettingsGroup("系统权限") {
        if store.isAwaitingAccessibilityGuide && !store.isAccessibilityTrusted {
          accessibilityDashedPlaceholderCard
        } else {
          OlloSettingsRow("辅助功能", "accessibility", .blue) {
            permissionStatus(store.isAccessibilityTrusted ? "已授权" : "未授权", granted: store.isAccessibilityTrusted)
            if store.isAccessibilityTrusted {
              Button("系统设置") { store.openAccessibilitySettings() }
            } else {
              Button("允许…") { launchAccessibilityGuideFlow() }
                .disabled(isLaunchingAccessibilityGuide)
            }
          }
        }
        OlloSettingsRowDivider()
        OlloSettingsRow("系统音频录制", "waveform", .purple) {
          permissionStatus(musicStore.audioCapturePermission.title, granted: musicStore.audioCapturePermission == .granted)
          if musicStore.audioCapturePermission != .granted {
            Button("允许…") { requestAudioCapturePermission() }
              .disabled(isRequestingAudioPermission)
          }
          Button("系统设置") { musicStore.openAudioCaptureSettings() }
        }
        OlloSettingsRowDivider()
        OlloSettingsRow("日历", "calendar", .red) {
          let authorized = calendar.authorizationState == .authorized
          let pending = calendar.authorizationState == .notDetermined
          permissionStatus(authorized ? "已授权" : (pending ? "待授权" : "未授权"), granted: authorized)
          if pending {
            Button("允许…") { calendar.requestAccess() }
          } else {
            Button("系统设置") { calendar.openCalendarPrivacySettings() }
          }
        }
      }
    }
    .onAppear {
      store.refreshAccessibilityStatus()
      calendar.refreshAuthorizationStatus()
    }
  }

  private func permissionStatus(_ title: String, granted: Bool) -> some View {
    Label(title, systemImage: granted ? "checkmark.circle.fill" : "circle.dashed")
      .foregroundStyle(granted ? Color.green : .secondary)
      .font(.system(size: 12, weight: .medium))
  }

  private var accessibilityDashedPlaceholderCard: some View {
    let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
    return Button {
      store.openAccessibilitySettings(prompt: false)
      OlloAccessibilityGuidePanelController.shared.show(
        store: store,
        relativeTo: NSApp.keyWindow
      )
    } label: {
      Text("请在系统设置中完成授权")
        .font(.system(size: 11.5, weight: .semibold))
        .tracking(0.8)
        .foregroundStyle(Color.primary.opacity(0.54))
        .frame(maxWidth: .infinity)
        .frame(height: 66)
        .background(Color.clear)
        .overlay {
          shape.stroke(
            Color.primary.opacity(isDark ? 0.18 : 0.16),
            style: StrokeStyle(lineWidth: 1, dash: [4.5, 4.5])
          )
        }
        .contentShape(shape)
    }
    .buttonStyle(.plain)
    .help("点击重新唤起系统设置与拖拽助手")
  }

  private func requestAudioCapturePermission() {
    guard !isRequestingAudioPermission else { return }
    isRequestingAudioPermission = true
    musicStore.requestAudioCapturePermission { status in
      isRequestingAudioPermission = false
      if status == .denied {
        musicStore.openAudioCaptureSettings()
      }
    }
  }

  private func launchAccessibilityGuideFlow() {
    guard !isLaunchingAccessibilityGuide else { return }
    isLaunchingAccessibilityGuide = true
    let anchor = NSApp.keyWindow
    Task { @MainActor in
      // Replicate the brief disabled-gray transition (~0.22s) before morphing into the dashed placeholder.
      try? await Task.sleep(for: .milliseconds(220))
      isLaunchingAccessibilityGuide = false
      store.isAwaitingAccessibilityGuide = true
      store.openAccessibilitySettings(prompt: false)
      try? await Task.sleep(for: .milliseconds(160))
      OlloAccessibilityGuidePanelController.shared.show(
        store: store,
        relativeTo: anchor
      )
    }
  }
}

struct OlloFilesSettingsView: View {
  @ObservedObject var fileStore = OlloFileTrayStore.shared
  @ObservedObject var preferences = OlloInteractionSettings.shared
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var confirmClear = false

  private var isDark: Bool { colorScheme == .dark }

  var body: some View {
    OlloSettingsPageContainer(title: "文件托盘", trailingBadge: "\(fileStore.items.count) 个文件") {
      VStack(alignment: .leading, spacing: 10) {
        OlloSettingsSectionHeader("操作区样式")
        HStack(spacing: 12) {
          ForEach(OlloFileTrayActionStyle.allCases) { style in
            styleCard(for: style)
          }
        }
      }
      OlloSettingsGroup("拖放与历史") {
        OlloSettingsRow("拖入文件时自动展开", "arrow.down.doc", .blue) {
          Toggle("拖入文件时自动展开", isOn: $preferences.expandsOnFileDrag).labelsHidden()
        }
        OlloSettingsRowDivider()
        OlloSettingsRow("最近移除", "clock.arrow.circlepath", .purple) {
          Text("\(fileStore.history.count) 项").foregroundStyle(.secondary).monospacedDigit()
          Button("清空记录…") { confirmClear = true }.disabled(fileStore.history.isEmpty)
            .alert("清空最近移除的 \(fileStore.history.count) 条记录？", isPresented: $confirmClear) {
              Button("取消", role: .cancel) {}
              Button("清空记录", role: .destructive) { fileStore.clearHistory() }
            }
        }
      }
    }
  }

  private func styleCard(for style: OlloFileTrayActionStyle) -> some View {
    let isSelected = fileStore.actionStyle == style
    let accent = Color(red: 0.12, green: 0.52, blue: 1.0)

    return Button {
      withAnimation(reduceMotion ? .none : .easeOut(duration: 0.18)) {
        fileStore.actionStyle = style
      }
    } label: {
      VStack(alignment: .leading, spacing: 10) {
        styleDiagram(for: style)

        HStack(spacing: 8) {
          Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(isSelected ? accent : Color.secondary.opacity(0.6))

          Text(style.title)
            .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
            .foregroundStyle(.primary)

          Spacer(minLength: 0)
        }
      }
      .padding(12)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        RoundedRectangle(cornerRadius: 14, style: .continuous)
          .fill(
            isSelected
              ? accent.opacity(isDark ? 0.14 : 0.08)
              : Color.primary.opacity(isDark ? 0.035 : 0.025)
          )
          .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
              .strokeBorder(
                isSelected
                  ? accent.opacity(0.85)
                  : Color.primary.opacity(isDark ? 0.09 : 0.07),
                lineWidth: isSelected ? 1.5 : 1
              )
          }
      )
      .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
    .buttonStyle(.plain)
    .accessibilityLabel(style.title)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .accessibilityIdentifier("OlloFileTrayActionStyle.\(style.rawValue)")
  }

  private func styleDiagram(for style: OlloFileTrayActionStyle) -> some View {
    ZStack(alignment: .top) {
      OlloPreviewBackdrop(tint: .teal)

      VStack(spacing: 5) {
        // Mini expanded notch with dashed tray inside
        UnevenRoundedRectangle(
          topLeadingRadius: 2,
          bottomLeadingRadius: 8,
          bottomTrailingRadius: 8,
          topTrailingRadius: 2,
          style: .continuous
        )
        .fill(Color.black)
        .frame(width: 144, height: 42)
        .overlay {
          RoundedRectangle(cornerRadius: 5, style: .continuous)
            .strokeBorder(
              Color.white.opacity(0.28),
              style: StrokeStyle(lineWidth: 1, dash: [3, 2])
            )
            .padding(5)
        }

        // Mini bottom function dock
        Capsule(style: .continuous)
          .fill(Color.black)
          .frame(width: 62, height: 11)

        // Optional mini frosted floating action panel below dock
        if style == .floatingPanel {
          HStack(spacing: 6) {
            ForEach(["square.on.square", "airplayaudio", "arrow.triangle.2.circlepath", "trash"], id: \.self) { icon in
              Image(systemName: icon)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(Color.white)
                .frame(width: 15, height: 14)
            }
          }
          .padding(.horizontal, 10)
          .padding(.vertical, 6)
          .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
              .fill(isDark ? Color.white.opacity(0.16) : Color.black.opacity(0.22))
              .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                  .strokeBorder(Color.white.opacity(0.32), lineWidth: 0.75)
              }
          )
        }
      }
    }
    .frame(height: 104)
    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
  }
}
