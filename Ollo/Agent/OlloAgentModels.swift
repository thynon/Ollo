import AppKit
import SwiftUI

enum OlloAgentProviderEdition: String, CaseIterable, Identifiable, Codable, Sendable {
  case international
  case china

  var id: String { rawValue }

  var title: String {
    switch self {
    case .international: "国际版"
    case .china: "国内版"
    }
  }
}

enum OlloAgentProvider: String, CaseIterable, Identifiable, Codable, Sendable {
  case antigravity
  case codex
  case claude
  case cursor
  case windsurf
  case geminiCLI = "gemini-cli"
  case openCode = "opencode"
  case grokBuild = "grok-build"
  case openClaw = "openclaw"
  case hermes
  case pi
  case minimaxCode = "minimax-code"
  case kimiCode = "kimi-code"
  case deepseekHarness = "deepseek-harness"
  case ohMyPi = "oh-my-pi"
  case copilotCLI = "copilot-cli"
  case workBuddy = "workbuddy"
  case codeBuddyCLI = "codebuddy-cli"
  case zcode
  case qoderCLI = "qoder-cli"

  var id: String { rawValue }

  var supportsEditionToggle: Bool {
    self == .workBuddy || self == .qoderCLI
  }

  var displayName: String {
    displayName(for: .china)
  }

  func displayName(for edition: OlloAgentProviderEdition) -> String {
    switch self {
    case .antigravity: "Antigravity"
    case .codex: "Codex"
    case .claude: "Claude"
    case .cursor: "Cursor"
    case .windsurf: "Windsurf"
    case .geminiCLI: "Gemini CLI"
    case .openCode: "OpenCode"
    case .grokBuild: "Grok Build"
    case .openClaw: "OpenClaw"
    case .hermes: "Hermes"
    case .pi: "Pi"
    case .minimaxCode: "MiniMax Code"
    case .kimiCode: "Kimi Code"
    case .deepseekHarness: "DeepSeek Harness"
    case .ohMyPi: "Oh My Pi"
    case .copilotCLI: "GitHub Copilot CLI"
    case .workBuddy: "WorkBuddy"
    case .codeBuddyCLI: "CodeBuddy CLI"
    case .zcode: "ZCode"
    case .qoderCLI: edition == .china ? "Qoder CLI CN" : "Qoder CLI"
    }
  }

  var shortLabel: String {
    switch self {
    case .antigravity: "Antigravity"
    case .codex: "Codex"
    case .claude: "Claude"
    case .cursor: "Cursor"
    case .windsurf: "Windsurf"
    case .geminiCLI: "Gemini"
    case .openCode: "OpenCode"
    case .grokBuild: "Grok"
    case .openClaw: "OpenClaw"
    case .hermes: "Hermes"
    case .pi: "Pi"
    case .minimaxCode: "MiniMax"
    case .kimiCode: "Kimi"
    case .deepseekHarness: "DeepSeek"
    case .ohMyPi: "Oh My Pi"
    case .copilotCLI: "Copilot"
    case .workBuddy: "WorkBuddy"
    case .codeBuddyCLI: "CodeBuddy"
    case .zcode: "ZCode"
    case .qoderCLI: "Qoder"
    }
  }

  var bundleIdentifier: String {
    switch self {
    case .antigravity: "com.google.antigravity"
    case .codex: "com.openai.codex"
    case .claude: "com.anthropic.claudefordesktop"
    case .cursor: "com.todesktop.230313mzl4w4u92"
    case .windsurf: "com.exafunction.windsurf"
    case .openCode: "ai.opencode.desktop"
    case .deepseekHarness: "com.deepseek.dsh"
    case .workBuddy: "com.tencent.workbuddy"
    default: ""
    }
  }

  var userDefaultsEnabledKey: String {
    switch self {
    case .antigravity: "OlloAgent.antigravityEnabled"
    case .codex: "OlloAgent.codexEnabled"
    case .claude: "OlloAgent.claudeEnabled"
    case .cursor: "OlloAgent.cursorEnabled"
    case .windsurf: "OlloAgent.windsurfEnabled"
    case .geminiCLI: "OlloAgent.geminiCLIEnabled"
    case .openCode: "OlloAgent.openCodeEnabled"
    default: "OlloAgent.\(rawValue).enabled"
    }
  }

  var userDefaultsEditionKey: String {
    "OlloAgent.\(rawValue).edition"
  }

  var configDisplayName: String {
    switch self {
    case .openCode, .openClaw, .hermes: "\(displayName) 插件配置"
    case .pi, .ohMyPi: "\(displayName) 扩展配置"
    default: "\(displayName) Hook 配置"
    }
  }

  var badgeTint: Color {
    switch self {
    case .antigravity: Color(red: 0.36, green: 0.62, blue: 1.0)
    case .codex: Color(red: 0.44, green: 0.72, blue: 1.0)
    case .claude: Color(red: 0.92, green: 0.58, blue: 0.38)
    case .cursor: Color(red: 0.72, green: 0.76, blue: 0.88)
    case .windsurf: Color(red: 0.24, green: 0.82, blue: 0.68)
    case .geminiCLI: Color(red: 0.54, green: 0.60, blue: 1.0)
    case .openCode: Color(red: 0.48, green: 0.84, blue: 0.92)
    case .grokBuild: Color(red: 0.84, green: 0.86, blue: 0.90)
    case .openClaw: Color(red: 0.96, green: 0.42, blue: 0.38)
    case .hermes: Color(red: 0.82, green: 0.74, blue: 0.96)
    case .pi: Color(red: 0.95, green: 0.64, blue: 0.42)
    case .minimaxCode: Color(red: 0.98, green: 0.44, blue: 0.54)
    case .kimiCode: Color(red: 0.30, green: 0.66, blue: 1.0)
    case .deepseekHarness: Color(red: 0.38, green: 0.56, blue: 1.0)
    case .ohMyPi: Color(red: 0.76, green: 0.52, blue: 1.0)
    case .copilotCLI: Color(red: 0.74, green: 0.80, blue: 0.92)
    case .workBuddy: Color(red: 0.26, green: 0.84, blue: 0.58)
    case .codeBuddyCLI: Color(red: 0.38, green: 0.80, blue: 0.72)
    case .zcode: Color(red: 0.80, green: 0.82, blue: 0.88)
    case .qoderCLI: Color(red: 0.68, green: 0.76, blue: 0.86)
    }
  }

  var badgeBackground: Color {
    badgeTint.opacity(0.22)
  }

  var fallbackGradientColors: [Color] {
    switch self {
    case .antigravity: [Color(red: 0.26, green: 0.52, blue: 0.98), Color(red: 0.16, green: 0.34, blue: 0.78)]
    case .codex: [Color(red: 0.20, green: 0.48, blue: 0.94), Color(red: 0.12, green: 0.28, blue: 0.68)]
    case .claude: [Color(red: 0.88, green: 0.50, blue: 0.30), Color(red: 0.68, green: 0.34, blue: 0.18)]
    case .cursor: [Color(red: 0.30, green: 0.32, blue: 0.38), Color(red: 0.16, green: 0.18, blue: 0.22)]
    case .windsurf: [Color(red: 0.12, green: 0.72, blue: 0.58), Color(red: 0.08, green: 0.46, blue: 0.42)]
    case .geminiCLI: [Color(red: 0.42, green: 0.48, blue: 0.98), Color(red: 0.28, green: 0.30, blue: 0.78)]
    case .openCode: [Color(red: 0.22, green: 0.62, blue: 0.70), Color(red: 0.12, green: 0.36, blue: 0.44)]
    case .grokBuild: [Color(red: 0.24, green: 0.25, blue: 0.28), Color(red: 0.12, green: 0.13, blue: 0.16)]
    case .openClaw: [Color(red: 0.88, green: 0.28, blue: 0.24), Color(red: 0.62, green: 0.16, blue: 0.14)]
    case .hermes: [Color(red: 0.44, green: 0.36, blue: 0.62), Color(red: 0.24, green: 0.20, blue: 0.36)]
    case .pi: [Color(red: 0.86, green: 0.44, blue: 0.36), Color(red: 0.42, green: 0.58, blue: 0.86)]
    case .minimaxCode: [Color(red: 0.94, green: 0.30, blue: 0.46), Color(red: 0.96, green: 0.56, blue: 0.32)]
    case .kimiCode: [Color(red: 0.16, green: 0.52, blue: 0.98), Color(red: 0.10, green: 0.32, blue: 0.76)]
    case .deepseekHarness: [Color(red: 0.28, green: 0.44, blue: 0.96), Color(red: 0.18, green: 0.28, blue: 0.74)]
    case .ohMyPi: [Color(red: 0.44, green: 0.26, blue: 0.86), Color(red: 0.18, green: 0.12, blue: 0.34)]
    case .copilotCLI: [Color(red: 0.24, green: 0.28, blue: 0.36), Color(red: 0.14, green: 0.16, blue: 0.22)]
    case .workBuddy: [Color(red: 0.16, green: 0.78, blue: 0.52), Color(red: 0.10, green: 0.52, blue: 0.38)]
    case .codeBuddyCLI: [Color(red: 0.20, green: 0.24, blue: 0.28), Color(red: 0.12, green: 0.44, blue: 0.40)]
    case .zcode: [Color(red: 0.22, green: 0.22, blue: 0.26), Color(red: 0.10, green: 0.10, blue: 0.14)]
    case .qoderCLI: [Color(red: 0.26, green: 0.28, blue: 0.34), Color(red: 0.14, green: 0.16, blue: 0.20)]
    }
  }

  var fallbackSymbolName: String {
    switch self {
    case .antigravity, .codex, .claude: "sparkles"
    case .cursor: "cursorarrow.rays"
    case .windsurf: "wind"
    case .geminiCLI: "sparkle"
    case .openCode: "chevron.left.forwardslash.chevron.right"
    case .grokBuild: "scope"
    case .openClaw: "ant.fill"
    case .hermes: "bolt.horizontal.fill"
    case .pi, .ohMyPi: "pi"
    case .minimaxCode: "waveform"
    case .kimiCode: "k.circle.fill"
    case .deepseekHarness: "brain.head.profile"
    case .copilotCLI: "terminal.fill"
    case .workBuddy: "person.2.fill"
    case .codeBuddyCLI: "cat.fill"
    case .zcode: "z.square.fill"
    case .qoderCLI: "q.circle.fill"
    }
  }

  @MainActor
  func applicationIcon() -> NSImage? {
    OlloAgentIconCache.shared.icon(for: self)
  }

  @MainActor
  var isInstalled: Bool {
    if !bundleIdentifier.isEmpty,
      NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) != nil
    {
      return true
    }
    let fm = FileManager.default
    let home = fm.homeDirectoryForCurrentUser
    switch self {
    case .antigravity:
      return false
    case .codex:
      return fm.fileExists(atPath: home.appendingPathComponent(".codex").path)
    case .claude:
      return fm.fileExists(atPath: OlloClaudeHistoryReader.defaultClaudeRoot().path)
    case .cursor:
      return fm.fileExists(atPath: home.appendingPathComponent(".cursor").path)
    case .windsurf:
      return fm.fileExists(atPath: home.appendingPathComponent(".codeium/windsurf").path)
    case .geminiCLI:
      return Self.commandExists("gemini")
        || fm.fileExists(atPath: home.appendingPathComponent(".gemini/settings.json").path)
    case .openCode:
      return Self.commandExists("opencode")
        || fm.fileExists(atPath: home.appendingPathComponent(".config/opencode").path)
    case .grokBuild:
      return Self.commandExists("grok")
        || fm.fileExists(atPath: home.appendingPathComponent(".grok").path)
    case .openClaw:
      return Self.commandExists("openclaw")
        || fm.fileExists(atPath: home.appendingPathComponent(".openclaw").path)
    case .hermes:
      return Self.commandExists("hermes")
        || fm.fileExists(atPath: home.appendingPathComponent(".hermes").path)
    case .pi:
      return Self.commandExists("pi")
        || fm.fileExists(atPath: home.appendingPathComponent(".pi/agent").path)
    case .minimaxCode:
      return Self.commandExists("mcode")
        || fm.fileExists(atPath: home.appendingPathComponent(".minimax").path)
    case .kimiCode:
      return Self.commandExists("kimi")
        || fm.fileExists(atPath: home.appendingPathComponent(".kimi-code").path)
    case .deepseekHarness:
      return Self.commandExists("dsh")
        || fm.fileExists(atPath: home.appendingPathComponent(".dsh").path)
    case .ohMyPi:
      return Self.commandExists("omp")
        || fm.fileExists(atPath: home.appendingPathComponent(".omp").path)
    case .copilotCLI:
      return Self.commandExists("copilot")
        || fm.fileExists(atPath: home.appendingPathComponent(".copilot").path)
    case .workBuddy:
      return fm.fileExists(atPath: home.appendingPathComponent(".workbuddy").path)
        || fm.fileExists(atPath: home.appendingPathComponent(".workbuddy-ai").path)
    case .codeBuddyCLI:
      return Self.commandExists("codebuddy")
        || fm.fileExists(atPath: home.appendingPathComponent(".codebuddy").path)
    case .zcode:
      return Self.commandExists("zcode")
        || fm.fileExists(atPath: home.appendingPathComponent(".zcode").path)
    case .qoderCLI:
      return Self.commandExists("qodercli")
        || Self.commandExists("qoderclicn")
        || fm.fileExists(atPath: home.appendingPathComponent(".qoder").path)
        || fm.fileExists(atPath: home.appendingPathComponent(".qoder-cn").path)
    }
  }

  private static func commandExists(_ binary: String) -> Bool {
    let fm = FileManager.default
    let home = fm.homeDirectoryForCurrentUser.path
    let dirs = [
      "/opt/homebrew/bin",
      "/usr/local/bin",
      "\(home)/.local/bin",
      "\(home)/.npm-global/bin",
      "\(home)/.opencode/bin",
      "\(home)/.cargo/bin",
    ]
    return dirs.contains { fm.isExecutableFile(atPath: "\($0)/\(binary)") }
  }
}

@MainActor
private final class OlloAgentIconCache {
  static let shared = OlloAgentIconCache()
  private var icons: [OlloAgentProvider: NSImage] = [:]

  func icon(for provider: OlloAgentProvider) -> NSImage? {
    guard !provider.bundleIdentifier.isEmpty else { return nil }
    if let cached = icons[provider] { return cached }
    guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: provider.bundleIdentifier)
    else { return nil }
    let icon = NSWorkspace.shared.icon(forFile: appURL.path)
    icon.size = NSSize(width: 64, height: 64)
    icons[provider] = icon
    return icon
  }
}

enum OlloAgentSessionPhase: Equatable, Sendable {
  case thinking
  case runningTool(name: String, detail: String?)
  case waitingApproval
  case waitingAnswer
  case completed
  case interrupted
  case failed(String?)
  case idle

  var isActive: Bool {
    switch self {
    case .thinking, .runningTool, .waitingApproval, .waitingAnswer:
      return true
    case .completed, .interrupted, .failed, .idle:
      return false
    }
  }

  var needsAttention: Bool {
    switch self {
    case .waitingApproval, .waitingAnswer: true
    default: false
    }
  }

  static func classifyStop(terminationReason: String?, error: String?) -> OlloAgentSessionPhase {
    let reason = (terminationReason ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    let cleanError = (error ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

    switch reason {
    case "user_canceled", "cancelled", "canceled":
      return .interrupted
    case "error", "max_invocations", "max_forced_invocations", "max_steps_exceeded",
      "max_token_budget_exceeded":
      return .failed(cleanError.isEmpty ? reason : cleanError)
    default:
      if !cleanError.isEmpty {
        return .failed(cleanError)
      }
      return .completed
    }
  }
}

struct OlloAgentActiveToolCall: Equatable, Sendable {
  let id: String
  let name: String
  let detail: String?
}

struct OlloAgentPlanProgress: Equatable, Sendable {
  let completed: Int
  let inProgress: Int
  let pending: Int

  var total: Int { completed + inProgress + pending }

  var isAllCompleted: Bool { total > 0 && pending == 0 && inProgress == 0 }

  var fraction: Double {
    guard total > 0 else { return 0 }
    return min(1.0, (Double(completed) + Double(inProgress) * 0.25) / Double(total))
  }

  init?(statuses: [String]) {
    guard !statuses.isEmpty, statuses.count <= 100 else { return nil }
    var done = 0
    var active = 0
    var waiting = 0
    for status in statuses {
      switch status {
      case "done", "completed":
        done += 1
      case "in_progress":
        active += 1
      case "pending":
        waiting += 1
      case "skipped", "failed":
        done += 1
      default:
        return nil
      }
    }
    completed = done
    inProgress = active
    pending = waiting
  }
}

struct OlloAgentSubagent: Identifiable, Equatable, Sendable {
  let id: String
  var role: String
  var phase: OlloAgentSessionPhase
  var updatedAt: Date
}

struct OlloAgentTraceItem: Identifiable, Equatable, Sendable {
  enum Kind: Equatable, Sendable {
    case focus
    case tool
    case reply
    case error
  }

  let id: String
  let kind: Kind
  let title: String
  let detail: String?
  let timestamp: Date
}

struct OlloAgentPendingInteraction: Identifiable, Equatable, Sendable {
  enum Kind: Equatable, Sendable {
    case approval(scopeLabel: String, targetText: String, canDeny: Bool)
    case question(title: String, options: [String], allowsWriteIn: Bool)
  }

  let id: String
  let conversationID: UUID
  let kind: Kind
  var isSubmitting: Bool = false
  var feedback: String?
}

struct OlloAgentSession: Identifiable, Equatable, Sendable {
  let id: String
  let provider: OlloAgentProvider
  var turnID: String = ""
  var workspaceName: String
  var title: String
  var lastUserPrompt: String
  var modelName: String
  var phase: OlloAgentSessionPhase
  var activeToolCalls: [OlloAgentActiveToolCall] = []
  var isTurnTerminal: Bool = false
  var completedTurnIDs: [String] = []
  var currentFocus: String?
  var planProgress: OlloAgentPlanProgress?
  var traces: [OlloAgentTraceItem] = []
  var finalResponse: String?
  var subagents: [OlloAgentSubagent] = []
  var pendingInteraction: OlloAgentPendingInteraction?
  var startedAt: Date
  var updatedAt: Date
  var transcriptPath: String?
  var currentTurnFirstStep: Int?
  var isArchived: Bool = false

  var conversationUUID: UUID? { UUID(uuidString: id) }

  var displayTitle: String {
    let cleanWorkspace = workspaceName.trimmingCharacters(in: .whitespacesAndNewlines)
    let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
    if !cleanWorkspace.isEmpty && !cleanTitle.isEmpty {
      if cleanTitle.lowercased() == cleanWorkspace.lowercased() {
        return cleanTitle
      }
      return "\(cleanWorkspace) · \(cleanTitle)"
    }
    if !cleanTitle.isEmpty { return cleanTitle }
    if !cleanWorkspace.isEmpty { return cleanWorkspace }
    return "\(provider.displayName) 会话"
  }

  var promptLineText: String {
    let cleanPrompt = lastUserPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
    if !cleanPrompt.isEmpty {
      return "你: \(cleanPrompt)"
    }
    if let focus = currentFocus, !focus.isEmpty {
      return focus
    }
    if !modelName.isEmpty {
      return modelName
    }
    return "等待新消息…"
  }

  var activeToolCodeLabel: String? {
    if case let .runningTool(name, detail) = phase {
      if let detail, !detail.isEmpty {
        return detail
      }
      return name
    }
    return nil
  }

  var statusLineText: String {
    if let pending = pendingInteraction {
      switch pending.kind {
      case let .approval(scopeLabel, _, _):
        return "等待确认 · \(scopeLabel)"
      case .question:
        return "等待回答 · 点击在岛内回复"
      }
    }
    switch phase {
    case .thinking:
      if let latestTrace = traces.last, !latestTrace.title.isEmpty {
        return latestTrace.title
      }
      if let focus = currentFocus, !focus.isEmpty {
        return focus
      }
      return "工作中..."
    case let .runningTool(name, detail):
      return detail?.isEmpty == false ? detail! : name
    case .waitingApproval:
      return "等待确认..."
    case .waitingAnswer:
      return "等待回答..."
    case .completed:
      return "已完成"
    case .interrupted:
      return "已中断"
    case let .failed(reason):
      if let reason, !reason.isEmpty {
        return "失败 · \(reason)"
      }
      return "执行失败"
    case .idle:
      return "空闲"
    }
  }

  func relativeTimeLabel(now: Date = Date()) -> String {
    let elapsed = max(0, Int(now.timeIntervalSince(updatedAt)))
    if elapsed < 60 { return "<1m" }
    let minutes = elapsed / 60
    if minutes < 60 { return "\(minutes)m" }
    let hours = minutes / 60
    if hours < 24 { return "\(hours)h" }
    return "\(hours / 24)d"
  }
}

enum OlloAgentConnectionStatus: Equatable, Sendable {
  case disabled
  case configuring
  case waitingForSession
  case connected
  case error(String)

  var shortTitle: String {
    switch self {
    case .disabled: "已停用"
    case .configuring: "配置中"
    case .waitingForSession: "等待会话"
    case .connected: "已连接"
    case .error: "需检查"
    }
  }

  var isHealthy: Bool {
    switch self {
    case .waitingForSession, .connected: true
    default: false
    }
  }
}

struct OlloAgentHookMessage: Codable, Equatable, Sendable {
  let token: String
  let provider: String
  let event: String
  let conversationId: String
  let turnId: String?
  let workspacePath: String?
  let transcriptPath: String?
  let modelName: String?
  let lastUserInput: String?
  let finalAssistantMessage: String?
  let toolCallId: String?
  let toolName: String?
  let toolSummary: String?
  let toolError: String?
  let planStatuses: [String]?
  let approvalRequestId: String?
  let approvalTarget: String?
  let stepIdx: Int?
  let invocationNum: Int?
  let terminationReason: String?
  let fullyIdle: Bool?
  let error: String?
  let timestamp: Double

  init(
    token: String,
    provider: String,
    event: String,
    conversationId: String,
    turnId: String? = nil,
    workspacePath: String?,
    transcriptPath: String?,
    modelName: String?,
    lastUserInput: String?,
    finalAssistantMessage: String? = nil,
    toolCallId: String? = nil,
    toolName: String?,
    toolSummary: String?,
    toolError: String?,
    planStatuses: [String]? = nil,
    approvalRequestId: String? = nil,
    approvalTarget: String? = nil,
    stepIdx: Int?,
    invocationNum: Int?,
    terminationReason: String?,
    fullyIdle: Bool?,
    error: String?,
    timestamp: Double
  ) {
    self.token = token
    self.provider = provider
    self.event = event
    self.conversationId = conversationId
    self.turnId = turnId
    self.workspacePath = workspacePath
    self.transcriptPath = transcriptPath
    self.modelName = modelName
    self.lastUserInput = lastUserInput
    self.finalAssistantMessage = finalAssistantMessage
    self.toolCallId = toolCallId
    self.toolName = toolName
    self.toolSummary = toolSummary
    self.toolError = toolError
    self.planStatuses = planStatuses
    self.approvalRequestId = approvalRequestId
    self.approvalTarget = approvalTarget
    self.stepIdx = stepIdx
    self.invocationNum = invocationNum
    self.terminationReason = terminationReason
    self.fullyIdle = fullyIdle
    self.error = error
    self.timestamp = timestamp
  }
}

enum OlloAgentTextCleaner {
  static func cleanUserPrompt(_ raw: String) -> String {
    var text = raw
    if let startRange = text.range(of: "<USER_REQUEST>"),
      let endRange = text.range(of: "</USER_REQUEST>", range: startRange.upperBound..<text.endIndex)
    {
      text = String(text[startRange.upperBound..<endRange.lowerBound])
    } else if let metaRange = text.range(of: "<ADDITIONAL_METADATA>") {
      text = String(text[..<metaRange.lowerBound])
    }
    let collapsed = text
      .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
      .joined(separator: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    if collapsed.count > 160 {
      return String(collapsed.prefix(160)) + "…"
    }
    return collapsed
  }

  static func workspaceName(from path: String?) -> String {
    guard let path, !path.isEmpty else { return "" }
    let trimmed = path.hasPrefix("file://")
      ? (URL(string: path)?.path ?? path)
      : path
    let name = URL(fileURLWithPath: trimmed).lastPathComponent
    return name == "/" ? "" : name
  }

  static func compactToolLabel(name: String, args: [String: Any]?) -> String {
    if name == "update_focus", let focus = args?["focus"] as? String {
      let clean = focus.split(whereSeparator: \.isWhitespace).joined(separator: " ")
      if !clean.isEmpty { return clean }
    }
    if ["run_command", "bash", "exec_command", "shell_command", "shell", "run_shell_command"].contains(name.lowercased()) {
      let rawCmd =
        (args?["CommandLine"] as? String)
        ?? (args?["command"] as? String)
        ?? (args?["cmd"] as? String)
      if let rawCmd {
        let trimmed = rawCmd.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
          let firstLine = trimmed.split(whereSeparator: \.isNewline).first.map(String.init) ?? trimmed
          return firstLine.count > 36 ? String(firstLine.prefix(36)) + "…" : firstLine
        }
      }
      return name
    }
    if let path =
      (args?["Path"] as? String)
      ?? (args?["TargetFile"] as? String)
      ?? (args?["file_path"] as? String)
      ?? (args?["path"] as? String)
    {
      let base = URL(fileURLWithPath: path).lastPathComponent
      if !base.isEmpty {
        return "\(name) \(base)"
      }
    }
    if let summary =
      (args?["toolSummary"] as? String)
      ?? (args?["description"] as? String),
      !summary.isEmpty
    {
      return summary.count > 36 ? String(summary.prefix(36)) + "…" : summary
    }
    if let pattern = args?["pattern"] as? String, !pattern.isEmpty {
      let label = "\(name) \(pattern)"
      return label.count > 36 ? String(label.prefix(36)) + "…" : label
    }
    return name
  }
}
