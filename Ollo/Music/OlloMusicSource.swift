import AppKit
import Foundation

/// Pluggable media source protocol (inspired by Boring Notch's `MediaControllerProtocol`).
/// Implement this protocol and pass an instance to `OlloMusicStore.shared.registerSource(_:)`
/// to plug in any new player or metadata backend without touching UI views or store state logic.
@MainActor
protocol OlloMusicSource: AnyObject {
  var id: String { get }
  /// Higher priority sources win when multiple sources handle the same player or emit updates.
  var priority: Int { get }
  var onSnapshot: ((OlloMusicSnapshot, URL?) -> Void)? { get set }
  var onArtworkData: ((_ bundleID: String, _ expectedTitle: String, _ data: Data) -> Void)? { get set }
  var onTimingUpdate: ((_ bundleID: String, _ isPlaying: Bool, _ duration: TimeInterval, _ elapsed: TimeInterval) -> Void)? { get set }
  var onClear: ((_ bundleID: String) -> Void)? { get set }

  func start()
  func stop()
  func handles(bundleIdentifier: String?) -> Bool
  func togglePlayPause() -> Bool
  func nextTrack() -> Bool
  func previousTrack() -> Bool
  func seek(to seconds: TimeInterval, duration: TimeInterval) -> Bool
  func refreshTiming()
}

extension OlloMusicSource {
  var priority: Int { 50 }
}

// The two players publish the same notification fields except for duration.
// AppleScript duration is in seconds for Music and milliseconds for Spotify.
enum OlloScriptPlayer: String, Sendable {
  case appleMusic = "Music"
  case spotify = "Spotify"

  var bundleID: String { self == .appleMusic ? "com.apple.Music" : "com.spotify.client" }
  var notificationName: Notification.Name {
    Notification.Name(
      self == .appleMusic ? "com.apple.Music.playerInfo" : "com.spotify.client.PlaybackStateChanged"
    )
  }

  func notificationSnapshot(_ info: [AnyHashable: Any]) -> OlloMusicSnapshot? {
    let state = info["Player State"] as? String
    let playing = state == "Playing"
    let title = info["Name"] as? String ?? ""
    guard state != "Stopped", playing || !title.isEmpty else { return nil }
    let raw = (info[self == .appleMusic ? "Total Time" : "Duration"] as? NSNumber)?.doubleValue ?? 0
    let seconds = max(0, self == .appleMusic || raw > 86_400 ? raw / 1000 : raw)
    return OlloMusicSnapshot(
      title: title, artist: info["Artist"] as? String ?? "", album: info["Album"] as? String ?? "",
      bundleIdentifier: bundleID, isPlaying: playing, duration: seconds,
      playbackRate: playing ? 1 : 0, hasTimingInfo: seconds > 0
    )
  }

  fileprivate func run(_ command: String) -> NSAppleEventDescriptor? {
    let source = """
      tell application "\(rawValue)"
        \(command)
      end tell
      """
    guard let script = NSAppleScript(source: source) else { return nil }
    var error: NSDictionary?
    let result = script.executeAndReturnError(&error)
    return error == nil ? result : nil
  }

  fileprivate func query(includeTrack: Bool) -> OlloMusicSnapshot? {
    let fields =
      includeTrack ? ", name of current track, artist of current track, album of current track" : ""
    guard
      let values = run(
        "return {(player state is playing), duration of current track, player position\(fields)}"),
      values.numberOfItems >= (includeTrack ? 6 : 3)
    else { return nil }
    let playing = values.atIndex(1)?.booleanValue ?? false
    let duration = (values.atIndex(2)?.doubleValue ?? 0) / (self == .spotify ? 1000 : 1)
    return OlloMusicSnapshot(
      title: includeTrack ? values.atIndex(4)?.stringValue ?? "" : "",
      artist: includeTrack ? values.atIndex(5)?.stringValue ?? "" : "",
      album: includeTrack ? values.atIndex(6)?.stringValue ?? "" : "",
      bundleIdentifier: bundleID, isPlaying: playing, duration: duration,
      elapsedTime: values.atIndex(3)?.doubleValue ?? 0, playbackRate: playing ? 1 : 0,
      hasTimingInfo: duration > 0
    )
  }
}

/// Dedicated players use their own notifications and targeted playback commands.
/// They share one reader implementation and never need a window metadata scan.
@MainActor
final class OlloScriptMusicSource: OlloMusicSource {
  private let player: OlloScriptPlayer
  var id: String { player == .appleMusic ? "apple-music" : "spotify" }
  let priority = 80
  var onSnapshot: ((OlloMusicSnapshot, URL?) -> Void)?
  var onArtworkData: ((String, String, Data) -> Void)?
  var onTimingUpdate: ((String, Bool, TimeInterval, TimeInterval) -> Void)?
  var onClear: ((String) -> Void)?

  private var observer: NSObjectProtocol?
  private var queryTask: Task<Void, Never>?
  private var pendingArtwork: (track: Track, task: Task<Void, Never>)?
  private var artwork: Artwork?

  struct Track: Equatable {
    let title: String
    let artist: String
    let album: String
  }

  struct Artwork {
    enum Origin: Equatable {
      case embedded
      case spotify(URL)
      case catalog
    }
    let track: Track
    let data: Data
    let origin: Origin

    func isStaleEmbeddedData(_ candidate: Data, for album: String) -> Bool {
      origin == .embedded && track.album != album && data == candidate
    }

    func data(for url: URL) -> Data? {
      origin == .spotify(url) ? data : nil
    }
  }

  init(_ player: OlloScriptPlayer) {
    self.player = player
  }

  func handles(bundleIdentifier: String?) -> Bool {
    bundleIdentifier == player.bundleID
  }

  func start() {
    guard observer == nil else { return }
    observer = DistributedNotificationCenter.default().addObserver(
      forName: player.notificationName, object: nil, queue: .main
    ) { [weak self, player] notification in
      let snapshot = player.notificationSnapshot(notification.userInfo ?? [:])
      Task { @MainActor [weak self] in
        guard let self, self.observer != nil else { return }
        guard let snapshot else {
          self.resetTrack()
          self.onClear?(player.bundleID)
          return
        }
        self.publish(snapshot)
        self.query(includeTrack: false)
      }
    }
    if !NSRunningApplication.runningApplications(withBundleIdentifier: player.bundleID).isEmpty {
      query(includeTrack: true)
    }
  }

  func stop() {
    if let observer {
      DistributedNotificationCenter.default().removeObserver(observer)
      self.observer = nil
    }
    resetTrack()
  }

  private func resetTrack() {
    queryTask?.cancel()
    queryTask = nil
    pendingArtwork?.task.cancel()
    pendingArtwork = nil
    artwork = nil
  }

  func togglePlayPause() -> Bool { send("playpause") }
  func nextTrack() -> Bool { send("next track") }
  func previousTrack() -> Bool { send("previous track") }

  func seek(to seconds: TimeInterval, duration: TimeInterval) -> Bool {
    send("set player position to \(min(max(0, seconds), duration))", refresh: false)
  }

  private func send(_ command: String, refresh: Bool = true) -> Bool {
    let sent = Task.detached(priority: .userInitiated) { [player] in
      _ = player.run(command)
    }
    // A normal notification supersedes this delayed timing check.
    if refresh { query(includeTrack: false, after: sent) }
    return true
  }

  func refreshTiming() {
    guard queryTask == nil, observer != nil else { return }
    query(includeTrack: false)
  }

  private func query(includeTrack: Bool, after command: Task<Void, Never>? = nil) {
    queryTask?.cancel()
    queryTask = Task.detached(priority: .utility) { [weak self, player] in
      if let command {
        await command.value
        do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
      }
      guard !Task.isCancelled else { return }
      let snapshot = player.query(includeTrack: includeTrack)
      await MainActor.run { [weak self] in
        guard let self, !Task.isCancelled else { return }
        self.queryTask = nil
        guard let snapshot else { return }
        if includeTrack {
          if snapshot.isPlaying { self.publish(snapshot) }
        } else if snapshot.hasTimingInfo {
          self.onTimingUpdate?(
            player.bundleID, snapshot.isPlaying, snapshot.duration, snapshot.elapsedTime)
        }
      }
    }
  }

  private func publish(_ snapshot: OlloMusicSnapshot) {
    // A pause/resume notification should reuse both completed and in-flight artwork.
    let track = Track(title: snapshot.title, artist: snapshot.artist, album: snapshot.album)
    if pendingArtwork?.track != track {
      pendingArtwork?.task.cancel()
      pendingArtwork = nil
    }
    var current = snapshot
    current.artworkData = artwork?.track == track ? artwork?.data : nil
    onSnapshot?(current, nil)
    guard current.artworkData == nil, pendingArtwork == nil, !track.title.isEmpty else { return }

    let task = Task(priority: .utility) { [weak self, player, artwork] in
      let resolved = await Self.fetchArtwork(for: track, player: player, previous: artwork)
      guard let self, !Task.isCancelled else { return }
      self.pendingArtwork = nil
      guard let resolved else { return }
      self.artwork = resolved
      self.onArtworkData?(player.bundleID, track.title, resolved.data)
    }
    pendingArtwork = (track, task)
  }

  nonisolated private static func fetchArtwork(
    for track: Track, player: OlloScriptPlayer, previous: Artwork?
  ) async -> Artwork? {
    guard !Task.isCancelled else { return nil }
    switch player {
    case .appleMusic:
      if let raw = player.run("return raw data of artwork 1 of current track")?.data,
        raw.count > 128, previous?.isStaleEmbeddedData(raw, for: track.album) != true
      {
        return Artwork(track: track, data: raw, origin: .embedded)
      }
    case .spotify:
      if let text = player.run("return artwork url of current track")?.stringValue,
        !text.isEmpty, let url = URL(string: text)
      {
        if let cached = previous?.data(for: url) {
          return Artwork(track: track, data: cached, origin: .spotify(url))
        }
        if let (image, response) = try? await URLSession.shared.data(from: url),
          (response as? HTTPURLResponse)?.statusCode == 200, image.count > 128
        {
          return Artwork(track: track, data: image, origin: .spotify(url))
        }
      }
    }
    guard !Task.isCancelled,
      let data = try? await OlloCatalogArtworkFetcher.shared.fetchArtwork(
        title: track.title, artist: track.artist)
    else { return nil }
    return Artwork(track: track, data: data, origin: .catalog)
  }
}
