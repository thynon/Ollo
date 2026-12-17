import AppKit
import SwiftUI

struct OlloHomeLayoutMetrics: Equatable {
  let horizontalPadding: CGFloat
  let verticalPadding: CGFloat
  let columnSpacing: CGFloat
  let musicColumnWidth: CGFloat
  let calendarColumnWidth: CGFloat
  let artworkSize: CGFloat
  let innerHeight: CGFloat
  let isCompactHeight: Bool

  init(availableSize: CGSize) {
    let width = max(240, availableSize.width)
    let height = max(90, availableSize.height)
    let isCompactH = height < 138
    let hPad: CGFloat = width < 460 ? 8 : 12
    let vPad: CGFloat = isCompactH ? 5 : 8
    let spacing: CGFloat = width < 460 ? 10 : 14

    let innerW = max(200, width - hPad * 2)
    let innerH = max(76, height - vPad * 2)
    let usableForColumns = max(180, innerW - spacing)

    // Atoll-style split: slightly wider left music player, compact right calendar column.
    let musicRatio: CGFloat = width < 480 ? 0.56 : 0.55
    let musicW = floor(usableForColumns * musicRatio)
    let calendarW = max(120, usableForColumns - musicW)

    // Square artwork scales smoothly with both panel height and music column width.
    let maxArtworkByHeight = innerH - (isCompactH ? 8 : 16)
    let maxArtworkByWidth = musicW * 0.42
    let resolvedArtwork = floor(
      min(132, max(68, min(maxArtworkByHeight, maxArtworkByWidth)))
    )

    self.horizontalPadding = hPad
    self.verticalPadding = vPad
    self.columnSpacing = spacing
    self.musicColumnWidth = musicW
    self.calendarColumnWidth = calendarW
    self.artworkSize = resolvedArtwork
    self.innerHeight = innerH
    self.isCompactHeight = isCompactH
  }
}

struct OlloHomePanelView: View {
  @ObservedObject var musicStore: OlloMusicStore
  @ObservedObject var taskStore: OlloHomeTaskStore
  let reduceMotion: Bool

  var body: some View {
    GeometryReader { proxy in
      let metrics = OlloHomeLayoutMetrics(availableSize: proxy.size)

      HStack(alignment: .center, spacing: 0) {
        Group {
          if musicStore.hasDisplayableTrack {
            OlloHomeMusicPlayerView(
              musicStore: musicStore,
              artworkSize: metrics.artworkSize,
              isCompactHeight: metrics.isCompactHeight,
              reduceMotion: reduceMotion
            )
          } else {
            OlloHomeMusicLauncherEmptyView(
              isCompactHeight: metrics.isCompactHeight,
              reduceMotion: reduceMotion
            )
          }
        }
        .frame(width: metrics.musicColumnWidth, height: metrics.innerHeight, alignment: .center)

        Spacer(minLength: 0)

        Rectangle()
          .fill(Color.white.opacity(0.08))
          .frame(width: 0.75, height: max(48, metrics.innerHeight - 16))
          .allowsHitTesting(false)

        Spacer(minLength: 0)

        OlloHomeTasksView(
          taskStore: taskStore,
          isCompactHeight: metrics.isCompactHeight,
          reduceMotion: reduceMotion
        )
        .frame(width: metrics.calendarColumnWidth, height: metrics.innerHeight, alignment: .center)
      }
      .padding(.horizontal, metrics.horizontalPadding)
      .padding(.vertical, metrics.verticalPadding)
      .frame(width: proxy.size.width, height: proxy.size.height, alignment: .center)
    }
    .onAppear {
      musicStore.refreshActivePlayerTiming()
    }
  }
}

// MARK: - Music Empty Launcher (Left Column when no player is active)

struct OlloMusicQuickLaunchApp: Identifiable {
  let id: String
  let name: String
  let appURL: URL
  let icon: NSImage

  private static let candidateBundleIDs: [(id: String, fallbackName: String)] = [
    ("com.apple.Music", "音乐"),
    ("com.spotify.client", "Spotify"),
    ("com.netease.163music", "网易云音乐"),
    ("com.tencent.QQMusicMac", "QQ 音乐"),
    ("com.soda.music", "汽水音乐"),
  ]

  @MainActor static func discoverInstalledMusicApps() -> [OlloMusicQuickLaunchApp] {
    let workspace = NSWorkspace.shared
    var found: [OlloMusicQuickLaunchApp] = []
    for candidate in candidateBundleIDs {
      guard let url = workspace.urlForApplication(withBundleIdentifier: candidate.id) else {
        continue
      }
      let icon = workspace.icon(forFile: url.path)
      let name = FileManager.default.displayName(atPath: url.path)
      found.append(
        OlloMusicQuickLaunchApp(
          id: candidate.id,
          name: name.isEmpty ? candidate.fallbackName : name,
          appURL: url,
          icon: icon
        )
      )
      if found.count >= 4 { break }
    }
    return found
  }
}

private struct OlloHomeMusicLauncherEmptyView: View {
  let isCompactHeight: Bool
  let reduceMotion: Bool

  @AppStorage("OlloHome.showsMusicLauncher") private var showsLauncher = true

  var body: some View {
    VStack(spacing: isCompactHeight ? 8 : 12) {
      Text("未在播放")
        .font(.system(size: isCompactHeight ? 12.5 : 13.5, weight: .semibold))
        .foregroundStyle(Color.white.opacity(0.75))
      if showsLauncher { OlloMusicLauncherButtons(reduceMotion: reduceMotion) }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
  }
}

struct OlloMusicLauncherButtons: View {
  let reduceMotion: Bool
  @State private var installedApps: [OlloMusicQuickLaunchApp] = []

  var body: some View {
    HStack(spacing: 10) {
      ForEach(installedApps) { app in
        OlloMusicQuickLaunchButton(app: app, reduceMotion: reduceMotion)
      }
    }
    .onAppear { installedApps = OlloMusicQuickLaunchApp.discoverInstalledMusicApps() }
  }
}

private struct OlloMusicQuickLaunchButton: View {
  let app: OlloMusicQuickLaunchApp
  let reduceMotion: Bool

  @State private var isHovered = false

  var body: some View {
    Button {
      let config = NSWorkspace.OpenConfiguration()
      config.activates = true
      NSWorkspace.shared.openApplication(at: app.appURL, configuration: config)
    } label: {
      Image(nsImage: app.icon)
        .resizable()
        .scaledToFit()
        .frame(width: 34, height: 34)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 4, y: 2)
        .scaleEffect(isHovered && !reduceMotion ? 1.08 : 1.0)
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
    .buttonStyle(.plain)
    .onHover { hovering in
      withAnimation(reduceMotion ? .none : .easeOut(duration: 0.14)) {
        isHovered = hovering
      }
    }
    .help("打开 \(app.name)")
    .accessibilityLabel("打开 \(app.name)")
  }
}

// MARK: - Music Player (Left Column)

private struct OlloHomeMusicPlayerView: View {
  @ObservedObject var musicStore: OlloMusicStore
  let artworkSize: CGFloat
  let isCompactHeight: Bool
  let reduceMotion: Bool

  private var accentColor: Color {
    musicStore.accentColor ?? Color.white.opacity(0.88)
  }

  var body: some View {
    HStack(alignment: .center, spacing: 12) {
      OlloHomeAlbumArtView(
        musicStore: musicStore,
        size: artworkSize,
        accentColor: accentColor,
        reduceMotion: reduceMotion
      )

      OlloHomeMusicControlsView(
        musicStore: musicStore,
        accentColor: accentColor,
        targetHeight: artworkSize,
        isCompactHeight: isCompactHeight,
        reduceMotion: reduceMotion
      )
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
  }
}

private struct OlloHomeAlbumArtView: View {
  @ObservedObject var musicStore: OlloMusicStore
  let size: CGFloat
  let accentColor: Color
  let reduceMotion: Bool

  @State private var isHovered = false

  private var cornerRadius: CGFloat {
    max(10, min(16, size * 0.13))
  }

  private var showsAppBadge: Bool {
    musicStore.artworkImage != nil && musicStore.appIconImage != nil
  }

  var body: some View {
    ZStack {
      // Multi-layer ambient bloom behind album artwork (Atoll-style atmospheric glow)
      ambientGlowLayer

      Button {
        musicStore.openActiveMusicApp()
      } label: {
        ZStack(alignment: .bottomTrailing) {
          artworkSurface
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
              RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(isHovered ? 0.24 : 0.12), lineWidth: 0.75)
            }
            .overlay {
              if !musicStore.isPlaying && musicStore.hasDisplayableTrack {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                  .fill(Color.black.opacity(0.28))
              }
            }
            .shadow(
              color: (musicStore.isPlaying ? accentColor : .black).opacity(
                musicStore.isPlaying ? 0.50 : 0.24
              ),
              radius: musicStore.isPlaying ? 20 : 10,
              y: musicStore.isPlaying ? 2 : 3
            )

          if showsAppBadge, let appIcon = musicStore.appIconImage {
            Image(nsImage: appIcon)
              .resizable()
              .scaledToFit()
              .frame(width: min(26, size * 0.23), height: min(26, size * 0.23))
              .shadow(color: .black.opacity(0.55), radius: 4, y: 1)
              .offset(x: 5, y: 5)
              .transition(.scale.combined(with: .opacity))
          }
        }
        .scaleEffect(musicStore.isPlaying ? (isHovered ? 1.02 : 1.0) : (isHovered ? 0.93 : 0.90))
        .animation(reduceMotion ? .none : .spring(response: 0.34, dampingFraction: 0.78), value: musicStore.isPlaying)
        .animation(reduceMotion ? .none : .easeOut(duration: 0.16), value: isHovered)
      }
      .buttonStyle(.plain)
      .onHover { isHovered = $0 }
      .help("打开音乐应用")
      .accessibilityLabel("专辑封面")
    }
    .frame(width: size, height: size)
  }

  @ViewBuilder
  private var ambientGlowLayer: some View {
    if let glowImage = musicStore.displayArtwork {
      let intensity: Double = musicStore.isPlaying ? 1.0 : 0.22
      ZStack {
        // 1. Wide atmospheric color wash so even dark covers radiate smoothly into the notch.
        Circle()
          .fill(
            RadialGradient(
              colors: [
                accentColor.opacity(0.62),
                accentColor.opacity(0.26),
                accentColor.opacity(0.06),
                .clear,
              ],
              center: .center,
              startRadius: size * 0.12,
              endRadius: size * 0.95
            )
          )
          .frame(width: size * 1.95, height: size * 1.95)
          .blur(radius: 18)

        // 2. Wide artwork bloom preserving real cover hues.
        Image(nsImage: glowImage)
          .resizable()
          .scaledToFill()
          .frame(width: size, height: size)
          .saturation(1.65)
          .brightness(0.08)
          .scaleEffect(x: 1.38, y: 1.42)
          .blur(radius: 34)
          .opacity(0.72)

        // 3. Close luminous rim halo hugging the artwork perimeter.
        Image(nsImage: glowImage)
          .resizable()
          .scaledToFill()
          .frame(width: size, height: size)
          .saturation(1.45)
          .brightness(0.05)
          .scaleEffect(x: 1.14, y: 1.16)
          .blur(radius: 15)
          .opacity(0.76)
      }
      .opacity(intensity)
      .animation(reduceMotion ? .none : .easeInOut(duration: 0.35), value: musicStore.isPlaying)
      .allowsHitTesting(false)
    }
  }

  @ViewBuilder
  private var artworkSurface: some View {
    if let artwork = musicStore.artworkImage {
      Image(nsImage: artwork)
        .resizable()
        .scaledToFill()
    } else if let appIcon = musicStore.appIconImage {
      ZStack {
        Color(white: 0.10)
        Image(nsImage: appIcon)
          .resizable()
          .scaledToFit()
          .padding(size * 0.14)
      }
    } else {
      ZStack {
        LinearGradient(
          colors: [Color(white: 0.15), Color(white: 0.08)],
          startPoint: .topLeading,
          endPoint: .bottomTrailing
        )
        Image(systemName: "music.note")
          .font(.system(size: size * 0.32, weight: .medium))
          .foregroundStyle(Color.white.opacity(0.32))
      }
    }
  }
}

private struct OlloHomeMusicControlsView: View {
  @ObservedObject var musicStore: OlloMusicStore
  let accentColor: Color
  let targetHeight: CGFloat
  let isCompactHeight: Bool
  let reduceMotion: Bool

  @State private var isDraggingSlider = false
  @State private var draggedValue: TimeInterval = 0

  private var displayTitle: String {
    if !musicStore.title.isEmpty {
      return musicStore.title
    }
    return musicStore.hasDisplayableTrack ? "正在播放" : "未在播放"
  }

  private var displaySubtitle: String {
    if !musicStore.artist.isEmpty {
      return musicStore.artist
    }
    if !musicStore.album.isEmpty {
      return musicStore.album
    }
    return musicStore.hasDisplayableTrack ? "媒体播放中" : "打开音乐应用开始播放"
  }

  private var subtitleColor: Color {
    if musicStore.hasDisplayableTrack {
      return accentColor.opacity(0.92)
    }
    return Color.white.opacity(0.45)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      // Song title & artist
      VStack(alignment: .leading, spacing: isCompactHeight ? 1 : 2) {
        OlloHomeMarqueeText(
          text: displayTitle,
          font: .system(size: isCompactHeight ? 13 : 14, weight: .semibold),
          color: musicStore.hasDisplayableTrack ? .white : Color.white.opacity(0.75),
          reduceMotion: reduceMotion
        )
        OlloHomeMarqueeText(
          text: displaySubtitle,
          font: .system(size: isCompactHeight ? 11.5 : 12.5, weight: .medium),
          color: subtitleColor,
          reduceMotion: reduceMotion
        )
      }
      .padding(.top, isCompactHeight ? 1 : 3)

      Spacer(minLength: isCompactHeight ? 4 : 6)

      // Progress scrubber & timestamps
      progressSection

      Spacer(minLength: isCompactHeight ? 4 : 6)

      // Transport controls
      HStack(spacing: isCompactHeight ? 10 : 14) {
        OlloHomeTransportButton(
          symbol: "backward.fill",
          iconSize: isCompactHeight ? 13 : 14,
          buttonSize: isCompactHeight ? 26 : 30,
          reduceMotion: reduceMotion,
          accessibilityLabel: "上一首"
        ) {
          musicStore.previousTrack()
        }

        OlloHomeTransportButton(
          symbol: musicStore.isPlaying ? "pause.fill" : "play.fill",
          iconSize: isCompactHeight ? 17 : 20,
          buttonSize: isCompactHeight ? 30 : 34,
          reduceMotion: reduceMotion,
          accessibilityLabel: musicStore.isPlaying ? "暂停" : "播放"
        ) {
          musicStore.togglePlayPause()
        }

        OlloHomeTransportButton(
          symbol: "forward.fill",
          iconSize: isCompactHeight ? 13 : 14,
          buttonSize: isCompactHeight ? 26 : 30,
          reduceMotion: reduceMotion,
          accessibilityLabel: "下一首"
        ) {
          musicStore.nextTrack()
        }
      }
      .frame(maxWidth: .infinity, alignment: .center)
    }
    .frame(height: max(targetHeight, isCompactHeight ? 72 : 108))
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var progressSection: some View {
    let pauseTimeline = !musicStore.isPlaying || !musicStore.hasUsableDuration
    return TimelineView(.animation(minimumInterval: 1.0 / 15.0, paused: pauseTimeline)) { context in
      let position = isDraggingSlider
        ? draggedValue
        : musicStore.estimatedPlaybackPosition(at: context.date)
      let duration = musicStore.hasUsableDuration ? musicStore.duration : 0
      let progress: Double = duration > 0 ? min(max(position / duration, 0), 1) : 0

      VStack(spacing: isCompactHeight ? 3 : 5) {
        OlloHomeProgressBar(
          progress: progress,
          tint: musicStore.hasDisplayableTrack ? accentColor : Color.white.opacity(0.35),
          isInteractive: musicStore.hasUsableDuration,
          isDragging: $isDraggingSlider,
          reduceMotion: reduceMotion,
          onScrub: { ratio in
            draggedValue = ratio * duration
          },
          onCommit: { ratio in
            let target = ratio * duration
            draggedValue = target
            musicStore.seek(to: target)
          }
        )

        HStack {
          Text(
            musicStore.hasUsableDuration
              ? OlloMusicStore.formatTime(position)
              : (musicStore.hasRealTiming
                ? OlloMusicStore.formatTime(position)
                : "--:--")
          )
          Spacer()
          Text(
            musicStore.hasUsableDuration
              ? OlloMusicStore.formatTime(duration)
              : "--:--"
          )
        }
        .font(.system(size: 10, weight: .medium).monospacedDigit())
        .foregroundStyle(
          musicStore.hasDisplayableTrack
            ? accentColor.opacity(0.76)
            : Color.white.opacity(0.36)
        )
      }
    }
  }
}

private struct OlloHomeProgressBar: View {
  let progress: Double
  let tint: Color
  let isInteractive: Bool
  @Binding var isDragging: Bool
  let reduceMotion: Bool
  let onScrub: (Double) -> Void
  let onCommit: (Double) -> Void

  @State private var isHovered = false

  private var trackHeight: CGFloat {
    if isDragging { return 8 }
    if isHovered && isInteractive { return 6.5 }
    return 4.5
  }

  var body: some View {
    GeometryReader { proxy in
      let width = max(1, proxy.size.width)
      let filledWidth = width * min(max(progress, 0), 1)

      ZStack(alignment: .leading) {
        Capsule(style: .continuous)
          .fill(Color.white.opacity(0.18))
          .frame(height: trackHeight)

        Capsule(style: .continuous)
          .fill(tint)
          .frame(width: max(progress > 0 ? trackHeight : 0, filledWidth), height: trackHeight)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
      .contentShape(Rectangle())
      .highPriorityGesture(
        DragGesture(minimumDistance: 0)
          .onChanged { value in
            guard isInteractive else { return }
            isDragging = true
            let ratio = min(max(Double(value.location.x / width), 0), 1)
            onScrub(ratio)
          }
          .onEnded { value in
            guard isInteractive else { return }
            let ratio = min(max(Double(value.location.x / width), 0), 1)
            onCommit(ratio)
            isDragging = false
          }
      )
      .onHover { isHovered = $0 }
      .animation(reduceMotion ? .none : .easeOut(duration: 0.16), value: trackHeight)
    }
    .frame(height: 12)
  }
}

private struct OlloHomeTransportButton: View {
  let symbol: String
  let iconSize: CGFloat
  let buttonSize: CGFloat
  let reduceMotion: Bool
  let accessibilityLabel: String
  let action: () -> Void

  @State private var isHovered = false

  var body: some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: iconSize, weight: .semibold))
        .foregroundStyle(isHovered ? Color.white : Color.white.opacity(0.90))
        .contentTransition(.symbolEffect(.replace))
        .frame(width: buttonSize, height: buttonSize)
        .background {
          Circle()
            .fill(Color.white.opacity(isHovered ? 0.14 : 0.0))
        }
        .contentShape(Circle())
    }
    .buttonStyle(OlloHomeScaleButtonStyle(reduceMotion: reduceMotion))
    .onHover { hovering in
      withAnimation(reduceMotion ? .none : .easeOut(duration: 0.14)) {
        isHovered = hovering
      }
    }
    .accessibilityLabel(accessibilityLabel)
  }
}

private struct OlloHomeScaleButtonStyle: ButtonStyle {
  let reduceMotion: Bool

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .scaleEffect(reduceMotion ? 1 : (configuration.isPressed ? 0.88 : 1.0))
      .animation(reduceMotion ? .none : .spring(response: 0.22, dampingFraction: 0.72), value: configuration.isPressed)
  }
}

private struct OlloHomeMarqueeText: View {
  let text: String
  let font: Font
  let color: Color
  let reduceMotion: Bool

  @State private var textWidth: CGFloat = 0
  @State private var containerWidth: CGFloat = 0
  @State private var offsetX: CGFloat = 0
  @State private var animationToken = UUID()

  private var overflow: CGFloat {
    max(0, textWidth - containerWidth)
  }

  var body: some View {
    GeometryReader { proxy in
      let availableW = proxy.size.width
      ZStack(alignment: .leading) {
        Text(text)
          .font(font)
          .foregroundStyle(color)
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
          .background {
            GeometryReader { textGeo in
              Color.clear
                .onAppear { textWidth = textGeo.size.width }
                .onChange(of: textGeo.size.width) { _, newValue in
                  textWidth = newValue
                }
            }
          }
          .offset(x: offsetX)
      }
      .frame(width: availableW, alignment: .leading)
      .clipped()
      .onAppear {
        containerWidth = availableW
        restartMarqueeIfNeeded()
      }
      .onChange(of: availableW) { _, newWidth in
        containerWidth = newWidth
        restartMarqueeIfNeeded()
      }
      .onChange(of: text) { _, _ in
        restartMarqueeIfNeeded()
      }
      .onChange(of: textWidth) { _, _ in
        restartMarqueeIfNeeded()
      }
      .onDisappear {
        animationToken = UUID()
      }
    }
    .frame(height: 18)
  }

  private func restartMarqueeIfNeeded() {
    let token = UUID()
    animationToken = token
    offsetX = 0

    guard !reduceMotion, overflow > 4 else { return }
    let travel = overflow + 8
    let scrollDuration = max(2.2, Double(travel) / 28.0)

    Task { @MainActor in
      while animationToken == token {
        try? await Task.sleep(for: .seconds(1.8))
        guard animationToken == token else { return }
        withAnimation(.linear(duration: scrollDuration)) {
          offsetX = -travel
        }
        try? await Task.sleep(for: .seconds(scrollDuration + 1.4))
        guard animationToken == token else { return }
        withAnimation(.easeInOut(duration: 0.45)) {
          offsetX = 0
        }
        try? await Task.sleep(for: .seconds(0.5))
      }
    }
  }
}

// MARK: - Tasks (Right Column, Warm Amber Accent)

private struct OlloHomeTasksView: View {
  @ObservedObject var taskStore: OlloHomeTaskStore
  let isCompactHeight: Bool
  let reduceMotion: Bool

  @State private var draftTitle = ""
  @FocusState private var isInputFocused: Bool

  private let amber = Color(red: 0.96, green: 0.64, blue: 0.16)

  var body: some View {
    let visibleTasks = taskStore.visibleTasks
    Group {
      if visibleTasks.isEmpty && !taskStore.isAddingTask {
        emptyTasksView
      } else {
        VStack(alignment: .leading, spacing: isCompactHeight ? 6 : 8) {
          headerRow

          if taskStore.isAddingTask {
            inlineComposerRow
          }

          if visibleTasks.isEmpty {
            Spacer(minLength: 0)
          } else {
            ScrollView(.vertical, showsIndicators: false) {
              VStack(alignment: .leading, spacing: 4) {
                ForEach(visibleTasks) { task in
                  OlloHomeTaskRow(
                    task: task,
                    amber: amber,
                    reduceMotion: reduceMotion,
                    onToggle: {
                      withAnimation(reduceMotion ? .none : .easeOut(duration: 0.16)) {
                        taskStore.toggleTask(id: task.id)
                      }
                    },
                    onDelete: {
                      withAnimation(reduceMotion ? .none : .easeOut(duration: 0.16)) {
                        taskStore.removeTask(id: task.id)
                      }
                    }
                  )
                }
              }
              .padding(.bottom, 2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
          }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      }
    }
    .animation(reduceMotion ? .none : .easeOut(duration: 0.18), value: taskStore.isAddingTask)
    .onChange(of: taskStore.isAddingTask) { _, adding in
      if adding {
        Task { @MainActor in
          try? await Task.sleep(for: .milliseconds(40))
          isInputFocused = true
        }
      } else {
        isInputFocused = false
        draftTitle = ""
      }
    }
  }

  private var emptyTasksView: some View {
    VStack(spacing: isCompactHeight ? 6 : 9) {
      Image(systemName: "checklist")
        .font(.system(size: isCompactHeight ? 18 : 21, weight: .medium))
        .foregroundStyle(amber)

      Text("尚无任务")
        .font(.system(size: isCompactHeight ? 11.5 : 12.5, weight: .medium))
        .foregroundStyle(Color.white.opacity(0.50))

      OlloAmberAddTaskButton(title: "添加任务", compact: isCompactHeight, amber: amber) {
        taskStore.isAddingTask = true
      }
      .padding(.top, 2)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    .accessibilityIdentifier("OlloHomeEmptyTasksView")
  }

  private var headerRow: some View {
    HStack(spacing: 6) {
      Image(systemName: "checklist")
        .font(.system(size: 12.5, weight: .semibold))
        .foregroundStyle(amber)

      Text("任务")
        .font(.system(size: 12.5, weight: .semibold))
        .foregroundStyle(Color.white.opacity(0.90))

      if taskStore.pendingCount > 0 {
        Text("\(taskStore.pendingCount)")
          .font(.system(size: 10, weight: .semibold).monospacedDigit())
          .foregroundStyle(amber)
          .padding(.horizontal, 5.5)
          .padding(.vertical, 1.5)
          .background(Capsule(style: .continuous).fill(amber.opacity(0.16)))
      }

      Spacer(minLength: 4)

      if taskStore.showsCompleted && taskStore.hasCompletedTasks && !taskStore.isAddingTask {
        Button("清除已完成") {
          withAnimation(reduceMotion ? .none : .easeOut(duration: 0.16)) {
            taskStore.clearCompleted()
          }
        }
        .buttonStyle(.plain)
        .font(.system(size: 10.5, weight: .medium))
        .foregroundStyle(Color.white.opacity(0.46))
      }

      if !taskStore.isAddingTask {
        OlloAmberAddTaskButton(title: "添加", compact: true, amber: amber) {
          taskStore.isAddingTask = true
        }
      }
    }
  }

  private var inlineComposerRow: some View {
    HStack(spacing: 6) {
      TextField("输入任务内容…", text: $draftTitle)
        .textFieldStyle(.plain)
        .font(.system(size: 12))
        .foregroundStyle(.white)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color.white.opacity(0.08))
            .overlay {
              RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(amber.opacity(0.65), lineWidth: 0.9)
            }
        )
        .focused($isInputFocused)
        .onSubmit(submitDraft)

      Button(action: submitDraft) {
        Image(systemName: "checkmark")
          .font(.system(size: 10.5, weight: .bold))
          .foregroundStyle(.black)
          .frame(width: 22, height: 22)
          .background(Circle().fill(amber))
      }
      .buttonStyle(.plain)
      .disabled(draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      .opacity(draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.45 : 1.0)
      .help("确认添加")

      Button {
        taskStore.isAddingTask = false
      } label: {
        Image(systemName: "xmark")
          .font(.system(size: 9.5, weight: .semibold))
          .foregroundStyle(Color.white.opacity(0.68))
          .frame(width: 22, height: 22)
          .background(Circle().fill(Color.white.opacity(0.09)))
      }
      .buttonStyle(.plain)
      .help("取消")
    }
  }

  private func submitDraft() {
    if taskStore.addTask(draftTitle) {
      draftTitle = ""
    }
  }
}

private struct OlloAmberAddTaskButton: View {
  let title: String
  let compact: Bool
  let amber: Color
  let action: () -> Void

  @State private var isHovered = false

  var body: some View {
    Button(action: action) {
      HStack(spacing: 4) {
        Image(systemName: "plus")
          .font(.system(size: compact ? 10 : 11, weight: .bold))
        Text(title)
          .font(.system(size: compact ? 11 : 12, weight: .semibold))
      }
      .foregroundStyle(amber)
      .padding(.horizontal, compact ? 9 : 13)
      .padding(.vertical, compact ? 4 : 6)
      .background(
        Capsule(style: .continuous)
          .fill(amber.opacity(isHovered ? 0.28 : 0.18))
          .overlay {
            Capsule(style: .continuous)
              .strokeBorder(amber.opacity(isHovered ? 0.45 : 0.20), lineWidth: 0.75)
          }
      )
      .contentShape(Capsule(style: .continuous))
    }
    .buttonStyle(.plain)
    .onHover { isHovered = $0 }
  }
}

private struct OlloHomeTaskRow: View {
  let task: OlloHomeTaskItem
  let amber: Color
  let reduceMotion: Bool
  let onToggle: () -> Void
  let onDelete: () -> Void

  @State private var isHovered = false

  var body: some View {
    HStack(spacing: 8) {
      Button(action: onToggle) {
        Image(systemName: task.isCompleted ? "checkmark.circle.fill" : "circle")
          .font(.system(size: 13.5, weight: .medium))
          .foregroundStyle(task.isCompleted ? amber : Color.white.opacity(0.38))
          .frame(width: 16, height: 16)
      }
      .buttonStyle(.plain)

      Text(task.title)
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(Color.white.opacity(task.isCompleted ? 0.42 : 0.90))
        .strikethrough(task.isCompleted)
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture(perform: onToggle)

      if isHovered {
        Button(action: onDelete) {
          Image(systemName: "xmark")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(Color.white.opacity(0.65))
            .frame(width: 18, height: 18)
            .background(Circle().fill(Color.white.opacity(0.10)))
        }
        .buttonStyle(.plain)
        .help("删除任务")
      }
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 5)
    .background(
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .fill(Color.white.opacity(isHovered ? 0.06 : 0.025))
    )
    .onHover { hovering in
      withAnimation(reduceMotion ? .none : .easeOut(duration: 0.12)) {
        isHovered = hovering
      }
    }
  }
}
