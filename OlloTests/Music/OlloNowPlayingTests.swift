import AppKit
import MediaRemoteAdapter
import XCTest

@testable import Ollo

@MainActor
final class OlloNowPlayingTests: XCTestCase {
  private let bundle = "com.soda.music"
  private let start = Date(timeIntervalSince1970: 1_700_000_000)

  func testSystemPayloadResolvesHelperAndUsesPlaybackClock() throws {
    let payload = TrackInfo.Payload(
      title: "  新歌 ", artist: "歌手\n", album: "专辑", isPlaying: true,
      durationMicros: 180_500_000, elapsedTimeMicros: 7_000_000,
      bundleIdentifier: "com.soda.music.helper", artworkDataBase64: "AQID",
      timestampEpochMicros: start.timeIntervalSince1970 * 1_000_000, playbackRate: 1
    )
    let track = try XCTUnwrap(OlloNowPlayingMonitor.snapshot(from: payload))
    XCTAssertEqual(track.bundleIdentifier, bundle)
    XCTAssertEqual(track.title, "新歌")
    XCTAssertEqual(track.artist, "歌手")
    XCTAssertEqual(track.album, "专辑")
    XCTAssertEqual(track.artworkData, Data([1, 2, 3]))
    XCTAssertTrue(track.hasTimingInfo)
    XCTAssertEqual(track.timestampDate, start)
    XCTAssertEqual(track.duration, 180.5)
    XCTAssertEqual(track.elapsedTime, 7)
    XCTAssertNil(OlloNowPlayingMonitor.snapshot(from: .init(title: "Video", bundleIdentifier: "com.apple.Safari")))
    XCTAssertNil(OlloNowPlayingMonitor.snapshot(from: .init(title: "  ", bundleIdentifier: bundle)))
  }

  func testBackgroundTransitionsIgnoreFrozenWindowAndLateArtwork() throws {
    let store = OlloMusicStore()
    let first = try artwork(.red)
    let second = try artwork(.blue)
    let frozen = OlloAXTrackMetadata(title: "旧歌", artist: "甲", elapsedTime: 100, duration: 180)
    let old = OlloMusicSnapshot(title: frozen.title, artist: frozen.artist, bundleIdentifier: bundle,
      isPlaying: true, artworkData: first, timestampDate: start)
    store.applySnapshot(old)
    store.applyNowPlaying(old, now: start)
    let oldImage = try XCTUnwrap(store.artworkImage)

    store.applyNowPlaying(nil, now: start.addingTimeInterval(1))
    XCTAssertTrue(store.artworkImage === oldImage)
    let change = start.addingTimeInterval(1.2)
    var new = OlloMusicSnapshot(title: "新歌", artist: "乙", bundleIdentifier: bundle,
      isPlaying: true, duration: 212, timestampDate: change, hasTimingInfo: true)
    store.applyNowPlaying(new, now: change)
    XCTAssertEqual(store.title, "新歌")
    XCTAssertEqual(store.artist, "乙")
    XCTAssertNil(store.artworkImage)
    new.artworkData = second
    store.applyNowPlaying(new, now: change.addingTimeInterval(0.1))
    let newImage = try XCTUnwrap(store.artworkImage)
    XCTAssertNotEqual(newImage.tiffRepresentation, oldImage.tiffRepresentation)
    new.artworkData = nil
    store.applyNowPlaying(new, now: change.addingTimeInterval(0.2))
    store.applyNowPlaying(old, now: change.addingTimeInterval(0.3))
    XCTAssertFalse(store.applyAXTrack(frozen, for: bundle, now: change.addingTimeInterval(40)))
    XCTAssertTrue(store.artworkImage === newImage)
    XCTAssertEqual(store.title, "新歌")
    XCTAssertEqual(store.artist, "乙")
    XCTAssertEqual(store.estimatedPlaybackPosition(at: change.addingTimeInterval(40)), 40)

    new.artist = "丙"
    new.timestampDate = change.addingTimeInterval(42)
    new.artworkData = Data([0, 1, 2])
    store.applyNowPlaying(new, now: new.timestampDate)
    XCTAssertEqual(store.artist, "丙")
    XCTAssertNil(store.artworkImage)
  }

  func testSystemSessionLossRestoresWindowFallbackAfterTransition() {
    let store = OlloMusicStore()
    store.applySnapshot(OlloMusicSnapshot(bundleIdentifier: bundle, isPlaying: true))
    let track = OlloMusicSnapshot(title: "系统", bundleIdentifier: bundle, isPlaying: true,
      duration: 200, timestampDate: start, hasTimingInfo: true)
    let window = OlloAXTrackMetadata(title: "窗口", artist: "歌手")
    store.applyNowPlaying(track, now: start)
    store.applyNowPlaying(nil, now: start.addingTimeInterval(1))
    XCTAssertFalse(store.applyAXTrack(window, for: bundle, now: start.addingTimeInterval(1.5)))
    XCTAssertTrue(store.applyAXTrack(window, for: bundle, now: start.addingTimeInterval(4)))
    store.applyNowPlaying(track, now: start.addingTimeInterval(205))
    XCTAssertEqual(store.title, "窗口")
    store.applyNowPlaying(OlloMusicSnapshot(title: "无进度", bundleIdentifier: bundle,
      isPlaying: true, timestampDate: start.addingTimeInterval(210)), now: start.addingTimeInterval(210))
    XCTAssertTrue(store.applyAXTrack(window, for: bundle, now: start.addingTimeInterval(300)))
  }

  func testPartialTitleChangeWaitsForMatchingArtistAndArtwork() async throws {
    let store = OlloMusicStore()
    let old = OlloMusicSnapshot(title: "旧歌", artist: "甲", bundleIdentifier: bundle,
      isPlaying: true, artworkData: try artwork(.red), duration: 187.84,
      timestampDate: start, hasTimingInfo: true)
    store.applySnapshot(old)
    store.applyNowPlaying(old, now: start)
    let oldImage = try XCTUnwrap(store.artworkImage)
    var next = old
    next.timestampDate = start.addingTimeInterval(95)
    next.title = "新歌"
    store.applyNowPlaying(next, now: next.timestampDate)
    XCTAssertEqual(store.title, old.title)
    XCTAssertTrue(store.artworkImage === oldImage)
    next.artist = "乙"
    next.duration = 274
    next.artworkData = try artwork(.blue)
    store.applyNowPlaying(next, now: next.timestampDate.addingTimeInterval(0.3))
    XCTAssertEqual(store.title, next.title)
    XCTAssertEqual(store.artist, next.artist)
    let newImage = try XCTUnwrap(store.artworkImage)
    XCTAssertFalse(newImage === oldImage)
    try await Task.sleep(for: .milliseconds(800))
    XCTAssertTrue(store.artworkImage === newImage)
    XCTAssertEqual(store.artist, next.artist)
  }

  func testSameAlbumTrackStillAppearsWithoutAnotherEvent() async throws {
    let store = OlloMusicStore()
    var track = OlloMusicSnapshot(title: "第一首", artist: "甲", album: "专辑", bundleIdentifier: bundle,
      isPlaying: true, artworkData: try artwork(.red), duration: 180, timestampDate: start, hasTimingInfo: true)
    store.applySnapshot(track)
    store.applyNowPlaying(track, now: start)
    let cover = try XCTUnwrap(store.artworkImage)
    track.title = "第二首"
    track.timestampDate = start.addingTimeInterval(180)
    store.applyNowPlaying(track, now: track.timestampDate)
    try await Task.sleep(for: .milliseconds(850))
    XCTAssertEqual(store.title, track.title)
    XCTAssertTrue(store.artworkImage === cover)
  }

  func testOtherPlayerCannotInvalidateFreshMetadataOrReenableFrozenWindow() {
    let store = OlloMusicStore()
    store.applySnapshot(OlloMusicSnapshot(bundleIdentifier: bundle, isPlaying: true))
    let track = OlloMusicSnapshot(title: "新歌", artist: "甲", bundleIdentifier: bundle,
      isPlaying: true, duration: 180, timestampDate: start, hasTimingInfo: true)
    store.applyNowPlaying(track, now: start)
    let other = OlloMusicSnapshot(title: "其他", bundleIdentifier: "com.netease.163music", isPlaying: true)
    store.applyNowPlaying(other, now: start.addingTimeInterval(1))
    let frozen = OlloAXTrackMetadata(title: "旧歌", artist: "乙")
    XCTAssertFalse(store.applyAXTrack(frozen, for: bundle, now: start.addingTimeInterval(30)))
    XCTAssertEqual(store.title, track.title)
    XCTAssertEqual(store.artist, track.artist)
    XCTAssertTrue(store.applyAXTrack(frozen, for: bundle, now: start.addingTimeInterval(184)))
  }

  func testSystemMetadataCannotSelectPlayerOrOverrideCoreAudioAndDedicatedSources() {
    let store = OlloMusicStore()
    let track = OlloMusicSnapshot(title: "系统", bundleIdentifier: bundle, isPlaying: true)
    store.applyNowPlaying(track)
    XCTAssertNil(store.bundleIdentifier)
    store.applySnapshot(OlloMusicSnapshot(bundleIdentifier: bundle, isPlaying: false))
    store.applyNowPlaying(track)
    XCTAssertEqual(store.title, "系统")
    XCTAssertFalse(store.hasActiveMusic)
    XCTAssertFalse(store.isPlaying)
    let other = OlloMusicSnapshot(title: "其他", bundleIdentifier: "com.netease.163music", isPlaying: true)
    store.applySnapshot(other)
    store.applyNowPlaying(track)
    XCTAssertEqual(store.title, "其他")
    XCTAssertTrue(store.applyAXTrack(.init(title: "切换", artist: "歌手"), for: "com.netease.163music"))
    for player in [OlloScriptPlayer.appleMusic, .spotify] {
      let source = OlloScriptMusicSource(player)
      let otherPlayer = player == .appleMusic ? OlloScriptPlayer.spotify : .appleMusic
      XCTAssertTrue(source.handles(bundleIdentifier: player.bundleID))
      XCTAssertFalse(source.handles(bundleIdentifier: otherPlayer.bundleID))
      XCTAssertFalse(source.handles(bundleIdentifier: bundle))
      XCTAssertFalse(source.handles(bundleIdentifier: nil))
      store.registerSource(source)
      store.applySnapshot(OlloMusicSnapshot(title: "专用", bundleIdentifier: player.bundleID))
      store.applyNowPlaying(OlloMusicSnapshot(title: "系统", bundleIdentifier: player.bundleID))
      XCTAssertEqual(store.title, "专用")
    }
  }

  private func artwork(_ color: NSColor) throws -> Data {
    try XCTUnwrap(NSImage(size: CGSize(width: 16, height: 16), flipped: false) { rect in
      color.setFill()
      rect.fill()
      return true
    }.tiffRepresentation)
  }
}
