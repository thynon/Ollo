import AppKit
import SwiftUI

struct OlloSettingsRow<Control: View>: View {
  let title: String
  let symbol: String
  let tint: Color
  @ViewBuilder let control: Control

  init(_ title: String, _ symbol: String, _ tint: Color = .blue, @ViewBuilder control: () -> Control) {
    self.title = title
    self.symbol = symbol
    self.tint = tint
    self.control = control()
  }

  var body: some View {
    HStack(spacing: 12) {
      Image(systemName: symbol)
        .font(.system(size: 14, weight: .semibold))
        .foregroundStyle(tint)
        .frame(width: 28, height: 28)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityHidden(true)
      Text(title).font(.system(size: 13, weight: .medium))
      Spacer(minLength: 6)
      control
        .controlSize(.small)
        .toggleStyle(.switch)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 11)
    .frame(maxWidth: .infinity)
  }
}

struct OlloSettingsGroup<Content: View>: View {
  let title: String
  let trailing: String?
  @ViewBuilder let content: Content

  init(_ title: String, trailing: String? = nil, @ViewBuilder content: () -> Content) {
    self.title = title
    self.trailing = trailing
    self.content = content()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      OlloSettingsSectionHeader(title, trailing: trailing)
      OlloSettingsGroupedCard { content }
    }
  }
}

/// A small desktop crop shared by the previews. No window or pointer monitor is installed.
struct OlloPreviewBackdrop: View {
  @Environment(\.colorScheme) private var scheme
  var tint: Color = .blue

  var body: some View {
    let dark = scheme == .dark
    LinearGradient(
      colors: [tint.opacity(dark ? 0.36 : 0.25), .indigo.opacity(dark ? 0.34 : 0.15),
               .purple.opacity(dark ? 0.26 : 0.18)],
      startPoint: .topLeading, endPoint: .bottomTrailing
    )
    .overlay {
      RadialGradient(colors: [.white.opacity(dark ? 0.09 : 0.60), .clear],
                     center: .bottomLeading, startRadius: 0, endRadius: 300)
    }
  }
}

struct OlloGeneralSettingsView: View {
  let navigation: OlloSettingsNavigation
  @ObservedObject var preferences = OlloInteractionSettings.shared
  @ObservedObject var sizes = OlloNotchSizeSettings.shared
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var preview: OlloNotchFeature = .home

  var body: some View {
    let geometry = currentOlloGeometry(preferences: sizes.preferences)
    OlloSettingsPageContainer(title: "通用") {
      VStack(spacing: OlloNotchGeometry.bottomFunctionDockSpacing) {
        OlloFeaturePreview(feature: preview)
          .frame(width: 288, height: 98)
          .background(.black, in: OlloNotchShape(topRadius: 9, bottomRadius: 24))
          .shadow(color: .black.opacity(0.20), radius: 10, y: 5)
        OlloBottomFunctionDock(
          isOpen: true, selectedFeature: preview, targetDockWidth: OlloNotchGeometry.bottomFunctionDockWidth,
          kinematics: OlloLiquidDockKinematics(progress: 1, reduceMotion: reduceMotion),
          reduceMotion: reduceMotion, onSelect: { preview = $0 }
        )
      }
      .padding(.bottom, 22)
      .frame(maxWidth: .infinity)
      .background(OlloPreviewBackdrop())
      .clipShape(RoundedRectangle(cornerRadius: 18))
      .onAppear { preview = preferences.openingFeature ?? .home }
      .onChange(of: preferences.openingFeature) { _, feature in
        if let feature { preview = feature }
      }

      OlloSettingsGroup("展开与收起") {
        OlloSettingsRow("展开时显示", "rectangle.3.group") {
          Picker("展开时显示", selection: $preferences.openingFeature) {
            Text("上次使用").tag(nil as OlloNotchFeature?)
            ForEach(OlloNotchFeature.allCases) { feature in
              Text(feature.title).tag(Optional(feature))
            }
          }
          .labelsHidden().pickerStyle(.segmented).frame(width: 320)
        }
        OlloSettingsRowDivider()
        OlloSettingsRow("指针移开后收起", "cursorarrow.motionlines", .purple) {
          Slider(value: Binding(get: { Double(preferences.collapseDelay) },
                                set: { preferences.collapseDelay = Int($0.rounded()) }),
                 in: 100...1000, step: 50)
            .frame(width: 194).accessibilityLabel("收起延迟")
            .accessibilityValue("\(preferences.collapseDelay) 毫秒")
          Text("\(preferences.collapseDelay) ms").monospacedDigit()
            .frame(width: 62, alignment: .trailing)
        }
      }
      OlloSettingsGroup("显示") {
        OlloSettingsRow("菜单栏图标", "menubar.rectangle", .indigo) {
          Toggle("菜单栏图标", isOn: $preferences.showsStatusItem).labelsHidden()
        }
        OlloSettingsRowDivider()
        OlloSettingsRow("展开尺寸", "arrow.up.left.and.arrow.down.right", .teal) {
          Text(formatOlloSize(geometry.expandedSize)).monospacedDigit().foregroundStyle(.secondary)
          Button("调整…") { navigation.section = .appearance }
        }
      }
    }
  }
}

private struct OlloFeaturePreview: View {
  let feature: OlloNotchFeature
  @ObservedObject var music = OlloMusicStore.shared
  @ObservedObject var calendar = OlloCalendarStore.shared
  @ObservedObject var tasks = OlloHomeTaskStore.shared
  @ObservedObject var files = OlloFileTrayStore.shared
  @ObservedObject var agents = OlloAgentStore.shared

  var body: some View {
    HStack(spacing: 12) {
      switch feature {
      case .home:
        OlloTrackArtwork(image: music.displayArtwork).frame(width: 42, height: 42)
        VStack(alignment: .leading, spacing: 5) {
          Text(music.title.isEmpty ? "音乐" : music.title).fontWeight(.semibold)
          Text(music.artist.isEmpty ? (music.isPlaying ? "播放中" : "未在播放") : music.artist)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        Divider().frame(height: 42)
        VStack(alignment: .leading, spacing: 6) {
          Label("任务", systemImage: "checklist").foregroundStyle(.orange)
          Text("\(tasks.pendingCount) 待完成").monospacedDigit()
        }
      case .calendar:
        Image(systemName: "calendar").font(.system(size: 28)).foregroundStyle(.red)
        VStack(alignment: .leading, spacing: 4) {
          Text("日历").fontWeight(.semibold)
          Text(
            calendar.authorizationState == .authorized
              ? (calendar.events.isEmpty ? "今日无活动" : "今日 \(calendar.events.count) 项活动")
              : "未授权访问"
          )
          .foregroundStyle(.secondary)
        }
      case .files:
        Image(systemName: "tray.full.fill").font(.system(size: 28)).foregroundStyle(.blue)
        Text("文件托盘").fontWeight(.semibold)
        Spacer()
        Text("\(files.items.count) 个文件").foregroundStyle(.secondary)
      case .agent:
        let activeProviders = OlloAgentProvider.allCases.filter { agents.isProviderEnabled($0) }
        let previewProviders = Array((activeProviders.isEmpty ? OlloAgentProvider.allCases : activeProviders).prefix(4))
        HStack(spacing: -6) {
          ForEach(previewProviders) { provider in
            OlloAgentProviderIconView(provider: provider, size: 24)
              .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                  .strokeBorder(Color.black, lineWidth: 1.5)
              }
          }
        }
        VStack(alignment: .leading, spacing: 3) {
          Text("Agent 接入").fontWeight(.semibold)
          Text(
            activeProviders.isEmpty
              ? "未启用"
              : "已开启 \(activeProviders.count) 个 · \(agents.overallConnectionStatus.shortTitle)"
          )
          .foregroundStyle(.secondary)
        }
        Spacer(minLength: 0)
      }
    }
    .padding(.horizontal, 28).padding(.top, 10)
    .lineLimit(1).font(.system(size: 12)).environment(\.colorScheme, .dark)
  }
}

private struct OlloTrackArtwork: View {
  let image: NSImage?
  var body: some View {
    Group {
      if let image {
        Image(nsImage: image).resizable().scaledToFill()
      } else {
        LinearGradient(colors: [.pink, .purple], startPoint: .topLeading, endPoint: .bottomTrailing)
          .overlay { Image(systemName: "music.note").font(.title2.bold()).foregroundStyle(.white) }
      }
    }
    .clipShape(RoundedRectangle(cornerRadius: 10))
  }
}

struct OlloHomeSettingsView: View {
  let navigation: OlloSettingsNavigation
  @ObservedObject var tasks = OlloHomeTaskStore.shared
  @ObservedObject var calendar = OlloCalendarStore.shared
  @AppStorage("OlloHome.showsMusicLauncher") private var showsLauncher = true
  @State private var confirmClear = false

  var body: some View {
    let completed = tasks.tasks.count - tasks.pendingCount
    OlloSettingsPageContainer(title: "主页") {
      OlloSettingsGroup("任务清单") {
        HStack(spacing: 24) {
          ZStack {
            Circle().stroke(Color.orange.opacity(0.16), lineWidth: 7)
            Circle().trim(from: 0, to: CGFloat(completed) / CGFloat(max(1, tasks.tasks.count)))
              .stroke(.orange, style: StrokeStyle(lineWidth: 7, lineCap: .round))
              .rotationEffect(.degrees(-90))
            Image(systemName: "checklist").font(.title).foregroundStyle(.orange)
          }
          .frame(width: 60, height: 60).accessibilityHidden(true)
          total("全部", tasks.tasks.count)
          Divider().frame(height: 32)
          total("待完成", tasks.pendingCount)
          Divider().frame(height: 32)
          total("已完成", completed)
        }
        .padding(.horizontal, 30).padding(.vertical, 22)
        OlloSettingsRowDivider(leadingInset: 16)
        OlloSettingsRow("显示已完成任务", "checkmark.circle", .green) {
          Toggle("显示已完成任务", isOn: $tasks.showsCompleted).labelsHidden()
        }
        OlloSettingsRowDivider()
        OlloSettingsRow("待完成任务置顶", "arrow.up.to.line", .orange) {
          Toggle("待完成任务置顶", isOn: $tasks.pendingFirst).labelsHidden().disabled(!tasks.showsCompleted)
        }
        OlloSettingsRowDivider()
        OlloSettingsRow("已完成任务", "archivebox", .secondary) {
          Button("清除…") { confirmClear = true }.disabled(!tasks.hasCompletedTasks)
            .alert("清除 \(completed) 项已完成任务？", isPresented: $confirmClear) {
              Button("取消", role: .cancel) {}
              Button("清除", role: .destructive) { tasks.clearCompleted() }
            }
        }
      }
      OlloSettingsGroup("快捷入口") {
        OlloSettingsRow("音乐快速启动", "music.note", .pink) {
          Toggle("音乐快速启动", isOn: $showsLauncher).labelsHidden()
        }
        OlloSettingsRowDivider()
        OlloSettingsRow("今日日程", "calendar", .red) {
          if calendar.authorizationState == .authorized {
            Text("\(calendar.events.count) 项").foregroundStyle(.secondary)
            Button("打开日历") { calendar.openCalendarApp() }
          } else {
            Button("日历权限…") { navigation.section = .permissions }
          }
        }
      }
    }
  }

  private func total(_ label: String, _ count: Int) -> some View {
    VStack(spacing: 3) {
      Text("\(count)").font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit()
      Text(label).font(.callout).foregroundStyle(.secondary)
    }.frame(maxWidth: .infinity)
  }
}

struct OlloMusicSettingsView: View {
  let navigation: OlloSettingsNavigation
  @ObservedObject var music = OlloMusicStore.shared
  @ObservedObject var preferences = OlloInteractionSettings.shared
  @ObservedObject var sizes = OlloNotchSizeSettings.shared
  @AppStorage("OlloMusic.rotatesArtwork") private var rotatesArtwork = true
  @AppStorage("OlloMusic.colorsWaveform") private var colorsWaveform = true
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let geometry = currentOlloGeometry(preferences: sizes.preferences)
    let size = geometry.size(for: .collapsed, hasActiveMusic: preferences.showsCollapsedPlayer)
    OlloSettingsPageContainer(title: "音乐", trailingBadge: music.isPlaying ? "播放中" : "未在播放") {
      VStack(spacing: 25) {
        OlloNotchShape(topRadius: geometry.topRadius, bottomRadius: geometry.restingBottomRadius)
          .fill(.black).frame(width: size.width, height: size.height)
          .overlay {
            if preferences.showsCollapsedPlayer {
              OlloCollapsedMusicView(musicStore: music, shellHeight: size.height,
                                    topRadius: geometry.topRadius, reduceMotion: reduceMotion)
            }
          }
        HStack(spacing: 14) {
          if music.hasDisplayableTrack {
            OlloTrackArtwork(image: music.displayArtwork).frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 4) {
              Text(music.title.isEmpty ? "音乐" : music.title).font(.headline)
              if !music.artist.isEmpty {
                Text(music.artist).font(.callout).foregroundStyle(.secondary)
              }
            }.lineLimit(1).frame(maxWidth: 280, alignment: .leading)
            if let icon = music.appIconImage {
              Image(nsImage: icon).resizable().frame(width: 26, height: 26)
            }
          } else {
            Text("快速启动").font(.system(size: 12.5, weight: .medium))
            OlloMusicLauncherButtons(reduceMotion: reduceMotion)
          }
        }
        .frame(minHeight: 44)
        .padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
      }
      .padding(.bottom, 24).frame(maxWidth: .infinity)
      .background(OlloPreviewBackdrop(tint: music.accentColor ?? .pink))
      .clipShape(RoundedRectangle(cornerRadius: 18))
      OlloSettingsGroup("收起时") {
        OlloSettingsRow("显示唱片与频谱", "music.note", .pink) {
          Toggle("显示唱片与频谱", isOn: $preferences.showsCollapsedPlayer).labelsHidden()
        }
        OlloSettingsRowDivider()
        OlloSettingsRow("唱片旋转", "opticaldisc", .purple) {
          Toggle("唱片旋转", isOn: $rotatesArtwork).labelsHidden()
            .disabled(!preferences.showsCollapsedPlayer || reduceMotion)
        }
        OlloSettingsRowDivider()
        OlloSettingsRow("频谱跟随封面颜色", "waveform", .teal) {
          Toggle("频谱跟随封面颜色", isOn: $colorsWaveform).labelsHidden()
            .disabled(!preferences.showsCollapsedPlayer)
        }
      }
      OlloSettingsGroupedCard {
        OlloSettingsRow("系统音频录制", "waveform.circle") {
          Text(music.audioCapturePermission.title).foregroundStyle(.secondary)
          Button("管理权限…") { navigation.section = .permissions }
        }
      }
    }
  }
}

extension OlloAudioCapturePermissionStatus {
  var title: String {
    switch self {
    case .granted: "已授权"
    case .notDetermined: "待授权"
    case .denied: "未授权"
    }
  }
}
