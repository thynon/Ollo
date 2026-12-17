import AppKit
import Combine
import CoreAudio
import Darwin
import SwiftUI

struct OlloMusicSnapshot: Equatable {
  var title: String = ""
  var artist: String = ""
  var album: String = ""
  var bundleIdentifier: String?
  var isPlaying: Bool = false
  var artworkData: Data?
  var duration: TimeInterval = 0
  var elapsedTime: TimeInterval = 0
  var playbackRate: Double = 1
  var timestampDate: Date = Date()
  var hasTimingInfo: Bool = false

  var hasTrack: Bool {
    isPlaying || !title.isEmpty || bundleIdentifier != nil
  }
}

/// Thread-safe cache for application icons resolved by bundle identifier.
final class OlloMusicAppIconCache {
  static let shared = OlloMusicAppIconCache()

  private let cache = NSCache<NSString, NSImage>()
  private var launchObserver: NSObjectProtocol?

  private init() {
    cache.countLimit = 32
    launchObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didLaunchApplicationNotification,
      object: nil,
      queue: nil
    ) { [weak self] _ in
      self?.cache.removeAllObjects()
    }
  }

  deinit {
    if let launchObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(launchObserver)
    }
  }

  func icon(for bundleIdentifier: String?, appURL: URL? = nil) -> NSImage? {
    if let bundleIdentifier, !bundleIdentifier.isEmpty {
      let key = bundleIdentifier as NSString
      if let cached = cache.object(forKey: key) {
        return cached
      }
      let resolvedURL =
        appURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
      if let resolvedURL {
        let icon = NSWorkspace.shared.icon(forFile: resolvedURL.path)
        cache.setObject(icon, forKey: key)
        return icon
      }
    }
    if let appURL {
      return NSWorkspace.shared.icon(forFile: appURL.path)
    }
    return nil
  }
}

enum OlloArtworkColorExtractor {
  /// Extracts a vivid accent color suitable for rendering waveform bars on a pure black notch.
  static func extractAccentColor(from image: NSImage) -> Color? {
    guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
      return nil
    }
    let sampleSize = 24
    let bytesPerRow = sampleSize * 4
    var pixels = [UInt8](repeating: 0, count: sampleSize * bytesPerRow)

    guard
      let context = CGContext(
        data: &pixels,
        width: sampleSize,
        height: sampleSize,
        bitsPerComponent: 8,
        bytesPerRow: bytesPerRow,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      )
    else {
      return nil
    }

    context.interpolationQuality = .low
    context.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleSize, height: sampleSize))

    var weightedR: Double = 0
    var weightedG: Double = 0
    var weightedB: Double = 0
    var totalWeight: Double = 0

    for i in stride(from: 0, to: pixels.count, by: 4) {
      let alpha = Double(pixels[i + 3]) / 255.0
      guard alpha > 0.5 else { continue }
      let r = Double(pixels[i]) / 255.0
      let g = Double(pixels[i + 1]) / 255.0
      let b = Double(pixels[i + 2]) / 255.0

      let maxC = max(r, g, b)
      let minC = min(r, g, b)
      let saturation = maxC > 0.001 ? (maxC - minC) / maxC : 0
      let brightness = maxC

      // Skip near-black or near-white neutral pixels so the accent stays legible on black.
      guard brightness > 0.2 else { continue }
      let weight = (0.25 + saturation * 2.2) * (0.4 + brightness * 0.6)
      weightedR += r * weight
      weightedG += g * weight
      weightedB += b * weight
      totalWeight += weight
    }

    guard totalWeight > 0 else { return nil }
    let avgR = weightedR / totalWeight
    let avgG = weightedG / totalWeight
    let avgB = weightedB / totalWeight

    let nsColor = NSColor(srgbRed: avgR, green: avgG, blue: avgB, alpha: 1.0)
    var h: CGFloat = 0
    var s: CGFloat = 0
    var b: CGFloat = 0
    var a: CGFloat = 0
    nsColor.getHue(&h, saturation: &s, brightness: &b, alpha: &a)

    let liftedBrightness = max(b, 0.78)
    let liftedSaturation = s > 0.12 ? min(max(s, 0.45), 0.92) : s
    let boosted = NSColor(
      hue: h,
      saturation: liftedSaturation,
      brightness: liftedBrightness,
      alpha: 1.0
    )
    return Color(nsColor: boosted)
  }
}

/// Known music application bundle identifiers monitored for audio/playback detection.
enum OlloKnownMusicApps {
  static let bundleIdentifiers: [String] = [
    OlloScriptPlayer.appleMusic.bundleID,
    OlloScriptPlayer.spotify.bundleID,
    "com.soda.music",
    "com.netease.163music",
    "com.tencent.QQMusicMac",
    "com.kugou.mac",
    "com.kugou.KugouMusic",
    "com.kuwo.mac",
    "com.kuwo.KuwoMusic",
    "com.migu.music",
    "com.amazon.music",
    "com.tidal.desktop",
    "sh.cider.genten.mac",
    "tv.plex.plexamp",
    "com.roon.Roon",
    "com.audirvana.Audirvana-Studio",
    "com.vox.vox",
    "com.coppertino.Vox",
    "com.swinsian.Swinsian",
    "com.foobar2000.mac",
    "com.github.th-ch.youtube-music",
  ]

  static func matchingKnownBundleID(for processBundleID: String) -> String? {
    let lower = processBundleID.lowercased()
    return bundleIdentifiers.first { known in
      let target = known.lowercased()
      return lower == target || lower.hasPrefix(target + ".")
    }
  }

  static func isMusicApp(bundleIdentifier: String?) -> Bool {
    guard let bundleIdentifier, !bundleIdentifier.isEmpty else { return false }
    return matchingKnownBundleID(for: bundleIdentifier) != nil
  }
}

enum OlloMediaRemoteCommand: Int32 {
  case togglePlayPause = 2
  case nextTrack = 4
  case previousTrack = 5
}

/// Playback commands only. OlloNowPlayingMonitor owns the system metadata subscription.
private final class OlloMediaRemoteBridge {
  static let shared = OlloMediaRemoteBridge()

  private typealias SendCommand = @convention(c) (Int32, CFDictionary?) -> UInt8
  private typealias SetElapsedTime = @convention(c) (Double) -> Void

  private let handle: UnsafeMutableRawPointer
  private let send: SendCommand?
  private let seek: SetElapsedTime?

  private init?() {
    let path = "/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote"
    guard let handle = dlopen(path, RTLD_LAZY | RTLD_LOCAL) else { return nil }
    self.handle = handle

    func load<T>(_ name: String, as type: T.Type) -> T? {
      dlsym(handle, name).map { unsafeBitCast($0, to: type) }
    }

    send = load("MRMediaRemoteSendCommand", as: SendCommand.self)
    seek = load("MRMediaRemoteSetElapsedTime", as: SetElapsedTime.self)
  }

  deinit { dlclose(handle) }

  func sendCommand(_ command: OlloMediaRemoteCommand) -> Bool {
    (send?(command.rawValue, nil) ?? 0) != 0
  }

  func setElapsedTime(_ seconds: TimeInterval) {
    seek?(seconds)
  }
}

@MainActor
final class OlloMusicStore: ObservableObject {
  static let shared = OlloMusicStore()

  /// Hide collapsed music wings immediately when paused (tests may inject a custom grace interval).
  nonisolated static let pausedGraceInterval: TimeInterval = 0.0

  @Published private(set) var hasActiveMusic = false
  @Published private(set) var isPlaying = false
  @Published private(set) var title = ""
  @Published private(set) var artist = ""
  @Published private(set) var album = ""
  @Published private(set) var bundleIdentifier: String?
  @Published private(set) var artworkImage: NSImage?
  @Published private(set) var appIconImage: NSImage?
  @Published private(set) var accentColor: Color?
  @Published private(set) var duration: TimeInterval = 0
  @Published private(set) var elapsedTime: TimeInterval = 0
  @Published private(set) var playbackRate: Double = 1
  @Published private(set) var timestampDate: Date = Date()
  @Published private(set) var hasRealTiming = false
  @Published private(set) var audioCapturePermission: OlloAudioCapturePermissionStatus = .notDetermined

  var displayArtwork: NSImage? {
    artworkImage ?? appIconImage
  }

  var hasUsableDuration: Bool {
    duration.isFinite && duration > 0 && duration <= 24 * 60 * 60
  }

  var hasDisplayableTrack: Bool {
    hasActiveMusic || !title.isEmpty || bundleIdentifier != nil
  }

  func estimatedPlaybackPosition(at date: Date = Date()) -> TimeInterval {
    guard hasRealTiming || hasUsableDuration else { return 0 }
    let base = elapsedTime.isFinite ? max(0, elapsedTime) : 0
    let estimated: TimeInterval
    if isPlaying, playbackRate > 0 {
      let delta = max(0, date.timeIntervalSince(timestampDate))
      estimated = base + delta * playbackRate
    } else {
      estimated = base
    }
    if hasUsableDuration {
      return min(max(0, estimated), duration)
    }
    return max(0, estimated)
  }

  static func formatTime(_ seconds: TimeInterval) -> String {
    guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else {
      return "--:--"
    }
    let totalSeconds = Int(seconds)
    let hours = totalSeconds / 3600
    let minutes = (totalSeconds % 3600) / 60
    let remainder = totalSeconds % 60
    if hours > 0 {
      return String(format: "%d:%02d:%02d", hours, minutes, remainder)
    }
    return String(format: "%d:%02d", minutes, remainder)
  }

  private var isStarted = false
  private var sources: [any OlloMusicSource] = []
  private var hasRegisteredDefaultSources = false
  private var lastArtworkData: Data?
  private var pauseHideTask: Task<Void, Never>?
  private var axMetadataTask: Task<Void, Never>?
  private var fallbackArtworkTask: Task<Void, Never>?
  private var artworkRetryAt: Date = .distantPast
  private var lastAXTiming: OlloAXPlaybackTiming?
  private var axTimingValueChangedAt: Date?
  private var lastAXScanDate: Date = .distantPast
  private var fallbackPollTimer: Timer?
  private let nowPlayingMonitor = OlloNowPlayingMonitor()
  private var nowPlayingValidUntil = Date.distantPast
  private var lastNowPlayingTimestamp: Date?
  private var pendingTrackChange: Task<Void, Never>?
  private var isMonitoringSilentFallbackTap = false
  private var fallbackProcessObjects = Set<AudioObjectID>()
  private let pauseGraceInterval: TimeInterval
  private let sendMediaRemoteCommand: (OlloMediaRemoteCommand) -> Bool
  private let setMediaRemoteElapsedTime: (TimeInterval) -> Void
  private let pressAXPlaybackAction: @Sendable (OlloMusicAXTrackReader.PlaybackAction, String) -> Bool

  init(
    pauseGraceInterval: TimeInterval = OlloMusicStore.pausedGraceInterval,
    sendMediaRemoteCommand: @escaping (OlloMediaRemoteCommand) -> Bool = {
      OlloMediaRemoteBridge.shared?.sendCommand($0) ?? false
    },
    pressAXPlaybackAction: @escaping @Sendable (OlloMusicAXTrackReader.PlaybackAction, String) -> Bool = {
      OlloMusicAXTrackReader.pressPlaybackAction($0, bundleIdentifier: $1)
    },
    setMediaRemoteElapsedTime: @escaping (TimeInterval) -> Void = {
      OlloMediaRemoteBridge.shared?.setElapsedTime($0)
    }
  ) {
    self.pauseGraceInterval = pauseGraceInterval
    self.sendMediaRemoteCommand = sendMediaRemoteCommand
    self.setMediaRemoteElapsedTime = setMediaRemoteElapsedTime
    self.pressAXPlaybackAction = pressAXPlaybackAction
  }

  /// Registers a pluggable `OlloMusicSource` (sorted by descending `priority`).
  /// If the store is already started, the source starts immediately.
  func registerSource(_ source: any OlloMusicSource) {
    sources.removeAll { $0.id == source.id }
    bindSourceCallbacks(source)
    sources.append(source)
    sources.sort { $0.priority > $1.priority }
    if isStarted {
      source.start()
    }
  }

  func start() {
    guard !isStarted else { return }
    registerDefaultSourcesIfNeeded()
    isStarted = true

    OlloAudioSpectrumMonitor.shared.onPermissionStatusChanged = { [weak self] status in
      Task { @MainActor [weak self] in
        self?.audioCapturePermission = status
      }
    }

    for source in sources {
      source.start()
    }
    startFallbackPolling()
  }

  private func registerDefaultSourcesIfNeeded() {
    guard !hasRegisteredDefaultSources else { return }
    hasRegisteredDefaultSources = true
    registerSource(OlloScriptMusicSource(.appleMusic))
    registerSource(OlloScriptMusicSource(.spotify))
  }

  private func bindSourceCallbacks(_ source: any OlloMusicSource) {
    source.onSnapshot = { [weak self] rawSnapshot, appURL in
      guard let self else { return }
      var snapshot = rawSnapshot
      let sameTrack =
        self.bundleIdentifier == snapshot.bundleIdentifier
        && self.title == snapshot.title
        && self.artist == snapshot.artist
        && self.album == snapshot.album
      if snapshot.artworkData == nil, sameTrack {
        snapshot.artworkData = self.lastArtworkData
      }
      if snapshot.hasTimingInfo, snapshot.elapsedTime == 0, sameTrack {
        snapshot.elapsedTime = self.estimatedPlaybackPosition()
      }
      self.applySnapshot(snapshot, appURL: appURL)
    }

    source.onArtworkData = { [weak self] bundleID, expectedTitle, data in
      guard let self, self.bundleIdentifier == bundleID, self.title == expectedTitle else { return }
      self.applyArtwork(data, trackChanged: false)
    }

    source.onTimingUpdate = { [weak self] bundleID, playing, total, elapsed in
      guard let self, self.bundleIdentifier == bundleID else { return }
      self.duration = total
      self.elapsedTime = elapsed
      self.isPlaying = playing
      self.playbackRate = playing ? 1 : 0
      self.timestampDate = Date()
      self.hasRealTiming = total > 0
      self.syncActiveMusicPresentation(isPlaying: playing, hasTrack: self.hasDisplayableTrack)
    }

    source.onClear = { [weak self] bundleID in
      guard let self, self.bundleIdentifier == bundleID else { return }
      self.clearMusicState()
    }
  }

  private func activeSource(for bundleID: String?) -> (any OlloMusicSource)? {
    sources.first { $0.handles(bundleIdentifier: bundleID) }
  }

  func requestAudioCapturePermission(
    completion: ((OlloAudioCapturePermissionStatus) -> Void)? = nil
  ) {
    OlloAudioSpectrumMonitor.shared.probeOrRequestPermission { [weak self] status in
      Task { @MainActor [weak self] in
        self?.audioCapturePermission = status
        completion?(status)
      }
    }
  }

  func openAudioCaptureSettings() {
    let urls = [
      "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture",
      "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture",
    ]
    for raw in urls {
      if let url = URL(string: raw), NSWorkspace.shared.open(url) {
        return
      }
    }
  }

  func stop() {
    guard isStarted else { return }
    isStarted = false

    pauseHideTask?.cancel()
    pauseHideTask = nil
    axMetadataTask?.cancel()
    axMetadataTask = nil
    fallbackArtworkTask?.cancel()
    fallbackArtworkTask = nil
    artworkRetryAt = .distantPast
    fallbackPollTimer?.invalidate()
    fallbackPollTimer = nil
    resetNowPlaying()

    for source in sources {
      source.stop()
    }

    lastAXScanDate = .distantPast
    isMonitoringSilentFallbackTap = false
    fallbackProcessObjects.removeAll()

    OlloAudioSpectrumMonitor.shared.stop()
  }

  func applySnapshot(
    _ snapshot: OlloMusicSnapshot, appURL: URL? = nil, processObjects: Set<AudioObjectID> = []
  ) {
    let previousPlaying = isPlaying
    let now = Date()
    let previousPosition = estimatedPlaybackPosition(at: now)
    let bundleChanged = bundleIdentifier != snapshot.bundleIdentifier
    let trackChanged = bundleChanged || title != snapshot.title || artist != snapshot.artist
      || album != snapshot.album
    if bundleChanged {
      resetNowPlaying()
      fallbackProcessObjects = processObjects
      axMetadataTask?.cancel()
      axMetadataTask = nil
      lastAXScanDate = .distantPast
    }
    if trackChanged {
      lastAXTiming = nil
      axTimingValueChangedAt = nil
      fallbackArtworkTask?.cancel()
      fallbackArtworkTask = nil
      artworkRetryAt = .distantPast
    }
    title = snapshot.title
    artist = snapshot.artist
    album = snapshot.album
    isPlaying = snapshot.isPlaying

    if snapshot.hasTimingInfo {
      duration = snapshot.duration.isFinite && snapshot.duration > 0 ? snapshot.duration : 0
      elapsedTime = snapshot.elapsedTime.isFinite ? max(0, snapshot.elapsedTime) : 0
      playbackRate = snapshot.playbackRate > 0 ? snapshot.playbackRate : (snapshot.isPlaying ? 1 : 0)
      timestampDate = snapshot.timestampDate
      hasRealTiming = duration > 0 || elapsedTime > 0
    } else if trackChanged {
      duration = 0
      elapsedTime = 0
      playbackRate = snapshot.isPlaying ? 1 : 0
      timestampDate = Date()
      hasRealTiming = false
    } else if previousPlaying != snapshot.isPlaying {
      elapsedTime = previousPosition
      playbackRate = snapshot.isPlaying ? 1 : 0
      timestampDate = now
    }

    if bundleChanged {
      bundleIdentifier = snapshot.bundleIdentifier
      appIconImage = OlloMusicAppIconCache.shared.icon(
        for: snapshot.bundleIdentifier,
        appURL: appURL
      )
    } else if appIconImage == nil, snapshot.bundleIdentifier != nil || appURL != nil {
      appIconImage = OlloMusicAppIconCache.shared.icon(
        for: snapshot.bundleIdentifier,
        appURL: appURL
      )
    }

    applyArtwork(snapshot.artworkData, trackChanged: trackChanged)

    syncActiveMusicPresentation(
      isPlaying: snapshot.isPlaying,
      hasTrack: snapshot.hasTrack,
      forceAudioSync: previousPlaying != isPlaying || isPlaying
    )
  }

  private func applyArtwork(_ data: Data?, trackChanged: Bool) {
    if let data, !data.isEmpty {
      guard data != lastArtworkData else { return }
      if let image = NSImage(data: data) {
        lastArtworkData = data
        artworkImage = image
        accentColor = OlloArtworkColorExtractor.extractAccentColor(from: image)
        return
      }
    }
    // An incomplete event for the same song can arrive after its artwork.
    guard trackChanged || (artworkImage == nil && accentColor == nil) else { return }
    lastArtworkData = nil
    artworkImage = nil
    accentColor = appIconImage.flatMap { OlloArtworkColorExtractor.extractAccentColor(from: $0) }
  }

  private func syncActiveMusicPresentation(
    isPlaying: Bool,
    hasTrack: Bool,
    forceAudioSync: Bool = true,
    keepMonitoringTap: Bool = false
  ) {
    if isPlaying {
      isMonitoringSilentFallbackTap = false
      pauseHideTask?.cancel()
      pauseHideTask = nil
      if !hasActiveMusic {
        hasActiveMusic = true
      }
    } else if hasActiveMusic {
      if !hasTrack {
        clearMusicState()
        return
      } else if pauseGraceInterval <= 0 {
        pauseHideTask?.cancel()
        pauseHideTask = nil
        hasActiveMusic = false
      } else {
        schedulePauseHide()
      }
    }

    if forceAudioSync || keepMonitoringTap {
      OlloAudioSpectrumMonitor.shared.updatePlaybackState(
        isPlaying: isPlaying,
        bundleIdentifier: (isPlaying || keepMonitoringTap) ? bundleIdentifier : nil,
        keepMonitoringTap: keepMonitoringTap,
        processObjects: fallbackProcessObjects.isEmpty ? nil : fallbackProcessObjects
      )
    }
  }

  func clearMusicState() {
    resetNowPlaying()
    pauseHideTask?.cancel()
    pauseHideTask = nil
    hasActiveMusic = false
    isPlaying = false
    title = ""
    artist = ""
    album = ""
    bundleIdentifier = nil
    artworkImage = nil
    appIconImage = nil
    accentColor = nil
    duration = 0
    elapsedTime = 0
    playbackRate = 1
    timestampDate = Date()
    hasRealTiming = false
    lastArtworkData = nil
    lastAXTiming = nil
    axTimingValueChangedAt = nil
    axMetadataTask?.cancel()
    axMetadataTask = nil
    lastAXScanDate = .distantPast
    fallbackArtworkTask?.cancel()
    fallbackArtworkTask = nil
    artworkRetryAt = .distantPast
    isMonitoringSilentFallbackTap = false
    fallbackProcessObjects.removeAll()
    OlloAudioSpectrumMonitor.shared.updatePlaybackState(isPlaying: false, bundleIdentifier: nil)
  }

  // MARK: - Playback Controls

  func togglePlayPause() {
    let now = Date()
    elapsedTime = estimatedPlaybackPosition(at: now)
    timestampDate = now

    if let source = activeSource(for: bundleIdentifier) {
      isPlaying.toggle()
      playbackRate = isPlaying ? 1 : 0
      syncActiveMusicPresentation(isPlaying: isPlaying, hasTrack: hasDisplayableTrack)
      if source.togglePlayPause() { return }
    }

    guard let bundleIdentifier else { return openActiveMusicApp() }
    performThirdPartyPlaybackCommand(
      .togglePlayPause, fallback: isPlaying ? .pause : .play, bundleIdentifier: bundleIdentifier
    )
  }

  func nextTrack() {
    if let source = activeSource(for: bundleIdentifier), source.nextTrack() {
      return
    }
    if let bundleIdentifier {
      performThirdPartyPlaybackCommand(.nextTrack, fallback: .next, bundleIdentifier: bundleIdentifier)
    }
  }

  func previousTrack() {
    if let source = activeSource(for: bundleIdentifier), source.previousTrack() {
      return
    }
    if let bundleIdentifier {
      performThirdPartyPlaybackCommand(
        .previousTrack, fallback: .previous, bundleIdentifier: bundleIdentifier
      )
    }
  }

  private func performThirdPartyPlaybackCommand(
    _ command: OlloMediaRemoteCommand,
    fallback action: OlloMusicAXTrackReader.PlaybackAction,
    bundleIdentifier: String
  ) {
    if sendMediaRemoteCommand(command) {
      if command == .togglePlayPause {
        updateFallbackPlayback(isPlaying: !isPlaying, keepMonitoringTap: false)
      }
      return
    }

    let press = pressAXPlaybackAction
    Task.detached(priority: .userInitiated) {
      _ = press(action, bundleIdentifier)
    }
  }

  func seek(to seconds: TimeInterval) {
    guard hasUsableDuration, seconds.isFinite else { return }
    let clamped = min(max(0, seconds), duration)
    elapsedTime = clamped
    timestampDate = Date()
    hasRealTiming = true

    if let source = activeSource(for: bundleIdentifier),
      source.seek(to: clamped, duration: duration)
    {
      return
    }

    guard let currentBundle = bundleIdentifier else { return }
    axTimingValueChangedAt = timestampDate
    setMediaRemoteElapsedTime(clamped)
    let totalDuration = duration
    Task.detached(priority: .userInitiated) {
      _ = OlloMusicAXTrackReader.seekViaAccessibility(
        bundleIdentifier: currentBundle, to: clamped, duration: totalDuration
      )
    }
  }

  func openActiveMusicApp() {
    let targetBundleID = bundleIdentifier ?? OlloScriptPlayer.appleMusic.bundleID
    if let running = NSRunningApplication.runningApplications(withBundleIdentifier: targetBundleID).first {
      running.activate(options: [.activateAllWindows])
      return
    }
    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: targetBundleID) {
      NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
  }

  func refreshActivePlayerTiming() {
    if let source = activeSource(for: bundleIdentifier) {
      source.refreshTiming()
      return
    }
    if let targetBundle = bundleIdentifier {
      refreshFallbackMetadata(bundleIdentifier: targetBundle, force: true)
    }
  }

  // MARK: - Private

  private func schedulePauseHide() {
    pauseHideTask?.cancel()
    let grace = pauseGraceInterval
    pauseHideTask = Task { [weak self] in
      do {
        try await Task.sleep(for: .seconds(grace))
      } catch {
        return
      }
      guard let self, !self.isPlaying else { return }
      self.hasActiveMusic = false
      OlloAudioSpectrumMonitor.shared.updatePlaybackState(isPlaying: false, bundleIdentifier: nil)
    }
  }

  /// CoreAudio selects the player. Now Playing and AX only supply metadata for that player.
  private func startFallbackPolling() {
    fallbackPollTimer?.invalidate()
    pollFallbackAudioProcessIfNeeded()
    let timer = Timer(timeInterval: 0.8, repeats: true) { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.pollFallbackAudioProcessIfNeeded()
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    fallbackPollTimer = timer
  }

  private func pollFallbackAudioProcessIfNeeded() {
    guard isStarted else { return }

    // If a dedicated-source player quit while active, clear it.
    if let currentBundle = bundleIdentifier, activeSource(for: currentBundle) != nil {
      let stillRunning = !NSRunningApplication.runningApplications(
        withBundleIdentifier: currentBundle
      ).isEmpty
      if !stillRunning {
        clearMusicState()
      }
    }

    // Dedicated sources report exact play/pause states; exclude them from CoreAudio fallback polling.
    let activeFallbackApps = OlloCoreAudioProcessQuery.activeAudioApps().filter {
      activeSource(for: $0.mainAppBundleID) == nil
    }

    if let activeApp = activeFallbackApps.first(where: { $0.mainAppBundleID == bundleIdentifier })
      ?? activeFallbackApps.first
    {
      let isSameApp = bundleIdentifier == activeApp.mainAppBundleID
      let processObjects = Set(activeFallbackApps.lazy
        .filter { $0.mainAppBundleID == activeApp.mainAppBundleID }
        .map(\.processObjectID))
      let isSilent = isSameApp && OlloAudioSpectrumMonitor.shared.isCapturingDigitalSilence(for: processObjects)
      if !isSameApp {
        let appName = activeApp.mainAppURL?.deletingPathExtension().lastPathComponent
          ?? activeApp.mainAppBundleID
        applySnapshot(
          OlloMusicSnapshot(title: appName, bundleIdentifier: activeApp.mainAppBundleID, isPlaying: true),
          appURL: activeApp.mainAppURL, processObjects: processObjects
        )
      } else {
        updateFallbackPlayback(
          isPlaying: !isSilent, keepMonitoringTap: isSilent, processObjects: processObjects
        )
      }
    } else if let currentBundle = bundleIdentifier, activeSource(for: currentBundle) == nil {
      guard !NSRunningApplication.runningApplications(withBundleIdentifier: currentBundle).isEmpty
      else {
        clearMusicState()
        return
      }
      updateFallbackPlayback(isPlaying: false, keepMonitoringTap: false, processObjects: [])
    }

    // Metadata can change while the audio stream is silent, restarting, or paused.
    if let currentBundle = bundleIdentifier, activeSource(for: currentBundle) == nil {
      if isPlaying, lastNowPlayingTimestamp != nil, Date() >= nowPlayingValidUntil {
        // A missed transition needs a fresh initial sample, even if no more events arrive.
        resetNowPlaying()
      }
      let started = nowPlayingMonitor.startIfNeeded { [weak self] snapshot in
        self?.applyNowPlaying(snapshot)
      }
      if started {
        // Give the first system event precedence over a window refresh from the home panel.
        nowPlayingValidUntil = max(nowPlayingValidUntil, Date().addingTimeInterval(0.7))
        return
      }
      refreshFallbackMetadata(
        bundleIdentifier: currentBundle, minInterval: isPlaying || hasActiveMusic ? 0.7 : 1.5
      )
    }
  }

  private func resetNowPlaying() {
    pendingTrackChange?.cancel()
    pendingTrackChange = nil
    nowPlayingMonitor.stop()
    nowPlayingValidUntil = .distantPast
    lastNowPlayingTimestamp = nil
  }

  func applyNowPlaying(_ incoming: OlloMusicSnapshot?, now: Date = Date()) {
    guard let bundleIdentifier, activeSource(for: bundleIdentifier) == nil else { return }
    guard let snapshot = incoming, !snapshot.title.isEmpty else {
      // Qishui briefly publishes an empty session between songs. Don't flash the old window.
      pendingTrackChange?.cancel()
      pendingTrackChange = nil
      nowPlayingValidUntil = min(nowPlayingValidUntil, now.addingTimeInterval(2))
      return
    }
    guard snapshot.bundleIdentifier == bundleIdentifier else { return }
    if now < nowPlayingValidUntil, let lastNowPlayingTimestamp,
      snapshot.timestampDate < lastNowPlayingTimestamp { return }

    // An untimed or paused sample must not suppress AX indefinitely if the stream goes quiet.
    var validUntil = now.addingTimeInterval(60)
    if snapshot.hasTimingInfo, snapshot.isPlaying, snapshot.playbackRate > 0 {
      let remaining = (snapshot.duration - snapshot.elapsedTime) / snapshot.playbackRate
      validUntil = snapshot.timestampDate.addingTimeInterval(remaining + 3)
      guard now < validUntil else { return }
    }

    pendingTrackChange?.cancel()
    pendingTrackChange = nil
    // On a skip, Qishui can publish just the new title with the previous artist, duration
    // and cover. Wait for the rest, but still accept a genuine same-album track if no update follows.
    if lastNowPlayingTimestamp != nil, title != snapshot.title, artist == snapshot.artist,
      (hasUsableDuration && duration == snapshot.duration)
        || (lastArtworkData != nil && lastArtworkData == snapshot.artworkData)
    {
      nowPlayingValidUntil = max(nowPlayingValidUntil, now.addingTimeInterval(1))
      pendingTrackChange = Task { [weak self] in
        do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
        self?.publishNowPlaying(snapshot, validUntil: validUntil, now: now)
      }
      return
    }
    publishNowPlaying(snapshot, validUntil: validUntil, now: now)
  }

  private func publishNowPlaying(_ incoming: OlloMusicSnapshot, validUntil: Date, now: Date) {
    pendingTrackChange = nil
    var snapshot = incoming
    lastNowPlayingTimestamp = snapshot.timestampDate
    nowPlayingValidUntil = validUntil
    axMetadataTask?.cancel()
    axMetadataTask = nil
    // Preserve CoreAudio's play/pause and silence detection, including during a track transition.
    snapshot.isPlaying = isPlaying
    applySnapshot(snapshot)
    if artworkImage != nil {
      fallbackArtworkTask?.cancel()
      fallbackArtworkTask = nil
    } else if artworkRetryAt == .distantPast {
      // Artwork often arrives in the next event. Give it a chance before searching the catalog.
      artworkRetryAt = now.addingTimeInterval(0.7)
    }
  }

  private func updateFallbackPlayback(
    isPlaying: Bool, keepMonitoringTap: Bool, processObjects: Set<AudioObjectID>? = nil
  ) {
    let targetsChanged = processObjects.map { $0 != fallbackProcessObjects } ?? false
    guard targetsChanged || self.isPlaying != isPlaying || isMonitoringSilentFallbackTap != keepMonitoringTap
    else { return }
    if let processObjects { fallbackProcessObjects = processObjects }
    let now = Date()
    elapsedTime = estimatedPlaybackPosition(at: now)
    timestampDate = now
    self.isPlaying = isPlaying
    playbackRate = isPlaying ? 1 : 0
    if isPlaying, hasRealTiming { axTimingValueChangedAt = now }
    isMonitoringSilentFallbackTap = keepMonitoringTap
    syncActiveMusicPresentation(
      isPlaying: isPlaying, hasTrack: hasDisplayableTrack, keepMonitoringTap: keepMonitoringTap
    )
  }

  private func refreshFallbackMetadata(
    bundleIdentifier: String,
    force: Bool = false,
    minInterval: TimeInterval = 1.0
  ) {
    if Date() < nowPlayingValidUntil {
      if lastNowPlayingTimestamp != nil { fetchFallbackArtworkIfNeeded() }
      return
    }
    guard axMetadataTask == nil else { return }
    if !force, Date().timeIntervalSince(lastAXScanDate) < minInterval { return }
    lastAXScanDate = Date()

    axMetadataTask = Task.detached(priority: .utility) { [weak self] in
      let track = OlloMusicAXTrackReader.readTrackMetadata(
        bundleIdentifier: bundleIdentifier,
        forceRefresh: force
      )
      guard !Task.isCancelled else { return }
      await MainActor.run { [weak self] in
        guard !Task.isCancelled, let self else { return }
        self.axMetadataTask = nil
        guard self.bundleIdentifier == bundleIdentifier else { return }
        guard let track else {
          self.expireStalledAXTiming(at: Date())
          return
        }
        self.applyAXTrack(track, for: bundleIdentifier)
        self.fetchFallbackArtworkIfNeeded(directURL: track.artworkURL)
      }
    }
  }

  /// Applies a player-window sample and reports a change in track identity.
  @discardableResult
  func applyAXTrack(_ track: OlloAXTrackMetadata, for bundleIdentifier: String, now: Date = Date()) -> Bool {
    guard self.bundleIdentifier == bundleIdentifier, now >= nowPlayingValidUntil else { return false }
    let trackChanged = title != track.title || artist != track.artist
    if trackChanged {
      fallbackArtworkTask?.cancel()
      fallbackArtworkTask = nil
      artworkRetryAt = .distantPast
      title = track.title
      artist = track.artist
      album = ""
      lastAXTiming = nil
      axTimingValueChangedAt = nil
      applyArtwork(nil, trackChanged: true)
      duration = 0
      elapsedTime = 0
      hasRealTiming = false
      playbackRate = isPlaying ? 1 : 0
      timestampDate = now
    }

    guard let total = track.duration, let position = track.elapsedTime,
      total.isFinite, total > 0, total <= 24 * 3600,
      position.isFinite, position >= 0, position <= total
    else {
      if !trackChanged { expireStalledAXTiming(at: now) }
      return trackChanged
    }

    let sampledAt = min(track.sampledAt ?? now, now)
    let repeated = lastAXTiming?.elapsedTime == position && lastAXTiming?.duration == total
    if repeated {
      if expireStalledAXTiming(at: now) || (isPlaying && !hasRealTiming) { return trackChanged }
      if hasRealTiming, sampledAt <= (lastAXTiming?.sampledAt ?? .distantPast)
        || abs(estimatedPlaybackPosition(at: sampledAt) - position) < 2
      {
        return trackChanged
      }
    } else {
      axTimingValueChangedAt = sampledAt
    }
    lastAXTiming = OlloAXPlaybackTiming(elapsedTime: position, duration: total, sampledAt: sampledAt)
    duration = total
    elapsedTime = position
    playbackRate = isPlaying ? 1 : 0
    timestampDate = sampledAt
    hasRealTiming = true
    return trackChanged
  }

  @discardableResult
  private func expireStalledAXTiming(at now: Date) -> Bool {
    guard isPlaying, hasRealTiming, let lastChange = axTimingValueChangedAt,
      now.timeIntervalSince(lastChange) >= 12
    else { return false }
    duration = 0
    elapsedTime = 0
    hasRealTiming = false
    return true
  }

  private func fetchFallbackArtworkIfNeeded(directURL: URL? = nil) {
    guard let bundleIdentifier, !title.isEmpty, artworkImage == nil, fallbackArtworkTask == nil,
      Date() >= artworkRetryAt else { return }
    let title = self.title
    let artist = self.artist
    fallbackArtworkTask = Task.detached(priority: .utility) { [weak self] in
      var artworkData: Data?
      if let directURL {
        var req = URLRequest(url: directURL)
        req.timeoutInterval = 5
        if let (data, _) = try? await URLSession.shared.data(for: req),
          data.count > 128,
          NSImage(data: data) != nil
        {
          artworkData = data
        }
      }
      if artworkData == nil {
        artworkData = try? await OlloCatalogArtworkFetcher.shared.fetchArtwork(title: title, artist: artist)
      }
      let resolvedArtworkData = artworkData
      guard !Task.isCancelled else { return }

      await MainActor.run { [weak self] in
        guard !Task.isCancelled, let self, self.bundleIdentifier == bundleIdentifier,
          self.title == title, self.artist == artist
        else {
          return
        }
        self.fallbackArtworkTask = nil
        self.artworkRetryAt = Date().addingTimeInterval(15)
        if self.artworkImage == nil { self.applyArtwork(resolvedArtworkData, trackChanged: false) }
      }
    }
  }

}
