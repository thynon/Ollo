import AppKit
import ApplicationServices
import Foundation

struct OlloClaudeDesktopChatSnapshot: Equatable, Sendable {
  let sessionID: String
  let title: String
  let modelName: String
  let lastUserPrompt: String
  let latestFocus: String?
  let latestReply: String?
  let isGenerating: Bool
  let contentSignature: Int
  let observedAt: Date
}

struct OlloClaudeDesktopScanDiagnostics: Equatable, Sendable {
  let scannedAt: Date
  let accessibilityTrusted: Bool
  let appRunning: Bool
  let windowCount: Int
  let webAreaURLs: [String]
  let visitedNodeCount: Int
  let detectedChatID: String?
  let detectedTitle: String?
  let isGenerating: Bool
  let sampleButtonLabels: [String]

  func hasSameContent(as other: OlloClaudeDesktopScanDiagnostics) -> Bool {
    accessibilityTrusted == other.accessibilityTrusted
      && appRunning == other.appRunning
      && windowCount == other.windowCount
      && webAreaURLs == other.webAreaURLs
      && detectedChatID == other.detectedChatID
      && detectedTitle == other.detectedTitle
      && isGenerating == other.isGenerating
      && sampleButtonLabels == other.sampleButtonLabels
  }

  var summaryLine: String {
    if !accessibilityTrusted {
      return "辅助功能未授权（无法读取 Claude Chat 窗口）"
    }
    if !appRunning {
      return "Claude 未运行"
    }
    if windowCount == 0 {
      return "Claude 已运行，但未发现可见窗口"
    }
    if let title = detectedTitle, !title.isEmpty {
      let state = isGenerating ? "生成中" : "空闲"
      return "已捕获 Chat「\(title)」· \(state)（节点 \(visitedNodeCount)）"
    }
    if webAreaURLs.isEmpty {
      return "Claude 窗口 \(windowCount) 个，未展开 WebArea（节点 \(visitedNodeCount)）"
    }
    return "Claude 窗口 \(windowCount) · 页面 \(webAreaURLs.count) · 当前非 Chat 对话页"
  }
}

struct OlloClaudeDesktopScanOutcome: Equatable, Sendable {
  let snapshot: OlloClaudeDesktopChatSnapshot?
  let diagnostics: OlloClaudeDesktopScanDiagnostics
}

/// Chromium/Electron Accessibility bridge for Claude Desktop's Chat tab (`com.anthropic.claudefordesktop`).
/// Reads the active `claude.ai/chat/<uuid>` WebArea URL, title, model label, generating state (Stop button),
/// and recent message text so regular Claude Desktop chats appear alongside Claude Code sessions.
enum OlloClaudeDesktopAXBridge {
  private static let pidLock = NSLock()
  private static var manualAccessibilityPID: pid_t = 0
  private static let nodeAttributeKeys = [
    "AXRole", "AXSubrole", "AXTitle", "AXDescription", "AXValue",
    "AXDOMClassList", "AXDOMIdentifier", "AXChildren", "AXURL", "AXEnabled",
  ] as CFArray

  private struct NodeSnapshot {
    let element: AXUIElement
    let role: String
    let subrole: String
    let title: String
    let description: String
    let value: String
    let classes: Set<String>
    let domID: String
    let children: [AXUIElement]
    let url: URL?
    let isEnabled: Bool
  }

  static func scanActiveChatWithDiagnostics() -> OlloClaudeDesktopScanOutcome {
    let now = Date()
    let trusted = AXIsProcessTrusted()
    guard trusted else {
      return OlloClaudeDesktopScanOutcome(
        snapshot: nil,
        diagnostics: OlloClaudeDesktopScanDiagnostics(
          scannedAt: now,
          accessibilityTrusted: false,
          appRunning: false,
          windowCount: 0,
          webAreaURLs: [],
          visitedNodeCount: 0,
          detectedChatID: nil,
          detectedTitle: nil,
          isGenerating: false,
          sampleButtonLabels: []
        )
      )
    }

    let apps = NSRunningApplication.runningApplications(
      withBundleIdentifier: OlloAgentProvider.claude.bundleIdentifier
    )
    guard let app = apps.first else {
      return OlloClaudeDesktopScanOutcome(
        snapshot: nil,
        diagnostics: OlloClaudeDesktopScanDiagnostics(
          scannedAt: now,
          accessibilityTrusted: true,
          appRunning: false,
          windowCount: 0,
          webAreaURLs: [],
          visitedNodeCount: 0,
          detectedChatID: nil,
          detectedTitle: nil,
          isGenerating: false,
          sampleButtonLabels: []
        )
      )
    }

    let pid = app.processIdentifier
    let isFrontmost = app.isActive
    let appElement = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(appElement, isFrontmost ? 0.18 : 0.25)
    ensureManualAccessibilityEnabled(appElement: appElement, pid: pid)

    let windows = collectCandidateWindows(appElement: appElement)
    let budgetSeconds: TimeInterval = isFrontmost ? 0.35 : 0.50
    let deadline = ProcessInfo.processInfo.systemUptime + budgetSeconds

    var webAreaURLs: [String] = []
    var totalVisited = 0
    var sampleButtons: [String] = []
    var bestSnapshot: OlloClaudeDesktopChatSnapshot?

    for window in windows.prefix(4) {
      if ProcessInfo.processInfo.systemUptime >= deadline { break }
      guard let winFrame = elementBounds(window), winFrame.width >= 320, winFrame.height >= 240 else {
        continue
      }

      // Wake Chromium's lazy accessibility tree on background/fresh windows.
      var wakeHit: AXUIElement?
      _ = AXUIElementCopyElementAtPosition(
        appElement,
        Float(winFrame.midX),
        Float(winFrame.midY),
        &wakeHit
      )

      let rawWindowTitle = (copyAttribute(window, kAXTitleAttribute) as? String ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)

      let scan = scanWindow(
        window,
        windowFrame: winFrame,
        windowTitle: rawWindowTitle,
        deadline: deadline,
        now: now
      )
      totalVisited += scan.visited
      for urlStr in scan.webAreaURLs where !webAreaURLs.contains(urlStr) {
        webAreaURLs.append(urlStr)
      }
      for label in scan.sampleButtons where sampleButtons.count < 10 && !sampleButtons.contains(label) {
        sampleButtons.append(label)
      }

      if let found = scan.snapshot {
        if bestSnapshot == nil || (found.isGenerating && bestSnapshot?.isGenerating == false) {
          bestSnapshot = found
        }
        if found.isGenerating { break }
      }
    }

    let diagnostics = OlloClaudeDesktopScanDiagnostics(
      scannedAt: now,
      accessibilityTrusted: true,
      appRunning: true,
      windowCount: windows.count,
      webAreaURLs: Array(webAreaURLs.prefix(4)),
      visitedNodeCount: totalVisited,
      detectedChatID: bestSnapshot?.sessionID,
      detectedTitle: bestSnapshot?.title,
      isGenerating: bestSnapshot?.isGenerating ?? false,
      sampleButtonLabels: sampleButtons
    )

    return OlloClaudeDesktopScanOutcome(snapshot: bestSnapshot, diagnostics: diagnostics)
  }

  // MARK: - Window Traversal

  private struct WindowScanResult {
    let snapshot: OlloClaudeDesktopChatSnapshot?
    let webAreaURLs: [String]
    let sampleButtons: [String]
    let visited: Int
  }

  private static func scanWindow(
    _ window: AXUIElement,
    windowFrame: CGRect,
    windowTitle: String,
    deadline: TimeInterval,
    now: Date
  ) -> WindowScanResult {
    var stack: [(element: AXUIElement, depth: Int, inChatWebArea: Bool, inUserMessage: Bool, inComposer: Bool)] = [
      (window, 0, false, false, false)
    ]
    var visited = 0
    let maxNodes = 950

    var webAreaURLs: [String] = []
    var sampleButtons: [String] = []

    var chatUUID: String?
    var webAreaTitle = ""
    var modelName = ""
    var isGenerating = false
    var latestThinkingFocus: String?
    var userMessageChunks: [String] = []
    var generalTextChunks: [String] = []
    var sawChatControls = false

    while let entry = stack.popLast(), visited < maxNodes {
      if visited % 32 == 0 && ProcessInfo.processInfo.systemUptime >= deadline { break }
      visited += 1

      let node = readNode(entry.element)
      let role = node.role
      let subrole = node.subrole

      // Prune left sidebar navigation landmarks immediately.
      if subrole == "AXLandmarkNavigation" || role == "AXMenuBar" || role == "AXScrollBar" {
        continue
      }

      var inChatWebArea = entry.inChatWebArea
      if role == "AXWebArea" {
        if let url = node.url {
          let urlString = url.absoluteString
          if !webAreaURLs.contains(urlString) {
            webAreaURLs.append(urlString)
          }
          if let extracted = extractChatUUID(from: url) {
            chatUUID = extracted
            inChatWebArea = true
            if !node.title.isEmpty {
              webAreaTitle = node.title
            }
          } else if isClaudeWebURL(url) {
            // Skip non-chat pages such as /new, /projects, /settings, or Claude Code views.
            continue
          }
        }
      }

      let isUserMsgNode = entry.inUserMessage || isUserMessageContainer(node)
      let isComposerNode =
        entry.inComposer
        || role == "AXTextArea"
        || node.classes.contains(where: { $0.contains("ProseMirror") })
        || node.domID.lowercased().contains("prompt")

      if inChatWebArea {
        if role == "AXButton" || role == "AXPopUpButton" {
          let label = primaryLabel(for: node)
          if !label.isEmpty {
            if sampleButtons.count < 10 && !sampleButtons.contains(label) {
              sampleButtons.append(label)
            }
            if isStopGeneratingButton(label: label) {
              isGenerating = true
              sawChatControls = true
            } else if isResponseActionButton(label: label) {
              sawChatControls = true
            }
            if modelName.isEmpty, let parsedModel = extractModelName(from: label) {
              modelName = parsedModel
            }
            if latestThinkingFocus == nil, isThinkingDisclosureLabel(label) {
              latestThinkingFocus = label
            }
          }
        } else if role == "AXStaticText", !isComposerNode {
          let text = primaryText(for: node)
          if isMeaningfulTranscriptText(text) {
            if isUserMsgNode {
              if userMessageChunks.last != text {
                userMessageChunks.append(text)
              }
            } else {
              if generalTextChunks.last != text {
                generalTextChunks.append(text)
              }
            }
          }
        }
      }

      if entry.depth < 24 && !node.children.isEmpty {
        // Avoid walking huge left-sidebar containers when landmark subrole isn't set.
        if inChatWebArea, role == "AXGroup",
          let bounds = elementBounds(entry.element),
          bounds.maxX < windowFrame.minX + 250 && bounds.width < 260 && bounds.height > windowFrame.height * 0.55
        {
          continue
        }
        for child in node.children.reversed() {
          stack.append((child, entry.depth + 1, inChatWebArea, isUserMsgNode, isComposerNode))
        }
      }
    }

    guard let chatUUID else {
      return WindowScanResult(
        snapshot: nil,
        webAreaURLs: webAreaURLs,
        sampleButtons: sampleButtons,
        visited: visited
      )
    }

    let resolvedTitle = cleanWindowTitle(!webAreaTitle.isEmpty ? webAreaTitle : windowTitle)
    let resolvedPrompt = userMessageChunks.last.map { trimLine($0, limit: 160) } ?? ""
    let replyCandidates = generalTextChunks.filter { chunk in
      chunk != resolvedTitle && chunk != resolvedPrompt && !isChromeBoilerplate(chunk)
    }
    let resolvedReply = replyCandidates.suffix(2).joined(separator: "\n")
    let finalReply = resolvedReply.isEmpty ? nil : trimLine(resolvedReply, limit: 2000)

    // Avoid emitting an empty card if WebArea URL matched before content rendered.
    guard !resolvedTitle.isEmpty || !resolvedPrompt.isEmpty || finalReply != nil || isGenerating || sawChatControls else {
      return WindowScanResult(
        snapshot: nil,
        webAreaURLs: webAreaURLs,
        sampleButtons: sampleButtons,
        visited: visited
      )
    }

    var hasher = Hasher()
    hasher.combine(resolvedPrompt)
    hasher.combine(finalReply ?? "")
    hasher.combine(generalTextChunks.count)
    hasher.combine(userMessageChunks.count)

    let snapshot = OlloClaudeDesktopChatSnapshot(
      sessionID: chatUUID,
      title: resolvedTitle.isEmpty ? (resolvedPrompt.isEmpty ? "Claude 对话" : resolvedPrompt) : resolvedTitle,
      modelName: modelName,
      lastUserPrompt: resolvedPrompt,
      latestFocus: isGenerating ? (latestThinkingFocus ?? "正在思考并回复…") : nil,
      latestReply: finalReply,
      isGenerating: isGenerating,
      contentSignature: hasher.finalize(),
      observedAt: now
    )

    return WindowScanResult(
      snapshot: snapshot,
      webAreaURLs: webAreaURLs,
      sampleButtons: sampleButtons,
      visited: visited
    )
  }

  // MARK: - Pure Parsing Helpers (Unit-Tested)

  static func extractChatUUID(from url: URL) -> String? {
    guard isClaudeWebURL(url) else { return nil }
    let parts = url.pathComponents.filter { $0 != "/" }
    guard let chatIdx = parts.firstIndex(of: "chat"), chatIdx + 1 < parts.count else {
      return nil
    }
    let rawID = parts[chatIdx + 1]
    guard let uuid = UUID(uuidString: rawID) else { return nil }
    return uuid.uuidString.lowercased()
  }

  static func isClaudeWebURL(_ url: URL) -> Bool {
    guard let host = url.host?.lowercased() else { return false }
    return host == "claude.ai" || host.hasSuffix(".claude.ai")
  }

  static func cleanWindowTitle(_ raw: String) -> String {
    var title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    for suffix in [" - Claude", " — Claude", " | Claude", " · Claude"] {
      if title.hasSuffix(suffix) {
        title = String(title.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
      }
    }
    if title.lowercased() == "claude" || title == "New chat" || title == "新对话" {
      return ""
    }
    return title
  }

  static func isStopGeneratingButton(label: String) -> Bool {
    let normalized = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !normalized.isEmpty else { return false }
    let exactMatches: Set<String> = [
      "stop",
      "stop response",
      "stop generating",
      "stop streaming",
      "stop message",
      "停止",
      "停止回复",
      "停止生成",
      "终止生成",
    ]
    if exactMatches.contains(normalized) { return true }
    return normalized.hasPrefix("stop response")
      || normalized.hasPrefix("stop generating")
      || normalized.hasPrefix("停止回复")
      || normalized.hasPrefix("停止生成")
  }

  static func extractModelName(from label: String) -> String? {
    let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.count <= 48 else { return nil }
    let lower = trimmed.lowercased()
    guard lower.contains("sonnet") || lower.contains("opus") || lower.contains("haiku") else {
      return nil
    }
    // Strip trailing plan/mode words like "Extended" or "Extra" if attached via newline.
    let firstLine = trimmed.split(whereSeparator: \.isNewline).first.map(String.init) ?? trimmed
    return firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func isResponseActionButton(label: String) -> Bool {
    let lower = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return lower == "copy"
      || lower == "retry"
      || lower == "复制"
      || lower == "重试"
      || lower.contains("positive feedback")
      || lower.contains("thumbs up")
  }

  private static func isThinkingDisclosureLabel(_ label: String) -> Bool {
    let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
    let lower = trimmed.lowercased()
    return lower.hasPrefix("thinking")
      || lower.hasPrefix("thought for")
      || trimmed.hasPrefix("正在思考")
      || trimmed.hasPrefix("已思考")
  }

  private static func isUserMessageContainer(_ node: NodeSnapshot) -> Bool {
    let idLower = node.domID.lowercased()
    if idLower.contains("user-message") || idLower.contains("human-message") {
      return true
    }
    return node.classes.contains(where: {
      let c = $0.lowercased()
      return c.contains("font-user-message") || c.contains("user-message")
    })
  }

  private static func isMeaningfulTranscriptText(_ text: String) -> Bool {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count >= 2 else { return false }
    return !isChromeBoilerplate(trimmed)
  }

  private static func isChromeBoilerplate(_ text: String) -> Bool {
    let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if lower.contains("claude is ai and can make mistakes")
      || lower.contains("please double-check responses")
      || lower.contains("claude 是人工智能")
      || lower == "reply"
      || lower == "share"
      || lower == "manual"
      || lower == "extra"
      || lower == "free"
      || lower == "pro"
      || lower == "max"
      || lower == "new"
      || lower == "search"
      || lower == "projects"
      || lower == "your library"
      || lower == "recents"
      || lower == "view all"
    {
      return true
    }
    return false
  }

  private static func trimLine(_ raw: String, limit: Int) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.count <= limit { return trimmed }
    return String(trimmed.prefix(limit)) + "…"
  }

  private static func primaryLabel(for node: NodeSnapshot) -> String {
    for candidate in [node.title, node.description, node.value] {
      let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty { return trimmed }
    }
    return ""
  }

  private static func primaryText(for node: NodeSnapshot) -> String {
    for candidate in [node.value, node.title, node.description] {
      let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty { return trimmed }
    }
    return ""
  }

  // MARK: - Low-Level AX Helpers

  private static func ensureManualAccessibilityEnabled(appElement: AXUIElement, pid: pid_t) {
    pidLock.lock()
    let alreadyEnabled = (manualAccessibilityPID == pid)
    if !alreadyEnabled {
      manualAccessibilityPID = pid
    }
    pidLock.unlock()
    guard !alreadyEnabled else { return }
    _ = AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    _ = AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
  }

  private static func collectCandidateWindows(appElement: AXUIElement) -> [AXUIElement] {
    var result: [AXUIElement] = []
    if let focused = copyAttribute(appElement, kAXFocusedWindowAttribute) {
      let win = focused as! AXUIElement
      result.append(win)
    }
    if let windows = copyAttribute(appElement, kAXWindowsAttribute) as? [AXUIElement] {
      for win in windows where !result.contains(where: { CFEqual($0, win) }) {
        result.append(win)
      }
    }
    return result
  }

  private static func readNode(_ element: AXUIElement) -> NodeSnapshot {
    var valuesRef: CFArray?
    let err = AXUIElementCopyMultipleAttributeValues(
      element,
      nodeAttributeKeys,
      AXCopyMultipleAttributeOptions(rawValue: 0),
      &valuesRef
    )
    guard err == .success, let rawValues = valuesRef as? [AnyObject], rawValues.count == 10 else {
      return NodeSnapshot(
        element: element,
        role: (copyAttribute(element, kAXRoleAttribute) as? String) ?? "",
        subrole: (copyAttribute(element, kAXSubroleAttribute) as? String) ?? "",
        title: (copyAttribute(element, kAXTitleAttribute) as? String) ?? "",
        description: (copyAttribute(element, kAXDescriptionAttribute) as? String) ?? "",
        value: (copyAttribute(element, kAXValueAttribute) as? String) ?? "",
        classes: [],
        domID: "",
        children: (copyAttribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? [],
        url: parseURL(copyAttribute(element, kAXURLAttribute)),
        isEnabled: (copyAttribute(element, kAXEnabledAttribute) as? Bool) ?? true
      )
    }

    let role = rawValues[0] as? String ?? ""
    let subrole = rawValues[1] as? String ?? ""
    let title = rawValues[2] as? String ?? ""
    let description = rawValues[3] as? String ?? ""
    let value = rawValues[4] as? String ?? ""
    let classes = Set((rawValues[5] as? [String]) ?? [])
    let domID = rawValues[6] as? String ?? ""
    let children = (rawValues[7] as? [AXUIElement]) ?? []
    let url = parseURL(rawValues[8])
    let isEnabled = (rawValues[9] as? Bool) ?? true

    return NodeSnapshot(
      element: element,
      role: role,
      subrole: subrole,
      title: title,
      description: description,
      value: value,
      classes: classes,
      domID: domID,
      children: children,
      url: url,
      isEnabled: isEnabled
    )
  }

  private static func parseURL(_ raw: AnyObject?) -> URL? {
    if let url = raw as? URL { return url }
    if let str = raw as? String, !str.isEmpty { return URL(string: str) }
    return nil
  }

  private static func copyAttribute(_ element: AXUIElement, _ attribute: String) -> AnyObject? {
    var value: AnyObject?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
      return nil
    }
    return value
  }

  private static func elementBounds(_ element: AXUIElement) -> CGRect? {
    guard let posVal = copyAttribute(element, kAXPositionAttribute),
      let sizeVal = copyAttribute(element, kAXSizeAttribute),
      CFGetTypeID(posVal) == AXValueGetTypeID(),
      CFGetTypeID(sizeVal) == AXValueGetTypeID()
    else { return nil }
    var point = CGPoint.zero
    var size = CGSize.zero
    guard AXValueGetValue(posVal as! AXValue, .cgPoint, &point),
      AXValueGetValue(sizeVal as! AXValue, .cgSize, &size)
    else { return nil }
    return CGRect(origin: point, size: size)
  }
}
