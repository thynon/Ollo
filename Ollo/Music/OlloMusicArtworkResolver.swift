import AppKit
import ApplicationServices
import Foundation
import ImageIO

struct OlloAXTrackMetadata: Equatable {
  let title: String
  let artist: String
  var elapsedTime: TimeInterval? = nil
  var duration: TimeInterval? = nil
  var sampledAt: Date? = nil
  var artworkURL: URL? = nil
}

struct OlloAXTextNode: Equatable {
  let text: String
  let role: String
  let frame: CGRect?
  var parentIndex: Int? = nil
  var sampledAt: Date? = nil
}

struct OlloAXSliderNode: Equatable {
  let value: Double
  let minValue: Double
  let maxValue: Double
  let title: String
  let description: String
  let frame: CGRect?
  var valueDescription: String? = nil
  var sampledAt: Date? = nil
}

struct OlloAXPlaybackTiming: Equatable {
  let elapsedTime: TimeInterval
  let duration: TimeInterval
  var sampledAt: Date? = nil
}

/// Reads the currently playing track's title, artist, and playback timing from third-party players
/// (e.g. Qishui Music, NetEase Cloud Music, QQ Music) using macOS Accessibility APIs when
/// Accessibility permission is granted.
enum OlloMusicAXTrackReader {
  private static let activationLock = NSLock()
  private static var activatedProcesses: [pid_t: Date] = [:]

  private static let ignoredExactTexts: Set<String> = [
    "汽水音乐", "推荐", "听歌模式", "我的音乐", "我喜欢的音乐", "抖音收藏的音乐",
    "历史播放", "创建的歌单", "极高音质", "标准音质", "无损音质", "空间音频",
    "词", "关注", "已关注", "歌手、歌曲或专辑名", "网易云音乐", "QQ音乐",
    "酷狗音乐", "酷我音乐", "发现音乐", "播客", "社区", "本地与下载",
    "最近播放", "播放", "暂停", "上一首", "下一首", "喜欢", "收藏",
    "下载", "分享", "评论", "播放列表", "倍速", "音效", "沉浸模式",
  ]

  static func readTrackMetadata(
    bundleIdentifier: String,
    forceRefresh: Bool = false
  ) -> OlloAXTrackMetadata? {
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first,
      let axApp = applicationElement(for: app, forceRefresh: forceRefresh)
    else { return nil }
    let windows = candidateWindows(of: axApp)
    let isQishui = bundleIdentifier == "com.soda.music"
    let isAppActive = app.isActive
    var track: OlloAXTrackMetadata?
    var sawFollowAnchor = false
    var alignedTrack: OlloAXTrackMetadata?
    var titledTrack: OlloAXTrackMetadata?

    for window in windows {
      let title = copyStringAttribute(window.element, kAXTitleAttribute)
      let snapshot = collectNodes(root: window.element, windowFrame: window.frame)
      let timing = extractPlaybackTiming(
        from: snapshot.textNodes, sliders: snapshot.sliders.map(\.node), windowFrame: window.frame
      )
      let coverURL = bestCoverImageURL(in: snapshot.images, windowFrame: window.frame)
      let identity = extractWindowIdentity(
        in: snapshot.textNodes, windowFrame: window.frame, isQishui: isQishui
      )
      if titledTrack == nil, let parsed = title.flatMap(parseTrackFromWindowTitle) {
        titledTrack = withTiming(parsed, timing, artworkURL: coverURL)
      }
      if identity.hasFollowAnchor {
        sawFollowAnchor = true
        if let anchored = identity.track {
          // When an Electron player is occluded in the background, Chromium can freeze its feed DOM
          // while BrowserWindow.setTitle still updates; prefer the fresh window title if it differs.
          if !isAppActive, let titled = titledTrack,
            titled.title != anchored.title || titled.artist != anchored.artist
          {
            track = titled
          } else {
            track = withTiming(anchored, timing, artworkURL: coverURL)
          }
          break
        }
        continue
      }
      if alignedTrack == nil, let aligned = identity.track {
        alignedTrack = withTiming(aligned, timing, artworkURL: coverURL)
      }
    }

    if track == nil, !sawFollowAnchor {
      track = titledTrack ?? alignedTrack
    }
    return track
  }

  private static func withTiming(
    _ track: OlloAXTrackMetadata,
    _ timing: OlloAXPlaybackTiming?,
    artworkURL: URL? = nil
  ) -> OlloAXTrackMetadata {
    OlloAXTrackMetadata(
      title: track.title,
      artist: track.artist,
      elapsedTime: timing?.elapsedTime,
      duration: timing?.duration,
      sampledAt: timing?.sampledAt,
      artworkURL: artworkURL ?? track.artworkURL
    )
  }

  enum PlaybackAction {
    case play, pause, next, previous

    func matches(_ label: String) -> Bool {
      let labels: [String]
      switch self {
      case .play: labels = ["play", "播放", "继续播放"]
      case .pause: labels = ["pause", "暂停", "暂停播放"]
      case .next: labels = ["next", "next track", "next song", "next track button", "下一首", "下一曲"]
      case .previous:
        labels = ["previous", "previous track", "previous song", "previous track button", "上一首", "上一曲"]
      }
      return labels.contains(label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }
  }

  @discardableResult
  static func pressPlaybackAction(_ action: PlaybackAction, bundleIdentifier: String) -> Bool {
    guard let axApp = applicationElement(bundleIdentifier: bundleIdentifier) else { return false }
    let menuBar = copyElementAttribute(axApp, kAXMenuBarAttribute)
    for root in candidateWindows(of: axApp).map(\.element) + [menuBar].compactMap({ $0 }) {
      let frame = copyFrame(of: root)
      let snapshot = collectNodes(root: root, windowFrame: frame, controlsOnly: true)
      for button in snapshot.buttons {
        guard [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute].contains(where: {
          copyStringAttribute(button, $0).map(action.matches) == true
        }) else { continue }
        let result = AXUIElementPerformAction(button, kAXPressAction as CFString)
        if result == .success { return true }
        if result == .cannotComplete { return false }
      }
    }
    return false
  }

  @discardableResult
  static func seekViaAccessibility(
    bundleIdentifier: String,
    to seconds: TimeInterval,
    duration: TimeInterval
  ) -> Bool {
    guard seconds.isFinite, duration.isFinite, duration > 0,
      let axApp = applicationElement(bundleIdentifier: bundleIdentifier)
    else { return false }
    let ratio = min(max(seconds / duration, 0), 1)
    for window in candidateWindows(of: axApp) {
      let sliders = collectNodes(root: window.element, windowFrame: window.frame, controlsOnly: true).sliders
      guard let match = bestPlaybackSlider(in: sliders, windowFrame: window.frame, duration: duration)
      else { continue }
      let target = match.node.minValue + ratio * (match.node.maxValue - match.node.minValue)
      let result = AXUIElementSetAttributeValue(
        match.element, kAXValueAttribute as CFString, NSNumber(value: target)
      )
      if result == .success { return true }
      if result == .cannotComplete { return false }
    }
    return false
  }

  private static func applicationElement(bundleIdentifier: String) -> AXUIElement? {
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first
    else { return nil }
    return applicationElement(for: app)
  }

  private static func applicationElement(
    for app: NSRunningApplication,
    forceRefresh: Bool = false
  ) -> AXUIElement? {
    guard AXIsProcessTrusted() else { return nil }
    let element = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(element, 0.5)
    // Electron uses both attributes to expose and maintain its web AX tree.
    activationLock.lock()
    defer { activationLock.unlock() }
    let pid = app.processIdentifier
    let launchedAt = app.launchDate ?? .distantPast
    if forceRefresh || activatedProcesses[pid] != launchedAt {
      let enhanced = AXUIElementSetAttributeValue(element, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
      let manual = AXUIElementSetAttributeValue(element, "AXManualAccessibility" as CFString, kCFBooleanTrue)
      if enhanced != .cannotComplete, manual != .cannotComplete {
        activatedProcesses[pid] = launchedAt
      }
    }
    return element
  }

  static func parseTrackFromWindowTitle(_ rawTitle: String) -> OlloAXTrackMetadata? {
    let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !ignoredExactTexts.contains(trimmed) else { return nil }

    for separator in [" - ", " – ", " — "] {
      let parts = trimmed.components(separatedBy: separator)
      if parts.count >= 2 {
        let title = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        if isPlausibleTrackText(title) && isPlausibleTrackText(artist) {
          return OlloAXTrackMetadata(title: title, artist: artist)
        }
      }
    }
    return nil
  }

  static func extractTrackMetadata(
    from nodes: [OlloAXTextNode],
    sliders: [OlloAXSliderNode] = [],
    windowFrame: CGRect?,
    bundleIdentifier: String
  ) -> OlloAXTrackMetadata? {
    let identity = extractWindowIdentity(
      in: nodes, windowFrame: windowFrame, isQishui: bundleIdentifier == "com.soda.music"
    )
    return identity.track.map {
      withTiming($0, extractPlaybackTiming(from: nodes, sliders: sliders, windowFrame: windowFrame))
    }
  }

  private static func extractWindowIdentity(
    in nodes: [OlloAXTextNode], windowFrame: CGRect?, isQishui: Bool
  ) -> (track: OlloAXTrackMetadata?, hasFollowAnchor: Bool) {
    if isQishui {
      let anchors = visibleFollowIndices(in: nodes, windowFrame: windowFrame)
      if !anchors.isEmpty {
        return (trackAtFollowAnchor(anchors, in: nodes, windowFrame: windowFrame), true)
      }
    }
    return (lowerCenterTrack(in: nodes, windowFrame: windowFrame), false)
  }

  private static func trackAtFollowAnchor(
    _ indices: [Int], in nodes: [OlloAXTextNode], windowFrame: CGRect?
  ) -> OlloAXTrackMetadata? {
    guard !indices.isEmpty, let windowFrame else { return nil }
    let labels = visibleTrackLabels(in: nodes, windowFrame: windowFrame)
    for index in indices {
      guard let anchor = nodes[index].frame else { continue }
      let artists = labels.filter {
        abs($0.frame.midY - anchor.midY) <= 12 && $0.frame.minX < anchor.minX
          && (-12...320).contains(anchor.minX - $0.frame.maxX)
          && $0.text.rangeOfCharacter(from: .alphanumerics) != nil
      }.sorted { $0.frame.minX < $1.frame.minX }
      let titles = labels.filter { title in
        artists.contains { artist in
          title.text != artist.text && title.frame.midY < artist.frame.midY
            && abs(title.frame.minX - artist.frame.minX) <= 32
            && (-6...54).contains(artist.frame.minY - title.frame.maxY)
        }
      }
      if let title = titles.max(by: { $0.frame.midY < $1.frame.midY }) {
        var seen = Set<String>()
        let names = artists.filter { $0.frame.minX >= title.frame.minX - 32 }
          .map(\.text).filter { seen.insert($0).inserted }
        return OlloAXTrackMetadata(title: title.text, artist: names.joined(separator: ", "))
      }
    }
    return nil
  }

  private static func lowerCenterTrack(
    in nodes: [OlloAXTextNode], windowFrame: CGRect?
  ) -> OlloAXTrackMetadata? {
    guard let windowFrame, windowFrame.height > 200 else { return nil }
    let labels = visibleTrackLabels(in: nodes, windowFrame: windowFrame).filter {
      let x = ($0.frame.minX - windowFrame.minX) / windowFrame.width
      let y = ($0.frame.minY - windowFrame.minY) / windowFrame.height
      return (0.16...0.58).contains(x) && (0.45...0.90).contains(y)
    }
    let pairs = labels.flatMap { title in
      labels.compactMap { artist -> OlloAXTrackMetadata? in
        guard title.text != artist.text,
          abs(title.frame.minX - artist.frame.minX) <= 16,
          (12...44).contains(artist.frame.midY - title.frame.midY),
          (-6...24).contains(artist.frame.minY - title.frame.maxY)
        else { return nil }
        return OlloAXTrackMetadata(title: title.text, artist: artist.text)
      }
    }
    let unique = pairs.first
    return pairs.allSatisfy { $0 == unique } ? unique : nil
  }

  private static func visibleTrackLabels(
    in nodes: [OlloAXTextNode], windowFrame: CGRect
  ) -> [(text: String, frame: CGRect)] {
    nodes.compactMap { node in
      guard ["AXStaticText", "AXLink", "AXHeading"].contains(node.role),
        let frame = node.frame, isVisible(frame, in: windowFrame), isPlausibleTrackText(node.text)
      else { return nil }
      return (node.text, frame)
    }
  }

  /// Extracts `(elapsedTime, duration)` from combined timestamps (`"02:55 / 03:28"`),
  /// paired separate timestamps (`"02:55"` ... `"03:28"` or `"-00:33"`), or playback `AXSlider`s.
  static func extractPlaybackTiming(
    from nodes: [OlloAXTextNode],
    sliders: [OlloAXSliderNode] = [],
    windowFrame: CGRect?
  ) -> OlloAXPlaybackTiming? {
    let visibleNodes = nodes.filter { node in
      guard let frame = node.frame, let windowFrame else { return true }
      return isVisible(frame, in: windowFrame)
    }
    let playbackSliders = sliders.filter { isLikelyPlaybackSlider($0, windowFrame: windowFrame) }
    let sliderFrames = playbackSliders.compactMap(\.frame)
    var matches: [(timing: OlloAXPlaybackTiming, frame: CGRect?, confidence: Int)] = []

    for node in visibleNodes {
      if var timing = parseCombinedTimestamp(node.text) {
        timing.sampledAt = node.sampledAt
        matches.append((timing, node.frame, 2))
      }
    }
    for slider in playbackSliders {
      if var timing = slider.valueDescription.flatMap(parseCombinedTimestamp) {
        timing.sampledAt = slider.sampledAt
        matches.append((timing, slider.frame, 3))
      }
    }

    let siblings = Dictionary(grouping: visibleNodes.filter { $0.parentIndex != nil }, by: \.parentIndex)
    for group in siblings.values {
      for (left, right) in zip(group, group.dropFirst()) where
        left.text.hasSuffix("/") || left.text.hasSuffix("／")
          || right.text.hasPrefix("/") || right.text.hasPrefix("／")
      {
        if var timing = parseCombinedTimestamp(left.text + right.text) {
          timing.sampledAt = left.sampledAt ?? right.sampledAt
          let frame = left.frame.flatMap { leftFrame in right.frame.map(leftFrame.union) }
          matches.append((timing, frame ?? left.frame ?? right.frame, 2))
        }
      }
      for index in group.indices.dropFirst().dropLast() {
        let separator = group[index]
        guard separator.text == "/" || separator.text == "／" else { continue }
        let left = group[index - 1]
        let right = group[index + 1]
        if let timing = pairedTiming(left, right) {
          matches.append((timing, separator.frame ?? left.frame ?? right.frame, 2))
        }
      }
    }

    // Players can also place independent labels at the two ends of the slider.
    let timeLabels = visibleNodes.filter { node in
      guard let frame = node.frame, parseSingleTimestamp(timestampWithoutSlash(node.text)) != nil else {
        return false
      }
      return windowFrame.map { frame.midY >= $0.minY + $0.height * 0.4 } ?? true
    }.sorted { $0.frame!.minX < $1.frame!.minX }
    for (index, left) in timeLabels.enumerated() {
      guard let leftFrame = left.frame else { continue }
      for right in timeLabels.dropFirst(index + 1) {
        guard let rightFrame = right.frame, rightFrame.minX >= leftFrame.maxX,
          abs(leftFrame.midY - rightFrame.midY) <= 22,
          let timing = pairedTiming(left, right)
        else { continue }
        matches.append((timing, leftFrame.union(rightFrame), 1))
      }
    }

    func rank(_ frame: CGRect?, confidence: Int) -> (Int, Int, CGFloat) {
      guard let frame else { return (0, confidence, 0) }
      let nearSlider = sliderFrames.contains {
        abs($0.midY - frame.midY) <= 40 && $0.maxX >= frame.minX - 80
          && $0.minX <= frame.maxX + 80
      }
      let inBottomBar = windowFrame.map { frame.midY >= $0.minY + $0.height * 0.82 } ?? false
      return (nearSlider ? 2 : (inBottomBar ? 1 : 0), confidence, frame.midY)
    }

    if let match = matches.max(by: {
      rank($0.frame, confidence: $0.confidence) < rank($1.frame, confidence: $1.confidence)
    }) {
      return match.timing
    }

    // Standard AXSlider bounds have no unit. Recognize seconds-shaped progress values
    // while excluding normalized ranges and explicit percentage values.
    return playbackSliders.compactMap { slider -> (OlloAXPlaybackTiming, CGFloat)? in
      let span = slider.maxValue - slider.minValue
      let label = [slider.title, slider.description, slider.valueDescription ?? ""]
        .joined(separator: " ").lowercased()
      let percent = label.contains("%") || label.contains("percent") || label.contains("百分")
      let explicitSeconds = label.contains("second") || label.contains("秒")
      let playbackLabel = label.contains("playback") || label.contains("progress")
        || label.contains("seek") || label.contains("进度")
      guard !percent, explicitSeconds || (playbackLabel && span > 10 && span != 100),
        span > 0, span <= 24 * 3600, slider.value >= slider.minValue, slider.value <= slider.maxValue
      else { return nil }
      return (OlloAXPlaybackTiming(
        elapsedTime: slider.value - slider.minValue, duration: span, sampledAt: slider.sampledAt
      ), slider.frame?.width ?? 0)
    }.max { $0.1 < $1.1 }?.0
  }

  private static func pairedTiming(
    _ left: OlloAXTextNode, _ right: OlloAXTextNode
  ) -> OlloAXPlaybackTiming? {
    guard let elapsed = parseSingleTimestamp(timestampWithoutSlash(left.text)), !elapsed.isNegative,
      let total = parseSingleTimestamp(timestampWithoutSlash(right.text))
    else { return nil }
    let duration = total.isNegative ? elapsed.seconds + total.seconds : total.seconds
    guard duration > 0, duration <= 24 * 3600, elapsed.seconds <= duration else { return nil }
    return OlloAXPlaybackTiming(
      elapsedTime: elapsed.seconds, duration: duration, sampledAt: left.sampledAt ?? right.sampledAt
    )
  }

  private static func timestampWithoutSlash(_ text: String) -> String {
    text.trimmingCharacters(in: CharacterSet(charactersIn: "/／"))
  }

  static func parseCombinedTimestamp(_ raw: String) -> OlloAXPlaybackTiming? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let parts = trimmed.split(maxSplits: 1, omittingEmptySubsequences: false) {
      $0 == "/" || $0 == "／"
    }
    guard parts.count == 2 else { return nil }
    guard
      let lhs = parseSingleTimestamp(String(parts[0])),
      let rhs = parseSingleTimestamp(String(parts[1])),
      !lhs.isNegative,
      !rhs.isNegative,
      rhs.seconds > 0,
      rhs.seconds <= 24 * 3600,
      lhs.seconds <= rhs.seconds
    else {
      return nil
    }
    return OlloAXPlaybackTiming(
      elapsedTime: min(lhs.seconds, rhs.seconds),
      duration: rhs.seconds
    )
  }

  static func parseSingleTimestamp(_ raw: String) -> (seconds: TimeInterval, isNegative: Bool)? {
    var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.count <= 12 else { return nil }
    var isNegative = false
    if trimmed.hasPrefix("-") || trimmed.hasPrefix("−") {
      isNegative = true
      trimmed.removeFirst()
    }
    let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 2 || parts.count == 3 else { return nil }
    var numbers: [Int] = []
    for (idx, part) in parts.enumerated() {
      guard !part.isEmpty, part.allSatisfy(\.isNumber) else { return nil }
      if idx > 0 && part.count != 2 { return nil }
      guard let value = Int(part) else { return nil }
      numbers.append(value)
    }
    let totalSeconds: Int
    if numbers.count == 2 {
      guard numbers[1] < 60 else { return nil }
      totalSeconds = numbers[0] * 60 + numbers[1]
    } else {
      guard numbers[1] < 60, numbers[2] < 60 else { return nil }
      totalSeconds = numbers[0] * 3600 + numbers[1] * 60 + numbers[2]
    }
    return (TimeInterval(totalSeconds), isNegative)
  }

  // MARK: - Private Helpers

  private static func visibleFollowIndices(in nodes: [OlloAXTextNode], windowFrame: CGRect?) -> [Int] {
    guard let windowFrame else { return [] }
    let targetY = windowFrame.minY + windowFrame.height * 0.72
    return nodes.indices.filter {
      guard nodes[$0].text == "关注" || nodes[$0].text == "已关注", let frame = nodes[$0].frame else {
        return false
      }
      return isVisible(frame, in: windowFrame)
    }.sorted {
      abs(nodes[$0].frame!.midY - targetY) < abs(nodes[$1].frame!.midY - targetY)
    }
  }

  private static func isVisible(_ frame: CGRect, in windowFrame: CGRect) -> Bool {
    windowFrame.contains(CGPoint(x: frame.midX, y: frame.midY))
  }

  private static func isLikelyPlaybackSlider(
    _ slider: OlloAXSliderNode,
    windowFrame: CGRect?
  ) -> Bool {
    let label = (slider.title + " " + slider.description).lowercased()
    if label.contains("volume") || label.contains("音量") {
      return false
    }
    if let f = slider.frame {
      if let windowFrame, !f.intersects(windowFrame.insetBy(dx: -6, dy: -6)) { return false }
      // Playback progress bars are horizontal and wider than volume controls.
      if f.width < 80 || f.height > f.width { return false }
    }
    return true
  }

  private static func bestPlaybackSlider(
    in sliders: [(element: AXUIElement, node: OlloAXSliderNode)],
    windowFrame: CGRect?,
    duration: TimeInterval
  ) -> (element: AXUIElement, node: OlloAXSliderNode)? {
    let candidates = sliders.filter { isLikelyPlaybackSlider($0.node, windowFrame: windowFrame) }
    if let exact = candidates.first(where: {
      let span = $0.node.maxValue - $0.node.minValue
      return span != 100 && abs(span - duration) <= max(3.0, duration * 0.05)
    }) {
      return exact
    }
    return candidates.max(by: { ($0.node.frame?.width ?? 0) < ($1.node.frame?.width ?? 0) })
  }

  private static func isPlausibleTrackText(_ raw: String) -> Bool {
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, text.count <= 48 else { return false }
    if ignoredExactTexts.contains(text) || text == "/" || text == "／" { return false }
    if text.hasPrefix("VIP") || text.hasPrefix("歌词贡献者") { return false }
    if isTimestampLabel(text) { return false }
    // Skip pure numbers / counters like "9179", "50w+", "1.2万".
    if text.range(of: #"^[\d.,]+[wW万kK+]*$"#, options: .regularExpression) != nil {
      return false
    }
    return true
  }

  private struct PlayerWindow {
    let element: AXUIElement
    let frame: CGRect?
    let subrole: String?
    let isMain: Bool

    var priority: (Int, Int, CGFloat) {
      (subrole == kAXStandardWindowSubrole ? 1 : 0, isMain ? 1 : 0,
        frame.map { $0.width * $0.height } ?? 0)
    }
  }

  private static func candidateWindows(of axApp: AXUIElement) -> [PlayerWindow] {
    let main = copyElementAttribute(axApp, kAXMainWindowAttribute)
    let focused = copyElementAttribute(axApp, kAXFocusedWindowAttribute)
    let windows = copyAttribute(axApp, kAXWindowsAttribute) as? [AXUIElement] ?? []
    let all = windows + [main, focused].compactMap { $0 }
    var seen = Set<AXUIElement>()
    return all.filter { seen.insert($0).inserted }.map { window in
      PlayerWindow(
        element: window, frame: copyFrame(of: window), subrole: copyStringAttribute(window, kAXSubroleAttribute),
        isMain: main.map { CFEqual($0, window) } ?? false
      )
    }.sorted { $0.priority > $1.priority }
  }

  private struct WindowNodes {
    var textNodes: [OlloAXTextNode] = []
    var sliders: [(element: AXUIElement, node: OlloAXSliderNode)] = []
    var buttons: [AXUIElement] = []
    var images: [(url: URL, frame: CGRect)] = []
  }

  private static func bestCoverImageURL(
    in images: [(url: URL, frame: CGRect)],
    windowFrame: CGRect?
  ) -> URL? {
    let candidates = images.filter { entry in
      let w = entry.frame.width
      let h = entry.frame.height
      guard w >= 90, h >= 90, abs(w - h) <= max(w, h) * 0.22 else { return false }
      if let windowFrame, !isVisible(entry.frame, in: windowFrame) { return false }
      return true
    }
    return candidates.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height })?.url
  }

  private static func copyURLAttribute(_ element: AXUIElement, _ attribute: String) -> URL? {
    guard let ref = copyAttribute(element, attribute) else { return nil }
    if let url = ref as? URL, let scheme = url.scheme?.lowercased(),
      scheme == "https" || scheme == "http" || scheme == "file"
    {
      return url
    }
    if let raw = ref as? String, let url = URL(string: raw),
      let scheme = url.scheme?.lowercased(),
      scheme == "https" || scheme == "http" || scheme == "file"
    {
      return url
    }
    return nil
  }

  private static func collectNodes(
    root: AXUIElement,
    windowFrame: CGRect?,
    controlsOnly: Bool = false
  ) -> WindowNodes {
    let maxVisited = 2000
    let deadline = ProcessInfo.processInfo.systemUptime + 1.25
    typealias Entry = (element: AXUIElement, parentIndex: Int?, depth: Int)
    var queue: [Entry] = [(root, nil, 0)]
    var preferred: [Entry] = []
    var deferred: [Entry] = []
    var head = 0
    var preferredHead = 0
    var deferredHead = 0
    var seen = Set<AXUIElement>()
    var result = WindowNodes()
    let textRoles: Set<String> = ["AXStaticText", "AXButton", "AXLink", "AXHeading",
      "AXMenuBarItem", "AXMenuItem"]
    let collectionRoles: Set<String> = ["AXList", "AXTable", "AXOutline", "AXRow"]
    let textAttributes = [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute]

    while seen.count < maxVisited, ProcessInfo.processInfo.systemUptime < deadline,
      !Task.isCancelled
    {
      let entry: Entry
      let isPreferred = preferredHead < preferred.count
      // Give feed rows a share of the scan even when wrapper groups fill the main queue.
      let isDeferred = !isPreferred && deferredHead < deferred.count
        && (head == queue.count || seen.count % 8 == 0)
      if isPreferred {
        entry = preferred[preferredHead]
        preferredHead += 1
      } else if isDeferred {
        entry = deferred[deferredHead]
        deferredHead += 1
      } else if head < queue.count {
        entry = queue[head]
        head += 1
      } else {
        break
      }
      let element = entry.element
      guard seen.insert(element).inserted else { continue }
      if !controlsOnly { AXUIElementSetMessagingTimeout(element, 0.15) }
      let role = copyStringAttribute(element, kAXRoleAttribute) ?? ""
      let children = copyAttribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
      let likelyBottomContainer = windowFrame != nil && !isPreferred && !isDeferred
        && role == "AXGroup" && children.count > 1 && (entry.depth <= 5 || children.count >= 5)
      let frame = likelyBottomContainer ? copyFrame(of: element) : nil
      if role == "AXSlider" {
        let slider = readSliderNode(element)
        if let slider { result.sliders.append((element, slider)) }
      }
      if !controlsOnly, role == "AXImage",
        let imageURL = copyURLAttribute(element, kAXURLAttribute),
        let imageFrame = copyFrame(of: element)
      {
        result.images.append((imageURL, imageFrame))
      }
      if controlsOnly, role == "AXButton" || role == "AXMenuItem" {
        if let windowFrame, let buttonFrame = copyFrame(of: element) {
          if buttonFrame.intersects(windowFrame.insetBy(dx: -6, dy: -6)) { result.buttons.append(element) }
        } else {
          result.buttons.append(element)
        }
      }
      if !controlsOnly, textRoles.contains(role) || (role == "AXGroup" && children.isEmpty) {
        var label: String?
        for attribute in textAttributes {
          guard let text = copyStringAttribute(element, attribute)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { continue }
          let isTimestamp = isTimestampLabel(text)
          if label == nil, role != "AXGroup" || isTimestamp { label = text }
          if label != nil { break }
        }
        if let label {
          let sampledAt = Date()
          result.textNodes.append(OlloAXTextNode(
            text: label, role: role, frame: copyFrame(of: element),
            parentIndex: entry.parentIndex, sampledAt: sampledAt
          ))
        }
      }

      let isUnlabelledWrapper = role == "AXGroup" && children.count == 1
      let parentIndex = isUnlabelledWrapper ? entry.parentIndex : seen.count
      let entries: [Entry] = children.prefix(maxVisited).map { ($0, parentIndex, entry.depth + 1) }
      if isDeferred || collectionRoles.contains(role) {
        deferred.append(contentsOf: entries.prefix(max(0, maxVisited * 2 - deferred.count)))
      } else if isPreferred || role == "AXToolbar" || isBottomPlaybackContainer(frame, in: windowFrame) {
        preferred.append(contentsOf: entries.prefix(max(0, maxVisited * 2 - preferred.count)))
      } else {
        queue.append(contentsOf: entries.prefix(max(0, maxVisited * 2 - queue.count)))
      }
    }
    return result
  }

  private static func isTimestampLabel(_ text: String) -> Bool {
    if text == "/" || text == "／" { return true }
    guard text.contains(":"), text.count <= 28 else { return false }
    let parts = text.split(omittingEmptySubsequences: true) { $0 == "/" || $0 == "／" }
    return !parts.isEmpty && parts.count <= 2 && parts.allSatisfy { parseSingleTimestamp(String($0)) != nil }
  }

  static func isBottomPlaybackContainer(_ frame: CGRect?, in windowFrame: CGRect?) -> Bool {
    guard let frame, let windowFrame, isVisible(frame, in: windowFrame) else { return false }
    return frame.midY >= windowFrame.minY + windowFrame.height * 0.82
      && frame.height <= windowFrame.height * 0.2 && frame.width >= windowFrame.width * 0.25
  }

  private static func copyAttribute(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
    var ref: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &ref) == .success else {
      return nil
    }
    return ref
  }

  private static func copyElementAttribute(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
    guard let ref = copyAttribute(element, attribute), CFGetTypeID(ref) == AXUIElementGetTypeID()
    else { return nil }
    return (ref as! AXUIElement)
  }

  private static func readSliderNode(
    _ element: AXUIElement
  ) -> OlloAXSliderNode? {
    let value = copyAttribute(element, kAXValueAttribute)
    let minimum = copyAttribute(element, kAXMinValueAttribute)
    let maximum = copyAttribute(element, kAXMaxValueAttribute)
    let valueDescription = copyStringAttribute(element, kAXValueDescriptionAttribute)
    let sampledAt = Date()
    guard let value = doubleValue(value), let minVal = doubleValue(minimum), let maxVal = doubleValue(maximum),
      value.isFinite, minVal.isFinite, maxVal.isFinite, maxVal > minVal
    else { return nil }
    return OlloAXSliderNode(
      value: value,
      minValue: minVal,
      maxValue: maxVal,
      title: copyStringAttribute(element, kAXTitleAttribute) ?? "",
      description: copyStringAttribute(element, kAXDescriptionAttribute) ?? "",
      frame: copyFrame(of: element),
      valueDescription: valueDescription,
      sampledAt: sampledAt
    )
  }

  private static func copyStringAttribute(_ element: AXUIElement, _ attribute: String) -> String? {
    copyAttribute(element, attribute) as? String
  }

  private static func doubleValue(_ ref: Any?) -> Double? {
    if let number = ref as? NSNumber {
      return number.doubleValue
    }
    if let string = ref as? String {
      return Double(string)
    }
    return nil
  }

  private static func copyFrame(of element: AXUIElement) -> CGRect? {
    guard
      let posVal = copyAttribute(element, kAXPositionAttribute),
      let sizeVal = copyAttribute(element, kAXSizeAttribute),
      CFGetTypeID(posVal) == AXValueGetTypeID(),
      CFGetTypeID(sizeVal) == AXValueGetTypeID()
    else {
      return nil
    }
    var origin = CGPoint.zero
    var size = CGSize.zero
    guard
      AXValueGetValue(posVal as! AXValue, .cgPoint, &origin),
      AXValueGetValue(sizeVal as! AXValue, .cgSize, &size),
      size.width > 0,
      size.height > 0
    else {
      return nil
    }
    return CGRect(origin: origin, size: size)
  }
}

// MARK: - Public Catalog Artwork Fetcher (iTunes Search API)

actor OlloCatalogArtworkFetcher {
  static let shared = OlloCatalogArtworkFetcher()

  private struct SearchResponse: Decodable {
    let results: [Track]
  }

  private struct Track: Decodable {
    let trackName: String?
    let artistName: String?
    let artworkUrl100: String?
  }

  private enum CacheEntry {
    case hit(Data)
    case miss(expiresAt: TimeInterval)
  }

  private var cache: [String: CacheEntry] = [:]
  private let load: @Sendable (URLRequest) async throws -> (Data, URLResponse)
  private let uptime: @Sendable () -> TimeInterval

  init(
    load: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse) = {
      try await URLSession.shared.data(for: $0)
    },
    uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
  ) {
    self.load = load
    self.uptime = uptime
  }

  func fetchArtwork(title: String, artist: String) async throws -> Data? {
    let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
    let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleanTitle.isEmpty else { return nil }

    let key = "\(cleanTitle.lowercased())|\(cleanArtist.lowercased())"
    if let cached = cache[key] {
      switch cached {
      case .hit(let data):
        return data
      case .miss(let expiresAt) where expiresAt > uptime():
        return nil
      case .miss:
        cache.removeValue(forKey: key)
      }
    }

    let strippedTitle = Self.stripSubtitle(cleanTitle)
    let artists = Self.artistTokens(cleanArtist)
    let expandedArtists = Self.expandedArtistTokens(cleanArtist)
    var queries = [cleanArtist.isEmpty ? cleanTitle : "\(cleanTitle) \(cleanArtist)"]
    if strippedTitle != cleanTitle {
      queries.append(cleanArtist.isEmpty ? strippedTitle : "\(strippedTitle) \(cleanArtist)")
    }
    if artists.count > 1 {
      queries.append(contentsOf: artists.map { "\(strippedTitle) \($0)" })
    }
    for token in expandedArtists where !artists.contains(token) {
      queries.append("\(strippedTitle) \(token)")
    }
    if cleanArtist.isEmpty {
      queries.append(strippedTitle)
    }
    var seenQueries = Set<String>()
    var requestError: Error?
    for query in queries where seenQueries.insert(query).inserted {
      for country in ["TW", "HK", "US", "CN"] {
        try Task.checkCancellation()
        do {
          if let data = try await searchAndDownload(
            query: query, expectedTitle: cleanTitle,
            expectedArtist: cleanArtist, country: country
          ) {
            try Task.checkCancellation()
            cache[key] = .hit(data)
            return data
          }
        } catch {
          try Task.checkCancellation()
          requestError = error
        }
      }
    }

    if case .hit(let data) = cache[key] { return data }
    if let requestError { throw requestError }
    try Task.checkCancellation()
    cache[key] = .miss(expiresAt: uptime() + 60)
    return nil
  }

  private enum CatalogError: Error {
    case httpStatus(Int?)
    case invalidArtwork
  }

  private func loadOK(_ request: URLRequest) async throws -> Data {
    let (data, response) = try await load(request)
    let status = (response as? HTTPURLResponse)?.statusCode
    guard status == 200 else { throw CatalogError.httpStatus(status) }
    return data
  }

  private func searchAndDownload(
    query: String,
    expectedTitle: String,
    expectedArtist: String,
    country: String
  ) async throws -> Data? {
    var components = URLComponents(string: "https://itunes.apple.com/search")
    components?.queryItems = [
      URLQueryItem(name: "term", value: query),
      URLQueryItem(name: "media", value: "music"),
      URLQueryItem(name: "entity", value: "song"),
      URLQueryItem(name: "country", value: country),
      URLQueryItem(name: "limit", value: "6"),
    ]
    guard let url = components?.url else { throw URLError(.badURL) }

    var request = URLRequest(url: url)
    request.timeoutInterval = 5

    let data = try await loadOK(request)
    let decoded = try JSONDecoder().decode(SearchResponse.self, from: data)

    let normTitle = Self.normalize(expectedTitle)
    let baseTitle = Self.normalize(Self.stripSubtitle(expectedTitle))
    let artists = Self.expandedArtistTokens(expectedArtist).map(Self.normalize).filter { !$0.isEmpty }

    let bestMatch = decoded.results
      .compactMap { track -> (track: Track, score: Int)? in
        guard let art = track.artworkUrl100, !art.isEmpty else { return nil }
        let title = track.trackName ?? ""
        let normalizedTitle = Self.normalize(title)
        let normalizedBase = Self.normalize(Self.stripSubtitle(title))
        guard !normalizedTitle.isEmpty, !baseTitle.isEmpty else { return nil }
        let titleScore: Int
        if normalizedTitle == normTitle {
          titleScore = 30
        } else if normalizedBase == baseTitle || normalizedTitle == baseTitle {
          titleScore = 26
        } else if !artists.isEmpty, baseTitle.count >= 4, normalizedTitle.contains(baseTitle) {
          titleScore = 15
        } else {
          return nil
        }
        let artist = Self.normalize(track.artistName ?? "")
        let artistScore = artists.map { token -> Int in
          if artist == token { return 12 }
          if token.count >= 2 && artist.contains(token) { return 7 }
          if artist.count >= 2 && token.contains(artist) { return 7 }
          return 0
        }.max() ?? 0
        guard artists.isEmpty || artistScore > 0 else { return nil }
        let variantPenalty = Self.isAlternateVersion(title) && !Self.isAlternateVersion(expectedTitle) ? 8 : 0
        return (track, titleScore + artistScore - variantPenalty)
      }
      .max(by: { $0.score < $1.score })?.track

    guard let art100 = bestMatch?.artworkUrl100 else { return nil }
    let art600 = art100.replacingOccurrences(of: "100x100", with: "600x600")
    guard let imageURL = URL(string: art600) else { throw URLError(.badURL) }

    var imageRequest = URLRequest(url: imageURL)
    imageRequest.timeoutInterval = 6
    let imageData = try await loadOK(imageRequest)
    guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
      CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
    else { throw CatalogError.invalidArtwork }
    return imageData
  }

  static func stripSubtitle(_ title: String) -> String {
    var base = title.trimmingCharacters(in: .whitespacesAndNewlines)
    let pattern = #"\s*(?:（[^（）]*）|\([^()]*\)|【[^【】]*】)\s*$"#
    while let range = base.range(of: pattern, options: .regularExpression) {
      let stripped = String(base[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
      guard !stripped.isEmpty else { break }
      base = stripped
    }
    return base
  }

  private static func artistTokens(_ artist: String) -> [String] {
    artist.components(separatedBy: CharacterSet(charactersIn: ",、/&"))
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
  }

  /// Splits mixed Latin + CJK artist names (e.g. `"Eric周兴哲"` -> `["Eric周兴哲", "周兴哲", "Eric"]`)
  /// so catalog matching succeeds without dropping the artist requirement.
  private static func expandedArtistTokens(_ artist: String) -> [String] {
    let base = artistTokens(artist)
    var result: [String] = []
    var seen = Set<String>()
    func appendUnique(_ value: String) {
      let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted else { return }
      result.append(trimmed)
    }

    for token in base {
      appendUnique(token)
      let cjkParts = matches(in: token, pattern: #"[\p{Han}]{2,}"#)
      let latinParts = matches(in: token, pattern: #"[A-Za-z][A-Za-z0-9.]{1,}"#)
      // Prefer CJK artist name first when mixed (e.g. "周兴哲" before "Eric").
      for part in cjkParts { appendUnique(part) }
      for part in latinParts { appendUnique(part) }
    }
    return result
  }

  private static func matches(in text: String, pattern: String) -> [String] {
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
    let range = NSRange(text.startIndex..., in: text)
    return regex.matches(in: text, range: range).compactMap {
      Range($0.range, in: text).map { String(text[$0]) }
    }
  }

  private static func isAlternateVersion(_ title: String) -> Bool {
    let simplified = title.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? title
    return simplified.range(
      of: #"伴奏|instrumental|karaoke|\bdj(?![a-z])|\d+(?:[.．]\d+)?\s*[xX倍]|sped[ -]?up|speed[ -]?up|加速"#,
      options: [.regularExpression, .caseInsensitive]
    ) != nil
  }

  private static func normalize(_ value: String) -> String {
    (value.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? value)
      .lowercased()
      .components(separatedBy: CharacterSet.alphanumerics.inverted)
      .joined()
  }
}
