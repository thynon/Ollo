import Foundation
import MediaRemoteAdapter

/// System metadata keeps changing even when an occluded Electron window stops updating its AX tree.
@MainActor
final class OlloNowPlayingMonitor {
  private var controller: MediaController?

  /// The adapter delivers callbacks on the main queue. Ignore queued events from a previous player.
  func startIfNeeded(onChange: @escaping (OlloMusicSnapshot?) -> Void) -> Bool {
    guard controller == nil, FileManager.default.isExecutableFile(atPath: "/usr/bin/perl") else { return false }
    let listener = MediaController()
    controller = listener
    listener.onTrackInfoReceived = { [weak self, weak listener] info in
      guard let self, let listener, self.controller === listener else { return }
      onChange(info.flatMap { Self.snapshot(from: $0.payload) })
    }
    listener.onListenerTerminated = { [weak self, weak listener] in
      guard let self, let listener, self.controller === listener else { return }
      self.controller = nil // The next CoreAudio poll can restart the stream.
      onChange(nil)
    }
    listener.startListening()
    return true
  }

  func stop() {
    controller?.stopListening()
    controller = nil
  }

  static func snapshot(from payload: TrackInfo.Payload) -> OlloMusicSnapshot? {
    guard let identifier = payload.bundleIdentifier,
      let bundle = OlloKnownMusicApps.matchingKnownBundleID(for: identifier),
      let title = payload.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty
    else { return nil }

    let duration = (payload.durationMicros ?? 0) / 1_000_000
    let elapsed = (payload.elapsedTimeMicros ?? 0) / 1_000_000
    let timestamp = payload.timestampEpochMicros.map { Date(timeIntervalSince1970: $0 / 1_000_000) }
    let playing = payload.isPlaying ?? ((payload.playbackRate ?? 0) > 0)
    return OlloMusicSnapshot(
      title: title,
      artist: payload.artist?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
      album: payload.album ?? "",
      bundleIdentifier: bundle,
      isPlaying: playing,
      artworkData: payload.artworkDataBase64.flatMap { Data(base64Encoded: $0) },
      duration: duration,
      elapsedTime: elapsed,
      playbackRate: playing ? (payload.playbackRate ?? 1) : 0,
      timestampDate: timestamp ?? Date(),
      hasTimingInfo: payload.elapsedTimeMicros != nil && duration > 0 && duration <= 86_400
        && elapsed >= 0 && elapsed <= duration
    )
  }
}
