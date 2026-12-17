import AppKit
import ApplicationServices
import Foundation

struct OlloCodexDesktopScanDiagnostics: Equatable, Sendable {
  let scannedAt: Date
  let accessibilityTrusted: Bool
  let appRunning: Bool
  let windowCount: Int
  let webAreaFound: Bool
  let footerFound: Bool
  let visitedNodeCount: Int
  let sampleButtonLabels: [String]
  let cardFound: Bool

  func hasSameContent(as other: OlloCodexDesktopScanDiagnostics) -> Bool {
    accessibilityTrusted == other.accessibilityTrusted
      && appRunning == other.appRunning
      && windowCount == other.windowCount
      && webAreaFound == other.webAreaFound
      && footerFound == other.footerFound
      && sampleButtonLabels == other.sampleButtonLabels
      && cardFound == other.cardFound
  }

  var summaryLine: String {
    if !accessibilityTrusted {
      return "辅助功能未授权"
    }
    if !appRunning {
      return "Codex 未运行"
    }
    if windowCount == 0 {
      return "Codex 已运行，但未发现可见窗口"
    }
    if cardFound {
      return "已捕获 Codex 审批卡（窗口 \(windowCount) · 节点 \(visitedNodeCount)）"
    }
    if !webAreaFound {
      return "Codex 窗口 \(windowCount) 个，未展开 WebArea（节点 \(visitedNodeCount)）"
    }
    return "Codex 窗口 \(windowCount) · footer=\(footerFound ? "是" : "否") · 节点 \(visitedNodeCount) · 当前无待审批"
  }
}

struct OlloCodexLiveApprovalCard {
  let id: String
  let windowTitle: String
  let scopeLabel: String
  let targetText: String
  let appPID: pid_t
  let windowElement: AXUIElement
  let allowButton: AXUIElement
  let denyButton: AXUIElement?
}

struct OlloCodexParsedApproval: Equatable {
  let scopeLabel: String
  let targetText: String
  let allowIndex: Int
  let denyIndex: Int?
}

struct OlloCodexDesktopScanOutcome {
  let card: OlloCodexLiveApprovalCard?
  let diagnostics: OlloCodexDesktopScanDiagnostics
}

/// Chromium-aware Accessibility bridge for modern Codex Desktop (`com.openai.codex` / `ChatGPT.app`).
/// Wakes Chromium's lazy accessibility tree, prunes `transcriptContent-*` chat history, targets the
/// `footer-*` permission card container, and delivers window-targeted `CGEvent` clicks (`postToPid`)
/// with `AXPress` fallback so React buttons fire reliably without moving the user's cursor.
enum OlloCodexDesktopAXBridge {
  private static let pidLock = NSLock()
  private static var manualAccessibilityPID: pid_t = 0
  private static let nodeAttributeKeys = [
    "AXRole", "AXSubrole", "AXTitle", "AXDescription", "AXValue",
    "AXDOMClassList", "AXChildren", "AXURL", "AXEnabled",
  ] as CFArray

  private struct NodeSnapshot {
    let element: AXUIElement
    let role: String
    let subrole: String
    let title: String
    let description: String
    let value: String
    let classes: Set<String>
    let children: [AXUIElement]
    let url: URL?
    let isEnabled: Bool
  }

  private struct CapturedControl {
    let element: AXUIElement
    let snapshot: OlloAXControlSnapshot
    let inFooter: Bool
  }

  static func scanPendingApprovalWithDiagnostics(allowFullTreeFallback: Bool = true) -> OlloCodexDesktopScanOutcome {
    let now = Date()
    let trusted = AXIsProcessTrusted()
    guard trusted else {
      return OlloCodexDesktopScanOutcome(
        card: nil,
        diagnostics: OlloCodexDesktopScanDiagnostics(
          scannedAt: now,
          accessibilityTrusted: false,
          appRunning: false,
          windowCount: 0,
          webAreaFound: false,
          footerFound: false,
          visitedNodeCount: 0,
          sampleButtonLabels: [],
          cardFound: false
        )
      )
    }

    let apps = NSRunningApplication.runningApplications(
      withBundleIdentifier: OlloAgentProvider.codex.bundleIdentifier
    )
    guard let app = apps.first else {
      return OlloCodexDesktopScanOutcome(
        card: nil,
        diagnostics: OlloCodexDesktopScanDiagnostics(
          scannedAt: now,
          accessibilityTrusted: true,
          appRunning: false,
          windowCount: 0,
          webAreaFound: false,
          footerFound: false,
          visitedNodeCount: 0,
          sampleButtonLabels: [],
          cardFound: false
        )
      )
    }

    let pid = app.processIdentifier
    let isFrontmost = app.isActive
    let appElement = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(appElement, isFrontmost ? 0.18 : 0.25)
    ensureManualAccessibilityEnabled(appElement: appElement, pid: pid)

    let windows = collectCandidateWindows(appElement: appElement)
    var webAreaFound = false
    var footerFound = false
    var totalVisited = 0
    var sampleButtons: [String] = []

    let budgetSeconds: TimeInterval =
      if !isFrontmost {
        allowFullTreeFallback ? 0.85 : 0.25
      } else {
        allowFullTreeFallback ? 0.45 : 0.18
      }
    let deadline = ProcessInfo.processInfo.systemUptime + budgetSeconds

    for window in windows.prefix(6) {
      if ProcessInfo.processInfo.systemUptime >= deadline { break }
      guard let winFrame = elementBounds(window), winFrame.width >= 320, winFrame.height >= 240 else {
        continue
      }

      let windowTitle = (copyAttribute(window, kAXTitleAttribute) as? String ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)

      // Phase 0: Wake Chromium's lazy AX tree via app-scoped hit-testing (works for BOTH foreground
      // and non-minimized background windows because it queries `appElement`, not `SystemWide`),
      // and short-circuit immediately if a bottom probe lands on the approval card.
      var wakeDone = false
      let probeOffsets: [(CGFloat, CGFloat)] =
        isFrontmost
        ? [(0.50, 85), (0.55, 130), (0.62, 68)]
        : [(0.50, 85), (0.55, 130)]
      var triedContainers: [AXUIElement] = []
      for (xRatio, bottomOffset) in probeOffsets {
        if ProcessInfo.processInfo.systemUptime >= deadline { break }
        if !wakeDone {
          var wakeHit: AXUIElement?
          _ = AXUIElementCopyElementAtPosition(
            appElement,
            Float(winFrame.minX + 32),
            Float(winFrame.minY + 80),
            &wakeHit
          )
          wakeDone = true
        }
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(
          appElement,
          Float(winFrame.minX + winFrame.width * xRatio),
          Float(winFrame.maxY - bottomOffset),
          &hit
        ) == .success,
          let hit,
          let container = findFooterAncestor(of: hit, within: window, windowFrame: winFrame),
          !triedContainers.contains(where: { CFEqual($0, container) })
        else { continue }
        triedContainers.append(container)

        let quickScan = scanSubtree(
          container,
          windowFrame: winFrame,
          inWeb: true,
          inFooter: true,
          deadline: deadline,
          maxNodes: 260
        )
        totalVisited += quickScan.visited
        webAreaFound = true
        footerFound = true
        for label in quickScan.sampleButtons where sampleButtons.count < 8 && !sampleButtons.contains(label) {
          sampleButtons.append(label)
        }
        if let liveCard = buildLiveCard(
          from: quickScan.controls,
          windowTitle: windowTitle,
          appPID: pid,
          window: window
        ) {
          return OlloCodexDesktopScanOutcome(
            card: liveCard,
            diagnostics: OlloCodexDesktopScanDiagnostics(
              scannedAt: now,
              accessibilityTrusted: true,
              appRunning: true,
              windowCount: windows.count,
              webAreaFound: true,
              footerFound: true,
              visitedNodeCount: totalVisited,
              sampleButtonLabels: sampleButtons,
              cardFound: true
            )
          )
        }
      }

      guard allowFullTreeFallback, ProcessInfo.processInfo.systemUptime < deadline else { continue }

      // Phase 1: Full pruned DOM-order tree walk (works for both background & foreground windows).
      let phase1MaxNodes = isFrontmost ? 1_400 : 2_200
      let scan = scanSubtree(
        window,
        windowFrame: winFrame,
        inWeb: false,
        inFooter: false,
        deadline: deadline,
        maxNodes: phase1MaxNodes
      )
      totalVisited += scan.visited
      if scan.webAreaFound { webAreaFound = true }
      if scan.footerFound { footerFound = true }
      for label in scan.sampleButtons where sampleButtons.count < 8 && !sampleButtons.contains(label) {
        sampleButtons.append(label)
      }

      // First try footer-only controls (most accurate and immune to transcript noise).
      let footerControls = scan.controls.filter(\.inFooter)
      if let liveCard = buildLiveCard(
        from: footerControls,
        windowTitle: windowTitle,
        appPID: pid,
        window: window
      ) {
        return OlloCodexDesktopScanOutcome(
          card: liveCard,
          diagnostics: OlloCodexDesktopScanDiagnostics(
            scannedAt: now,
            accessibilityTrusted: true,
            appRunning: true,
            windowCount: windows.count,
            webAreaFound: webAreaFound,
            footerFound: footerFound,
            visitedNodeCount: totalVisited,
            sampleButtonLabels: sampleButtons,
            cardFound: true
          )
        )
      }

      // Fallback if Codex changed its footer class name: parse all pruned non-transcript controls.
      if let liveCard = buildLiveCard(
        from: scan.controls,
        windowTitle: windowTitle,
        appPID: pid,
        window: window
      ) {
        return OlloCodexDesktopScanOutcome(
          card: liveCard,
          diagnostics: OlloCodexDesktopScanDiagnostics(
            scannedAt: now,
            accessibilityTrusted: true,
            appRunning: true,
            windowCount: windows.count,
            webAreaFound: webAreaFound,
            footerFound: footerFound,
            visitedNodeCount: totalVisited,
            sampleButtonLabels: sampleButtons,
            cardFound: true
          )
        )
      }
    }

    if !webAreaFound && !windows.isEmpty {
      // Chromium renderer may not have materialized its web tree yet; re-assert on next cycle.
      resetManualAccessibilityCache(for: pid)
    }

    return OlloCodexDesktopScanOutcome(
      card: nil,
      diagnostics: OlloCodexDesktopScanDiagnostics(
        scannedAt: now,
        accessibilityTrusted: true,
        appRunning: true,
        windowCount: windows.count,
        webAreaFound: webAreaFound,
        footerFound: footerFound,
        visitedNodeCount: totalVisited,
        sampleButtonLabels: sampleButtons,
        cardFound: false
      )
    )
  }

  /// Pure parser for unit-testing permission card extraction from AX control snapshots.
  static func parseApprovalControls(_ controls: [OlloAXControlSnapshot]) -> OlloCodexParsedApproval? {
    guard !controls.isEmpty else { return nil }

    // Walk backwards: the live permission card sits at the bottom footer of the window.
    for allowIdx in stride(from: controls.count - 1, through: 0, by: -1) {
      let ctrl = controls[allowIdx]
      guard ctrl.role == "AXButton", ctrl.isEnabled else { continue }
      guard let scopeLabel = classifyAllowButtonLabel(ctrl.label) else { continue }

      // Require a matching Deny button nearby so normal UI buttons never false-trigger.
      let searchStart = max(0, allowIdx - 8)
      let searchEnd = min(controls.count - 1, allowIdx + 4)
      let denyIdx = (searchStart...searchEnd).first { idx in
        idx != allowIdx
          && controls[idx].role == "AXButton"
          && controls[idx].isEnabled
          && isDenyButtonLabel(controls[idx].label)
      }
      guard let denyIdx else { continue }

      // Gather descriptive static text immediately preceding the button pair.
      let textStart = max(0, min(allowIdx, denyIdx) - 14)
      let textEnd = min(allowIdx, denyIdx)
      var lines: [String] = []
      var hasPermissionHeader = false
      for idx in textStart..<textEnd {
        let item = controls[idx]
        guard item.role == "AXStaticText" || item.role == "AXHeading" || item.role == "AXTextArea" else {
          continue
        }
        let text = preferredText(from: item)
        guard !text.isEmpty else { continue }
        if isPermissionHeaderText(text) {
          hasPermissionHeader = true
          continue
        }
        if !lines.contains(text) {
          lines.append(text)
        }
      }

      // If no permission header preceded the buttons, require meaningful descriptive text
      // containing a question / permission / path / command cue.
      let combined = lines.suffix(4).joined(separator: "\n")
      if !hasPermissionHeader && !looksLikeApprovalPrompt(combined) {
        continue
      }

      let targetText = combined.isEmpty ? "Codex 请求权限确认" : combined
      return OlloCodexParsedApproval(
        scopeLabel: scopeLabel,
        targetText: targetText,
        allowIndex: allowIdx,
        denyIndex: denyIdx
      )
    }

    return nil
  }

  /// Dispatches a click to the target Codex approval button.
  /// Prefers window-targeted `CGEvent.postToPid` (verified on Chromium `ChatGPT.app`) without moving
  /// the user's physical mouse pointer, with `AXPress` fallback.
  static func performApproval(card: OlloCodexLiveApprovalCard, allow: Bool) -> Bool {
    guard AXIsProcessTrusted() else { return false }
    let button = allow ? card.allowButton : (card.denyButton ?? card.allowButton)
    if !allow && card.denyButton == nil { return false }

    if (copyAttribute(button, kAXEnabledAttribute) as? Bool) == false {
      return false
    }

    let app = NSRunningApplication(processIdentifier: card.appPID)
    let isFrontmost = (app?.isActive == true)

    // Path 1: When Codex is already frontmost (normal case when clicking Ollo's non-activating notch),
    // dispatch window-targeted left-click CGEvents directly to the button center.
    if isFrontmost, postWindowClick(button: button, window: card.windowElement, pid: card.appPID) {
      return true
    }

    // Path 2: If Codex is in the background, try AXPress first so we don't steal focus unnecessarily.
    if !isFrontmost {
      let pressResult = AXUIElementPerformAction(button, kAXPressAction as CFString)
      if pressResult == .success {
        usleep(140_000)
        // Check if the card dismissed (button disappeared or disabled).
        if !isButtonStillLive(button) {
          return true
        }
      }
      // Chromium ignored background AXPress; bring Codex forward briefly and send targeted click.
      _ = app?.activate()
      usleep(140_000)
      if postWindowClick(button: button, window: card.windowElement, pid: card.appPID) {
        return true
      }
    }

    // Final fallback: AXPress.
    return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
  }

  /// Brings the Codex thread forward when an approval was detected from rollout while Codex's
  /// background AX tree was occluded/throttled, scans for the freshly materialized card, and clicks it.
  static func activateAndPerformApproval(threadUUID: UUID?, allow: Bool) -> Bool {
    guard AXIsProcessTrusted() else { return false }

    let bringForward = {
      if let uuid = threadUUID,
        let url = URL(string: "codex://threads/\(uuid.uuidString.lowercased())")
      {
        NSWorkspace.shared.open(url)
      } else if let app = NSRunningApplication.runningApplications(
        withBundleIdentifier: OlloAgentProvider.codex.bundleIdentifier
      ).first {
        _ = app.activate()
      }
    }
    if Thread.isMainThread {
      bringForward()
    } else {
      DispatchQueue.main.sync(execute: bringForward)
    }

    for attempt in 0..<6 {
      usleep(attempt == 0 ? 180_000 : 120_000)
      let outcome = scanPendingApprovalWithDiagnostics(allowFullTreeFallback: true)
      if let card = outcome.card {
        return performApproval(card: card, allow: allow)
      }
    }
    return false
  }

  // MARK: - Window & Chromium AX Traversal

  private static func collectCandidateWindows(appElement: AXUIElement) -> [AXUIElement] {
    var rawWindows: [AXUIElement] = []
    for attr in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
      if let win = copyAttribute(appElement, attr),
        CFGetTypeID(win) == AXUIElementGetTypeID()
      {
        let el = win as! AXUIElement
        if !rawWindows.contains(where: { CFEqual($0, el) }) {
          rawWindows.append(el)
        }
      }
    }
    if let all = copyAttribute(appElement, kAXWindowsAttribute) as? [AXUIElement] {
      for win in all {
        if !rawWindows.contains(where: { CFEqual($0, win) }) {
          rawWindows.append(win)
        }
      }
    }
    // Prefer standard main windows over companion/helper overlays.
    var standard: [AXUIElement] = []
    var other: [AXUIElement] = []
    for win in rawWindows {
      let subrole = (copyAttribute(win, kAXSubroleAttribute) as? String) ?? ""
      if subrole == "AXStandardWindow" {
        standard.append(win)
      } else {
        other.append(win)
      }
    }
    return standard + other
  }

  private static func ensureManualAccessibilityEnabled(appElement: AXUIElement, pid: pid_t) {
    pidLock.lock()
    let alreadyEnabled = (manualAccessibilityPID == pid)
    if !alreadyEnabled {
      manualAccessibilityPID = pid
    }
    pidLock.unlock()
    guard !alreadyEnabled else { return }
    _ = AXUIElementSetAttributeValue(
      appElement,
      "AXManualAccessibility" as CFString,
      kCFBooleanTrue
    )
  }

  private static func resetManualAccessibilityCache(for pid: pid_t) {
    pidLock.lock()
    if manualAccessibilityPID == pid {
      manualAccessibilityPID = 0
    }
    pidLock.unlock()
  }

  /// Walks up from a bottom-area hit element to locate the enclosing footer or approval card container.
  private static func findFooterAncestor(
    of start: AXUIElement,
    within window: AXUIElement,
    windowFrame winFrame: CGRect
  ) -> AXUIElement? {
    var current: AXUIElement = start
    var bestCandidate: AXUIElement?
    for _ in 0..<14 {
      if CFEqual(current, window) { break }
      if let node = readNode(current) {
        if node.role == "AXWebArea" { break }
        if node.classes.contains(where: {
          $0.hasPrefix("footer-") || $0.contains("approval") || $0.contains("permission")
        }) {
          return current
        }
        if let box = elementBounds(current),
          box.width >= 260,
          box.height >= 70,
          box.height <= min(420, winFrame.height * 0.65)
        {
          bestCandidate = current
        }
      }
      guard let parent = copyAttribute(current, kAXParentAttribute),
        CFGetTypeID(parent) == AXUIElementGetTypeID()
      else { break }
      current = parent as! AXUIElement
    }
    return bestCandidate
  }

  private struct WindowScanResult {
    var controls: [CapturedControl]
    var visited: Int
    var webAreaFound: Bool
    var footerFound: Bool
    var sampleButtons: [String]
  }

  private static func scanSubtree(
    _ root: AXUIElement,
    windowFrame winFrame: CGRect,
    inWeb initialInWeb: Bool,
    inFooter initialInFooter: Bool,
    deadline: TimeInterval,
    maxNodes: Int
  ) -> WindowScanResult {
    var controls: [CapturedControl] = []
    var sampleButtons: [String] = []
    var visited = 0
    var webAreaFound = initialInWeb
    var footerFound = initialInFooter

    // DFS stack: (element, inWebArea, inFooter, depth)
    var stack: [(AXUIElement, Bool, Bool, Int)] = [(root, initialInWeb, initialInFooter, 0)]

    while let (element, inWeb, inFooter, depth) = stack.popLast() {
      guard visited < maxNodes, ProcessInfo.processInfo.systemUptime < deadline else { break }
      visited += 1
      guard let node = readNode(element) else { continue }

      var nextInWeb = inWeb
      if node.role == "AXWebArea" {
        if !inWeb {
          webAreaFound = true
          nextInWeb = true
        } else {
          // Skip nested iframes/sub-webareas to stay fast.
          continue
        }
      }

      // Skip huge transcript history, sidebars & inspector landmarks — permission cards live in main footer.
      if !inFooter && nextInWeb {
        if node.classes.contains(where: {
          $0.hasPrefix("transcriptContent-") || $0.hasPrefix("sidebar-")
        }) {
          continue
        }
        if node.role == "AXOutline" || node.role == "AXList" {
          continue
        }
        if node.subrole == "AXLandmarkNavigation" || node.subrole == "AXLandmarkComplementary" {
          continue
        }
        // Geometry prune for top-level layout panes: skip left sidebar & right inspector even if
        // Codex renames CSS classes or omits ARIA landmark roles.
        if depth <= 9,
          winFrame.width >= 760,
          node.role == "AXGroup",
          let box = elementBounds(element)
        {
          let isLeftSidebar = box.maxX <= winFrame.minX + 275 && box.width <= 290
          let isRightInspector = box.minX >= winFrame.maxX - 310 && box.width <= 320
          if isLeftSidebar || isRightInspector {
            continue
          }
        }
      }

      let nextInFooter =
        inFooter
        || (nextInWeb
          && node.classes.contains(where: {
            $0.hasPrefix("footer-") || $0.contains("approval") || $0.contains("permission")
          }))
      if nextInFooter && !inFooter {
        footerFound = true
      }

      switch node.role {
      case "AXButton":
        let label = resolveButtonLabel(node)
        if !label.isEmpty {
          if sampleButtons.count < 8 && !sampleButtons.contains(label) {
            sampleButtons.append(label)
          }
          let snap = OlloAXControlSnapshot(
            index: controls.count,
            role: "AXButton",
            label: label,
            value: node.value.isEmpty ? nil : node.value,
            isEnabled: node.isEnabled,
            isSelected: false,
            domIdentifier: nil
          )
          controls.append(CapturedControl(element: element, snapshot: snap, inFooter: nextInFooter))
        }
        continue

      case "AXStaticText", "AXHeading":
        let text = node.value.isEmpty ? (node.title.isEmpty ? node.description : node.title) : node.value
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
          let snap = OlloAXControlSnapshot(
            index: controls.count,
            role: node.role,
            label: trimmed,
            value: trimmed,
            isEnabled: node.isEnabled,
            isSelected: false,
            domIdentifier: nil
          )
          controls.append(CapturedControl(element: element, snapshot: snap, inFooter: nextInFooter))
        }
        continue

      case "AXLink":
        if nextInFooter {
          let label = resolveButtonLabel(node)
          if !label.isEmpty {
            let snap = OlloAXControlSnapshot(
              index: controls.count,
              role: "AXStaticText",
              label: label,
              value: label,
              isEnabled: node.isEnabled,
              isSelected: false,
              domIdentifier: nil
            )
            controls.append(CapturedControl(element: element, snapshot: snap, inFooter: true))
          }
        }
        continue

      case "AXImage", "AXScrollBar":
        continue

      default:
        break
      }

      guard depth < 40 else { continue }
      // Always preserve natural top-to-bottom DOM order so prompt text precedes buttons in BOTH
      // Phase 0 (foreground hit-test) and Phase 1 (background tree walk).
      for child in node.children.reversed() {
        stack.append((child, nextInWeb, nextInFooter, depth + 1))
      }
    }

    return WindowScanResult(
      controls: controls,
      visited: visited,
      webAreaFound: webAreaFound,
      footerFound: footerFound,
      sampleButtons: sampleButtons
    )
  }

  private static func buildLiveCard(
    from captured: [CapturedControl],
    windowTitle: String,
    appPID: pid_t,
    window: AXUIElement
  ) -> OlloCodexLiveApprovalCard? {
    guard !captured.isEmpty else { return nil }
    let snapshots = captured.enumerated().map { idx, item in
      OlloAXControlSnapshot(
        index: idx,
        role: item.snapshot.role,
        label: item.snapshot.label,
        value: item.snapshot.value,
        isEnabled: item.snapshot.isEnabled,
        isSelected: item.snapshot.isSelected,
        domIdentifier: item.snapshot.domIdentifier
      )
    }
    guard let parsed = parseApprovalControls(snapshots),
      parsed.allowIndex < captured.count
    else { return nil }

    let allowEl = captured[parsed.allowIndex].element
    let denyEl = parsed.denyIndex.flatMap { $0 < captured.count ? captured[$0].element : nil }
    let fingerprint = canonicalFingerprint(
      windowTitle: windowTitle,
      scopeLabel: parsed.scopeLabel,
      targetText: parsed.targetText
    )
    return OlloCodexLiveApprovalCard(
      id: fingerprint,
      windowTitle: windowTitle,
      scopeLabel: parsed.scopeLabel,
      targetText: parsed.targetText,
      appPID: appPID,
      windowElement: window,
      allowButton: allowEl,
      denyButton: denyEl
    )
  }

  /// Deterministic approval identity that remains identical across Phase 0 and Phase 1 scans
  /// even if trailing helper lines vary slightly between probes.
  static func canonicalFingerprint(
    windowTitle: String,
    scopeLabel: String,
    targetText: String
  ) -> String {
    let lines = targetText
      .components(separatedBy: .newlines)
      .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
      .filter { !$0.isEmpty }
    let anchor = lines.first(where: { looksLikeApprovalPrompt($0) }) ?? lines.first ?? ""
    let normTitle = windowTitle.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    let raw = "\(normTitle)|\(scopeLabel)|\(anchor)"
    var hash: UInt64 = 14_695_981_039_346_656_037
    for byte in raw.utf8 {
      hash ^= UInt64(byte)
      hash &*= 1_099_511_628_211
    }
    return String(format: "codex-ax-%016llx", hash)
  }

  /// Extracts visible label for a Chromium `<button>`, falling back to nested `AXStaticText` children
  /// (common for `<button><span>允许一次</span><kbd>↵</kbd></button>`).
  private static func resolveButtonLabel(_ node: NodeSnapshot) -> String {
    let direct = [node.title, node.description, node.value]
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .first(where: { !$0.isEmpty })
    if let direct { return direct }

    var parts: [String] = []
    var stack: [(AXUIElement, Int)] = node.children.reversed().map { ($0, 1) }
    var seen = 0
    while let (child, depth) = stack.popLast(), seen < 16 {
      seen += 1
      guard let childNode = readNode(child) else { continue }
      let text = [childNode.value, childNode.title, childNode.description]
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .first(where: { !$0.isEmpty })
      if let text, !parts.contains(text) {
        parts.append(text)
      }
      if depth < 4 {
        for grand in childNode.children.reversed() {
          stack.append((grand, depth + 1))
        }
      }
    }
    return parts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func readNode(_ element: AXUIElement) -> NodeSnapshot? {
    var values: CFArray?
    guard AXUIElementCopyMultipleAttributeValues(element, Self.nodeAttributeKeys, [], &values) == .success,
      let row = values as? [Any],
      row.count == 9,
      let role = row[0] as? String
    else { return nil }

    return NodeSnapshot(
      element: element,
      role: role,
      subrole: row[1] as? String ?? "",
      title: row[2] as? String ?? "",
      description: row[3] as? String ?? "",
      value: row[4] as? String ?? "",
      classes: Set(row[5] as? [String] ?? []),
      children: row[6] as? [AXUIElement] ?? [],
      url: row[7] as? URL,
      isEnabled: (row[8] as? Bool) ?? true
    )
  }

  // MARK: - Window-Targeted CGEvent Click (Chromium React-safe)

  private static func postWindowClick(
    button: AXUIElement,
    window: AXUIElement,
    pid: pid_t
  ) -> Bool {
    guard CGPreflightPostEventAccess(),
      let windowFrame = elementBounds(window),
      let buttonFrame = elementBounds(button),
      let winNumber = windowNumber(for: windowFrame, pid: pid)
    else { return false }

    let point = CGPoint(x: buttonFrame.midX, y: buttonFrame.midY)
    guard windowFrame.contains(point) else { return false }

    let makeEvents = { () -> (CGEvent, CGEvent)? in
      guard let primary = NSScreen.screens.first else { return nil }
      let encoded = CGPoint(
        x: point.x - windowFrame.minX,
        y: primary.frame.height - (point.y - windowFrame.minY)
      )
      let ts = ProcessInfo.processInfo.systemUptime

      func makeMouseEvent(_ type: NSEvent.EventType) -> CGEvent? {
        guard let ev = NSEvent.mouseEvent(
          with: type,
          location: encoded,
          modifierFlags: [],
          timestamp: ts,
          windowNumber: winNumber,
          context: nil,
          eventNumber: 0,
          clickCount: 1,
          pressure: type == .leftMouseDown ? 1 : 0
        )?.cgEvent?.copy() else { return nil }
        ev.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(winNumber))
        ev.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(winNumber))
        return ev
      }

      guard let down = makeMouseEvent(.leftMouseDown),
        let up = makeMouseEvent(.leftMouseUp)
      else { return nil }
      return (down, up)
    }

    let events: (CGEvent, CGEvent)? =
      Thread.isMainThread ? makeEvents() : DispatchQueue.main.sync(execute: makeEvents)
    guard let (down, up) = events else { return false }

    down.postToPid(pid)
    usleep(20_000)
    up.postToPid(pid)
    return true
  }

  private static func isButtonStillLive(_ button: AXUIElement) -> Bool {
    guard let enabled = copyAttribute(button, kAXEnabledAttribute) as? Bool, enabled else {
      return false
    }
    return elementBounds(button) != nil
  }

  private static func elementBounds(_ element: AXUIElement) -> CGRect? {
    guard let posVal = copyAttribute(element, kAXPositionAttribute),
      CFGetTypeID(posVal) == AXValueGetTypeID(),
      let sizeVal = copyAttribute(element, kAXSizeAttribute),
      CFGetTypeID(sizeVal) == AXValueGetTypeID()
    else { return nil }
    var origin = CGPoint.zero
    var size = CGSize.zero
    guard AXValueGetValue(posVal as! AXValue, .cgPoint, &origin),
      AXValueGetValue(sizeVal as! AXValue, .cgSize, &size),
      origin.x.isFinite, origin.y.isFinite,
      size.width.isFinite, size.height.isFinite,
      size.width > 0, size.height > 0
    else { return nil }
    return CGRect(origin: origin, size: size)
  }

  private static func windowNumber(for frame: CGRect, pid: pid_t) -> Int? {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
    let matches = (list as? [[String: Any]] ?? []).compactMap { info -> Int? in
      guard info[kCGWindowOwnerPID as String] as? Int == Int(pid),
        info[kCGWindowLayer as String] as? Int == 0,
        let dict = info[kCGWindowBounds as String] as? NSDictionary,
        let rect = CGRect(dictionaryRepresentation: dict),
        abs(rect.minX - frame.minX) <= 2,
        abs(rect.minY - frame.minY) <= 2,
        abs(rect.width - frame.width) <= 2,
        abs(rect.height - frame.height) <= 2
      else { return nil }
      return info[kCGWindowNumber as String] as? Int
    }
    return matches.first
  }

  private static func copyAttribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success ? value : nil
  }

  // MARK: - Label Classification

  private static func normalizedButtonText(_ raw: String) -> String {
    var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let stripTokens = ["↵", "⏎", "↩", "⎋", "Esc", "ESC", "Enter", "Return"]
    for token in stripTokens {
      text = text.replacingOccurrences(of: token, with: "")
    }
    return text.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func classifyAllowButtonLabel(_ raw: String) -> String? {
    let clean = normalizedButtonText(raw)
    let lower = clean.lowercased()
    switch clean {
    case "允许一次", "仅本次允许", "本次允许", "允许", "批准", "同意", "是":
      return clean == "允许" ? "允许一次" : clean
    case "本会话允许", "在此会话中允许", "在此对话中允许":
      return "本会话允许"
    case "始终允许", "总是允许":
      return "始终允许"
    default:
      break
    }
    switch lower {
    case "allow once", "allow", "approve", "accept", "yes", "yes, allow once":
      return "允许一次"
    case "allow for session", "allow in session", "allow for conversation":
      return "本会话允许"
    case "always allow":
      return "始终允许"
    default:
      return nil
    }
  }

  private static func isDenyButtonLabel(_ raw: String) -> Bool {
    let clean = normalizedButtonText(raw)
    let lower = clean.lowercased()
    return ["拒绝", "取消", "不同意", "跳过", "否"].contains(clean)
      || ["deny", "decline", "reject", "cancel", "no", "skip"].contains(lower)
  }

  private static func isPermissionHeaderText(_ text: String) -> Bool {
    let lower = text.lowercased()
    return ["权限", "审批", "确认", "运行时权限", "命令审批", "文件审批"].contains(text)
      || ["permission", "permissions", "approval", "confirm"].contains(lower)
  }

  private static func looksLikeApprovalPrompt(_ text: String) -> Bool {
    guard !text.isEmpty else { return false }
    let lower = text.lowercased()
    return text.contains("允许")
      || text.contains("权限")
      || text.contains("编辑")
      || text.contains("写入")
      || text.contains("运行")
      || text.contains("执行")
      || lower.contains("allow")
      || lower.contains("permission")
      || lower.contains("approve")
      || lower.contains("edit")
      || lower.contains("command")
  }

  private static func preferredText(from item: OlloAXControlSnapshot) -> String {
    let candidate = (item.value?.isEmpty == false ? item.value! : item.label)
    return candidate.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
