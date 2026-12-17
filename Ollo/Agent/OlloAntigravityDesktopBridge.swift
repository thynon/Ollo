import AppKit
import ApplicationServices
import Foundation

enum OlloAntigravityJumpResult: Equatable, Sendable {
  case jumped
  case needsAccessibility
  case appNotRunning
  case conversationNotFound
}

enum OlloAntigravityApprovalScope: String, Equatable, Sendable {
  case once = "Allow once"
  case conversation = "Allow for conversation"
  case project = "Allow in project"
  case workspace = "Allow in workspace"
  case always = "Always allow"

  var localizedLabel: String {
    switch self {
    case .once: "仅本次允许"
    case .conversation: "本会话允许"
    case .project: "此项目允许"
    case .workspace: "此工作区允许"
    case .always: "始终允许"
    }
  }

  static func fromButtonLabel(_ raw: String) -> OlloAntigravityApprovalScope? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if let direct = Self(rawValue: trimmed) { return direct }
    switch trimmed {
    case "允许一次", "仅本次允许", "本次允许", "Allow", "允许":
      return .once
    case "本会话允许", "在此对话中允许", "在本次对话中允许", "在此会话中允许":
      return .conversation
    case "此项目允许", "在此项目中允许":
      return .project
    case "此工作区允许", "在此工作区中允许":
      return .workspace
    case "始终允许", "总是允许":
      return .always
    default:
      return nil
    }
  }
}

struct OlloAXControlSnapshot: Equatable {
  let index: Int
  let role: String
  let label: String
  let value: String?
  let isEnabled: Bool
  let isSelected: Bool
  let domIdentifier: String?
}

struct OlloParsedDesktopCard: Equatable {
  enum Kind: Equatable {
    case approval(
      scope: OlloAntigravityApprovalScope,
      targetText: String,
      allowControlIndex: Int,
      denyControlIndex: Int
    )
    case question(
      title: String,
      options: [(label: String, radioIndex: Int)],
      writeInRadioIndex: Int,
      textFieldIndex: Int,
      submitIndex: Int
    )

    static func == (lhs: Kind, rhs: Kind) -> Bool {
      switch (lhs, rhs) {
      case let (.approval(ls, lt, la, ld), .approval(rs, rt, ra, rd)):
        return ls == rs && lt == rt && la == ra && ld == rd
      case let (.question(lt, lo, lw, lf, ls), .question(rt, ro, rw, rf, rs)):
        return lt == rt
          && lo.count == ro.count
          && zip(lo, ro).allSatisfy { $0.label == $1.label && $0.radioIndex == $1.radioIndex }
          && lw == rw && lf == rf && ls == rs
      default:
        return false
      }
    }
  }

  let conversationID: UUID
  let kind: Kind

  var fingerprint: String {
    switch kind {
    case let .approval(scope, targetText, _, _):
      return "approval|\(conversationID.uuidString.lowercased())|\(scope.rawValue)|\(targetText.hashValue)"
    case let .question(title, options, _, _, _):
      let opts = options.map(\.label).joined(separator: "\u{1F}")
      return "question|\(conversationID.uuidString.lowercased())|\(title.hashValue)|\(opts.hashValue)"
    }
  }

  func toPendingInteraction() -> OlloAgentPendingInteraction {
    switch kind {
    case let .approval(scope, targetText, _, _):
      return OlloAgentPendingInteraction(
        id: fingerprint,
        conversationID: conversationID,
        kind: .approval(scopeLabel: scope.localizedLabel, targetText: targetText, canDeny: true)
      )
    case let .question(title, options, _, _, _):
      return OlloAgentPendingInteraction(
        id: fingerprint,
        conversationID: conversationID,
        kind: .question(title: title, options: options.map(\.label), allowsWriteIn: true)
      )
    }
  }
}

struct OlloLiveDesktopCard {
  let parsed: OlloParsedDesktopCard
  let rootElement: AXUIElement
  let controlElements: [AXUIElement]
  let surfaceKind: OlloAntigravityDesktopBridge.SurfaceKind
}

struct OlloDesktopScanDiagnostics: Equatable, Sendable {
  let scannedAt: Date
  let accessibilityTrusted: Bool
  let appRunning: Bool
  let windowCount: Int
  let webAreaURLs: [String]
  let matchedConversations: [String]
  let candidateSurfaces: Int
  let parsedCardCount: Int
  let sampleButtonLabels: [String]
  let rejectionNotes: [String]

  func hasSameContent(as other: OlloDesktopScanDiagnostics) -> Bool {
    accessibilityTrusted == other.accessibilityTrusted
      && appRunning == other.appRunning
      && windowCount == other.windowCount
      && webAreaURLs == other.webAreaURLs
      && matchedConversations == other.matchedConversations
      && candidateSurfaces == other.candidateSurfaces
      && parsedCardCount == other.parsedCardCount
      && sampleButtonLabels == other.sampleButtonLabels
      && rejectionNotes == other.rejectionNotes
  }

  var summaryLine: String {
    if !accessibilityTrusted {
      return "辅助功能未授权（无法读取 Antigravity 窗口）"
    }
    if !appRunning {
      return "Antigravity 未运行"
    }
    var parts = ["窗口 \(windowCount)", "页面 \(webAreaURLs.count)", "对话页 \(matchedConversations.count)"]
    if parsedCardCount > 0 {
      parts.append("识别到 \(parsedCardCount) 张审批/问答卡")
    } else if candidateSurfaces > 0 {
      let reason = rejectionNotes.first.map { "（\($0)）" } ?? ""
      parts.append("发现 \(candidateSurfaces) 个候选容器但未匹配规则\(reason)")
    } else {
      parts.append("当前无待审批卡片")
    }
    return parts.joined(separator: " · ")
  }
}

struct OlloDesktopScanOutcome {
  let cards: [UUID: OlloLiveDesktopCard]
  let diagnostics: OlloDesktopScanDiagnostics
}

enum OlloAntigravityDesktopBridge {
  static let bundleIdentifier = OlloAgentProvider.antigravity.bundleIdentifier
  private static let pidLock = NSLock()
  private static var manualAccessibilityPID: pid_t = 0
  private static let jumpFields = [kAXRoleAttribute, kAXURLAttribute, kAXChildrenAttribute] as CFArray
  private static let scanFields = [kAXRoleAttribute, kAXURLAttribute, "AXDOMClassList", kAXChildrenAttribute] as CFArray

  private static func ensureManualAccessibilityEnabled(appElement: AXUIElement, pid: pid_t) {
    pidLock.lock()
    let alreadyEnabled = (manualAccessibilityPID == pid)
    if !alreadyEnabled {
      manualAccessibilityPID = pid
    }
    pidLock.unlock()
    guard !alreadyEnabled else { return }
    _ = AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
  }

  enum SurfaceKind: Equatable {
    case inlinePermission
    case questionnaire
    case genericCandidate

    init?(domClasses: Set<String>) {
      if domClasses.isSuperset(of: ["no-focus-agent-input", "border-warning/40", "bg-card", "rounded-xl"]) {
        self = .inlinePermission
      } else if domClasses.isSuperset(of: ["no-focus-agent-input", "outline-none", "no-focus-ring", "flex-col"]) {
        self = .questionnaire
      } else if domClasses.contains("no-focus-agent-input") {
        self = .genericCandidate
      } else {
        return nil
      }
    }
  }

  static var isAccessibilityTrusted: Bool {
    AXIsProcessTrusted()
  }

  static var currentAppBundleURL: URL {
    Bundle.main.bundleURL
  }

  static func revealCurrentAppInFinder(bundleURL: URL = Bundle.main.bundleURL) {
    NSWorkspace.shared.activateFileViewerSelecting([bundleURL])
  }

  static func openAccessibilitySettings(prompt: Bool = false) {
    if prompt {
      let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
      _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }
    if let url = URL(
      string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    ) {
      NSWorkspace.shared.open(url)
    }
  }

  static func extractConversationUUID(from url: URL?) -> UUID? {
    guard let url else { return nil }
    let scheme = url.scheme?.lowercased() ?? ""
    guard scheme == "https" || scheme == "http" else { return nil }
    let host = url.host?.lowercased() ?? ""
    guard host == "127.0.0.1" || host == "localhost" else { return nil }
    guard url.port != nil, url.user == nil, url.password == nil else { return nil }

    let components = url.pathComponents
    if let cIndex = components.firstIndex(where: { $0.lowercased() == "c" }),
      components.indices.contains(cIndex + 1),
      let uuid = UUID(uuidString: components[cIndex + 1])
    {
      return uuid
    }
    return nil
  }

  static func matchesConversationURL(_ url: URL?, conversationID: UUID) -> Bool {
    extractConversationUUID(from: url) == conversationID
  }

  // MARK: - Pure Control Parsers (Unit-Testable, EN + zh-CN)

  static func parseInlinePermission(
    controls: [OlloAXControlSnapshot],
    conversationID: UUID
  ) -> OlloParsedDesktopCard? {
    let staticTexts = controls.filter { $0.role == "AXStaticText" }.map {
      ($0.value ?? $0.label).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let hasRuntimeHeading = staticTexts.contains(where: isRuntimePermissionHeading)
    let hasScopeGroup = controls.contains(where: {
      $0.role == "AXRadioGroup" && isPermissionScopeGroupLabel($0.label)
    })
    guard hasRuntimeHeading || hasScopeGroup,
      !controls.contains(where: { $0.role == "AXButton" && $0.label.hasPrefix("Open Subagent:") })
    else { return nil }

    let enabledButtons = controls.filter { $0.role == "AXButton" && $0.isEnabled }
    let allowButtons = enabledButtons.filter { OlloAntigravityApprovalScope.fromButtonLabel($0.label) != nil }
    let denyButtons = enabledButtons.filter { isDenyButtonLabel($0.label) }
    guard allowButtons.count == 1,
      denyButtons.count == 1,
      let scope = OlloAntigravityApprovalScope.fromButtonLabel(allowButtons[0].label)
    else { return nil }

    let selectedRadios = controls.filter { $0.role == "AXRadioButton" && $0.isSelected && $0.isEnabled }
    guard selectedRadios.count <= 1 else { return nil }
    if scope != .once && (selectedRadios.first?.label.isEmpty != false) {
      return nil
    }

    let textAreas = controls.filter { $0.role == "AXTextArea" }
    guard textAreas.allSatisfy({ isPermissionTargetFieldLabel($0.label) && $0.value?.isEmpty == false }) else {
      return nil
    }

    let descriptionParts = controls.prefix { $0.role != "AXRadioGroup" }.compactMap { item -> String? in
      if item.role == "AXTextArea", isPermissionTargetFieldLabel(item.label) { return item.value }
      guard item.role == "AXStaticText" else { return nil }
      let text = (item.value ?? item.label).trimmingCharacters(in: .whitespacesAndNewlines)
      return text.isEmpty || isRuntimePermissionHeading(text) ? nil : text
    }
    guard !descriptionParts.isEmpty else { return nil }

    let fullText = (descriptionParts + selectedRadios.map(\.label)).joined(separator: "\n")
    guard !fullText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      fullText.utf8.count <= 48_000
    else { return nil }

    return OlloParsedDesktopCard(
      conversationID: conversationID,
      kind: .approval(
        scope: scope,
        targetText: fullText,
        allowControlIndex: allowButtons[0].index,
        denyControlIndex: denyButtons[0].index
      )
    )
  }

  static func parseQuestionnairePermission(
    controls: [OlloAXControlSnapshot],
    conversationID: UUID
  ) -> OlloParsedDesktopCard? {
    guard let groupIndex = controls.firstIndex(where: { $0.role == "AXRadioGroup" }),
      controls[(groupIndex + 1)...].allSatisfy({ $0.role != "AXRadioGroup" })
    else { return nil }

    let header = controls[..<groupIndex]
    let choices = controls[groupIndex...]

    let headerEditors = header.filter { $0.role == "AXTextArea" }
    guard headerEditors.count == 1,
      let target = headerEditors[0].value,
      !target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      choices.filter({ $0.role == "AXTextArea" }).allSatisfy({ ($0.value ?? "").isEmpty })
    else { return nil }

    let radios = choices.filter { $0.role == "AXRadioButton" }
    let selected = radios.filter(\.isSelected)
    guard selected.count == 1,
      selected[0].isEnabled,
      let scope = commandPermissionScope(fromOption: selected[0].label),
      radios.contains(where: { isNegativePermissionOption($0.label) })
    else { return nil }

    let enabledButtons = choices.filter { $0.role == "AXButton" && $0.isEnabled }
    let submitButtons = enabledButtons.filter { isSubmitLabel($0.label) }
    let skipButtons = enabledButtons.filter { isSkipOrDenyLabel($0.label) }
    guard submitButtons.count == 1, skipButtons.count == 1 else { return nil }

    let details = header.compactMap { item -> String? in
      if item.role == "AXTextArea" { return target }
      guard item.role == "AXStaticText" else { return nil }
      let text = (item.value ?? item.label).trimmingCharacters(in: .whitespacesAndNewlines)
      return text.isEmpty ? nil : text
    }
    guard details.count > 1 else { return nil }

    let combined = (details + [stripNumericPrefix(selected[0].label)]).joined(separator: "\n")
    guard combined.utf8.count <= 48_000 else { return nil }

    return OlloParsedDesktopCard(
      conversationID: conversationID,
      kind: .approval(
        scope: scope,
        targetText: combined,
        allowControlIndex: submitButtons[0].index,
        denyControlIndex: skipButtons[0].index
      )
    )
  }

  static func parseSingleChoiceQuestion(
    controls: [OlloAXControlSnapshot],
    conversationID: UUID
  ) -> OlloParsedDesktopCard? {
    let buttons = controls.filter { $0.role == "AXButton" }
    guard buttons.filter({ isCollapseQuestionnaireLabel($0.label) }).count == 1,
      !buttons.contains(where: { isMultiPageButtonLabel($0.label) }),
      !controls.contains(where: { $0.role == "AXCheckBox" || isPermissionTargetFieldLabel($0.label) }),
      let groupIndex = controls.firstIndex(where: { $0.role == "AXRadioGroup" }),
      controls.filter({ $0.role == "AXRadioGroup" }).count == 1
    else { return nil }

    let headings = controls[..<groupIndex]
      .filter { $0.role == "AXStaticText" }
      .compactMap { ($0.value ?? $0.label).trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    let radios = controls[groupIndex...].filter { $0.role == "AXRadioButton" }
    let fields = controls.filter { $0.role == "AXTextArea" }
    let submits = buttons.filter { isSubmitLabel($0.label) }

    guard !headings.isEmpty,
      (2...33).contains(radios.count),
      fields.count == 1,
      fields[0].isEnabled,
      submits.count == 1,
      radios.allSatisfy(\.isEnabled),
      let writeIn = radios.last,
      let writeInDomID = writeIn.domIdentifier,
      writeInDomID.hasPrefix("ask-opt-"),
      writeInDomID.hasSuffix("-__write_in__")
    else { return nil }

    let prefix = String(writeInDomID.dropLast("__write_in__".count))
    let choiceRadios = Array(radios.dropLast())
    guard
      choiceRadios.allSatisfy({
        $0.domIdentifier?.hasPrefix(prefix) == true && !$0.label.isEmpty && $0.label.utf8.count <= 2048
      }),
      Set(radios.compactMap(\.domIdentifier)).count == radios.count,
      Set(choiceRadios.map(\.label)).count == choiceRadios.count
    else { return nil }

    let title = headings.joined(separator: "\n")
    guard title.utf8.count <= 4096 else { return nil }

    return OlloParsedDesktopCard(
      conversationID: conversationID,
      kind: .question(
        title: title,
        options: choiceRadios.map { ($0.label, $0.index) },
        writeInRadioIndex: writeIn.index,
        textFieldIndex: fields[0].index,
        submitIndex: submits[0].index
      )
    )
  }

  private static func isRuntimePermissionHeading(_ text: String) -> Bool {
    ["Runtime permission", "运行时权限", "权限请求"].contains(text)
  }

  private static func isPermissionScopeGroupLabel(_ label: String) -> Bool {
    ["Permission approval scope", "权限审批范围", "审批范围"].contains(label.trimmingCharacters(in: .whitespacesAndNewlines))
  }

  private static func isPermissionTargetFieldLabel(_ label: String) -> Bool {
    let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
    if ["Edit permission target", "编辑权限目标", "编辑命令", "编辑目标"].contains(trimmed) {
      return true
    }
    return trimmed.localizedCaseInsensitiveContains("permission target")
      || trimmed.contains("权限目标")
  }

  private static func isDenyButtonLabel(_ label: String) -> Bool {
    ["Deny", "Reject", "拒绝", "不允许"].contains(label.trimmingCharacters(in: .whitespacesAndNewlines))
  }

  private static func isSkipOrDenyLabel(_ label: String) -> Bool {
    ["Skip", "Deny", "跳过", "拒绝"].contains(label.trimmingCharacters(in: .whitespacesAndNewlines))
  }

  private static func isSubmitLabel(_ label: String) -> Bool {
    let cleaned = label
      .replacingOccurrences(of: "↵", with: "")
      .replacingOccurrences(of: "⏎", with: "")
      .replacingOccurrences(of: "↩", with: "")
      .replacingOccurrences(of: "\u{FE0E}", with: "")
      .replacingOccurrences(of: "\u{FE0F}", with: "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return ["Submit", "提交", "确认"].contains(cleaned)
  }

  private static func isCollapseQuestionnaireLabel(_ label: String) -> Bool {
    ["Collapse questionnaire", "收起问卷", "收起问题", "折叠问卷"].contains(
      label.trimmingCharacters(in: .whitespacesAndNewlines)
    )
  }

  private static func isMultiPageButtonLabel(_ label: String) -> Bool {
    ["Previous question", "Next question", "Next", "上一题", "下一题", "下一步"].contains(
      label.trimmingCharacters(in: .whitespacesAndNewlines)
    )
  }

  private static func isNegativePermissionOption(_ label: String) -> Bool {
    let text = stripNumericPrefix(label)
    if text == "No" || text == "否" || text.hasPrefix("拒绝") { return true }
    if text.hasPrefix("No") {
      let rest = text.dropFirst(2).trimmingCharacters(in: .whitespacesAndNewlines)
      return rest.hasPrefix("(") || rest.hasPrefix("（")
    }
    if text.hasPrefix("否") {
      let rest = text.dropFirst(1).trimmingCharacters(in: .whitespacesAndNewlines)
      return rest.hasPrefix("(") || rest.hasPrefix("（")
    }
    return false
  }

  private static func stripNumericPrefix(_ label: String) -> String {
    var trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
    let withoutDigits = trimmed.drop(while: \.isNumber)
    if withoutDigits.count < trimmed.count {
      trimmed = String(withoutDigits)
      if let first = trimmed.first, [".", "、", ")", "）"].contains(first) {
        trimmed.removeFirst()
      }
      trimmed = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return trimmed
  }

  private static func commandPermissionScope(fromOption label: String) -> OlloAntigravityApprovalScope? {
    let text = stripNumericPrefix(label)
    if [
      "Yes, allow this time",
      "是，仅本次允许",
      "是, 仅本次允许",
      "仅本次允许",
      "是，允许本次",
      "是, 允许本次",
    ].contains(text) {
      return .once
    }
    let enPrefix = "Yes, and always allow '"
    if text.hasPrefix(enPrefix) {
      let remainder = text.dropFirst(enPrefix.count)
      if remainder.hasSuffix("' in this conversation"), remainder.count > "' in this conversation".count {
        return .conversation
      }
      if remainder.hasSuffix("'"), remainder.count > 1 {
        return .always
      }
    }
    if text.contains("本会话") || text.contains("此对话") {
      return .conversation
    }
    if text.contains("始终允许") || text.contains("总是允许") {
      return .always
    }
    return nil
  }

  // MARK: - Live Accessibility Tree Operations

  static func jumpToConversation(uuid: UUID) -> OlloAntigravityJumpResult {
    let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
    guard let app = apps.first else { return .appNotRunning }
    guard AXIsProcessTrusted() else {
      app.activate(options: [])
      return .needsAccessibility
    }

    let root = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(root, 0.15)
    ensureManualAccessibilityEnabled(appElement: root, pid: app.processIdentifier)

    guard let windows = copyAttribute(root, kAXWindowsAttribute) as? [AXUIElement] else {
      return .conversationNotFound
    }

    let deadline = ProcessInfo.processInfo.systemUptime + 2.0
    let fields = Self.jumpFields

    for window in windows {
      var stack: [(AXUIElement, URL?)] = [(window, nil)]
      while let (element, webOrigin) = stack.popLast() {
        guard ProcessInfo.processInfo.systemUptime < deadline else { return .conversationNotFound }
        guard let row = copyAttributes(element, fields),
          let role = row[0] as? String
        else { continue }

        var origin = webOrigin
        if role == "AXWebArea" {
          guard webOrigin == nil,
            let url = row[1] as? URL,
            let host = url.host?.lowercased(),
            host == "127.0.0.1" || host == "localhost"
          else { continue }
          origin = url
        }

        if let origin,
          role == "AXLink",
          let linkURL = row[1] as? URL,
          linkURL.port == origin.port,
          matchesConversationURL(linkURL, conversationID: uuid)
        {
          if AXUIElementPerformAction(element, kAXPressAction as CFString) == .success {
            _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            _ = app.activate(options: [])
            return .jumped
          }
        }

        if let children = row[2] as? [AXUIElement],
          !["AXStaticText", "AXTextArea", "AXImage"].contains(role)
        {
          stack.append(contentsOf: children.reversed().map { ($0, origin) })
        }
      }
    }

    return .conversationNotFound
  }

  /// Scans all open Antigravity conversation web areas for pending approval/question cards.
  /// If `conversations` is non-empty, prioritizes those UUIDs; when `includeAnyOpenConversation` is true,
  /// also inspects any open `/c/<UUID>` conversation page even if a Hook event was missed.
  static func scanPendingCards(
    for conversations: Set<UUID>,
    includeAnyOpenConversation: Bool = true
  ) -> OlloDesktopScanOutcome {
    let now = Date()
    guard AXIsProcessTrusted() else {
      return OlloDesktopScanOutcome(
        cards: [:],
        diagnostics: OlloDesktopScanDiagnostics(
          scannedAt: now,
          accessibilityTrusted: false,
          appRunning: !NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty,
          windowCount: 0,
          webAreaURLs: [],
          matchedConversations: [],
          candidateSurfaces: 0,
          parsedCardCount: 0,
          sampleButtonLabels: [],
          rejectionNotes: []
        )
      )
    }

    let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
    guard let app = apps.first else {
      return OlloDesktopScanOutcome(
        cards: [:],
        diagnostics: OlloDesktopScanDiagnostics(
          scannedAt: now,
          accessibilityTrusted: true,
          appRunning: false,
          windowCount: 0,
          webAreaURLs: [],
          matchedConversations: [],
          candidateSurfaces: 0,
          parsedCardCount: 0,
          sampleButtonLabels: [],
          rejectionNotes: []
        )
      )
    }

    let root = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(root, 0.15)
    ensureManualAccessibilityEnabled(appElement: root, pid: app.processIdentifier)

    let windows = (copyAttribute(root, kAXWindowsAttribute) as? [AXUIElement]) ?? []
    let fields = Self.scanFields
    let deadline = ProcessInfo.processInfo.systemUptime + 1.8

    var found: [UUID: OlloLiveDesktopCard] = [:]
    var ambiguous: Set<UUID> = []
    var webAreaURLs: [String] = []
    var matchedConversations: [String] = []
    var candidateSurfaces = 0
    var sampleButtonLabels: [String] = []
    var rejectionNotes: [String] = []

    var stack: [(AXUIElement, UUID?, Bool)] = windows.map { ($0, nil, false) }
    while let (element, currentSession, inWebArea) = stack.popLast() {
      guard !Task.isCancelled, ProcessInfo.processInfo.systemUptime < deadline else { break }
      guard let row = copyAttributes(element, fields),
        let role = row[0] as? String
      else { continue }

      var session = currentSession
      if role == "AXWebArea" {
        guard !inWebArea else { continue }
        let pageURL = row[1] as? URL
        if let urlStr = pageURL?.absoluteString, webAreaURLs.count < 8 {
          webAreaURLs.append(urlStr)
        }
        guard let id = extractConversationUUID(from: pageURL),
          includeAnyOpenConversation || conversations.contains(id)
        else { continue }
        session = id
        let shortID = id.uuidString.lowercased()
        if !matchedConversations.contains(shortID) {
          matchedConversations.append(shortID)
        }
      }

      let classes = Set(row[2] as? [String] ?? [])
      if let session, let surface = SurfaceKind(domClasses: classes) {
        if surface != .genericCandidate {
          candidateSurfaces += 1
        }
        let (card, labels, note) = readLiveCardWithDiagnostics(
          from: element,
          surface: surface,
          conversationID: session,
          deadline: deadline
        )
        if sampleButtonLabels.count < 12 {
          for label in labels where !label.isEmpty && !sampleButtonLabels.contains(label) {
            sampleButtonLabels.append(label)
            if sampleButtonLabels.count >= 12 { break }
          }
        }
        if let card {
          if found.updateValue(card, forKey: session) != nil {
            ambiguous.insert(session)
          }
          continue
        }
        if surface != .genericCandidate {
          if let note, !note.isEmpty, rejectionNotes.count < 4, !rejectionNotes.contains(note) {
            rejectionNotes.append(note)
          }
          continue
        }
        // Generic `no-focus-agent-input` wrapper didn't parse directly; keep descending to inner cards.
      }

      if classes.contains("group/bubble")
        || ["AXStaticText", "AXTextArea", "AXButton", "AXLink", "AXImage"].contains(role)
      {
        continue
      }

      if let children = row[3] as? [AXUIElement] {
        stack.append(contentsOf: children.map { ($0, session, inWebArea || role == "AXWebArea") })
      }
    }

    for id in ambiguous { found.removeValue(forKey: id) }

    return OlloDesktopScanOutcome(
      cards: found,
      diagnostics: OlloDesktopScanDiagnostics(
        scannedAt: now,
        accessibilityTrusted: true,
        appRunning: true,
        windowCount: windows.count,
        webAreaURLs: webAreaURLs,
        matchedConversations: matchedConversations,
        candidateSurfaces: candidateSurfaces,
        parsedCardCount: found.count,
        sampleButtonLabels: sampleButtonLabels,
        rejectionNotes: rejectionNotes
      )
    )
  }

  static func performApproval(card: OlloLiveDesktopCard, allow: Bool) -> Bool {
    guard AXIsProcessTrusted(),
      let verified = revalidate(card: card),
      case let .approval(_, _, allowIdx, denyIdx) = verified.parsed.kind
    else { return false }

    let buttonIndex = allow ? allowIdx : denyIdx
    guard verified.controlElements.indices.contains(buttonIndex) else { return false }
    return AXUIElementPerformAction(verified.controlElements[buttonIndex], kAXPressAction as CFString) == .success
  }

  static func submitQuestionAnswer(card: OlloLiveDesktopCard, answer: String) async -> Bool {
    let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
    guard AXIsProcessTrusted(),
      !trimmed.isEmpty,
      trimmed.utf8.count <= 4096,
      let verified = revalidate(card: card),
      case let .question(_, options, writeInIdx, fieldIdx, submitIdx) = verified.parsed.kind
    else { return false }

    let matchedOption = options.first(where: { $0.label == trimmed })
    let targetRadioIdx = matchedOption?.radioIndex ?? writeInIdx

    guard verified.controlElements.indices.contains(targetRadioIdx),
      verified.controlElements.indices.contains(fieldIdx),
      verified.controlElements.indices.contains(submitIdx)
    else { return false }

    let radioEl = verified.controlElements[targetRadioIdx]
    let fieldEl = verified.controlElements[fieldIdx]
    let submitEl = verified.controlElements[submitIdx]

    let existingText = (copyAttribute(fieldEl, kAXValueAttribute) as? String) ?? ""
    if !existingText.isEmpty && !(matchedOption == nil && existingText == trimmed) {
      return false
    }

    let radioAlreadySelected = (copyAttribute(radioEl, kAXValueAttribute) as? NSNumber)?.boolValue == true
    if !radioAlreadySelected {
      guard AXUIElementPerformAction(radioEl, kAXPressAction as CFString) == .success else { return false }
    }

    if matchedOption == nil && existingText != trimmed {
      guard AXUIElementSetAttributeValue(fieldEl, kAXValueAttribute as CFString, trimmed as CFString) == .success
      else { return false }
    }

    for _ in 0..<8 {
      guard !Task.isCancelled, revalidate(card: card) != nil else { return false }
      let radioSelected = (copyAttribute(radioEl, kAXValueAttribute) as? NSNumber)?.boolValue == true
      let fieldMatches =
        matchedOption != nil || ((copyAttribute(fieldEl, kAXValueAttribute) as? String) == trimmed)
      let submitEnabled = (copyAttribute(submitEl, kAXEnabledAttribute) as? Bool) == true
      if radioSelected && fieldMatches && submitEnabled {
        return AXUIElementPerformAction(submitEl, kAXPressAction as CFString) == .success
      }
      try? await Task.sleep(for: .milliseconds(35))
    }

    return false
  }

  private static func revalidate(card: OlloLiveDesktopCard) -> OlloLiveDesktopCard? {
    guard let row = copyAttributes(card.rootElement, ["AXDOMClassList"] as CFArray),
      let surface = SurfaceKind(domClasses: Set(row[0] as? [String] ?? [])),
      surface == card.surfaceKind
    else { return nil }
    let (refreshed, _, _) = readLiveCardWithDiagnostics(
      from: card.rootElement,
      surface: surface,
      conversationID: card.parsed.conversationID,
      deadline: ProcessInfo.processInfo.systemUptime + 0.5
    )
    guard let refreshed, refreshed.parsed == card.parsed else { return nil }
    return refreshed
  }

  private static func readLiveCardWithDiagnostics(
    from root: AXUIElement,
    surface: SurfaceKind,
    conversationID: UUID,
    deadline: TimeInterval
  ) -> (OlloLiveDesktopCard?, [String], String?) {
    let fields = [
      kAXRoleAttribute,
      kAXTitleAttribute,
      kAXDescriptionAttribute,
      kAXValueAttribute,
      kAXEnabledAttribute,
      kAXChildrenAttribute,
      "AXDOMIdentifier",
    ] as CFArray

    var stack: [AXUIElement] = [root]
    var snapshots: [OlloAXControlSnapshot] = []
    var elements: [AXUIElement] = []

    while let current = stack.popLast() {
      guard snapshots.count < 256,
        ProcessInfo.processInfo.systemUptime < deadline,
        let row = copyAttributes(current, fields),
        let role = row[0] as? String,
        role != "AXWebArea"
      else { return (nil, [], "控件数超限或超时") }

      let title = row[1] as? String ?? ""
      let description = row[2] as? String ?? ""
      let snapshot = OlloAXControlSnapshot(
        index: snapshots.count,
        role: role,
        label: title.isEmpty ? description : title,
        value: row[3] as? String,
        isEnabled: row[4] as? Bool == true,
        isSelected: (row[3] as? NSNumber)?.boolValue == true,
        domIdentifier: row[6] as? String
      )
      snapshots.append(snapshot)
      elements.append(current)

      if let children = row[5] as? [AXUIElement] {
        stack.append(contentsOf: children.reversed())
      }
    }

    let buttonLabels = snapshots
      .filter { $0.role == "AXButton" || $0.role == "AXRadioButton" || $0.role == "AXTextArea" }
      .map { $0.label.isEmpty ? "[\($0.role)]" : $0.label }

    let parsed: OlloParsedDesktopCard?
    switch surface {
    case .inlinePermission:
      parsed = parseInlinePermission(controls: snapshots, conversationID: conversationID)
    case .questionnaire:
      parsed =
        parseQuestionnairePermission(controls: snapshots, conversationID: conversationID)
        ?? parseSingleChoiceQuestion(controls: snapshots, conversationID: conversationID)
    case .genericCandidate:
      parsed =
        parseInlinePermission(controls: snapshots, conversationID: conversationID)
        ?? parseQuestionnairePermission(controls: snapshots, conversationID: conversationID)
        ?? parseSingleChoiceQuestion(controls: snapshots, conversationID: conversationID)
    }

    guard let parsed else {
      let rolesSummary =
        "radios=\(snapshots.filter { $0.role == "AXRadioButton" }.count),buttons=\(snapshots.filter { $0.role == "AXButton" }.count),areas=\(snapshots.filter { $0.role == "AXTextArea" }.count)"
      return (nil, buttonLabels, rolesSummary)
    }
    return (
      OlloLiveDesktopCard(
        parsed: parsed,
        rootElement: root,
        controlElements: elements,
        surfaceKind: surface
      ),
      buttonLabels,
      nil
    )
  }

  private static func copyAttribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
    return value
  }

  private static func copyAttributes(_ element: AXUIElement, _ names: CFArray) -> [Any]? {
    var result: CFArray?
    guard AXUIElementCopyMultipleAttributeValues(element, names, [], &result) == .success,
      let array = result as? [Any],
      array.count == CFArrayGetCount(names)
    else { return nil }
    return array
  }
}
