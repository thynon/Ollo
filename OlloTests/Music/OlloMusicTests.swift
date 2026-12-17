import AppKit
import XCTest

@testable import Ollo

final class OlloMusicTests: XCTestCase {
  private let builtInGeometry = OlloNotchGeometry(
    screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
    safeAreaTop: 32,
    leftAuxiliaryArea: CGRect(x: 0, y: 950, width: 663.5, height: 32),
    rightAuxiliaryArea: CGRect(x: 848.5, y: 950, width: 663.5, height: 32),
    menuBarHeight: 33,
    backingScaleFactor: 2
  )

  func testCollapsedAndHoveringGeometryExpandBy36PtOnEachSideForMusic() {
    let baseCollapsed = builtInGeometry.size(for: .collapsed, hasActiveMusic: false)
    let musicCollapsed = builtInGeometry.size(for: .collapsed, hasActiveMusic: true)
    let baseHovering = builtInGeometry.size(for: .hovering, hasActiveMusic: false)
    let musicHovering = builtInGeometry.size(for: .hovering, hasActiveMusic: true)
    let baseExpanded = builtInGeometry.size(for: .expanded, hasActiveMusic: false)
    let musicExpanded = builtInGeometry.size(for: .expanded, hasActiveMusic: true)

    XCTAssertEqual(OlloNotchGeometry.musicSideSlotWidth, 36)
    XCTAssertEqual(musicCollapsed.width - baseCollapsed.width, 72, accuracy: 0.01)
    XCTAssertEqual(musicCollapsed.height, baseCollapsed.height)
    XCTAssertEqual(musicHovering.width - baseHovering.width, 72, accuracy: 0.01)
    XCTAssertEqual(musicExpanded, baseExpanded)

    // Left music wing point should be outside base collapsed frame, but inside music collapsed frame.
    let baseFrame = builtInGeometry.hitFrame(for: .collapsed, hasActiveMusic: false)
    let leftWingPoint = CGPoint(x: baseFrame.minX - 18, y: baseFrame.midY)
    XCTAssertFalse(builtInGeometry.containsPointer(leftWingPoint, in: .collapsed, hasActiveMusic: false))
    XCTAssertTrue(builtInGeometry.containsPointer(leftWingPoint, in: .collapsed, hasActiveMusic: true))
  }

  @MainActor
  func testNotchModelPointerHitTestExpandsWhenMusicIsActive() {
    let model = OlloNotchModel(geometry: builtInGeometry)
    let baseFrame = builtInGeometry.hitFrame(for: .collapsed, hasActiveMusic: false)
    let leftWingPoint = CGPoint(x: baseFrame.minX - 18, y: baseFrame.midY)

    model.updatePointer(leftWingPoint)
    XCTAssertEqual(model.state, .collapsed)

    model.setHasActiveMusic(true)
    model.updatePointer(leftWingPoint)
    XCTAssertEqual(model.state, .hovering)
  }

  @MainActor
  func testMusicStoreHidesCollapsedWingsImmediatelyWhenPausedByDefault() {
    let store = OlloMusicStore()
    XCTAssertFalse(store.hasActiveMusic)

    store.applySnapshot(
      OlloMusicSnapshot(
        title: "Test Track",
        artist: "Test Artist",
        album: "Test Album",
        bundleIdentifier: "com.apple.Music",
        isPlaying: true,
        artworkData: nil
      )
    )
    XCTAssertTrue(store.hasActiveMusic)
    XCTAssertTrue(store.isPlaying)

    // Pausing hides collapsed music wings immediately while retaining track metadata for the expanded panel.
    store.applySnapshot(
      OlloMusicSnapshot(
        title: "Test Track",
        artist: "Test Artist",
        album: "Test Album",
        bundleIdentifier: "com.apple.Music",
        isPlaying: false,
        artworkData: nil
      )
    )
    XCTAssertFalse(store.hasActiveMusic)
    XCTAssertFalse(store.isPlaying)
    XCTAssertEqual(store.title, "Test Track")
    XCTAssertTrue(store.hasDisplayableTrack)
  }

  @MainActor
  func testMusicStoreTracksCustomPauseGraceIntervalWhenConfigured() async throws {
    let store = OlloMusicStore(pauseGraceInterval: 0.12)
    XCTAssertFalse(store.hasActiveMusic)

    store.applySnapshot(
      OlloMusicSnapshot(
        title: "Test Track",
        artist: "Test Artist",
        album: "Test Album",
        bundleIdentifier: "com.apple.Music",
        isPlaying: true,
        artworkData: nil
      ),
      appURL: Bundle(for: Self.self).bundleURL
    )

    XCTAssertTrue(store.hasActiveMusic)
    XCTAssertTrue(store.isPlaying)
    XCTAssertEqual(store.title, "Test Track")
    XCTAssertNotNil(store.appIconImage)
    XCTAssertNotNil(store.displayArtwork)

    store.applySnapshot(
      OlloMusicSnapshot(
        title: "Test Track",
        artist: "Test Artist",
        album: "Test Album",
        bundleIdentifier: "com.apple.Music",
        isPlaying: false,
        artworkData: nil
      )
    )
    XCTAssertTrue(store.hasActiveMusic)
    XCTAssertFalse(store.isPlaying)

    try await Task.sleep(for: .milliseconds(220))
    XCTAssertFalse(store.hasActiveMusic)
  }

  func testBiquadSpectrumProcessorDetectsDigitalSilenceAfterAudioStops() {
    let processor = OlloBiquadSpectrumProcessor(sampleRate: 48_000)
    XCTAssertNil(processor.silenceDuration())

    let silence = [Float](repeating: 0, count: 1024)
    silence.withUnsafeBufferPointer { buffer in
      guard let base = buffer.baseAddress else { return }
      processor.process(samples: base, count: silence.count)
    }

    let future = CFAbsoluteTimeGetCurrent() + 1.5
    let duration = processor.silenceDuration(now: future)
    XCTAssertNotNil(duration)
    XCTAssertGreaterThanOrEqual(duration ?? 0, 1.2)

    processor.reset()
    XCTAssertNil(processor.silenceDuration())
  }

  func testBiquadSpectrumProcessorDetectsLiveAudioSignal() {
    let processor = OlloBiquadSpectrumProcessor(sampleRate: 48_000)
    let sampleCount = 1024
    var sine = [Float](repeating: 0, count: sampleCount)
    for i in 0..<sampleCount {
      sine[i] = 0.5 * sin(Float(2.0 * Double.pi * 1000.0 * Double(i) / 48_000.0))
    }

    sine.withUnsafeBufferPointer { buffer in
      guard let base = buffer.baseAddress else { return }
      processor.process(samples: base, count: sampleCount)
    }

    let snapshot = processor.snapshot()
    XCTAssertTrue(snapshot.hasLiveSignal)
    XCTAssertEqual(snapshot.values.count, OlloBiquadSpectrumProcessor.bandCount)
    XCTAssertGreaterThan(snapshot.values[2], 0.1)

    processor.reset()
    let cleared = processor.snapshot()
    XCTAssertFalse(cleared.hasLiveSignal)
    XCTAssertEqual(cleared.values, Array(repeating: 0, count: OlloBiquadSpectrumProcessor.bandCount))
  }

  func testEnclosingMainAppURLResolvesElectronHelperBackToMainApp() {
    let helperPath =
      "/Applications/汽水音乐.app/Contents/Frameworks/汽水音乐 Helper.app/Contents/MacOS/汽水音乐 Helper"
    let resolved = OlloCoreAudioProcessQuery.enclosingMainAppURL(for: helperPath)
    XCTAssertEqual(resolved?.path, "/Applications/汽水音乐.app")
    XCTAssertNil(OlloCoreAudioProcessQuery.enclosingMainAppURL(for: "/usr/libexec/coreaudiod"))
  }

  func testAXTrackExtractorParsesQishuiLayoutAndWindowTitles() {
    let nodes: [OlloAXTextNode] = [
      OlloAXTextNode(text: "汽水音乐", role: "AXStaticText", frame: CGRect(x: 40, y: 60, width: 80, height: 24)),
      OlloAXTextNode(text: "推荐", role: "AXStaticText", frame: CGRect(x: 40, y: 120, width: 40, height: 20)),
      OlloAXTextNode(text: "美丽谎言", role: "AXStaticText", frame: CGRect(x: 320, y: 460, width: 90, height: 24)),
      OlloAXTextNode(text: "南池涌珠", role: "AXStaticText", frame: CGRect(x: 320, y: 492, width: 64, height: 18)),
      OlloAXTextNode(text: "关注", role: "AXButton", frame: CGRect(x: 392, y: 491, width: 38, height: 20)),
      OlloAXTextNode(text: "9179", role: "AXStaticText", frame: CGRect(x: 520, y: 492, width: 36, height: 18)),
    ]
    let extracted = OlloMusicAXTrackReader.extractTrackMetadata(
      from: nodes,
      windowFrame: CGRect(x: 0, y: 0, width: 960, height: 680),
      bundleIdentifier: "com.soda.music"
    )
    XCTAssertEqual(extracted, OlloAXTrackMetadata(title: "美丽谎言", artist: "南池涌珠"))

    let fromTitle = OlloMusicAXTrackReader.parseTrackFromWindowTitle("于是 - G.E.M. 邓紫棋")
    XCTAssertEqual(fromTitle, OlloAXTrackMetadata(title: "于是", artist: "G.E.M. 邓紫棋"))
  }

  func testAXTrackExtractorPrefersVisibleSlideAndParsesPlaybackTimestamps() {
    let windowFrame = CGRect(x: 0, y: 0, width: 960, height: 680)
    // Simulate Qishui's vertical feed where the previous song remains mounted off-screen above y=0.
    let nodes: [OlloAXTextNode] = [
      OlloAXTextNode(text: "慢慢离开你", role: "AXStaticText", frame: CGRect(x: 320, y: -220, width: 90, height: 24)),
      OlloAXTextNode(text: "金润吉", role: "AXStaticText", frame: CGRect(x: 320, y: -188, width: 64, height: 18)),
      OlloAXTextNode(text: "关注", role: "AXButton", frame: CGRect(x: 392, y: -189, width: 38, height: 20)),
      OlloAXTextNode(text: "03:40 / 03:40", role: "AXStaticText", frame: CGRect(x: 320, y: -140, width: 80, height: 16)),

      OlloAXTextNode(text: "海阔天空", role: "AXStaticText", frame: CGRect(x: 320, y: 460, width: 90, height: 24)),
      OlloAXTextNode(text: "Beyond", role: "AXStaticText", frame: CGRect(x: 320, y: 492, width: 64, height: 18)),
      OlloAXTextNode(text: "关注", role: "AXButton", frame: CGRect(x: 392, y: 491, width: 38, height: 20)),
      OlloAXTextNode(text: "02:55 / 03:28", role: "AXStaticText", frame: CGRect(x: 320, y: 620, width: 88, height: 16)),
    ]

    let extracted = OlloMusicAXTrackReader.extractTrackMetadata(
      from: nodes,
      windowFrame: windowFrame,
      bundleIdentifier: "com.soda.music"
    )
    XCTAssertEqual(
      extracted,
      OlloAXTrackMetadata(title: "海阔天空", artist: "Beyond", elapsedTime: 175, duration: 208)
    )
  }

  func testAXTimingExtractorHandlesPairedTimestampsAndSliders() {
    let windowFrame = CGRect(x: 0, y: 0, width: 960, height: 680)

    let pairedNodes: [OlloAXTextNode] = [
      OlloAXTextNode(text: "01:12", role: "AXStaticText", frame: CGRect(x: 240, y: 632, width: 36, height: 14)),
      OlloAXTextNode(text: "04:05", role: "AXStaticText", frame: CGRect(x: 680, y: 632, width: 36, height: 14)),
    ]
    XCTAssertEqual(
      OlloMusicAXTrackReader.extractPlaybackTiming(from: pairedNodes, windowFrame: windowFrame),
      OlloAXPlaybackTiming(elapsedTime: 72, duration: 245)
    )

    let remainingNodes: [OlloAXTextNode] = [
      OlloAXTextNode(text: "01:12", role: "AXStaticText", frame: CGRect(x: 240, y: 632, width: 36, height: 14)),
      OlloAXTextNode(text: "-02:53", role: "AXStaticText", frame: CGRect(x: 680, y: 632, width: 42, height: 14)),
    ]
    XCTAssertEqual(
      OlloMusicAXTrackReader.extractPlaybackTiming(from: remainingNodes, windowFrame: windowFrame),
      OlloAXPlaybackTiming(elapsedTime: 72, duration: 245)
    )

    let sliders: [OlloAXSliderNode] = [
      OlloAXSliderNode(
        value: 60, minValue: 0, maxValue: 100, title: "音量", description: "volume",
        frame: CGRect(x: 820, y: 630, width: 90, height: 12)
      ),
      OlloAXSliderNode(
        value: 95, minValue: 0, maxValue: 230, title: "进度", description: "playback",
        frame: CGRect(x: 260, y: 628, width: 400, height: 12)
      ),
    ]
    XCTAssertEqual(
      OlloMusicAXTrackReader.extractPlaybackTiming(from: [], sliders: sliders, windowFrame: windowFrame),
      OlloAXPlaybackTiming(elapsedTime: 95, duration: 230)
    )
  }

  func testAXTimingDoesNotInterpretNormalizedSlidersAsSeconds() {
    let frame = CGRect(x: 100, y: 610, width: 500, height: 12)
    let normalized = [
      OlloAXSliderNode(value: 28, minValue: 0, maxValue: 100, title: "进度", description: "", frame: frame),
      OlloAXSliderNode(value: 0.28, minValue: 0, maxValue: 1, title: "Playback", description: "", frame: frame),
      OlloAXSliderNode(value: 28, minValue: 0, maxValue: 1000, title: "Progress", description: "28%", frame: frame),
    ]
    for slider in normalized {
      XCTAssertNil(OlloMusicAXTrackReader.extractPlaybackTiming(from: [], sliders: [slider], windowFrame: nil))
    }

    let seconds = OlloAXSliderNode(
      value: 58, minValue: 0, maxValue: 100, title: "Playback", description: "Seconds", frame: frame
    )
    XCTAssertEqual(
      OlloMusicAXTrackReader.extractPlaybackTiming(from: [], sliders: [seconds], windowFrame: nil),
      OlloAXPlaybackTiming(elapsedTime: 58, duration: 100)
    )

    var described = normalized[0]
    described.valueDescription = "00:58 / 03:29"
    XCTAssertEqual(
      OlloMusicAXTrackReader.extractPlaybackTiming(from: [], sliders: [described], windowFrame: nil),
      OlloAXPlaybackTiming(elapsedTime: 58, duration: 209)
    )
  }

  func testAXTimingReadsSplitSiblingLabelsWithoutFrames() {
    let nodes = [
      OlloAXTextNode(text: "04:13", role: "AXStaticText", frame: nil, parentIndex: 7),
      OlloAXTextNode(text: "00:58", role: "AXGroup", frame: nil, parentIndex: 8),
      OlloAXTextNode(text: "／", role: "AXStaticText", frame: nil, parentIndex: 8),
      OlloAXTextNode(text: "03:29", role: "AXStaticText", frame: nil, parentIndex: 8),
    ]
    XCTAssertEqual(
      OlloMusicAXTrackReader.extractPlaybackTiming(from: nodes, windowFrame: nil),
      OlloAXPlaybackTiming(elapsedTime: 58, duration: 209)
    )
    XCTAssertNil(
      OlloMusicAXTrackReader.extractPlaybackTiming(from: Array(nodes.dropLast()), windowFrame: nil)
    )
  }

  func testAXTimingReadsSlashAttachedToEitherSibling() {
    let sampledAt = Date(timeIntervalSince1970: 1000)
    for labels in [["00:58", "/ 03:29"], ["00:58 /", "03:29"]] {
      let nodes = labels.map {
        OlloAXTextNode(text: $0, role: "AXStaticText", frame: nil, parentIndex: 8, sampledAt: sampledAt)
      }
      XCTAssertEqual(
        OlloMusicAXTrackReader.extractPlaybackTiming(from: nodes, windowFrame: nil),
        OlloAXPlaybackTiming(elapsedTime: 58, duration: 209, sampledAt: sampledAt)
      )
    }
  }

  func testQishuiUnresolvedVisibleAnchorBlocksUnrelatedFallbackLabels() {
    let window = CGRect(x: 0, y: 0, width: 960, height: 680)
    let fallback = [
      OlloAXTextNode(text: "另一首歌", role: "AXStaticText", frame: CGRect(x: 220, y: 560, width: 80, height: 21)),
      OlloAXTextNode(text: "其他歌手", role: "AXStaticText", frame: CGRect(x: 220, y: 585, width: 70, height: 18)),
    ]
    let follow = OlloAXTextNode(text: "已关注", role: "AXButton", frame: CGRect(x: 410, y: 490, width: 50, height: 20))
    XCTAssertNil(OlloMusicAXTrackReader.extractTrackMetadata(
      from: fallback + [follow], windowFrame: window, bundleIdentifier: "com.soda.music"
    ))
    XCTAssertEqual(OlloMusicAXTrackReader.extractTrackMetadata(
      from: fallback, windowFrame: window, bundleIdentifier: "com.soda.music"
    ), OlloAXTrackMetadata(title: "另一首歌", artist: "其他歌手"))
  }

  func testAXTimingPrefersPlaybackControlsOverLyricsTimestamps() {
    let window = CGRect(x: -800, y: 100, width: 960, height: 680)
    let nodes = [
      OlloAXTextNode(text: "02:32 / 04:34", role: "AXStaticText", frame: CGRect(x: -400, y: 480, width: 100, height: 16)),
      OlloAXTextNode(text: "03:29", role: "AXStaticText", frame: CGRect(x: -600, y: 742, width: 44, height: 16)),
      OlloAXTextNode(text: "00:58", role: "AXStaticText", frame: CGRect(x: -646, y: 742, width: 36, height: 16)),
    ]
    XCTAssertEqual(
      OlloMusicAXTrackReader.extractPlaybackTiming(from: nodes, windowFrame: window),
      OlloAXPlaybackTiming(elapsedTime: 58, duration: 209)
    )
    XCTAssertTrue(OlloMusicAXTrackReader.isBottomPlaybackContainer(
      CGRect(x: -800, y: 710, width: 960, height: 70), in: window
    ))
    XCTAssertFalse(OlloMusicAXTrackReader.isBottomPlaybackContainer(
      CGRect(x: -300, y: 300, width: 460, height: 480), in: window
    ))
  }

  func testQishuiVisibleFollowAnchorTakesPriorityOverBottomBar() {
    let window = CGRect(x: 0, y: 0, width: 960, height: 680)
    let nodes = [
      OlloAXTextNode(text: "旧歌", role: "AXStaticText", frame: CGRect(x: 320, y: 460, width: 90, height: 24)),
      OlloAXTextNode(text: "旧歌手", role: "AXStaticText", frame: CGRect(x: 320, y: 492, width: 64, height: 18)),
      OlloAXTextNode(text: "关注", role: "AXButton", frame: CGRect(x: 392, y: 491, width: 38, height: 20)),
      OlloAXTextNode(text: "这叫爱", role: "AXStaticText", frame: CGRect(x: 80, y: 608, width: 60, height: 20)),
      OlloAXTextNode(text: "By2", role: "AXStaticText", frame: CGRect(x: 80, y: 632, width: 36, height: 16)),
      OlloAXTextNode(text: "00:58 / 03:29", role: "AXGroup", frame: CGRect(x: 260, y: 645, width: 90, height: 16)),
    ]
    XCTAssertEqual(
      OlloMusicAXTrackReader.extractTrackMetadata(
        from: nodes, windowFrame: window, bundleIdentifier: "com.soda.music"
      ),
      OlloAXTrackMetadata(title: "旧歌", artist: "旧歌手", elapsedTime: 58, duration: 209)
    )
  }

  @MainActor
  func testAXTrackCorrectsSmallDriftAndUsesSampleTimestamp() {
    let store = OlloMusicStore()
    let bundle = "com.soda.music"
    let start = Date(timeIntervalSince1970: 1000)
    store.applySnapshot(OlloMusicSnapshot(bundleIdentifier: bundle, isPlaying: true))
    let initial = OlloAXTrackMetadata(
      title: "这叫爱", artist: "By2", elapsedTime: 58, duration: 209, sampledAt: start
    )
    XCTAssertTrue(store.applyAXTrack(initial, for: bundle, now: start.addingTimeInterval(0.2)))
    XCTAssertEqual(store.timestampDate, start)
    XCTAssertEqual(OlloMusicStore.formatTime(store.elapsedTime), "0:58")
    XCTAssertEqual(OlloMusicStore.formatTime(store.duration), "3:29")

    XCTAssertFalse(store.applyAXTrack(initial, for: bundle, now: start.addingTimeInterval(0.9)))
    XCTAssertEqual(store.timestampDate, start)

    let correction = start.addingTimeInterval(1.4)
    var nextSample = initial
    nextSample.elapsedTime = 59
    nextSample.sampledAt = correction
    XCTAssertFalse(store.applyAXTrack(nextSample, for: bundle, now: correction))
    XCTAssertEqual(store.timestampDate, correction)
    XCTAssertEqual(store.estimatedPlaybackPosition(at: correction), 59)
  }

  @MainActor
  func testStalledAXTimingExpiresAndRecovers() {
    let store = OlloMusicStore()
    let bundle = "com.soda.music"
    let start = Date(timeIntervalSince1970: 1000)
    store.applySnapshot(OlloMusicSnapshot(bundleIdentifier: bundle, isPlaying: true))
    let track = OlloAXTrackMetadata(title: "这叫爱", artist: "By2", elapsedTime: 58, duration: 209)
    store.applyAXTrack(track, for: bundle, now: start)
    store.applyAXTrack(track, for: bundle, now: start.addingTimeInterval(1))
    XCTAssertTrue(store.hasRealTiming)
    store.applyAXTrack(
      OlloAXTrackMetadata(title: track.title, artist: track.artist),
      for: bundle, now: start.addingTimeInterval(3.9)
    )
    XCTAssertTrue(store.hasRealTiming)
    XCTAssertEqual(store.duration, 209)
    XCTAssertEqual(store.estimatedPlaybackPosition(at: start.addingTimeInterval(4)), 62)
    store.applyAXTrack(track, for: bundle, now: start.addingTimeInterval(4))
    XCTAssertEqual(store.timestampDate, start.addingTimeInterval(4))
    XCTAssertEqual(store.estimatedPlaybackPosition(at: start.addingTimeInterval(4)), 58)
    store.applyAXTrack(track, for: bundle, now: start.addingTimeInterval(12))
    XCTAssertFalse(store.hasRealTiming)
    XCTAssertFalse(store.hasUsableDuration)
    XCTAssertEqual(store.estimatedPlaybackPosition(), 0)
    var resumed = track
    resumed.elapsedTime = 63
    store.applyAXTrack(resumed, for: bundle, now: start.addingTimeInterval(13))
    XCTAssertTrue(store.hasRealTiming)
    XCTAssertEqual(store.elapsedTime, 63)
  }

  @MainActor
  func testAXTrackChangeClearsArtworkAndWaitsForFreshTimingDuringSilence() throws {
    let store = OlloMusicStore()
    let bundle = "com.soda.music"
    let start = Date(timeIntervalSince1970: 1000)
    let artwork = try XCTUnwrap(NSImage(size: CGSize(width: 16, height: 16), flipped: false) { rect in
      NSColor.red.setFill()
      rect.fill()
      return true
    }.tiffRepresentation)
    store.applySnapshot(OlloMusicSnapshot(bundleIdentifier: bundle, isPlaying: true))
    let old = OlloAXTrackMetadata(title: "旧歌", artist: "By2", elapsedTime: 207, duration: 209)
    XCTAssertTrue(store.applyAXTrack(old, for: bundle, now: start))
    store.applySnapshot(OlloMusicSnapshot(title: "旧歌", artist: "By2", bundleIdentifier: bundle, artworkData: artwork))
    let loadedArtwork = try XCTUnwrap(store.artworkImage)
    store.applySnapshot(OlloMusicSnapshot(title: "旧歌", artist: "By2", bundleIdentifier: bundle))
    XCTAssertFalse(store.applyAXTrack(old, for: bundle, now: start.addingTimeInterval(0.5)))
    XCTAssertFalse(store.applyAXTrack(
      OlloAXTrackMetadata(title: old.title, artist: old.artist), for: bundle, now: start.addingTimeInterval(0.8)
    ))
    XCTAssertTrue(store.artworkImage === loadedArtwork)

    let waitingForTiming = OlloAXTrackMetadata(title: "这叫爱", artist: "By2")
    XCTAssertTrue(store.applyAXTrack(waitingForTiming, for: bundle, now: start.addingTimeInterval(1)))
    XCTAssertEqual(store.title, "这叫爱")
    XCTAssertNil(store.artworkImage)
    XCTAssertFalse(store.hasRealTiming)
    XCTAssertEqual(store.duration, 0)

    let newTiming = OlloAXTrackMetadata(title: "这叫爱", artist: "By2", elapsedTime: 0, duration: 209)
    XCTAssertFalse(store.applyAXTrack(newTiming, for: bundle, now: start.addingTimeInterval(2)))
    XCTAssertTrue(store.hasRealTiming)
    XCTAssertEqual(store.elapsedTime, 0)
    XCTAssertEqual(store.duration, 209)
    XCTAssertFalse(store.applyAXTrack(old, for: "com.netease.163music", now: start))
    XCTAssertEqual(store.title, "这叫爱")
  }

  @MainActor
  func testAXTrackChangeImmediatelyUsesParsedTimingEvenWhenItMatchesThePreviousTrack() {
    let store = OlloMusicStore()
    let bundle = "com.soda.music"
    let start = Date(timeIntervalSince1970: 1000)
    store.applySnapshot(OlloMusicSnapshot(bundleIdentifier: bundle, isPlaying: true))
    store.applyAXTrack(
      OlloAXTrackMetadata(title: "旧歌", artist: "By2", elapsedTime: 58, duration: 209),
      for: bundle, now: start
    )
    let sampledAt = start.addingTimeInterval(1)
    XCTAssertTrue(store.applyAXTrack(
      OlloAXTrackMetadata(title: "这叫爱", artist: "By2", elapsedTime: 58, duration: 209, sampledAt: sampledAt),
      for: bundle, now: sampledAt.addingTimeInterval(0.3)
    ))
    XCTAssertEqual(store.elapsedTime, 58)
    XCTAssertEqual(store.duration, 209)
    XCTAssertEqual(store.timestampDate, sampledAt)
    XCTAssertTrue(store.hasRealTiming)
  }

  func testAXTrackExtractorJoinsArtistsLeftToRightAtFollowAnchor() {
    for follow in ["关注", "已关注"] {
      let nodes: [OlloAXTextNode] = [
        OlloAXTextNode(text: "先说谎的人", role: "AXStaticText", frame: CGRect(x: 320, y: 460, width: 180, height: 24)),
        OlloAXTextNode(text: "h3R3", role: "AXLink", frame: CGRect(x: 375, y: 492, width: 45, height: 18)),
        OlloAXTextNode(text: "张鑫", role: "AXStaticText", frame: CGRect(x: 320, y: 492, width: 36, height: 18)),
        OlloAXTextNode(text: "张鑫", role: "AXLink", frame: CGRect(x: 320, y: 492, width: 36, height: 18)),
        OlloAXTextNode(text: follow, role: "AXButton", frame: CGRect(x: 432, y: 491, width: 50, height: 20)),
        OlloAXTextNode(text: "侧栏", role: "AXStaticText", frame: CGRect(x: 140, y: 492, width: 40, height: 18)),
        OlloAXTextNode(text: "评论", role: "AXStaticText", frame: CGRect(x: 520, y: 492, width: 40, height: 18)),
      ]
      XCTAssertEqual(OlloMusicAXTrackReader.extractTrackMetadata(
        from: nodes, windowFrame: CGRect(x: 0, y: 0, width: 960, height: 680),
        bundleIdentifier: "com.soda.music"
      ), OlloAXTrackMetadata(title: "先说谎的人", artist: "张鑫, h3R3"))
    }
  }

  func testCatalogNormalizesChineseAndPrefersOriginalArtwork() async throws {
    let fixture = ArtworkFixture(tracks: [
      ("遺失的心跳", "蕭亞軒", "original"),
      ("遗失的心跳 (0.8x)", "萧亚轩", "slow"),
      ("遺失的心跳 (DJ版)", "蕭亞軒", "dj"),
      ("遗失的心跳 (伴奏)", "萧亚轩", "karaoke"),
      ("遗失的心跳 (Instrumental)", "萧亚轩", "instrumental"),
    ])
    let fetcher = OlloCatalogArtworkFetcher(load: { try await fixture.load($0) })
    let artwork = try await fetcher.fetchArtwork(title: "遗失的心跳", artist: "萧亚轩")
    XCTAssertNotNil(artwork)
    let urls = await fixture.urls
    XCTAssertEqual(urls.count, 2)
    let firstURL = try XCTUnwrap(urls.first)
    XCTAssertEqual(URLComponents(url: firstURL, resolvingAgainstBaseURL: false)?.queryItems?
      .first { $0.name == "country" }?.value, "TW")
    XCTAssertEqual(urls.last?.path, "/original/600x600.png")
  }

  func testCatalogStripsSubtitlesAndFallsBackToIndividualArtists() async throws {
    let title = "先说谎的人（苍白的话语刺痛着耳朵）"
    XCTAssertEqual(OlloCatalogArtworkFetcher.stripSubtitle(title), "先说谎的人")
    XCTAssertEqual(OlloCatalogArtworkFetcher.stripSubtitle("Song (Live)【现场】"), "Song")
    XCTAssertEqual(OlloCatalogArtworkFetcher.stripSubtitle("（完整标题）"), "（完整标题）")
    for separator in [", ", "、", "/", "&"] {
      let fixture = ArtworkFixture(
        tracks: [("先說謊的人", "h3R3 劉清雲", "original")],
        matchingQuery: "先说谎的人 h3R3", matchingCountry: "HK"
      )
      let fetcher = OlloCatalogArtworkFetcher(load: { try await fixture.load($0) })
      let artwork = try await fetcher.fetchArtwork(title: title, artist: "张鑫\(separator)h3R3")
      XCTAssertNotNil(artwork)
      let searches = await fixture.urls.filter { $0.path == "/search" }.map {
        URLComponents(url: $0, resolvingAgainstBaseURL: false)!.queryItems!
      }
      let terms = searches.map { $0.first { $0.name == "term" }!.value! }
      XCTAssertEqual(terms, Array(repeating: "\(title) 张鑫\(separator)h3R3", count: 4)
        + Array(repeating: "先说谎的人 张鑫\(separator)h3R3", count: 4)
        + Array(repeating: "先说谎的人 张鑫", count: 4)
        + Array(repeating: "先说谎的人 h3R3", count: 2))
      XCTAssertEqual(searches.prefix(4).map { $0.first { $0.name == "country" }!.value! },
        ["TW", "HK", "US", "CN"])
    }
  }

  func testCatalogTitleOnlyFallbackRequiresExactNormalizedBaseTitle() async throws {
    for candidate in ["先說謊的人", "先說謊的人們", "先說"] {
      let fixture = ArtworkFixture(
        tracks: [(candidate, "h3R3 劉清雲", "original")], matchingQuery: "先说谎的人"
      )
      let fetcher = OlloCatalogArtworkFetcher(load: { try await fixture.load($0) })
      // Title-only fallback only runs when artist is unknown, preventing wrong-artist covers.
      let artwork = try await fetcher.fetchArtwork(
        title: "先说谎的人（苍白的话语刺痛着耳朵）", artist: ""
      )
      XCTAssertEqual(artwork != nil, candidate == "先說謊的人")
    }
  }

  func testCatalogSplitsMixedCJKLatinArtistAndRejectsWrongSingerCover() async throws {
    // Mixed CJK+Latin "Eric周兴哲" must match iTunes "周興哲".
    let ericFixture = ArtworkFixture(
      tracks: [("無人知曉的我", "周興哲", "eric")],
      matchingQuery: "无人知晓的我 周兴哲",
      matchingCountry: "TW"
    )
    let ericFetcher = OlloCatalogArtworkFetcher(load: { try await ericFixture.load($0) })
    let ericArt = try await ericFetcher.fetchArtwork(title: "无人知晓的我", artist: "Eric周兴哲")
    XCTAssertNotNil(ericArt)

    // Known artist "7pixelz" must NOT fall back to an unrelated singer's cover of "了断".
    let wrongSingerFixture = ArtworkFixture(
      tracks: [("了斷", "完全不相关的歌手", "wrong")]
    )
    let strictFetcher = OlloCatalogArtworkFetcher(load: { try await wrongSingerFixture.load($0) })
    let mismatched = try await strictFetcher.fetchArtwork(
      title: "了断(情绪零落live合唱版)", artist: "7pixelz"
    )
    XCTAssertNil(mismatched)
  }

  private actor ArtworkFixture {
    let tracks: [(String, String, String)]
    let matchingQuery: String?
    let matchingCountry: String?
    var urls: [URL] = []

    init(tracks: [(String, String, String)], matchingQuery: String? = nil, matchingCountry: String? = nil) {
      self.tracks = tracks
      self.matchingQuery = matchingQuery
      self.matchingCountry = matchingCountry
    }

    func load(_ request: URLRequest) throws -> (Data, URLResponse) {
      let url = try XCTUnwrap(request.url)
      urls.append(url)
      let data: Data
      if url.path == "/search" {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let query = items.first { $0.name == "term" }?.value
        let country = items.first { $0.name == "country" }?.value
        let matches = (matchingQuery == nil || matchingQuery == query)
          && (matchingCountry == nil || matchingCountry == country)
        let results = matches ? tracks.map { title, artist, image in
          ["trackName": title, "artistName": artist,
           "artworkUrl100": "https://example.com/\(image)/100x100.png"]
        } : []
        data = try JSONSerialization.data(withJSONObject: ["results": results])
      } else {
        data = try XCTUnwrap(Data(base64Encoded:
          "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aX1sAAAAASUVORK5CYII="
        ))
      }
      return (data, try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
    }
  }

  func testCatalogCachesUnmatchedResultsForOnlySixtySeconds() async throws {
    let clock = CatalogClock()
    let fixture = CatalogFixture(searchResult: .unmatched)
    let fetcher = OlloCatalogArtworkFetcher(
      load: { try await fixture.load($0) },
      uptime: { clock.now }
    )

    let miss = try await fetcher.fetchArtwork(title: "Track", artist: "Artist")
    XCTAssertNil(miss)
    let initialRequests = await fixture.requests()
    // One search per storefront. With a known artist there is no title-only retry.
    XCTAssertEqual(initialRequests, 4)
    await fixture.setSearchResult(.match)
    clock.advance(by: 59)
    let cachedMiss = try await fetcher.fetchArtwork(title: "Track", artist: "Artist")
    XCTAssertNil(cachedMiss)
    let cachedMissRequests = await fixture.requests()
    XCTAssertEqual(cachedMissRequests, initialRequests)

    clock.advance(by: 1)
    let hit = try await fetcher.fetchArtwork(title: "Track", artist: "Artist")
    XCTAssertNotNil(hit)
    let hitRequests = await fixture.requests()
    XCTAssertEqual(hitRequests, initialRequests + 2)
    let cachedHit = try await fetcher.fetchArtwork(title: "Track", artist: "Artist")
    XCTAssertEqual(cachedHit, hit)
    let cachedHitRequests = await fixture.requests()
    XCTAssertEqual(cachedHitRequests, hitRequests)
  }

  func testCatalogRetriesAfterSearchAndImageFailures() async throws {
    for failure in [CatalogFixture.SearchResult.timeout, .httpError, .invalidJSON, .imageError] {
      let fixture = CatalogFixture(searchResult: failure)
      let fetcher = OlloCatalogArtworkFetcher(load: { try await fixture.load($0) })
      do {
        _ = try await fetcher.fetchArtwork(title: "Track", artist: "Artist")
        XCTFail("Expected a retryable catalog error for \(failure)")
      } catch {
        await fixture.setSearchResult(.match)
        let hit = try await fetcher.fetchArtwork(title: "Track", artist: "Artist")
        XCTAssertNotNil(hit)
      }
    }
  }

  private final class CatalogClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time: TimeInterval = 100

    var now: TimeInterval { lock.withLock { time } }

    func advance(by interval: TimeInterval) {
      lock.withLock { time += interval }
    }
  }

  private actor CatalogFixture {
    enum SearchResult {
      case unmatched, match, timeout, httpError, invalidJSON, imageError
    }

    private var searchResult: SearchResult
    private var requestCount = 0

    init(searchResult: SearchResult) {
      self.searchResult = searchResult
    }

    func setSearchResult(_ result: SearchResult) { searchResult = result }
    func requests() -> Int { requestCount }

    func load(_ request: URLRequest) throws -> (Data, URLResponse) {
      requestCount += 1
      let url = try XCTUnwrap(request.url)
      let status: Int
      let data: Data
      if url.path == "/search" {
        switch searchResult {
        case .timeout: throw URLError(.timedOut)
        case .httpError:
          status = 503
          data = Data()
        case .invalidJSON:
          status = 200
          data = Data()
        case .unmatched, .match, .imageError:
          status = 200
          let title = searchResult == .unmatched ? "Unrelated" : "Track"
          data = Data("""
            {"results":[{"trackName":"\(title)","artistName":"Artist","artworkUrl100":"https://example.com/100x100.jpg"}]}
            """.utf8)
        }
      } else {
        XCTAssertEqual(url.path, "/600x600.jpg")
        status = searchResult == .imageError ? 502 : 200
        data = try XCTUnwrap(Data(base64Encoded:
          "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aX1sAAAAASUVORK5CYII="
        ))
      }
      let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
      return (data, response)
    }
  }

  @MainActor
  func testThirdPartyPlaybackCommandsPreferMediaRemote() async {
    var commands: [OlloMediaRemoteCommand] = []
    let fallback = expectation(description: "AX fallback")
    fallback.isInverted = true
    let store = OlloMusicStore(
      sendMediaRemoteCommand: {
        commands.append($0)
        return true
      },
      pressAXPlaybackAction: { _, _ in
        fallback.fulfill()
        return true
      }
    )
    store.applySnapshot(OlloMusicSnapshot(bundleIdentifier: "com.soda.music", isPlaying: true))
    store.nextTrack()
    store.previousTrack()
    store.togglePlayPause()
    XCTAssertFalse(store.isPlaying)
    store.togglePlayPause()
    XCTAssertTrue(store.isPlaying)
    XCTAssertEqual(commands, [.nextTrack, .previousTrack, .togglePlayPause, .togglePlayPause])
    XCTAssertEqual(commands.map(\.rawValue), [4, 5, 2, 2])
    await fulfillment(of: [fallback], timeout: 0.15)
  }

  @MainActor
  func testThirdPartySeekSendsClampedPositionToMediaRemote() {
    var seeks: [TimeInterval] = []
    let store = OlloMusicStore(setMediaRemoteElapsedTime: { seeks.append($0) })
    store.applySnapshot(OlloMusicSnapshot(bundleIdentifier: "com.example.ollo.music-test"))
    store.seek(to: 37)
    XCTAssertTrue(seeks.isEmpty)
    store.applyAXTrack(
      OlloAXTrackMetadata(title: "Track", artist: "Artist", elapsedTime: 15, duration: 209),
      for: "com.example.ollo.music-test"
    )

    store.seek(to: 37)
    store.seek(to: 250)
    XCTAssertEqual(seeks, [37, 209])
    XCTAssertEqual(store.elapsedTime, 209)
  }

  @MainActor
  func testThirdPartyPlaybackCommandsFallBackToAXWhenMediaRemoteRejectsThem() async {
    let next = expectation(description: "AX next")
    let previous = expectation(description: "AX previous")
    let pause = expectation(description: "AX pause")
    var commands: [OlloMediaRemoteCommand] = []
    let bundle = "com.soda.music"
    let store = OlloMusicStore(
      sendMediaRemoteCommand: {
        commands.append($0)
        return false
      },
      pressAXPlaybackAction: { action, target in
        XCTAssertEqual(target, bundle)
        switch action {
        case .next: next.fulfill()
        case .previous: previous.fulfill()
        case .pause: pause.fulfill()
        case .play: XCTFail("Expected AX pause for a playing track")
        }
        return true
      }
    )
    store.applySnapshot(OlloMusicSnapshot(bundleIdentifier: bundle, isPlaying: true))
    store.nextTrack()
    store.previousTrack()
    store.togglePlayPause()
    XCTAssertEqual(commands, [.nextTrack, .previousTrack, .togglePlayPause])
    await fulfillment(of: [next, previous, pause], timeout: 1)
  }

  func testAXPlaybackActionsMatchSpecificControls() {
    XCTAssertTrue(OlloMusicAXTrackReader.PlaybackAction.next.matches(" 下一首 "))
    XCTAssertTrue(OlloMusicAXTrackReader.PlaybackAction.previous.matches("Previous Track"))
    XCTAssertFalse(OlloMusicAXTrackReader.PlaybackAction.play.matches("播放列表"))
    XCTAssertFalse(OlloMusicAXTrackReader.PlaybackAction.next.matches("Play Next"))
  }

  @MainActor
  func testMusicStoreDoesNotFabricateElapsedTimeWithoutRealTiming() {
    let store = OlloMusicStore()
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    store.applySnapshot(
      OlloMusicSnapshot(
        title: "汽水音乐",
        artist: "",
        album: "",
        bundleIdentifier: "com.soda.music",
        isPlaying: true,
        artworkData: nil
      )
    )
    XCTAssertFalse(store.hasRealTiming)
    XCTAssertEqual(store.estimatedPlaybackPosition(at: start.addingTimeInterval(45)), 0)
  }

  func testKnownMusicAppFilterOnlyAllowsDedicatedMusicPlayers() {
    XCTAssertTrue(OlloKnownMusicApps.isMusicApp(bundleIdentifier: "com.soda.music"))
    XCTAssertTrue(OlloKnownMusicApps.isMusicApp(bundleIdentifier: "com.soda.music.helper"))
    XCTAssertTrue(OlloKnownMusicApps.isMusicApp(bundleIdentifier: "com.apple.Music"))
    XCTAssertTrue(OlloKnownMusicApps.isMusicApp(bundleIdentifier: "com.spotify.client"))
    XCTAssertFalse(OlloKnownMusicApps.isMusicApp(bundleIdentifier: "com.bytedance.douyin.desktop"))
    XCTAssertFalse(OlloKnownMusicApps.isMusicApp(bundleIdentifier: "com.apple.Safari"))
    XCTAssertFalse(OlloKnownMusicApps.isMusicApp(bundleIdentifier: "com.google.Chrome"))
  }

  func testPlayerNotificationsUseTheCorrectDurationAndPlaybackState() throws {
    for player in [OlloScriptPlayer.appleMusic, .spotify] {
      let apple = player == .appleMusic
      var info: [String: Any] = [
        "Player State": "Playing", "Name": "序曲", "Artist": "甲", "Album": "现场",
        "Total Time": 42_500, "Duration": 182_500,
      ]
      let playing = try XCTUnwrap(player.notificationSnapshot(info))
      XCTAssertEqual(playing.bundleIdentifier, apple ? "com.apple.Music" : "com.spotify.client")
      XCTAssertEqual(playing.title, "序曲")
      XCTAssertEqual(playing.artist, "甲")
      XCTAssertEqual(playing.album, "现场")
      XCTAssertEqual(playing.duration, apple ? 42.5 : 182.5)
      XCTAssertTrue(playing.hasTimingInfo)
      XCTAssertTrue(playing.isPlaying)
      XCTAssertEqual(playing.playbackRate, 1)

      info["Player State"] = "Paused"
      info["Duration"] = 182.5
      let paused = try XCTUnwrap(player.notificationSnapshot(info))
      XCTAssertFalse(paused.isPlaying)
      XCTAssertEqual(paused.playbackRate, 0)
      XCTAssertEqual(paused.duration, playing.duration)
      info["Player State"] = "Stopped"
      XCTAssertNil(player.notificationSnapshot(info))
      XCTAssertNil(player.notificationSnapshot([:]))
    }
  }

  func testScriptArtworkReusesOnlyMatchingCovers() throws {
    let track = OlloScriptMusicSource.Track(title: "序曲", artist: "甲", album: "现场")
    let bytes = Data([1, 2, 3])
    let embedded = OlloScriptMusicSource.Artwork(track: track, data: bytes, origin: .embedded)
    XCTAssertTrue(embedded.isStaleEmbeddedData(bytes, for: "精选"))
    XCTAssertFalse(embedded.isStaleEmbeddedData(bytes, for: "现场"))
    XCTAssertFalse(embedded.isStaleEmbeddedData(Data([4, 5]), for: "精选"))

    let url = try XCTUnwrap(URL(string: "https://example.com/album.jpg"))
    let cover = OlloScriptMusicSource.Artwork(track: track, data: bytes, origin: .spotify(url))
    XCTAssertEqual(cover.data(for: url), bytes)
    XCTAssertNil(cover.data(for: url.appendingPathComponent("other")))
    XCTAssertNil(embedded.data(for: url))
  }

  func testSpectrumTargetsPreferAllHelpersOfOnePlayerAndFilterBluetoothSpotify() {
    let soda = "com.soda.music"
    let spotify = "com.spotify.client"
    let apps = [
      OlloActiveAudioApp(processObjectID: 1, mainAppBundleID: soda, mainAppURL: nil),
      OlloActiveAudioApp(processObjectID: 2, mainAppBundleID: spotify, mainAppURL: nil),
      OlloActiveAudioApp(processObjectID: 3, mainAppBundleID: soda, mainAppURL: nil),
    ]
    let targets = OlloAudioSpectrumMonitor.activeTargets(in:preferred:bluetooth:)
    XCTAssertEqual(targets(apps, soda, false), [1, 3])
    XCTAssertEqual(targets(apps, spotify, false), [2])
    XCTAssertEqual(targets(apps, "com.apple.Music", false), [1, 2, 3])
    XCTAssertEqual(targets(apps, nil, false), [1, 2, 3])
    XCTAssertEqual(targets(apps, spotify, true), [1, 3])
    XCTAssertTrue(targets([apps[1]], spotify, true).isEmpty)
    XCTAssertTrue(targets([], nil, false).isEmpty)
  }

  @MainActor
  func testPluggableMusicSourceRoutesCommandsAndPriority() {
    let store = OlloMusicStore()
    let low = MockMusicSource(id: "low", priority: 40, bundleID: "com.example.player")
    let high = MockMusicSource(id: "high", priority: 100, bundleID: "com.example.player")
    store.registerSource(low)
    store.registerSource(high)

    high.onSnapshot?(
      OlloMusicSnapshot(
        title: "Song X",
        artist: "Artist X",
        bundleIdentifier: "com.example.player",
        isPlaying: true,
        duration: 200,
        elapsedTime: 20,
        playbackRate: 1,
        hasTimingInfo: true
      ),
      nil
    )
    XCTAssertEqual(store.title, "Song X")
    XCTAssertTrue(store.isPlaying)

    store.nextTrack()
    store.previousTrack()
    store.seek(to: 80)
    store.togglePlayPause()

    XCTAssertEqual(high.nextCount, 1)
    XCTAssertEqual(high.previousCount, 1)
    XCTAssertEqual(high.lastSeekSeconds, 80)
    XCTAssertEqual(high.toggleCount, 1)
    XCTAssertEqual(low.nextCount, 0)

    high.onClear?("com.example.player")
    XCTAssertEqual(store.title, "")
    XCTAssertFalse(store.isPlaying)
  }
}

@MainActor
private final class MockMusicSource: OlloMusicSource {
  let id: String
  let priority: Int
  let bundleID: String
  var onSnapshot: ((OlloMusicSnapshot, URL?) -> Void)?
  var onArtworkData: ((String, String, Data) -> Void)?
  var onTimingUpdate: ((String, Bool, TimeInterval, TimeInterval) -> Void)?
  var onClear: ((String) -> Void)?

  var toggleCount = 0
  var nextCount = 0
  var previousCount = 0
  var lastSeekSeconds: TimeInterval?

  init(id: String, priority: Int, bundleID: String) {
    self.id = id
    self.priority = priority
    self.bundleID = bundleID
  }

  func start() {}
  func stop() {}
  func handles(bundleIdentifier: String?) -> Bool { bundleIdentifier == bundleID }
  func togglePlayPause() -> Bool { toggleCount += 1; return true }
  func nextTrack() -> Bool { nextCount += 1; return true }
  func previousTrack() -> Bool { previousCount += 1; return true }
  func seek(to seconds: TimeInterval, duration: TimeInterval) -> Bool {
    lastSeekSeconds = seconds
    return true
  }
  func refreshTiming() {}
}
