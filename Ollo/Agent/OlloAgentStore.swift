import AppKit
import Combine
import Foundation

@MainActor
final class OlloAgentStore: ObservableObject {
  static let shared = OlloAgentStore()

  private enum Keys {
    static let enablesInNotchApproval = "OlloAgent.enablesInNotchApproval"
    static let autoExpandForApproval = "OlloAgent.autoExpandForApproval"
    static let archivedTurns = "OlloAgent.archivedTurns"
  }

  private struct SessionMetadataHint {
    var workspaceName: String?
    var transcriptPath: String?
    var modelName: String?
    var lastUserPrompt: String?
  }

  private static let maxSessions = 64
  private static let maxCompletedTurnsPerSession = 16
  private static let maxMetadataHints = 512
  private static let maxArchivedTurns = 256
  private static let staleSettledEventAgeSeconds: TimeInterval = 20
  private static let maxSeededActiveAgeSeconds: TimeInterval = 300

  @Published private(set) var enabledProviders: Set<OlloAgentProvider> = []
  @Published private(set) var connectionStatuses: [OlloAgentProvider: OlloAgentConnectionStatus] = [:]
  @Published private(set) var providerEditions: [OlloAgentProvider: OlloAgentProviderEdition] = [:]

  func edition(for provider: OlloAgentProvider) -> OlloAgentProviderEdition {
    providerEditions[provider] ?? .china
  }

  func setEdition(_ edition: OlloAgentProviderEdition, for provider: OlloAgentProvider) {
    guard provider.supportsEditionToggle else { return }
    let oldEdition = self.edition(for: provider)
    guard oldEdition != edition else { return }
    let oldInstaller = installersByProvider[provider]
    providerEditions[provider] = edition
    userDefaults.set(edition.rawValue, forKey: provider.userDefaultsEditionKey)
    installersByProvider[provider] = OlloAgentInstallerFactory.makeInstaller(
      for: provider,
      edition: edition,
      antigravityInstaller: installer
    )
    guard enableLiveSideEffects else { return }
    if isProviderEnabled(provider) {
      try? oldInstaller?.uninstall()
      reconcileIntegration()
    }
  }

  var isAntigravityEnabled: Bool {
    get { isProviderEnabled(.antigravity) }
    set { setProviderEnabled(.antigravity, newValue) }
  }

  var isCodexEnabled: Bool {
    get { isProviderEnabled(.codex) }
    set { setProviderEnabled(.codex, newValue) }
  }

  var isClaudeEnabled: Bool {
    get { isProviderEnabled(.claude) }
    set { setProviderEnabled(.claude, newValue) }
  }

  func isProviderEnabled(_ provider: OlloAgentProvider) -> Bool {
    enabledProviders.contains(provider)
  }

  func setProviderEnabled(_ provider: OlloAgentProvider, _ enabled: Bool) {
    let wasEnabled = enabledProviders.contains(provider)
    guard wasEnabled != enabled else { return }
    if enabled {
      enabledProviders.insert(provider)
    } else {
      enabledProviders.remove(provider)
    }
    userDefaults.set(enabled, forKey: provider.userDefaultsEnabledKey)
    guard enableLiveSideEffects else { return }
    reconcileIntegration()
  }

  func connectionStatus(for provider: OlloAgentProvider) -> OlloAgentConnectionStatus {
    connectionStatuses[provider] ?? .disabled
  }

  var connectionStatus: OlloAgentConnectionStatus {
    connectionStatus(for: .antigravity)
  }

  var codexConnectionStatus: OlloAgentConnectionStatus {
    connectionStatus(for: .codex)
  }

  var claudeConnectionStatus: OlloAgentConnectionStatus {
    connectionStatus(for: .claude)
  }

  @Published var enablesInNotchApproval: Bool {
    didSet {
      guard oldValue != enablesInNotchApproval else { return }
      userDefaults.set(enablesInNotchApproval, forKey: Keys.enablesInNotchApproval)
      if !enablesInNotchApproval {
        clearPendingInteractions()
      } else {
        refreshDesktopMonitor()
        refreshCodexIPCMonitor()
        codexIPCClient?.refreshAllSnapshots()
      }
    }
  }

  @Published var autoExpandForApproval: Bool {
    didSet {
      guard oldValue != autoExpandForApproval else { return }
      userDefaults.set(autoExpandForApproval, forKey: Keys.autoExpandForApproval)
    }
  }

  @Published private(set) var sessions: [OlloAgentSession] = []
  @Published var selectedSessionID: String?
  @Published private(set) var isAccessibilityTrusted: Bool = false
  @Published var isAwaitingAccessibilityGuide: Bool = false
  @Published private(set) var lastActionNotice: String?
  @Published var isEditingTextInput: Bool = false
  @Published private(set) var totalHooksReceived: Int = 0
  @Published private(set) var lastHookEventName: String?
  @Published private(set) var lastHookEventAt: Date?
  @Published private(set) var lastDesktopScan: OlloDesktopScanDiagnostics?
  @Published private(set) var lastCodexDesktopScan: OlloCodexDesktopScanDiagnostics?
  @Published private(set) var lastClaudeDesktopScan: OlloClaudeDesktopScanDiagnostics?
  @Published private(set) var lastCodexIPCDiagnostics: OlloCodexIPCDiagnostics?

  /// Invoked when a brand-new pending approval or question arrives and `autoExpandForApproval` is enabled.
  var onNewPendingInteraction: ((String) -> Void)?

  var visibleSessions: [OlloAgentSession] {
    sessions.filter { !$0.isArchived }
  }

  var selectedSession: OlloAgentSession? {
    guard let selectedSessionID else { return nil }
    return sessions.first(where: { $0.id == selectedSessionID && !$0.isArchived })
  }

  var hasPendingInteraction: Bool {
    visibleSessions.contains(where: { $0.pendingInteraction != nil })
  }

  var shouldKeepExpandedForApproval: Bool {
    visibleSessions.contains { session in
      guard let pending = session.pendingInteraction else { return false }
      return !manuallyDismissedInteractionIDs.contains(pending.id)
    }
  }

  var hasActiveSession: Bool {
    visibleSessions.contains(where: { $0.phase.isActive })
  }

  var anyIntegrationEnabled: Bool {
    !enabledProviders.isEmpty
  }

  var overallConnectionStatus: OlloAgentConnectionStatus {
    let statuses = OlloAgentProvider.allCases.map { connectionStatus(for: $0) }
    if statuses.contains(.connected) { return .connected }
    if statuses.contains(.configuring) { return .configuring }
    if let err = statuses.first(where: {
      if case .error = $0 { return true }
      return false
    }) {
      return err
    }
    if statuses.contains(.waitingForSession) { return .waitingForSession }
    return .disabled
  }

  func hooksFilePath(for provider: OlloAgentProvider) -> String {
    installersByProvider[provider]?.configFileURL.path ?? ""
  }

  var hooksFilePath: String {
    hooksFilePath(for: .antigravity)
  }

  var codexHooksFilePath: String {
    hooksFilePath(for: .codex)
  }

  var claudeHooksFilePath: String {
    hooksFilePath(for: .claude)
  }

  private let userDefaults: UserDefaults
  private let installer: OlloAntigravityHooksInstaller
  private var installersByProvider: [OlloAgentProvider: any OlloAgentIntegrationInstaller]
  private let geminiRoot: URL
  private let codexRoot: URL
  private let claudeRoot: URL
  private let enableLiveSideEffects: Bool
  private let nowProvider: () -> Date
  private let soundPlayer: ((OlloAgentSoundCue) -> Void)?

  private var socketServer: OlloAgentSocketServer?
  private var authToken: String = UUID().uuidString
  private var isStarted = false
  private var parentByChildID: [String: String] = [:]
  private var sessionMetadataHints: [String: SessionMetadataHint] = [:]
  private var archivedTurns: [String: String] = [:]
  private var liveCardsBySessionID: [String: OlloLiveDesktopCard] = [:]
  private var codexLiveCardsBySessionID: [String: OlloCodexLiveApprovalCard] = [:]
  private var codexRolloutPendingCallIDBySessionID: [String: String] = [:]
  private var codexIPCRequestsBySessionID: [String: OlloCodexIPCPendingRequest] = [:]
  private var codexIPCClient: OlloCodexIPCClient?
  private var codexAXConsecutiveMisses: Int = 0
  private var codexAutoExpandedTurnKeys: Set<String> = []
  private var pendingHookApprovals: [String: (requestID: String, respond: (String) -> Void)] = [:]
  private var handledFingerprints: Set<String> = []
  private var autoExpandedInteractionIDs: Set<String> = []
  private var manuallyDismissedInteractionIDs: Set<String> = []
  private var soundedInteractionIDs: Set<String> = []
  private var transcriptPollTask: Task<Void, Never>?
  private var desktopScanTask: Task<Void, Never>?
  private var codexRolloutPollTask: Task<Void, Never>?
  private var claudeDesktopPollTask: Task<Void, Never>?
  private var claudeDesktopChatSignatures: [String: Int] = [:]
  private var claudeDesktopChatSessionIDs: Set<String> = []
  private var noticeClearTask: Task<Void, Never>?
  private var inFlightEnrichments: Set<String> = []
  private var lastEnrichAtBySessionID: [String: TimeInterval] = [:]
  private var workspaceObservers: [NSObjectProtocol] = []

  init(
    userDefaults: UserDefaults = .standard,
    installer: OlloAntigravityHooksInstaller = .production(),
    codexInstaller: OlloCodexHooksInstaller? = nil,
    claudeInstaller: OlloClaudeHooksInstaller? = nil,
    extraInstallers: [OlloAgentProvider: any OlloAgentIntegrationInstaller] = [:],
    geminiRoot: URL = OlloAntigravityHistoryReader.defaultGeminiRoot(),
    codexRoot: URL = OlloCodexHistoryReader.defaultCodexRoot(),
    claudeRoot: URL = OlloClaudeHistoryReader.defaultClaudeRoot(),
    enableLiveSideEffects: Bool = true,
    nowProvider: @escaping () -> Date = Date.init,
    soundPlayer: ((OlloAgentSoundCue) -> Void)? = nil
  ) {
    self.userDefaults = userDefaults
    self.installer = installer

    var initialEditions: [OlloAgentProvider: OlloAgentProviderEdition] = [:]
    for provider in OlloAgentProvider.allCases where provider.supportsEditionToggle {
      let saved = userDefaults.string(forKey: provider.userDefaultsEditionKey)
        .flatMap(OlloAgentProviderEdition.init(rawValue:))
      initialEditions[provider] = saved ?? .china
    }
    self.providerEditions = initialEditions

    var map: [OlloAgentProvider: any OlloAgentIntegrationInstaller] = [:]
    for provider in OlloAgentProvider.allCases {
      map[provider] = OlloAgentInstallerFactory.makeInstaller(
        for: provider,
        edition: initialEditions[provider] ?? .china,
        antigravityInstaller: installer,
        codexInstaller: codexInstaller,
        claudeInstaller: claudeInstaller
      )
    }
    for (provider, custom) in extraInstallers {
      map[provider] = custom
    }
    self.installersByProvider = map
    self.geminiRoot = geminiRoot
    self.codexRoot = codexRoot
    self.claudeRoot = claudeRoot
    self.enableLiveSideEffects = enableLiveSideEffects
    self.nowProvider = nowProvider
    self.soundPlayer = soundPlayer

    var initialEnabled = Set<OlloAgentProvider>()
    var initialStatuses: [OlloAgentProvider: OlloAgentConnectionStatus] = [:]
    for provider in OlloAgentProvider.allCases {
      let enabled: Bool
      if userDefaults.object(forKey: provider.userDefaultsEnabledKey) == nil {
        enabled = provider.isInstalled
      } else {
        enabled = userDefaults.bool(forKey: provider.userDefaultsEnabledKey)
      }
      if enabled { initialEnabled.insert(provider) }
      initialStatuses[provider] = .disabled
    }
    self.enabledProviders = initialEnabled
    self.connectionStatuses = initialStatuses

    if userDefaults.object(forKey: Keys.enablesInNotchApproval) == nil {
      self.enablesInNotchApproval = true
    } else {
      self.enablesInNotchApproval = userDefaults.bool(forKey: Keys.enablesInNotchApproval)
    }

    if userDefaults.object(forKey: Keys.autoExpandForApproval) == nil {
      self.autoExpandForApproval = true
    } else {
      self.autoExpandForApproval = userDefaults.bool(forKey: Keys.autoExpandForApproval)
    }

    self.archivedTurns = userDefaults.dictionary(forKey: Keys.archivedTurns) as? [String: String] ?? [:]
    self.isAccessibilityTrusted = enableLiveSideEffects ? OlloAntigravityDesktopBridge.isAccessibilityTrusted : false
  }

  func start() {
    guard !isStarted else { return }
    isStarted = true
    refreshAccessibilityStatus()
    guard enableLiveSideEffects else { return }
    installWorkspaceObserversIfNeeded()
    reconcileIntegration()
  }

  func stop() {
    isStarted = false
    removeWorkspaceObservers()
    stopMonitors()
    passthroughAllHookApprovals()
    socketServer?.stop()
    socketServer = nil
    noticeClearTask?.cancel()
    noticeClearTask = nil
  }

  private func installWorkspaceObserversIfNeeded() {
    guard workspaceObservers.isEmpty else { return }
    let nc = NSWorkspace.shared.notificationCenter
    let names = [
      NSWorkspace.didLaunchApplicationNotification,
      NSWorkspace.didTerminateApplicationNotification,
    ]
    workspaceObservers = names.map { name in
      nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
        guard
          let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey]
            as? NSRunningApplication,
          let bundleID = app.bundleIdentifier,
          bundleID == OlloAgentProvider.antigravity.bundleIdentifier
            || bundleID == OlloAgentProvider.codex.bundleIdentifier
            || bundleID == OlloAgentProvider.claude.bundleIdentifier
        else { return }
        Task { @MainActor [weak self] in
          self?.wakeMonitorsForAppLifecycle(bundleID: bundleID)
        }
      }
    }
  }

  private func removeWorkspaceObservers() {
    let nc = NSWorkspace.shared.notificationCenter
    for observer in workspaceObservers {
      nc.removeObserver(observer)
    }
    workspaceObservers.removeAll()
  }

  private func wakeMonitorsForAppLifecycle(bundleID: String) {
    guard isStarted, enableLiveSideEffects else { return }
    if bundleID == OlloAgentProvider.antigravity.bundleIdentifier, isAntigravityEnabled {
      desktopScanTask?.cancel()
      desktopScanTask = nil
      refreshDesktopMonitor()
    } else if bundleID == OlloAgentProvider.codex.bundleIdentifier, isCodexEnabled {
      codexRolloutPollTask?.cancel()
      codexRolloutPollTask = nil
      refreshCodexRolloutMonitor()
      codexIPCClient?.refreshAllSnapshots()
    } else if bundleID == OlloAgentProvider.claude.bundleIdentifier, isClaudeEnabled {
      claudeDesktopPollTask?.cancel()
      claudeDesktopPollTask = nil
      refreshClaudeDesktopMonitor()
      seedRecentClaudeSessionsFromDisk()
    }
  }

  func refreshAccessibilityStatus() {
    guard enableLiveSideEffects else { return }
    isAccessibilityTrusted = OlloAntigravityDesktopBridge.isAccessibilityTrusted
    if isAccessibilityTrusted {
      isAwaitingAccessibilityGuide = false
    }
    refreshDesktopMonitor()
    refreshClaudeDesktopMonitor()
  }

  func recheckConnection() {
    refreshAccessibilityStatus()
    guard enableLiveSideEffects else { return }
    reconcileIntegration()
    runDiagnosticScanNow()
  }

  func runDiagnosticScanNow() {
    guard enableLiveSideEffects else { return }
    let activeUUIDs = Set(
      visibleSessions.filter { $0.phase.isActive }.compactMap(\.conversationUUID)
    )
    let codexRootCopy = codexRoot
    let claudeRootCopy = claudeRoot
    let scanCodex = isCodexEnabled
    let scanClaude = isClaudeEnabled
    if scanCodex {
      refreshCodexIPCMonitor()
      syncCodexIPCFollows()
      codexIPCClient?.refreshAllSnapshots()
    }
    Task { [weak self] in
      let (outcome, codexRollouts, codexAX, claudeSessions, claudeAX) = await Task.detached(priority: .userInitiated) {
        let ag = OlloAntigravityDesktopBridge.scanPendingCards(
          for: activeUUIDs,
          includeAnyOpenConversation: true
        )
        let rollouts = scanCodex
          ? OlloCodexHistoryReader.scanRecentRollouts(maxAge: 600, limit: 8, codexRoot: codexRootCopy)
          : []
        let cx = scanCodex ? OlloCodexDesktopAXBridge.scanPendingApprovalWithDiagnostics() : nil
        let claude = scanClaude
          ? OlloClaudeHistoryReader.scanRecentSessions(maxAge: 600, limit: 6, claudeRoot: claudeRootCopy)
          : []
        let claudeDesktop = scanClaude ? OlloClaudeDesktopAXBridge.scanActiveChatWithDiagnostics() : nil
        return (ag, rollouts, cx, claude, claudeDesktop)
      }.value
      guard let self else { return }
      self.isAccessibilityTrusted = outcome.diagnostics.accessibilityTrusted
      self.lastDesktopScan = outcome.diagnostics
      if let codexAX {
        self.lastCodexDesktopScan = codexAX.diagnostics
      }
      if let claudeAX {
        self.updateClaudeDesktopScanIfChanged(claudeAX.diagnostics)
      }
      if self.isAntigravityEnabled && self.enablesInNotchApproval {
        self.applyScannedDesktopCards(outcome.cards)
      }
      if self.isCodexEnabled {
        self.applyCodexRolloutStates(codexRollouts, desktopApprovalCard: codexAX?.card)
      }
      if self.isClaudeEnabled {
        self.applyClaudeTranscriptStates(claudeSessions)
        if let claudeAX {
          self.applyClaudeDesktopChatSnapshot(
            claudeAX.snapshot,
            appRunning: claudeAX.diagnostics.appRunning
          )
        }
      }
    }
  }

  func noteNotchCollapsed() {
    isEditingTextInput = false
    for session in visibleSessions {
      if let pending = session.pendingInteraction {
        manuallyDismissedInteractionIDs.insert(pending.id)
      }
    }
  }

  func diagnosticReportText() -> String {
    var lines: [String] = []
    let providerSummary = OlloAgentProvider.allCases
      .map { "\($0.displayName): \(connectionStatus(for: $0).shortTitle) (开关=\(isProviderEnabled($0)))" }
      .joined(separator: " | ")
    lines.append(providerSummary)
    lines.append("交互设置: 岛内审批=\(enablesInNotchApproval), 自动展开=\(autoExpandForApproval)")
    lines.append("辅助功能: \(isAccessibilityTrusted ? "已授权" : "未授权")")
    if let lastEvent = lastHookEventName, let at = lastHookEventAt {
      lines.append("Hook 通道: 累计 \(totalHooksReceived) 条，最近 \(lastEvent) @ \(Self.shortTime(at))")
    } else {
      lines.append("Hook 通道: 尚未收到实时 Hook 事件")
    }
    if let scan = lastDesktopScan {
      lines.append("Antigravity AX (@ \(Self.shortTime(scan.scannedAt))): \(scan.summaryLine)")
      if !scan.webAreaURLs.isEmpty {
        lines.append("WebArea URLs: \(scan.webAreaURLs.joined(separator: ", "))")
      }
      if !scan.sampleButtonLabels.isEmpty {
        lines.append("Antigravity 候选按钮: \(scan.sampleButtonLabels.joined(separator: " | "))")
      }
    } else {
      lines.append("Antigravity AX: 尚未执行")
    }
    if let codexScan = lastCodexDesktopScan {
      lines.append("Codex 桌面 (@ \(Self.shortTime(codexScan.scannedAt))): \(codexScan.summaryLine)")
      if !codexScan.sampleButtonLabels.isEmpty {
        lines.append("Codex 候选按钮: \(codexScan.sampleButtonLabels.joined(separator: " | "))")
      }
    } else {
      lines.append("Codex 桌面: 尚未扫描")
    }
    if let codexIPC = lastCodexIPCDiagnostics, codexIPC.isConnected {
      lines.append("Codex IPC (@ \(Self.shortTime(codexIPC.updatedAt))): \(codexIPC.summaryLine)")
    }
    if let claudeScan = lastClaudeDesktopScan {
      lines.append("Claude 桌面 (@ \(Self.shortTime(claudeScan.scannedAt))): \(claudeScan.summaryLine)")
      if !claudeScan.webAreaURLs.isEmpty {
        lines.append("Claude WebArea URLs: \(claudeScan.webAreaURLs.joined(separator: ", "))")
      }
      if !claudeScan.sampleButtonLabels.isEmpty {
        lines.append("Claude 按钮: \(claudeScan.sampleButtonLabels.joined(separator: " | "))")
      }
    } else if isClaudeEnabled {
      lines.append("Claude 桌面: 尚未扫描")
    }
    lines.append("可见会话数: \(visibleSessions.count)（活跃 \(visibleSessions.filter(\.phase.isActive).count)，待确认 \(visibleSessions.filter { $0.pendingInteraction != nil }.count)）")
    return lines.joined(separator: "\n")
  }

  private static let shortTimeFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "HH:mm:ss"
    return formatter
  }()

  private static func shortTime(_ date: Date) -> String {
    shortTimeFormatter.string(from: date)
  }

  var currentAppBundleURL: URL {
    OlloAntigravityDesktopBridge.currentAppBundleURL
  }

  func openAccessibilitySettings(prompt: Bool = false) {
    OlloAntigravityDesktopBridge.openAccessibilitySettings(prompt: prompt)
  }

  func revealCurrentAppInFinder() {
    OlloAntigravityDesktopBridge.revealCurrentAppInFinder(bundleURL: currentAppBundleURL)
  }

  func revealHooksFileInFinder(for provider: OlloAgentProvider) {
    guard let url = installersByProvider[provider]?.configFileURL else { return }
    revealFileInFinder(url)
  }

  func revealHooksFileInFinder() {
    revealHooksFileInFinder(for: .antigravity)
  }

  func revealCodexHooksFileInFinder() {
    revealHooksFileInFinder(for: .codex)
  }

  func revealClaudeHooksFileInFinder() {
    revealHooksFileInFinder(for: .claude)
  }

  private func revealFileInFinder(_ url: URL) {
    if FileManager.default.fileExists(atPath: url.path) {
      NSWorkspace.shared.activateFileViewerSelecting([url])
    } else {
      NSWorkspace.shared.open(url.deletingLastPathComponent())
    }
  }

  // MARK: - Hook Event Ingestion

  func handleHookEvent(_ message: OlloAgentHookMessage) {
    let provider = OlloAgentProvider(rawValue: message.provider.lowercased()) ?? .antigravity
    guard isProviderEnabled(provider) else { return }
    let rawID = message.conversationId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !rawID.isEmpty else { return }

    markProviderConnected(provider)

    let currentClock = nowProvider()
    totalHooksReceived += 1
    lastHookEventName = "\(provider.shortLabel): \(message.event)"
    lastHookEventAt = currentClock
    let eventTime = Date(
      timeIntervalSince1970: message.timestamp > 0 ? message.timestamp : currentClock.timeIntervalSince1970
    )

    // Fold known child subagent events into its parent card.
    if let parentID = parentByChildID[rawID] {
      updateSubagent(childID: rawID, parentID: parentID, message: message, now: eventTime)
      return
    }

    // Record metadata hints from every event (including SessionStart) without spawning a card.
    recordMetadataHint(for: rawID, message: message)

    // SessionEnd removes a closed session immediately.
    if message.event == "SessionEnd" {
      passthroughHookApproval(for: rawID)
      liveCardsBySessionID.removeValue(forKey: rawID)
      codexLiveCardsBySessionID.removeValue(forKey: rawID)
      codexRolloutPendingCallIDBySessionID.removeValue(forKey: rawID)
      codexIPCRequestsBySessionID.removeValue(forKey: rawID)
      sessions.removeAll { $0.id == rawID }
      if selectedSessionID == rawID {
        selectedSessionID = nil
        isEditingTextInput = false
      }
      refreshMonitors()
      return
    }

    // SessionStart never opens a visible card until a real active turn begins.
    if message.event == "SessionStart" {
      if let idx = sessions.firstIndex(where: { $0.id == rawID }) {
        applyMetadata(from: message, to: &sessions[idx])
      }
      return
    }

    let existingIndex = sessions.firstIndex(where: { $0.id == rawID })
    let isPositiveStartEvent = [
      "PreInvocation", "PreToolUse", "UserPromptSubmit", "PermissionRequest", "PreCompact",
    ].contains(message.event)

    // Ignore stale mid-turn / settlement events (>20s old) for inactive or unknown sessions.
    if !isPositiveStartEvent {
      let eventAge = currentClock.timeIntervalSince(eventTime)
      let hasActiveSession = existingIndex.map { sessions[$0].phase.isActive && !sessions[$0].isTurnTerminal } ?? false
      if !hasActiveSession && eventAge > Self.staleSettledEventAgeSeconds {
        return
      }
    }

    // Non-start events (PostToolUse / PostInvocation / Stop) cannot spawn a brand-new card.
    guard existingIndex != nil || isPositiveStartEvent else { return }

    let index: Int
    var startedNewTurn = false
    if let existingIndex {
      index = existingIndex
    } else {
      index = createSession(id: rawID, provider: provider, message: message, now: eventTime)
      startedNewTurn = true
    }

    var session = sessions[index]
    applyMetadata(from: message, to: &session)

    switch message.event {
    case "UserPromptSubmit", "PreInvocation":
      let incomingTurn = message.turnId?.trimmingCharacters(in: .whitespacesAndNewlines)
      let isDifferentExplicitTurn =
        incomingTurn.map { !$0.isEmpty && session.turnID != $0 } ?? false
      // Same-turn guard: repeated PreInvocation inside an active turn keeps the current turnID & progress.
      if !startedNewTurn && (!session.phase.isActive || session.isTurnTerminal || isDifferentExplicitTurn) {
        beginNewTurn(on: &session, explicitTurnID: incomingTurn, stepIdx: message.stepIdx, now: eventTime)
        startedNewTurn = true
      }
      session.updatedAt = eventTime
      if session.pendingInteraction == nil && session.activeToolCalls.isEmpty {
        session.phase = .thinking
      }

    case "PreCompact":
      guard !session.isTurnTerminal else { return }
      session.updatedAt = eventTime
      session.currentFocus = "正在压缩上下文…"
      if session.pendingInteraction == nil {
        session.phase = .thinking
      }

    case "PostCompact":
      guard !session.isTurnTerminal else { return }
      session.updatedAt = eventTime
      if session.currentFocus == "正在压缩上下文…" {
        session.currentFocus = nil
      }
      if session.pendingInteraction == nil && session.activeToolCalls.isEmpty {
        session.phase = .thinking
      }

    case "PreToolUse":
      if !startedNewTurn && (!session.phase.isActive || session.isTurnTerminal) {
        beginNewTurn(on: &session, explicitTurnID: message.turnId, stepIdx: message.stepIdx, now: eventTime)
        startedNewTurn = true
      }
      session.updatedAt = eventTime
      let toolName = message.toolName ?? "tool"
      let detail = message.toolSummary
      let callID =
        (message.toolCallId?.isEmpty == false ? message.toolCallId! : nil)
        ?? "tool-\(message.stepIdx ?? Int(eventTime.timeIntervalSince1970))-\(toolName)"

      if toolName == "update_focus" {
        if let focus = detail, !focus.isEmpty {
          session.currentFocus = focus
          appendTrace(
            to: &session,
            item: OlloAgentTraceItem(
              id: "focus-\(callID)",
              kind: .focus,
              title: focus,
              detail: nil,
              timestamp: eventTime
            )
          )
        }
        if session.pendingInteraction == nil && session.activeToolCalls.isEmpty {
          session.phase = .thinking
        }
      } else if toolName == "update_steps" || toolName == "TodoWrite" {
        if let statuses = message.planStatuses, let progress = OlloAgentPlanProgress(statuses: statuses) {
          session.planProgress = progress.isAllCompleted ? nil : progress
        }
        if session.pendingInteraction == nil && session.activeToolCalls.isEmpty {
          session.phase = .thinking
        }
      } else {
        if !session.activeToolCalls.contains(where: { $0.id == callID }) {
          session.activeToolCalls.append(
            OlloAgentActiveToolCall(id: callID, name: toolName, detail: detail)
          )
        }
        if session.pendingInteraction == nil {
          session.phase = .runningTool(name: toolName, detail: detail)
        }
        appendTrace(
          to: &session,
          item: OlloAgentTraceItem(
            id: callID,
            kind: .tool,
            title: detail ?? toolName,
            detail: toolName != detail ? toolName : nil,
            timestamp: eventTime
          )
        )
      }

    case "PostToolUse", "PostToolUseFailure":
      // Terminal tombstone: late tool results never resurrect an already-ended turn.
      guard !session.isTurnTerminal else { return }
      session.updatedAt = eventTime
      removeActiveToolCall(from: &session, callID: message.toolCallId, toolName: message.toolName)
      let toolErrText =
        message.toolError?.trimmingCharacters(in: .whitespacesAndNewlines)
        ?? (message.event == "PostToolUseFailure" ? "工具执行失败" : nil)
      if let err = toolErrText, !err.isEmpty {
        appendTrace(
          to: &session,
          item: OlloAgentTraceItem(
            id: "tool-err-\(message.toolCallId ?? UUID().uuidString)",
            kind: .error,
            title: "\(message.toolName ?? "工具") 报错",
            detail: String(err.prefix(160)),
            timestamp: eventTime
          )
        )
      }
      if session.pendingInteraction == nil {
        if let remaining = session.activeToolCalls.last {
          session.phase = .runningTool(name: remaining.name, detail: remaining.detail)
        } else {
          session.phase = .thinking
        }
      }

    case "PostInvocation":
      guard !session.isTurnTerminal else { return }
      session.updatedAt = eventTime
      if session.pendingInteraction == nil && session.activeToolCalls.isEmpty && session.phase.isActive {
        session.phase = .thinking
      }

    case "Stop", "StopFailure":
      // Ignore Stop while background tasks are still running (`fullyIdle == false`).
      guard message.fullyIdle != false else {
        session.updatedAt = eventTime
        sessions[index] = session
        return
      }
      // Terminal tombstone: ignore duplicate Stop for an already-settled turn.
      guard !session.isTurnTerminal else { return }
      session.updatedAt = eventTime
      session.activeToolCalls.removeAll()
      session.pendingInteraction = nil
      session.planProgress = nil
      session.currentFocus = nil
      passthroughHookApproval(for: rawID)
      liveCardsBySessionID.removeValue(forKey: rawID)
      codexLiveCardsBySessionID.removeValue(forKey: rawID)
      codexRolloutPendingCallIDBySessionID.removeValue(forKey: rawID)
      codexIPCRequestsBySessionID.removeValue(forKey: rawID)
      if let reply = message.finalAssistantMessage, !reply.isEmpty {
        session.finalResponse = reply
      }
      let effectiveReason =
        message.event == "StopFailure" && (message.terminationReason?.isEmpty != false)
        ? "error"
        : message.terminationReason
      session.phase = OlloAgentSessionPhase.classifyStop(
        terminationReason: effectiveReason,
        error: message.error
      )
      markTurnTerminal(&session)
      switch session.phase {
      case .completed:
        playSound(.sessionCompleted)
      case .failed:
        playSound(.sessionError)
      default:
        break
      }

    default:
      return
    }

    if startedNewTurn {
      clearArchivedTurnIfNeeded(for: rawID, newTurnID: session.turnID)
      session.isArchived = false
    } else {
      session.isArchived = (archivedTurns[rawID] == session.turnID)
    }

    sessions[index] = session
    sortSessions()

    if enableLiveSideEffects {
      enrichSessionFromDisk(
        sessionID: rawID,
        provider: session.provider,
        expectedTurnID: session.turnID,
        transcriptHint: session.transcriptPath
      )
      refreshMonitors()
    }
  }

  /// Handles a synchronous Codex `PermissionRequest` hook arriving over the private Unix socket.
  func handleHookApprovalRequest(
    _ message: OlloAgentHookMessage,
    respond: @escaping (String) -> Void
  ) {
    let provider = OlloAgentProvider(rawValue: message.provider.lowercased()) ?? .codex
    guard isProviderEnabled(provider), enablesInNotchApproval else {
      respond("passthrough")
      return
    }

    let rawID = message.conversationId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let requestID = message.approvalRequestId ?? UUID().uuidString.lowercased()
    guard !rawID.isEmpty else {
      respond("passthrough")
      return
    }

    markProviderConnected(provider)
    let now = nowProvider()
    totalHooksReceived += 1
    lastHookEventName = "\(provider.shortLabel): PermissionRequest"
    lastHookEventAt = now
    recordMetadataHint(for: rawID, message: message)

    let index: Int
    if let existingIdx = sessions.firstIndex(where: { $0.id == rawID }) {
      index = existingIdx
      if sessions[index].isArchived || sessions[index].isTurnTerminal {
        beginNewTurn(on: &sessions[index], explicitTurnID: message.turnId, stepIdx: message.stepIdx, now: now)
        clearArchivedTurnIfNeeded(for: rawID, newTurnID: sessions[index].turnID)
        sessions[index].isArchived = false
      }
    } else {
      index = createSession(id: rawID, provider: provider, message: message, now: now)
    }

    applyMetadata(from: message, to: &sessions[index])
    passthroughHookApproval(for: rawID)

    let target =
      (message.approvalTarget?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
      ?? message.toolSummary
      ?? message.toolName
      ?? "请求执行工具操作"
    let convUUID = UUID(uuidString: rawID) ?? UUID()
    let interaction = OlloAgentPendingInteraction(
      id: "hook-\(requestID)",
      conversationID: convUUID,
      kind: .approval(scopeLabel: "允许执行", targetText: target, canDeny: true)
    )

    pendingHookApprovals[rawID] = (requestID: requestID, respond: respond)
    sessions[index].pendingInteraction = interaction
    sessions[index].phase = .waitingApproval
    sessions[index].updatedAt = now
    sortSessions()
    playApprovalPromptIfNeeded(interaction: interaction, hadPreviousInteraction: false)

    if enableLiveSideEffects {
      enrichSessionFromDisk(
        sessionID: rawID,
        provider: provider,
        expectedTurnID: sessions[index].turnID,
        transcriptHint: sessions[index].transcriptPath
      )
      refreshMonitors()
    }

    if autoExpandForApproval,
      !autoExpandedInteractionIDs.contains(interaction.id),
      !manuallyDismissedInteractionIDs.contains(interaction.id)
    {
      autoExpandedInteractionIDs.insert(interaction.id)
      onNewPendingInteraction?(rawID)
    }
  }

  // MARK: - User Actions

  func selectSession(_ id: String?) {
    selectedSessionID = id
    isEditingTextInput = false
    if let id, enableLiveSideEffects,
      let session = sessions.first(where: { $0.id == id })
    {
      enrichSessionFromDisk(
        sessionID: id,
        provider: session.provider,
        expectedTurnID: session.turnID,
        transcriptHint: session.transcriptPath,
        force: true
      )
    }
  }

  func archiveSession(id: String) {
    guard let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
    let turnID = sessions[idx].turnID
    sessions[idx].isArchived = true
    sessions[idx].pendingInteraction = nil
    passthroughHookApproval(for: id)
    liveCardsBySessionID.removeValue(forKey: id)
    codexLiveCardsBySessionID.removeValue(forKey: id)
    codexRolloutPendingCallIDBySessionID.removeValue(forKey: id)
    codexIPCRequestsBySessionID.removeValue(forKey: id)
    if !turnID.isEmpty {
      recordArchivedTurn(sessionID: id, turnID: turnID)
    }
    if selectedSessionID == id {
      selectedSessionID = nil
      isEditingTextInput = false
    }
    refreshMonitors()
  }

  func jumpToSession(id: String) {
    let provider = sessions.first(where: { $0.id == id })?.provider ?? .antigravity

    if provider != .antigravity {
      if pendingHookApprovals[id] != nil {
        passthroughHookApproval(for: id)
        if let idx = sessions.firstIndex(where: { $0.id == id }) {
          sessions[idx].pendingInteraction = nil
          if sessions[idx].phase.needsAttention {
            sessions[idx].phase = .thinking
          }
        }
      }
      if provider == .codex,
        let uuid = UUID(uuidString: id),
        let url = URL(string: "codex://threads/\(uuid.uuidString.lowercased())"),
        NSWorkspace.shared.open(url)
      {
        showNotice("已切回 Codex 对话")
        return
      }
      if !provider.bundleIdentifier.isEmpty,
        let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: provider.bundleIdentifier)
      {
        NSWorkspace.shared.openApplication(at: appURL, configuration: .init())
        showNotice("已切回 \(provider.displayName)")
      } else {
        showNotice("请在终端查看 \(provider.displayName) 会话")
      }
      return
    }

    guard let uuid = UUID(uuidString: id) else {
      showNotice("无法识别该会话标识")
      return
    }

    Task { [weak self] in
      let result = await Task.detached(priority: .userInitiated) {
        OlloAntigravityDesktopBridge.jumpToConversation(uuid: uuid)
      }.value
      guard let self else { return }
      switch result {
      case .jumped:
        self.showNotice("已切回原对话")
      case .needsAccessibility:
        self.isAccessibilityTrusted = false
        self.showNotice("请在设置中开启辅助功能以精准定位会话")
      case .appNotRunning:
        self.showNotice("Antigravity 未运行")
      case .conversationNotFound:
        self.showNotice("未在当前窗口侧栏找到该会话")
      }
    }
  }

  func respondToApproval(sessionID: String, allow: Bool) {
    guard let idx = sessions.firstIndex(where: { $0.id == sessionID }),
      var pending = sessions[idx].pendingInteraction,
      !pending.isSubmitting
    else { return }

    // Path 1: Live synchronous Codex `PermissionRequest` hook over Unix domain socket.
    if let hookApproval = pendingHookApprovals.removeValue(forKey: sessionID) {
      hookApproval.respond(allow ? "allow" : "deny")
      sessions[idx].pendingInteraction = nil
      if sessions[idx].phase.needsAttention {
        sessions[idx].phase = .thinking
      }
      if allow { playSound(.approvalGranted) }
      showNotice(allow ? "已允许执行" : "已拒绝请求")
      return
    }

    // Path 2: Codex Desktop native IPC follower protocol (`~/.codex/ipc/ipc.sock`).
    if let codexReq = codexIPCRequestsBySessionID[sessionID], let ipcClient = codexIPCClient {
      pending.isSubmitting = true
      pending.feedback = nil
      sessions[idx].pendingInteraction = pending
      let fingerprint = codexReq.fingerprint
      ipcClient.submitApproval(request: codexReq, allow: allow) { [weak self] ok in
        Task { @MainActor in
          guard let self,
            let currentIdx = self.sessions.firstIndex(where: { $0.id == sessionID })
          else { return }
          if ok {
            self.handledFingerprints.insert(fingerprint)
            self.codexIPCRequestsBySessionID.removeValue(forKey: sessionID)
            self.sessions[currentIdx].pendingInteraction = nil
            if self.sessions[currentIdx].phase.needsAttention {
              self.sessions[currentIdx].phase = .thinking
            }
            if allow { self.playSound(.approvalGranted) }
            self.showNotice(allow ? "已允许执行" : "已拒绝请求")
          } else {
            self.sessions[currentIdx].pendingInteraction?.isSubmitting = false
            self.sessions[currentIdx].pendingInteraction?.feedback = "提交未确认，请在 Codex 中确认"
          }
        }
      }
      return
    }

    // Path 3: Codex Desktop Chromium AX permission card (`ChatGPT.app` / `com.openai.codex`).
    if let codexCard = codexLiveCardsBySessionID[sessionID] {
      pending.isSubmitting = true
      pending.feedback = nil
      sessions[idx].pendingInteraction = pending
      let fingerprint = codexCard.id
      let rolloutCallID = codexRolloutPendingCallIDBySessionID[sessionID]
      Task { [weak self] in
        let ok = await Task.detached(priority: .userInitiated) {
          OlloCodexDesktopAXBridge.performApproval(card: codexCard, allow: allow)
        }.value
        guard let self else { return }
        guard let currentIdx = self.sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        if ok {
          self.handledFingerprints.insert(fingerprint)
          if let rolloutCallID {
            self.handledFingerprints.insert("codex-rollout-\(rolloutCallID)")
          }
          self.codexLiveCardsBySessionID.removeValue(forKey: sessionID)
          self.codexRolloutPendingCallIDBySessionID.removeValue(forKey: sessionID)
          self.codexAXConsecutiveMisses = 0
          self.sessions[currentIdx].pendingInteraction = nil
          if self.sessions[currentIdx].phase.needsAttention {
            self.sessions[currentIdx].phase = .thinking
          }
          if allow { self.playSound(.approvalGranted) }
          self.showNotice(allow ? "已允许执行" : "已拒绝请求")
        } else {
          self.sessions[currentIdx].pendingInteraction?.isSubmitting = false
          self.sessions[currentIdx].pendingInteraction?.feedback = "原卡片状态已变化，请在 Codex 中确认"
        }
      }
      return
    }

    // Path 3b: Background Codex rollout-detected approval (when Codex window was occluded/throttled
    // and AX hadn't materialized the button yet) — seamlessly bring Codex forward, scan, and click.
    if let rolloutCallID = codexRolloutPendingCallIDBySessionID[sessionID] {
      pending.isSubmitting = true
      pending.feedback = nil
      sessions[idx].pendingInteraction = pending
      let rolloutFingerprint = "codex-rollout-\(rolloutCallID)"
      let threadUUID = UUID(uuidString: sessionID)
      Task { [weak self] in
        let ok = await Task.detached(priority: .userInitiated) {
          OlloCodexDesktopAXBridge.activateAndPerformApproval(threadUUID: threadUUID, allow: allow)
        }.value
        guard let self else { return }
        guard let currentIdx = self.sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        if ok {
          self.handledFingerprints.insert(rolloutFingerprint)
          self.codexRolloutPendingCallIDBySessionID.removeValue(forKey: sessionID)
          self.codexLiveCardsBySessionID.removeValue(forKey: sessionID)
          self.codexAXConsecutiveMisses = 0
          self.sessions[currentIdx].pendingInteraction = nil
          if self.sessions[currentIdx].phase.needsAttention {
            self.sessions[currentIdx].phase = .thinking
          }
          if allow { self.playSound(.approvalGranted) }
          self.showNotice(allow ? "已允许执行" : "已拒绝请求")
        } else {
          self.sessions[currentIdx].pendingInteraction?.isSubmitting = false
          self.sessions[currentIdx].pendingInteraction?.feedback = "未能命中原按钮，已在 Codex 打开该对话"
        }
      }
      return
    }

    // Path 4: Antigravity AX desktop permission card.
    guard let liveCard = liveCardsBySessionID[sessionID] else { return }

    pending.isSubmitting = true
    pending.feedback = nil
    sessions[idx].pendingInteraction = pending

    let fingerprint = liveCard.parsed.fingerprint
    Task { [weak self] in
      let ok = await Task.detached(priority: .userInitiated) {
        OlloAntigravityDesktopBridge.performApproval(card: liveCard, allow: allow)
      }.value
      guard let self else { return }
      guard let currentIdx = self.sessions.firstIndex(where: { $0.id == sessionID }) else { return }
      if ok {
        self.handledFingerprints.insert(fingerprint)
        self.liveCardsBySessionID.removeValue(forKey: sessionID)
        self.sessions[currentIdx].pendingInteraction = nil
        if self.sessions[currentIdx].phase.needsAttention {
          self.sessions[currentIdx].phase = .thinking
        }
        if allow { self.playSound(.approvalGranted) }
        self.showNotice(allow ? "已允许执行" : "已拒绝请求")
      } else {
        self.sessions[currentIdx].pendingInteraction?.isSubmitting = false
        self.sessions[currentIdx].pendingInteraction?.feedback = "原卡片状态已变化，请在 Antigravity 中确认"
      }
    }
  }

  func submitQuestionAnswer(sessionID: String, answer: String) {
    let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
      let idx = sessions.firstIndex(where: { $0.id == sessionID }),
      var pending = sessions[idx].pendingInteraction,
      !pending.isSubmitting
    else { return }

    // Path 1: Codex Desktop IPC `item/tool/requestUserInput`.
    if let codexReq = codexIPCRequestsBySessionID[sessionID],
      codexReq.method == "item/tool/requestUserInput",
      let ipcClient = codexIPCClient
    {
      pending.isSubmitting = true
      pending.feedback = nil
      sessions[idx].pendingInteraction = pending
      let fingerprint = codexReq.fingerprint
      ipcClient.submitQuestionAnswer(request: codexReq, answer: trimmed) { [weak self] ok in
        Task { @MainActor in
          guard let self,
            let currentIdx = self.sessions.firstIndex(where: { $0.id == sessionID })
          else { return }
          if ok {
            self.handledFingerprints.insert(fingerprint)
            self.codexIPCRequestsBySessionID.removeValue(forKey: sessionID)
            self.sessions[currentIdx].pendingInteraction = nil
            self.isEditingTextInput = false
            if self.sessions[currentIdx].phase.needsAttention {
              self.sessions[currentIdx].phase = .thinking
            }
            self.showNotice("已提交回答")
          } else {
            self.sessions[currentIdx].pendingInteraction?.isSubmitting = false
            self.sessions[currentIdx].pendingInteraction?.feedback = "提交未确认，请在 Codex 中核对"
          }
        }
      }
      return
    }

    // Path 2: Antigravity AX desktop question card.
    guard let liveCard = liveCardsBySessionID[sessionID] else { return }

    pending.isSubmitting = true
    pending.feedback = nil
    sessions[idx].pendingInteraction = pending

    let fingerprint = liveCard.parsed.fingerprint
    Task { [weak self] in
      let ok = await Task.detached(priority: .userInitiated) {
        await OlloAntigravityDesktopBridge.submitQuestionAnswer(card: liveCard, answer: trimmed)
      }.value
      guard let self else { return }
      guard let currentIdx = self.sessions.firstIndex(where: { $0.id == sessionID }) else { return }
      if ok {
        self.handledFingerprints.insert(fingerprint)
        self.liveCardsBySessionID.removeValue(forKey: sessionID)
        self.sessions[currentIdx].pendingInteraction = nil
        self.isEditingTextInput = false
        if self.sessions[currentIdx].phase.needsAttention {
          self.sessions[currentIdx].phase = .thinking
        }
        self.showNotice("已提交回答")
      } else {
        self.sessions[currentIdx].pendingInteraction?.isSubmitting = false
        self.sessions[currentIdx].pendingInteraction?.feedback = "提交未确认，请在 Antigravity 中核对"
      }
    }
  }

  // MARK: - Integration & Monitors

  private func markProviderConnected(_ provider: OlloAgentProvider) {
    if connectionStatuses[provider] != .connected {
      connectionStatuses[provider] = .connected
    }
  }

  private func reconcileIntegration() {
    if !anyIntegrationEnabled {
      stopMonitors()
      passthroughAllHookApprovals()
      socketServer?.stop()
      socketServer = nil
      clearPendingInteractions(provider: nil)
      sessions.removeAll()
      selectedSessionID = nil
    } else {
      do {
        let route = try installer.writeRoute(token: authToken)
        if socketServer == nil {
          let server = OlloAgentSocketServer(
            socketPath: route.socketPath,
            token: route.token,
            onMessage: { [weak self] message in
              Task { @MainActor in
                self?.handleHookEvent(message)
              }
            },
            onApprovalRequest: { [weak self] message, respond in
              Task { @MainActor in
                guard let self else {
                  respond("passthrough")
                  return
                }
                self.handleHookApprovalRequest(message, respond: respond)
              }
            }
          )
          try server.start()
          socketServer = server
        }
      } catch {
        for provider in enabledProviders {
          connectionStatuses[provider] = .error(error.localizedDescription)
        }
        return
      }
    }

    for provider in OlloAgentProvider.allCases {
      guard let providerInstaller = installersByProvider[provider] else { continue }
      if isProviderEnabled(provider) {
        connectionStatuses[provider] = .configuring
        do {
          try providerInstaller.install()
          let hasSessions = visibleSessions.contains { $0.provider == provider }
          connectionStatuses[provider] = hasSessions ? .connected : .waitingForSession
          if provider == .antigravity {
            seedRecentSessionsFromDisk()
          } else if provider == .claude {
            seedRecentClaudeSessionsFromDisk()
          }
        } catch {
          connectionStatuses[provider] = .error(error.localizedDescription)
        }
      } else {
        clearPendingInteractions(provider: provider)
        if provider == .claude {
          claudeDesktopChatSignatures.removeAll()
          claudeDesktopChatSessionIDs.removeAll()
          lastClaudeDesktopScan = nil
        }
        sessions.removeAll { $0.provider == provider }
        if let selectedID = selectedSessionID, !sessions.contains(where: { $0.id == selectedID }) {
          selectedSessionID = nil
        }
        do {
          try providerInstaller.uninstall()
          connectionStatuses[provider] = .disabled
        } catch {
          connectionStatuses[provider] = .error(error.localizedDescription)
        }
      }
    }

    refreshMonitors()
  }

  private func seedRecentSessionsFromDisk() {
    let root = geminiRoot
    Task.detached(priority: .utility) { [weak self] in
      let records = OlloAntigravityHistoryReader.recentRootSessions(
        limit: 4,
        maxAge: 1800,
        geminiRoot: root
      )
      var enriched: [(OlloAntigravitySummaryRecord, OlloAntigravityTranscriptSnapshot)] = []
      for record in records {
        let snapshot: OlloAntigravityTranscriptSnapshot
        if let file = OlloAntigravityHistoryReader.locateTranscriptFile(
          conversationID: record.conversationID,
          hintPath: nil,
          geminiRoot: root
        ) {
          snapshot = OlloAntigravityHistoryReader.readTranscriptSnapshot(at: file)
        } else {
          snapshot = OlloAntigravityTranscriptSnapshot()
        }
        enriched.append((record, snapshot))
      }

      let finalEnriched = enriched
      await MainActor.run { [weak self] in
        guard let self, self.isAntigravityEnabled else { return }
        let now = self.nowProvider()
        let appRunning = !NSRunningApplication.runningApplications(
          withBundleIdentifier: OlloAgentProvider.antigravity.bundleIdentifier
        ).isEmpty

        for (record, snapshot) in finalEnriched {
          if self.sessions.contains(where: { $0.id == record.conversationID }) { continue }
          let turnID = "disk-\(Int(record.lastModifiedAt.timeIntervalSince1970))"
          let isArchived = (self.archivedTurns[record.conversationID] == turnID)
          let isFreshActive =
            record.isActive
            && appRunning
            && now.timeIntervalSince(record.lastModifiedAt) <= Self.maxSeededActiveAgeSeconds
          let prompt = snapshot.latestUserPrompt ?? record.preview
          let session = OlloAgentSession(
            id: record.conversationID,
            provider: .antigravity,
            turnID: turnID,
            workspaceName: record.workspaceName,
            title: record.title,
            lastUserPrompt: prompt,
            modelName: snapshot.latestModelName ?? "",
            phase: isFreshActive ? .thinking : .completed,
            isTurnTerminal: !isFreshActive,
            currentFocus: isFreshActive ? snapshot.latestFocus : nil,
            planProgress: (isFreshActive && snapshot.planProgress?.isAllCompleted == false)
              ? snapshot.planProgress
              : nil,
            traces: snapshot.focusItems,
            finalResponse: snapshot.latestReply,
            startedAt: record.lastModifiedAt,
            updatedAt: record.lastModifiedAt,
            transcriptPath: nil,
            isArchived: isArchived
          )
          self.sessions.append(session)
        }
        if !self.visibleSessions.isEmpty && self.connectionStatus == .waitingForSession {
          self.connectionStatuses[.antigravity] = .connected
        }
        self.sortSessions()
        self.refreshMonitors()
      }
    }
  }

  private func enrichSessionFromDisk(
    sessionID: String,
    provider: OlloAgentProvider,
    expectedTurnID: String,
    transcriptHint: String?,
    force: Bool = false
  ) {
    let nowUptime = ProcessInfo.processInfo.systemUptime
    if inFlightEnrichments.contains(sessionID) { return }
    if !force, let last = lastEnrichAtBySessionID[sessionID], nowUptime - last < 0.8 {
      return
    }
    inFlightEnrichments.insert(sessionID)
    lastEnrichAtBySessionID[sessionID] = nowUptime

    switch provider {
    case .antigravity:
      let root = geminiRoot
      let minStep = sessions.first(where: { $0.id == sessionID })?.currentTurnFirstStep
      Task.detached(priority: .utility) { [weak self] in
        let summary = OlloAntigravityHistoryReader.readSummary(conversationID: sessionID, geminiRoot: root)
        let transcript: OlloAntigravityTranscriptSnapshot?
        if let file = OlloAntigravityHistoryReader.locateTranscriptFile(
          conversationID: sessionID,
          hintPath: transcriptHint,
          geminiRoot: root
        ) {
          transcript = OlloAntigravityHistoryReader.readTranscriptSnapshot(at: file, minimumStep: minStep)
        } else {
          transcript = nil
        }

        await MainActor.run { [weak self] in
          guard let self else { return }
          self.inFlightEnrichments.remove(sessionID)
          guard self.isAntigravityEnabled else { return }
          self.applyDiskEnrichment(
            sessionID: sessionID,
            expectedTurnID: expectedTurnID,
            summary: summary,
            transcript: transcript
          )
        }
      }

    case .codex:
      let root = codexRoot
      Task.detached(priority: .utility) { [weak self] in
        let metadata = OlloCodexHistoryReader.readMetadata(
          sessionID: sessionID,
          transcriptHint: transcriptHint,
          codexRoot: root
        )
        await MainActor.run { [weak self] in
          guard let self else { return }
          self.inFlightEnrichments.remove(sessionID)
          guard self.isCodexEnabled else { return }
          self.applyCodexDiskEnrichment(
            sessionID: sessionID,
            expectedTurnID: expectedTurnID,
            metadata: metadata
          )
        }
      }

    case .claude:
      let root = claudeRoot
      Task.detached(priority: .utility) { [weak self] in
        let metadata = OlloClaudeHistoryReader.readMetadata(
          sessionID: sessionID,
          transcriptHint: transcriptHint,
          claudeRoot: root
        )
        await MainActor.run { [weak self] in
          guard let self else { return }
          self.inFlightEnrichments.remove(sessionID)
          guard self.isClaudeEnabled else { return }
          self.applyClaudeDiskEnrichment(
            sessionID: sessionID,
            expectedTurnID: expectedTurnID,
            metadata: metadata
          )
        }
      }

    default:
      inFlightEnrichments.remove(sessionID)
    }
  }

  private func seedRecentClaudeSessionsFromDisk() {
    let root = claudeRoot
    Task.detached(priority: .utility) { [weak self] in
      let recent = OlloClaudeHistoryReader.scanRecentSessions(
        maxAge: 1800,
        limit: 4,
        claudeRoot: root
      )
      await MainActor.run { [weak self] in
        guard let self, self.isClaudeEnabled else { return }
        self.applyClaudeTranscriptStates(recent)
      }
    }
  }

  func applyClaudeTranscriptStates(_ states: [OlloClaudeTranscriptState]) {
    guard isClaudeEnabled else { return }
    let now = nowProvider()
    var didChange = false

    for state in states {
      let sid = state.sessionID
      if sessions.contains(where: { $0.id == sid }) { continue }
      let recentlyUpdated = now.timeIntervalSince(state.updatedAt) <= 1800
      guard state.isTurnActive || recentlyUpdated else { continue }

      let turnID = "claude-disk-\(Int(state.updatedAt.timeIntervalSince1970))"
      let isArchived = (archivedTurns[sid] == turnID)
      guard !isArchived else { continue }

      let phase: OlloAgentSessionPhase
      if state.isTurnActive {
        if let toolName = state.activeToolName {
          phase = .runningTool(name: toolName, detail: state.activeToolDetail)
        } else {
          phase = .thinking
        }
      } else {
        phase = .completed
      }

      var session = OlloAgentSession(
        id: sid,
        provider: .claude,
        turnID: turnID,
        workspaceName: state.workspaceName,
        title: state.title.isEmpty ? state.latestUserPrompt : state.title,
        lastUserPrompt: state.latestUserPrompt,
        modelName: state.modelName,
        phase: phase,
        isTurnTerminal: !state.isTurnActive,
        currentFocus: state.isTurnActive ? state.latestFocus : nil,
        planProgress: (state.isTurnActive && state.planProgress?.isAllCompleted == false)
          ? state.planProgress
          : nil,
        traces: state.traces,
        finalResponse: state.latestReply,
        startedAt: state.startedAt,
        updatedAt: state.updatedAt,
        transcriptPath: state.filePath,
        isArchived: false
      )
      if !state.isTurnActive {
        markTurnTerminal(&session)
      }
      sessions.append(session)
      evictOverflowSessionsIfNeeded(protecting: sid)
      didChange = true
    }

    if didChange {
      if visibleSessions.contains(where: { $0.provider == .claude }) && claudeConnectionStatus == .waitingForSession {
        connectionStatuses[.claude] = .connected
      }
      sortSessions()
      refreshMonitors()
    }
  }

  private func applyClaudeDiskEnrichment(
    sessionID: String,
    expectedTurnID: String,
    metadata: OlloClaudeSessionMetadata
  ) {
    guard let idx = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
    var session = sessions[idx]
    let sameTurn = (session.turnID == expectedTurnID)

    if let title = metadata.title, !title.isEmpty {
      session.title = title
    }
    if session.workspaceName.isEmpty, let ws = metadata.workspaceName, !ws.isEmpty {
      session.workspaceName = ws
    }
    if session.modelName.isEmpty, let model = metadata.modelName, !model.isEmpty {
      session.modelName = model
    }
    if sameTurn {
      if session.lastUserPrompt.isEmpty, let prompt = metadata.latestUserPrompt, !prompt.isEmpty {
        session.lastUserPrompt = prompt
        if session.title.isEmpty { session.title = prompt }
      }
      if let focus = metadata.latestFocus, !focus.isEmpty {
        session.currentFocus = focus
      }
      if session.phase.isActive, let plan = metadata.planProgress, !plan.isAllCompleted {
        session.planProgress = plan
      }
      if session.finalResponse == nil, let reply = metadata.latestReply, !reply.isEmpty {
        session.finalResponse = reply
      }
      if !metadata.traces.isEmpty {
        for item in metadata.traces {
          appendTrace(to: &session, item: item)
        }
      }
    }

    if sessions[idx] != session {
      sessions[idx] = session
    }
  }

  private func applyCodexDiskEnrichment(
    sessionID: String,
    expectedTurnID: String,
    metadata: OlloCodexSessionMetadata
  ) {
    guard let idx = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
    var session = sessions[idx]
    let sameTurn = (session.turnID == expectedTurnID)

    if let title = metadata.title, !title.isEmpty {
      session.title = title
    }
    if session.workspaceName.isEmpty, let ws = metadata.workspaceName, !ws.isEmpty {
      session.workspaceName = ws
    }
    if session.modelName.isEmpty, let model = metadata.modelName, !model.isEmpty {
      session.modelName = model
    }
    if sameTurn {
      if session.lastUserPrompt.isEmpty, let prompt = metadata.latestUserPrompt, !prompt.isEmpty {
        session.lastUserPrompt = prompt
      }
      if let focus = metadata.latestFocus, !focus.isEmpty {
        session.currentFocus = focus
      }
      if session.finalResponse == nil, let reply = metadata.latestReply, !reply.isEmpty {
        session.finalResponse = reply
      }
      if !metadata.traces.isEmpty {
        for item in metadata.traces {
          appendTrace(to: &session, item: item)
        }
      }
    }

    if sessions[idx] != session {
      sessions[idx] = session
    }
  }

  private func applyDiskEnrichment(
    sessionID: String,
    expectedTurnID: String,
    summary: OlloAntigravitySummaryRecord?,
    transcript: OlloAntigravityTranscriptSnapshot?
  ) {
    let parentID = summary?.parentConversationID ?? transcript?.parentFromSystemMessage
    if let parentID, parentID != sessionID {
      parentByChildID[sessionID] = parentID
      foldChildSessionIntoParent(childID: sessionID, parentID: parentID, role: summary?.agentName)
      return
    }

    guard let idx = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
    var session = sessions[idx]
    let sameTurn = (session.turnID == expectedTurnID)

    if let summary {
      if !summary.title.isEmpty { session.title = summary.title }
      if session.workspaceName.isEmpty && !summary.workspaceName.isEmpty {
        session.workspaceName = summary.workspaceName
      }
      if session.lastUserPrompt.isEmpty && !summary.preview.isEmpty {
        session.lastUserPrompt = summary.preview
      }
    }

    if sameTurn, let transcript {
      if let prompt = transcript.latestUserPrompt, !prompt.isEmpty {
        session.lastUserPrompt = prompt
      }
      if let focus = transcript.latestFocus, !focus.isEmpty {
        session.currentFocus = focus
      }
      if session.phase.isActive, let plan = transcript.planProgress, !plan.isAllCompleted {
        session.planProgress = plan
      } else {
        session.planProgress = nil
      }
      if let reply = transcript.latestReply, !reply.isEmpty {
        session.finalResponse = reply
      }
      if session.modelName.isEmpty, let model = transcript.latestModelName {
        session.modelName = model
      }
      for item in transcript.focusItems {
        if !session.traces.contains(where: { $0.kind == .focus && $0.title == item.title }) {
          appendTrace(to: &session, item: item)
        }
      }
    }

    if sessions[idx] != session {
      sessions[idx] = session
    }
  }

  private func refreshMonitors() {
    guard enableLiveSideEffects, anyIntegrationEnabled else {
      stopMonitors()
      return
    }
    refreshTranscriptPoller()
    refreshDesktopMonitor()
    refreshCodexRolloutMonitor()
    refreshCodexIPCMonitor()
    syncCodexIPCFollows()
    refreshClaudeDesktopMonitor()
  }

  private func stopMonitors() {
    transcriptPollTask?.cancel()
    transcriptPollTask = nil
    desktopScanTask?.cancel()
    desktopScanTask = nil
    codexRolloutPollTask?.cancel()
    codexRolloutPollTask = nil
    claudeDesktopPollTask?.cancel()
    claudeDesktopPollTask = nil
    codexIPCClient?.stop()
    codexIPCClient = nil
  }

  private func refreshClaudeDesktopMonitor() {
    guard enableLiveSideEffects, isClaudeEnabled else {
      claudeDesktopPollTask?.cancel()
      claudeDesktopPollTask = nil
      return
    }
    guard claudeDesktopPollTask == nil else { return }
    claudeDesktopPollTask = Task { [weak self] in
      while !Task.isCancelled {
        guard let self else { return }
        let claudeRunning = !NSRunningApplication.runningApplications(
          withBundleIdentifier: OlloAgentProvider.claude.bundleIdentifier
        ).isEmpty
        if !claudeRunning {
          let trusted = OlloAntigravityDesktopBridge.isAccessibilityTrusted
          self.updateClaudeDesktopScanIfChanged(
            OlloClaudeDesktopScanDiagnostics(
              scannedAt: Date(),
              accessibilityTrusted: trusted,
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
          self.applyClaudeDesktopChatSnapshot(nil, appRunning: false)
          try? await Task.sleep(for: .milliseconds(10_000))
          continue
        }

        let claudeFrontmost =
          NSWorkspace.shared.frontmostApplication?.bundleIdentifier == OlloAgentProvider.claude.bundleIdentifier
        let outcome = await Task.detached(priority: .utility) {
          OlloClaudeDesktopAXBridge.scanActiveChatWithDiagnostics()
        }.value
        guard !Task.isCancelled else { return }

        if self.isAccessibilityTrusted != outcome.diagnostics.accessibilityTrusted {
          self.isAccessibilityTrusted = outcome.diagnostics.accessibilityTrusted
        }
        self.updateClaudeDesktopScanIfChanged(outcome.diagnostics)
        self.applyClaudeDesktopChatSnapshot(
          outcome.snapshot,
          appRunning: outcome.diagnostics.appRunning
        )

        let hasActiveClaudeChat = self.sessions.contains {
          self.claudeDesktopChatSessionIDs.contains($0.id) && $0.phase.isActive
        }
        let sleepMs: Int
        if hasActiveClaudeChat {
          sleepMs = 800
        } else if claudeFrontmost {
          sleepMs = 1200
        } else {
          sleepMs = 3500
        }
        try? await Task.sleep(for: .milliseconds(sleepMs))
      }
    }
  }

  private func updateClaudeDesktopScanIfChanged(_ next: OlloClaudeDesktopScanDiagnostics) {
    if let prev = lastClaudeDesktopScan, prev.hasSameContent(as: next) {
      return
    }
    lastClaudeDesktopScan = next
  }

  /// Applies a live Claude Desktop Chat snapshot (`claude.ai/chat/<uuid>`) observed via AX.
  func applyClaudeDesktopChatSnapshot(
    _ snapshot: OlloClaudeDesktopChatSnapshot?,
    appRunning: Bool = true
  ) {
    guard isClaudeEnabled else { return }
    var didChange = false

    if !appRunning {
      for idx in sessions.indices where claudeDesktopChatSessionIDs.contains(sessions[idx].id) {
        if sessions[idx].phase.isActive && !sessions[idx].isTurnTerminal {
          sessions[idx].phase = .completed
          sessions[idx].currentFocus = nil
          markTurnTerminal(&sessions[idx])
          didChange = true
        }
      }
      if didChange {
        sortSessions()
      }
      return
    }

    guard let snapshot else { return }
    let sid = snapshot.sessionID.lowercased()
    claudeDesktopChatSessionIDs.insert(sid)
    markProviderConnected(.claude)

    let previousSignature = claudeDesktopChatSignatures[sid]
    let signatureChanged = previousSignature != nil && previousSignature != snapshot.contentSignature
    claudeDesktopChatSignatures[sid] = snapshot.contentSignature

    if let idx = sessions.firstIndex(where: { $0.id == sid }) {
      var session = sessions[idx]

      if !snapshot.title.isEmpty && session.title != snapshot.title {
        session.title = snapshot.title
        didChange = true
      }
      if !snapshot.modelName.isEmpty && session.modelName != snapshot.modelName {
        session.modelName = snapshot.modelName
        didChange = true
      }
      if !snapshot.lastUserPrompt.isEmpty && session.lastUserPrompt != snapshot.lastUserPrompt {
        session.lastUserPrompt = snapshot.lastUserPrompt
        didChange = true
      }
      if let reply = snapshot.latestReply, !reply.isEmpty, session.finalResponse != reply {
        session.finalResponse = reply
        didChange = true
      }

      if snapshot.isGenerating {
        if !session.phase.isActive || session.isTurnTerminal {
          beginNewTurn(on: &session, stepIdx: nil, now: snapshot.observedAt)
          clearArchivedTurnIfNeeded(for: sid, newTurnID: session.turnID)
          session.isArchived = false
          didChange = true
        }
        if session.phase != .thinking {
          session.phase = .thinking
          didChange = true
        }
        if session.currentFocus != snapshot.latestFocus {
          session.currentFocus = snapshot.latestFocus
          didChange = true
        }
        session.updatedAt = snapshot.observedAt
      } else {
        if session.phase.isActive && !session.isTurnTerminal {
          session.phase = .completed
          session.currentFocus = nil
          session.updatedAt = snapshot.observedAt
          markTurnTerminal(&session)
          playSound(.sessionCompleted)
          didChange = true
        } else if signatureChanged {
          let nextTurnID = "claude-chat-\(snapshot.contentSignature)"
          session.turnID = nextTurnID
          clearArchivedTurnIfNeeded(for: sid, newTurnID: nextTurnID)
          session.isArchived = false
          session.phase = .completed
          session.currentFocus = nil
          session.updatedAt = snapshot.observedAt
          markTurnTerminal(&session)
          didChange = true
        }
      }

      if sessions[idx] != session {
        sessions[idx] = session
        didChange = true
      }
    } else {
      let initialTurnID = snapshot.isGenerating
        ? makeTurnID(stepIdx: nil)
        : "claude-chat-\(snapshot.contentSignature)"
      guard archivedTurns[sid] != initialTurnID else { return }

      var session = OlloAgentSession(
        id: sid,
        provider: .claude,
        turnID: initialTurnID,
        workspaceName: "Chat",
        title: snapshot.title,
        lastUserPrompt: snapshot.lastUserPrompt,
        modelName: snapshot.modelName,
        phase: snapshot.isGenerating ? .thinking : .completed,
        isTurnTerminal: !snapshot.isGenerating,
        currentFocus: snapshot.isGenerating ? snapshot.latestFocus : nil,
        finalResponse: snapshot.latestReply,
        startedAt: snapshot.observedAt,
        updatedAt: snapshot.observedAt,
        transcriptPath: nil,
        isArchived: false
      )
      if !snapshot.isGenerating {
        markTurnTerminal(&session)
      }
      sessions.append(session)
      evictOverflowSessionsIfNeeded(protecting: sid)
      didChange = true
    }

    if didChange {
      sortSessions()
    }
  }

  private func refreshCodexIPCMonitor() {
    guard enableLiveSideEffects, isCodexEnabled, enablesInNotchApproval else {
      codexIPCClient?.stop()
      codexIPCClient = nil
      codexIPCRequestsBySessionID.removeAll()
      return
    }
    if codexIPCClient == nil {
      let client = OlloCodexIPCClient(
        codexRoot: codexRoot,
        onRequestsChanged: { [weak self] convID, requests in
          Task { @MainActor in
            self?.applyCodexIPCRequests(conversationID: convID, requests: requests)
          }
        },
        onDiagnosticsChanged: { [weak self] diag in
          Task { @MainActor in
            self?.lastCodexIPCDiagnostics = diag
          }
        }
      )
      codexIPCClient = client
      client.start()
    }
    syncCodexIPCFollows()
  }

  private func syncCodexIPCFollows() {
    guard let client = codexIPCClient else { return }
    let codexIDs = Set(
      visibleSessions
        .filter { $0.provider == .codex }
        .map(\.id)
    )
    client.syncFollowedConversations(codexIDs)
  }

  /// Applies pending approval/question requests delivered over Codex Desktop's `~/.codex/ipc/ipc.sock`.
  func applyCodexIPCRequests(
    conversationID: String,
    requests: [OlloCodexIPCPendingRequest]
  ) {
    guard isCodexEnabled, enablesInNotchApproval else { return }
    let sid = conversationID.lowercased()
    guard let idx = sessions.firstIndex(where: { $0.id == sid && !$0.isArchived }) else { return }
    // Keep live synchronous Codex Hook approval taking precedence if one is active.
    guard pendingHookApprovals[sid] == nil else { return }

    let now = nowProvider()
    if let first = requests.first(where: { !handledFingerprints.contains($0.fingerprint) }) {
      let interaction = first.toPendingInteraction()
      codexIPCRequestsBySessionID[sid] = first
      let previousInteraction = sessions[idx].pendingInteraction
      let isNew = previousInteraction?.id != interaction.id
      if isNew {
        sessions[idx].pendingInteraction = interaction
        sessions[idx].isTurnTerminal = false
        switch interaction.kind {
        case .approval:
          sessions[idx].phase = .waitingApproval
        case .question:
          sessions[idx].phase = .waitingAnswer
        }
        sessions[idx].updatedAt = now
        sortSessions()
        playApprovalPromptIfNeeded(
          interaction: interaction,
          hadPreviousInteraction: previousInteraction != nil
        )

        if autoExpandForApproval,
          !autoExpandedInteractionIDs.contains(interaction.id),
          !manuallyDismissedInteractionIDs.contains(interaction.id)
        {
          autoExpandedInteractionIDs.insert(interaction.id)
          onNewPendingInteraction?(sid)
        }
      }
    } else if codexIPCRequestsBySessionID.removeValue(forKey: sid) != nil {
      if sessions[idx].pendingInteraction != nil {
        sessions[idx].pendingInteraction = nil
        if sessions[idx].phase.needsAttention {
          sessions[idx].phase = .thinking
        }
        sortSessions()
      }
    }
  }

  private func refreshCodexRolloutMonitor() {
    guard enableLiveSideEffects, isCodexEnabled else {
      codexRolloutPollTask?.cancel()
      codexRolloutPollTask = nil
      return
    }
    guard codexRolloutPollTask == nil else { return }
    let root = codexRoot
    codexRolloutPollTask = Task { [weak self] in
      var tick = 0
      while !Task.isCancelled {
        guard let self else { return }
        tick &+= 1
        let codexRunning = !NSRunningApplication.runningApplications(
          withBundleIdentifier: OlloAgentProvider.codex.bundleIdentifier
        ).isEmpty
        let shouldScanAX = codexRunning && self.enablesInNotchApproval && self.isAccessibilityTrusted
        let codexFrontmost =
          codexRunning
          && NSWorkspace.shared.frontmostApplication?.bundleIdentifier == OlloAgentProvider.codex.bundleIdentifier
        let hasActiveCodex = self.sessions.contains(where: { $0.provider == .codex && $0.phase.isActive })
        let waitingForCardBefore = self.sessions.contains(where: {
          $0.provider == .codex && $0.phase == .waitingApproval && $0.pendingInteraction == nil
        })
        let hasPendingCodexAX = !self.codexLiveCardsBySessionID.isEmpty
        // Background Codex windows cannot use screen hit-testing (Phase 0), so always run
        // Phase 1 DOM-order traversal when Codex is active/waiting in background.
        let allowFullFallback =
          waitingForCardBefore
          || (!codexFrontmost && (hasActiveCodex || hasPendingCodexAX || tick % 2 == 0))
          || (codexFrontmost && tick % 3 == 0)

        let (states, axOutcome) = await Task.detached(priority: .utility) {
          let rollouts = OlloCodexHistoryReader.scanRecentRollouts(
            maxAge: 600,
            limit: 8,
            codexRoot: root
          )
          let outcome = shouldScanAX
            ? OlloCodexDesktopAXBridge.scanPendingApprovalWithDiagnostics(
              allowFullTreeFallback: allowFullFallback
            )
            : nil
          return (rollouts, outcome)
        }.value
        guard !Task.isCancelled else { return }

        if let axOutcome {
          self.updateCodexDesktopScanIfChanged(axOutcome.diagnostics)
        }
        self.applyCodexRolloutStates(states, desktopApprovalCard: axOutcome?.card)

        let waitingForCard = self.sessions.contains(where: {
          $0.provider == .codex && $0.phase == .waitingApproval && $0.pendingInteraction == nil
        })
        let stillActive = self.sessions.contains(where: { $0.provider == .codex && $0.phase.isActive })
        let sleepMs: Int
        if waitingForCard {
          sleepMs = 350
        } else if stillActive {
          sleepMs = 900
        } else if codexFrontmost {
          sleepMs = 1500
        } else if codexRunning {
          sleepMs = 4000
        } else {
          sleepMs = 10_000
        }
        try? await Task.sleep(for: .milliseconds(sleepMs))
      }
    }
  }

  /// Applies live Codex rollout files + optional Codex Desktop AX permission card to store state
  /// and syncs followed conversations with Codex IPC.
  func applyCodexRolloutStates(
    _ states: [OlloCodexRolloutSessionState],
    desktopApprovalCard: OlloCodexLiveApprovalCard? = nil
  ) {
    guard isCodexEnabled else { return }
    let now = nowProvider()
    var didChange = false
    var newlyArrivedApprovalSessionID: String?
    var activeRolloutPermissions: [String: (callID: String, target: String)] = [:]

    for state in states {
      let sid = state.sessionID
      if state.isTurnActive, let callID = state.pendingPermissionCallID {
        activeRolloutPermissions[sid] = (
          callID: callID,
          target: state.pendingPermissionTarget ?? "Codex 请求权限确认"
        )
      }
      let existingIdx = sessions.firstIndex(where: { $0.id == sid })
      let recentlyFinished = now.timeIntervalSince(state.updatedAt) <= 120
      guard state.isTurnActive || existingIdx != nil || recentlyFinished else { continue }

      if codexConnectionStatus != .connected {
        connectionStatuses[.codex] = .connected
      }

      let isArchivedTurn = (archivedTurns[sid] == state.turnID)

      if let idx = existingIdx {
        var session = sessions[idx]
        let turnChanged = !state.turnID.isEmpty && session.turnID != state.turnID
        if turnChanged && state.isTurnActive {
          beginNewTurn(on: &session, explicitTurnID: state.turnID, stepIdx: nil, now: state.startedAt)
          clearArchivedTurnIfNeeded(for: sid, newTurnID: state.turnID)
          session.isArchived = false
          didChange = true
        } else if isArchivedTurn {
          session.isArchived = true
        }

        if !state.title.isEmpty && session.title != state.title {
          session.title = state.title
          didChange = true
        }
        if !state.workspaceName.isEmpty && session.workspaceName != state.workspaceName {
          session.workspaceName = state.workspaceName
          didChange = true
        }
        if !state.modelName.isEmpty && session.modelName != state.modelName {
          session.modelName = state.modelName
          didChange = true
        }
        if !state.latestUserPrompt.isEmpty && session.lastUserPrompt != state.latestUserPrompt {
          session.lastUserPrompt = state.latestUserPrompt
          if session.title.isEmpty { session.title = state.latestUserPrompt }
          didChange = true
        }
        if let focus = state.latestFocus, !focus.isEmpty, session.currentFocus != focus {
          session.currentFocus = focus
          didChange = true
        }
        if let reply = state.latestReply, !reply.isEmpty, session.finalResponse != reply {
          session.finalResponse = reply
          didChange = true
        }
        if !state.traces.isEmpty && session.traces != state.traces {
          session.traces = state.traces
          didChange = true
        }
        if session.transcriptPath == nil {
          session.transcriptPath = state.filePath
        }
        if state.updatedAt > session.updatedAt {
          session.updatedAt = state.updatedAt
        }

        let hasLiveInteraction = session.pendingInteraction != nil
        if state.isTurnActive {
          session.isTurnTerminal = false
          if !hasLiveInteraction {
            let nextPhase: OlloAgentSessionPhase
            if state.isWaitingPermissionCall {
              nextPhase = .waitingApproval
            } else if let toolName = state.activeToolName {
              nextPhase = .runningTool(name: toolName, detail: state.activeToolDetail)
            } else {
              nextPhase = .thinking
            }
            if session.phase != nextPhase {
              session.phase = nextPhase
              didChange = true
            }
          }
        } else if !session.isTurnTerminal {
          session.activeToolCalls.removeAll()
          if pendingHookApprovals[sid] == nil {
            session.pendingInteraction = nil
            codexLiveCardsBySessionID.removeValue(forKey: sid)
            codexRolloutPendingCallIDBySessionID.removeValue(forKey: sid)
            codexIPCRequestsBySessionID.removeValue(forKey: sid)
          }
          session.phase = state.isInterrupted ? .interrupted : .completed
          markTurnTerminal(&session)
          if session.phase == .completed {
            playSound(.sessionCompleted)
          }
          didChange = true
        }

        if sessions[idx] != session {
          sessions[idx] = session
        }
      } else {
        guard !isArchivedTurn else { continue }
        let phase: OlloAgentSessionPhase
        if state.isTurnActive {
          if state.isWaitingPermissionCall {
            phase = .waitingApproval
          } else if let toolName = state.activeToolName {
            phase = .runningTool(name: toolName, detail: state.activeToolDetail)
          } else {
            phase = .thinking
          }
        } else {
          phase = state.isInterrupted ? .interrupted : .completed
        }

        var session = OlloAgentSession(
          id: sid,
          provider: .codex,
          turnID: state.turnID,
          workspaceName: state.workspaceName,
          title: state.title.isEmpty ? state.latestUserPrompt : state.title,
          lastUserPrompt: state.latestUserPrompt,
          modelName: state.modelName,
          phase: phase,
          isTurnTerminal: !state.isTurnActive,
          currentFocus: state.isTurnActive ? state.latestFocus : nil,
          traces: state.traces,
          finalResponse: state.latestReply,
          startedAt: state.startedAt,
          updatedAt: state.updatedAt,
          transcriptPath: state.filePath,
          isArchived: false
        )
        if !state.isTurnActive {
          markTurnTerminal(&session)
        }
        sessions.append(session)
        evictOverflowSessionsIfNeeded(protecting: sid)
        didChange = true
      }
    }

    // Bind or clear Codex Desktop Chromium AX approval card (Tier 3 when Hook & IPC are inactive).
    if enablesInNotchApproval,
      let card = desktopApprovalCard,
      !handledFingerprints.contains(card.id)
    {
      codexAXConsecutiveMisses = 0
      let codexCandidates = sessions.filter { $0.provider == .codex && !$0.isArchived }
      let targetSession =
        codexCandidates.first(where: {
          !card.windowTitle.isEmpty && !$0.title.isEmpty
            && ($0.title == card.windowTitle || card.windowTitle.contains($0.title))
        })
        ?? codexCandidates.first(where: { $0.phase == .waitingApproval })
        ?? codexCandidates.first(where: { $0.phase.isActive })
        ?? codexCandidates.max(by: { $0.updatedAt < $1.updatedAt })

      if let target = targetSession,
        let idx = sessions.firstIndex(where: { $0.id == target.id }),
        pendingHookApprovals[target.id] == nil,
        codexIPCRequestsBySessionID[target.id] == nil
      {
        let convUUID = UUID(uuidString: target.id) ?? UUID()
        let interaction = OlloAgentPendingInteraction(
          id: card.id,
          conversationID: convUUID,
          kind: .approval(scopeLabel: card.scopeLabel, targetText: card.targetText, canDeny: card.denyButton != nil)
        )
        let turnCardKey = "\(target.id)|\(sessions[idx].turnID)|\(card.id)"
        let previousInteraction = sessions[idx].pendingInteraction
        codexLiveCardsBySessionID[target.id] = card

        if previousInteraction?.id != interaction.id {
          if let prevID = previousInteraction?.id, manuallyDismissedInteractionIDs.contains(prevID) {
            manuallyDismissedInteractionIDs.insert(interaction.id)
          }
          sessions[idx].pendingInteraction = interaction
          sessions[idx].isTurnTerminal = false
          sessions[idx].phase = .waitingApproval
          sessions[idx].updatedAt = now
          didChange = true
          playApprovalPromptIfNeeded(
            interaction: interaction,
            hadPreviousInteraction: previousInteraction != nil,
            dedupKey: turnCardKey
          )

          // Only auto-expand once per (session, turn, card); never re-pop if already shown or dismissed.
          if previousInteraction == nil,
            !autoExpandedInteractionIDs.contains(interaction.id),
            !manuallyDismissedInteractionIDs.contains(interaction.id),
            !codexAutoExpandedTurnKeys.contains(turnCardKey)
          {
            autoExpandedInteractionIDs.insert(interaction.id)
            codexAutoExpandedTurnKeys.insert(turnCardKey)
            newlyArrivedApprovalSessionID = target.id
          }
        }
      }
    } else if desktopApprovalCard == nil, !codexLiveCardsBySessionID.isEmpty {
      // Hysteresis: tolerate up to 2 transient AX misses so a single busy tick never flickers the card
      // out and re-triggers auto-expand on the next tick.
      codexAXConsecutiveMisses += 1
      if codexAXConsecutiveMisses >= 3 {
        codexAXConsecutiveMisses = 0
        for (sid, _) in codexLiveCardsBySessionID {
          if let idx = sessions.firstIndex(where: { $0.id == sid }),
            pendingHookApprovals[sid] == nil,
            codexIPCRequestsBySessionID[sid] == nil,
            activeRolloutPermissions[sid] == nil,
            sessions[idx].pendingInteraction != nil
          {
            sessions[idx].pendingInteraction = nil
            if sessions[idx].phase.needsAttention {
              sessions[idx].phase = .thinking
            }
            didChange = true
          }
        }
        codexLiveCardsBySessionID.removeAll()
      }
    }

    // Tier 3b: Background rollout-backed approval card — works even when `ChatGPT.app` is occluded,
    // hidden, minimized, or on another Space so Chromium suspends its background AX tree.
    if enablesInNotchApproval {
      for (sid, perm) in activeRolloutPermissions {
        guard let idx = sessions.firstIndex(where: { $0.id == sid && !$0.isArchived }),
          pendingHookApprovals[sid] == nil,
          codexIPCRequestsBySessionID[sid] == nil
        else { continue }

        codexRolloutPendingCallIDBySessionID[sid] = perm.callID
        guard codexLiveCardsBySessionID[sid] == nil else { continue }

        let interactionID = "codex-rollout-\(perm.callID)"
        guard !handledFingerprints.contains(interactionID) else { continue }

        let convUUID = UUID(uuidString: sid) ?? UUID()
        let interaction = OlloAgentPendingInteraction(
          id: interactionID,
          conversationID: convUUID,
          kind: .approval(scopeLabel: "允许一次", targetText: perm.target, canDeny: true)
        )
        let turnCardKey = "\(sid)|\(sessions[idx].turnID)|\(interactionID)"
        let previousInteraction = sessions[idx].pendingInteraction

        if previousInteraction?.id != interaction.id {
          if let prevID = previousInteraction?.id, manuallyDismissedInteractionIDs.contains(prevID) {
            manuallyDismissedInteractionIDs.insert(interaction.id)
          }
          sessions[idx].pendingInteraction = interaction
          sessions[idx].isTurnTerminal = false
          sessions[idx].phase = .waitingApproval
          sessions[idx].updatedAt = now
          didChange = true
          playApprovalPromptIfNeeded(
            interaction: interaction,
            hadPreviousInteraction: previousInteraction != nil,
            dedupKey: turnCardKey
          )

          if previousInteraction == nil,
            !autoExpandedInteractionIDs.contains(interaction.id),
            !manuallyDismissedInteractionIDs.contains(interaction.id),
            !codexAutoExpandedTurnKeys.contains(turnCardKey)
          {
            autoExpandedInteractionIDs.insert(interaction.id)
            codexAutoExpandedTurnKeys.insert(turnCardKey)
            if newlyArrivedApprovalSessionID == nil {
              newlyArrivedApprovalSessionID = sid
            }
          }
        }
      }

      // Clear rollout-backed approvals immediately once Codex writes `custom_tool_call_output`.
      for sid in Array(codexRolloutPendingCallIDBySessionID.keys) where activeRolloutPermissions[sid] == nil {
        codexRolloutPendingCallIDBySessionID.removeValue(forKey: sid)
        if let idx = sessions.firstIndex(where: { $0.id == sid }),
          pendingHookApprovals[sid] == nil,
          codexIPCRequestsBySessionID[sid] == nil,
          codexLiveCardsBySessionID[sid] == nil,
          let current = sessions[idx].pendingInteraction,
          current.id.hasPrefix("codex-rollout-")
        {
          sessions[idx].pendingInteraction = nil
          if sessions[idx].phase.needsAttention {
            sessions[idx].phase = .thinking
          }
          didChange = true
        }
      }
    }

    if didChange {
      sortSessions()
    }

    if let newlyArrivedApprovalSessionID, autoExpandForApproval {
      onNewPendingInteraction?(newlyArrivedApprovalSessionID)
    }

    if enableLiveSideEffects {
      syncCodexIPCFollows()
    }
  }

  private func refreshTranscriptPoller() {
    guard hasActiveSession else {
      transcriptPollTask?.cancel()
      transcriptPollTask = nil
      return
    }
    guard transcriptPollTask == nil else { return }
    transcriptPollTask = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(2500))
        guard !Task.isCancelled, let self else { return }
        let active = self.visibleSessions.filter { $0.phase.isActive }
        guard !active.isEmpty else {
          self.transcriptPollTask = nil
          return
        }
        for session in active {
          self.enrichSessionFromDisk(
            sessionID: session.id,
            provider: session.provider,
            expectedTurnID: session.turnID,
            transcriptHint: session.transcriptPath
          )
        }
      }
    }
  }

  private func refreshDesktopMonitor() {
    guard enableLiveSideEffects,
      isAntigravityEnabled,
      enablesInNotchApproval
    else {
      desktopScanTask?.cancel()
      desktopScanTask = nil
      return
    }

    guard desktopScanTask == nil else { return }
    desktopScanTask = Task { [weak self] in
      while !Task.isCancelled {
        guard let self else { return }
        let antigravityRunning = !NSRunningApplication.runningApplications(
          withBundleIdentifier: OlloAgentProvider.antigravity.bundleIdentifier
        ).isEmpty

        if !antigravityRunning {
          self.clearPendingInteractions(provider: .antigravity)
          let trusted = OlloAntigravityDesktopBridge.isAccessibilityTrusted
          if self.isAccessibilityTrusted != trusted {
            self.isAccessibilityTrusted = trusted
          }
          self.updateDesktopScanIfChanged(
            OlloDesktopScanDiagnostics(
              scannedAt: Date(),
              accessibilityTrusted: trusted,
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
          try? await Task.sleep(for: .milliseconds(10_000))
          continue
        }

        let activeUUIDs = Set(
          self.visibleSessions.filter { $0.phase.isActive }.compactMap(\.conversationUUID)
        )

        let outcome = await Task.detached(priority: .utility) {
          OlloAntigravityDesktopBridge.scanPendingCards(
            for: activeUUIDs,
            includeAnyOpenConversation: true
          )
        }.value
        guard !Task.isCancelled else { return }

        if self.isAccessibilityTrusted != outcome.diagnostics.accessibilityTrusted {
          self.isAccessibilityTrusted = outcome.diagnostics.accessibilityTrusted
        }
        self.updateDesktopScanIfChanged(outcome.diagnostics)

        if outcome.diagnostics.accessibilityTrusted && outcome.diagnostics.appRunning {
          self.applyScannedDesktopCards(outcome.cards)
        } else if !outcome.diagnostics.accessibilityTrusted || !outcome.diagnostics.appRunning {
          self.clearPendingInteractions(provider: .antigravity)
        }

        let hasActiveAG = self.visibleSessions.contains {
          $0.provider == .antigravity && ($0.phase.isActive || $0.pendingInteraction != nil)
        }
        let sleepMs = hasActiveAG ? 1200 : 4000
        try? await Task.sleep(for: .milliseconds(sleepMs))
      }
    }
  }

  private func updateDesktopScanIfChanged(_ next: OlloDesktopScanDiagnostics) {
    if let prev = lastDesktopScan, prev.hasSameContent(as: next) {
      return
    }
    lastDesktopScan = next
  }

  private func updateCodexDesktopScanIfChanged(_ next: OlloCodexDesktopScanDiagnostics) {
    if let prev = lastCodexDesktopScan, prev.hasSameContent(as: next) {
      return
    }
    lastCodexDesktopScan = next
  }

  private func applyScannedDesktopCards(_ scanned: [UUID: OlloLiveDesktopCard]) {
    var interactionsBySessionID: [String: OlloAgentPendingInteraction] = [:]
    for (uuid, liveCard) in scanned {
      let sid = uuid.uuidString.lowercased()
      if handledFingerprints.contains(liveCard.parsed.fingerprint) { continue }
      liveCardsBySessionID[sid] = liveCard
      interactionsBySessionID[sid] = liveCard.parsed.toPendingInteraction()
    }
    applyObservedInteractions(interactionsBySessionID)
  }

  /// Applies discovered pending interactions to existing sessions, auto-admitting sessions
  /// discovered directly from an open Antigravity window even if an earlier Hook was missed.
  func applyObservedInteractions(_ interactionsBySessionID: [String: OlloAgentPendingInteraction]) {
    var didChange = false
    var newlyArrivedSessionID: String?
    let now = nowProvider()

    // Ensure every conversation with a live approval/question card has a visible session row.
    for (sid, interaction) in interactionsBySessionID {
      if let idx = sessions.firstIndex(where: { $0.id == sid }) {
        if sessions[idx].isArchived || sessions[idx].isTurnTerminal {
          if sessions[idx].pendingInteraction?.id != interaction.id {
            beginNewTurn(on: &sessions[idx], stepIdx: nil, now: now)
            clearArchivedTurnIfNeeded(for: sid, newTurnID: sessions[idx].turnID)
            sessions[idx].isArchived = false
            didChange = true
          }
        }
      } else {
        let session = OlloAgentSession(
          id: sid,
          provider: .antigravity,
          turnID: makeTurnID(stepIdx: nil),
          workspaceName: sessionMetadataHints[sid]?.workspaceName ?? "",
          title: sessionMetadataHints[sid]?.lastUserPrompt ?? "",
          lastUserPrompt: sessionMetadataHints[sid]?.lastUserPrompt ?? "",
          modelName: sessionMetadataHints[sid]?.modelName ?? "",
          phase: .waitingApproval,
          startedAt: now,
          updatedAt: now,
          transcriptPath: sessionMetadataHints[sid]?.transcriptPath
        )
        sessions.append(session)
        evictOverflowSessionsIfNeeded(protecting: sid)
        didChange = true
        if enableLiveSideEffects {
          enrichSessionFromDisk(
            sessionID: sid,
            provider: .antigravity,
            expectedTurnID: session.turnID,
            transcriptHint: session.transcriptPath
          )
        }
      }
    }

    var activeInteractionIDs = Set<String>()
    for idx in sessions.indices where !sessions[idx].isArchived {
      if sessions[idx].provider != .antigravity {
        if let pending = sessions[idx].pendingInteraction {
          activeInteractionIDs.insert(pending.id)
        }
        continue
      }
      let sid = sessions[idx].id
      if let interaction = interactionsBySessionID[sid] {
        activeInteractionIDs.insert(interaction.id)
        let previousInteraction = sessions[idx].pendingInteraction
        if previousInteraction?.id != interaction.id {
          sessions[idx].pendingInteraction = interaction
          sessions[idx].updatedAt = now
          switch interaction.kind {
          case .approval:
            sessions[idx].phase = .waitingApproval
          case .question:
            sessions[idx].phase = .waitingAnswer
          }
          didChange = true
          playApprovalPromptIfNeeded(
            interaction: interaction,
            hadPreviousInteraction: previousInteraction != nil
          )

          if !autoExpandedInteractionIDs.contains(interaction.id),
            !manuallyDismissedInteractionIDs.contains(interaction.id)
          {
            autoExpandedInteractionIDs.insert(interaction.id)
            if newlyArrivedSessionID == nil {
              newlyArrivedSessionID = sid
            }
          }
        }
      } else if sessions[idx].pendingInteraction != nil {
        liveCardsBySessionID.removeValue(forKey: sid)
        sessions[idx].pendingInteraction = nil
        if sessions[idx].phase.needsAttention {
          sessions[idx].phase = .thinking
        }
        didChange = true
      }
    }

    // Drop stale Antigravity dismissal/auto-expand records once their cards disappear,
    // without ever wiping Codex's dedup/dismissal records during Antigravity polling.
    autoExpandedInteractionIDs = autoExpandedInteractionIDs.filter { id in
      id.hasPrefix("codex-") || id.hasPrefix("hook-") || activeInteractionIDs.contains(id)
    }
    manuallyDismissedInteractionIDs = manuallyDismissedInteractionIDs.filter { id in
      id.hasPrefix("codex-") || id.hasPrefix("hook-") || activeInteractionIDs.contains(id)
    }
    soundedInteractionIDs = soundedInteractionIDs.filter { id in
      id.hasPrefix("codex-") || id.hasPrefix("hook-") || id.contains("|") || activeInteractionIDs.contains(id)
    }

    if didChange {
      if connectionStatus == .waitingForSession && !visibleSessions.isEmpty {
        connectionStatuses[.antigravity] = .connected
      }
      sortSessions()
    }

    if let newlyArrivedSessionID, autoExpandForApproval {
      onNewPendingInteraction?(newlyArrivedSessionID)
    }
  }

  private func clearPendingInteractions(provider: OlloAgentProvider? = nil) {
    if provider == nil || provider == .antigravity {
      liveCardsBySessionID.removeAll()
    }
    if provider == nil || provider == .codex {
      passthroughHookApprovals(for: provider == nil ? nil : .codex)
      codexLiveCardsBySessionID.removeAll()
      codexRolloutPendingCallIDBySessionID.removeAll()
      codexIPCRequestsBySessionID.removeAll()
      codexAXConsecutiveMisses = 0
    }
    if let provider, provider != .antigravity && provider != .codex {
      passthroughHookApprovals(for: provider)
    }
    for idx in sessions.indices where sessions[idx].pendingInteraction != nil {
      if let provider, sessions[idx].provider != provider { continue }
      sessions[idx].pendingInteraction = nil
      if sessions[idx].phase.needsAttention {
        sessions[idx].phase = .thinking
      }
    }
  }

  private func passthroughHookApprovals(for provider: OlloAgentProvider?) {
    guard let provider else {
      passthroughAllHookApprovals()
      return
    }
    let matchingIDs = Set(sessions.filter { $0.provider == provider }.map(\.id))
    for sid in matchingIDs {
      passthroughHookApproval(for: sid)
    }
  }

  private func passthroughHookApproval(for sessionID: String) {
    if let pending = pendingHookApprovals.removeValue(forKey: sessionID) {
      pending.respond("passthrough")
    }
  }

  private func passthroughAllHookApprovals() {
    let entries = pendingHookApprovals
    pendingHookApprovals.removeAll()
    for (_, entry) in entries {
      entry.respond("passthrough")
    }
  }

  private func recordMetadataHint(for id: String, message: OlloAgentHookMessage) {
    var hint = sessionMetadataHints[id] ?? SessionMetadataHint()
    if let ws = message.workspacePath, !ws.isEmpty {
      let name = OlloAgentTextCleaner.workspaceName(from: ws)
      if !name.isEmpty { hint.workspaceName = name }
    }
    if let path = message.transcriptPath, !path.isEmpty {
      hint.transcriptPath = path
    }
    if let model = message.modelName, !model.isEmpty {
      hint.modelName = model
    }
    if let input = message.lastUserInput, !input.isEmpty {
      let cleaned = OlloAgentTextCleaner.cleanUserPrompt(input)
      if !cleaned.isEmpty { hint.lastUserPrompt = cleaned }
    }
    sessionMetadataHints[id] = hint
    if sessionMetadataHints.count > Self.maxMetadataHints,
      let staleKey = sessionMetadataHints.keys.first(where: { $0 != id })
    {
      sessionMetadataHints.removeValue(forKey: staleKey)
    }
  }

  private func applyMetadata(from message: OlloAgentHookMessage, to session: inout OlloAgentSession) {
    if let ws = message.workspacePath, !ws.isEmpty {
      let name = OlloAgentTextCleaner.workspaceName(from: ws)
      if !name.isEmpty { session.workspaceName = name }
    }
    if let path = message.transcriptPath, !path.isEmpty {
      session.transcriptPath = path
    }
    if let model = message.modelName, !model.isEmpty {
      session.modelName = model
    }
    if let input = message.lastUserInput, !input.isEmpty {
      let cleaned = OlloAgentTextCleaner.cleanUserPrompt(input)
      if !cleaned.isEmpty {
        session.lastUserPrompt = cleaned
        if session.title.isEmpty {
          session.title = cleaned
        }
      }
    }
  }

  private func createSession(
    id: String,
    provider: OlloAgentProvider,
    message: OlloAgentHookMessage,
    now: Date
  ) -> Int {
    let hint = sessionMetadataHints[id]
    let prompt = message.lastUserInput.map(OlloAgentTextCleaner.cleanUserPrompt) ?? hint?.lastUserPrompt ?? ""
    let workspace = OlloAgentTextCleaner.workspaceName(from: message.workspacePath)
    let explicitTurn = message.turnId?.trimmingCharacters(in: .whitespacesAndNewlines)
    let turnID = (explicitTurn?.isEmpty == false ? explicitTurn! : nil) ?? makeTurnID(stepIdx: message.stepIdx)
    let session = OlloAgentSession(
      id: id,
      provider: provider,
      turnID: turnID,
      workspaceName: workspace.isEmpty ? (hint?.workspaceName ?? "") : workspace,
      title: prompt,
      lastUserPrompt: prompt,
      modelName: message.modelName ?? hint?.modelName ?? "",
      phase: .thinking,
      startedAt: now,
      updatedAt: now,
      transcriptPath: message.transcriptPath ?? hint?.transcriptPath,
      currentTurnFirstStep: message.stepIdx
    )
    sessions.append(session)
    evictOverflowSessionsIfNeeded(protecting: id)
    return sessions.firstIndex(where: { $0.id == id }) ?? (sessions.count - 1)
  }

  private func beginNewTurn(
    on session: inout OlloAgentSession,
    explicitTurnID: String? = nil,
    stepIdx: Int?,
    now: Date
  ) {
    let cleanTurn = explicitTurnID?.trimmingCharacters(in: .whitespacesAndNewlines)
    session.turnID = (cleanTurn?.isEmpty == false ? cleanTurn! : nil) ?? makeTurnID(stepIdx: stepIdx)
    session.isTurnTerminal = false
    session.activeToolCalls.removeAll()
    session.pendingInteraction = nil
    session.finalResponse = nil
    session.currentFocus = nil
    session.planProgress = nil
    session.traces.removeAll()
    session.startedAt = now
    session.currentTurnFirstStep = stepIdx
    session.phase = .thinking
    if session.provider == .codex {
      let prefix = "\(session.id)|"
      codexAutoExpandedTurnKeys = codexAutoExpandedTurnKeys.filter { !$0.hasPrefix(prefix) }
      let otherActiveCodexIDs = Set(
        sessions.filter { $0.id != session.id && $0.provider == .codex }.compactMap { $0.pendingInteraction?.id }
      )
      handledFingerprints = handledFingerprints.filter { !$0.hasPrefix("codex-ax-") || otherActiveCodexIDs.contains($0) }
      autoExpandedInteractionIDs = autoExpandedInteractionIDs.filter {
        !$0.hasPrefix("codex-ax-") || otherActiveCodexIDs.contains($0)
      }
      manuallyDismissedInteractionIDs = manuallyDismissedInteractionIDs.filter {
        !$0.hasPrefix("codex-ax-") || otherActiveCodexIDs.contains($0)
      }
      soundedInteractionIDs = soundedInteractionIDs.filter {
        !$0.hasPrefix(prefix) && (!$0.hasPrefix("codex-ax-") || otherActiveCodexIDs.contains($0))
      }
      codexLiveCardsBySessionID.removeValue(forKey: session.id)
      codexRolloutPendingCallIDBySessionID.removeValue(forKey: session.id)
      codexAXConsecutiveMisses = 0
    }
  }

  private func markTurnTerminal(_ session: inout OlloAgentSession) {
    session.isTurnTerminal = true
    if !session.turnID.isEmpty && !session.completedTurnIDs.contains(session.turnID) {
      session.completedTurnIDs.append(session.turnID)
      if session.completedTurnIDs.count > Self.maxCompletedTurnsPerSession {
        session.completedTurnIDs.removeFirst(
          session.completedTurnIDs.count - Self.maxCompletedTurnsPerSession
        )
      }
    }
  }

  private func makeTurnID(stepIdx: Int?) -> String {
    "turn-\(stepIdx ?? 0)-\(UUID().uuidString.prefix(8))"
  }

  private func removeActiveToolCall(
    from session: inout OlloAgentSession,
    callID: String?,
    toolName: String?
  ) {
    if let callID, !callID.isEmpty,
      let idx = session.activeToolCalls.firstIndex(where: { $0.id == callID })
    {
      session.activeToolCalls.remove(at: idx)
      return
    }
    if let toolName, !toolName.isEmpty,
      let idx = session.activeToolCalls.lastIndex(where: { $0.name == toolName })
    {
      session.activeToolCalls.remove(at: idx)
    } else if !session.activeToolCalls.isEmpty {
      session.activeToolCalls.removeLast()
    }
  }

  private func evictOverflowSessionsIfNeeded(protecting protectedID: String) {
    while sessions.count > Self.maxSessions {
      if let inactiveIdx = sessions.enumerated()
        .filter({ $0.element.id != protectedID && $0.element.id != selectedSessionID && !$0.element.phase.isActive })
        .min(by: { $0.element.updatedAt < $1.element.updatedAt })?.offset
      {
        let removedID = sessions.remove(at: inactiveIdx).id
        liveCardsBySessionID.removeValue(forKey: removedID)
      } else if let oldestIdx = sessions.enumerated()
        .filter({ $0.element.id != protectedID && $0.element.id != selectedSessionID })
        .min(by: { $0.element.updatedAt < $1.element.updatedAt })?.offset
      {
        let removedID = sessions.remove(at: oldestIdx).id
        liveCardsBySessionID.removeValue(forKey: removedID)
      } else {
        break
      }
    }
  }

  private func recordArchivedTurn(sessionID: String, turnID: String) {
    archivedTurns[sessionID] = turnID
    if archivedTurns.count > Self.maxArchivedTurns,
      let dropKey = archivedTurns.keys.first(where: { $0 != sessionID })
    {
      archivedTurns.removeValue(forKey: dropKey)
    }
    userDefaults.set(archivedTurns, forKey: Keys.archivedTurns)
  }

  private func clearArchivedTurnIfNeeded(for sessionID: String, newTurnID: String) {
    if let archived = archivedTurns[sessionID], archived != newTurnID {
      archivedTurns.removeValue(forKey: sessionID)
      userDefaults.set(archivedTurns, forKey: Keys.archivedTurns)
    }
  }

  private func foldChildSessionIntoParent(childID: String, parentID: String, role: String?) {
    guard let childIdx = sessions.firstIndex(where: { $0.id == childID }) else { return }
    let child = sessions.remove(at: childIdx)
    if selectedSessionID == childID {
      selectedSessionID = nil
    }
    liveCardsBySessionID.removeValue(forKey: childID)
    guard let parentIdx = sessions.firstIndex(where: { $0.id == parentID }) else { return }
    let subagent = OlloAgentSubagent(
      id: childID,
      role: role ?? (child.title.isEmpty ? "子任务" : child.title),
      phase: child.phase,
      updatedAt: child.updatedAt
    )
    if let existingSub = sessions[parentIdx].subagents.firstIndex(where: { $0.id == childID }) {
      sessions[parentIdx].subagents[existingSub] = subagent
    } else {
      sessions[parentIdx].subagents.append(subagent)
    }
  }

  private func updateSubagent(childID: String, parentID: String, message: OlloAgentHookMessage, now: Date) {
    guard let parentIdx = sessions.firstIndex(where: { $0.id == parentID }) else { return }
    let phase: OlloAgentSessionPhase
    switch message.event {
    case "PreToolUse":
      phase = .runningTool(name: message.toolName ?? "tool", detail: message.toolSummary)
    case "Stop" where message.fullyIdle != false:
      phase = OlloAgentSessionPhase.classifyStop(
        terminationReason: message.terminationReason,
        error: message.error
      )
    default:
      phase = .thinking
    }
    if let existingSub = sessions[parentIdx].subagents.firstIndex(where: { $0.id == childID }) {
      sessions[parentIdx].subagents[existingSub].phase = phase
      sessions[parentIdx].subagents[existingSub].updatedAt = now
    } else {
      sessions[parentIdx].subagents.append(
        OlloAgentSubagent(id: childID, role: "子任务", phase: phase, updatedAt: now)
      )
    }
  }

  private func appendTrace(to session: inout OlloAgentSession, item: OlloAgentTraceItem) {
    if session.traces.contains(where: { $0.id == item.id }) { return }
    session.traces.append(item)
    session.traces.sort { $0.timestamp < $1.timestamp }
    if session.traces.count > 24 {
      session.traces.removeFirst(session.traces.count - 24)
    }
  }

  private func sortSessions() {
    sessions.sort { lhs, rhs in
      if lhs.pendingInteraction != nil, rhs.pendingInteraction == nil { return true }
      if lhs.pendingInteraction == nil, rhs.pendingInteraction != nil { return false }
      if lhs.phase.isActive != rhs.phase.isActive { return lhs.phase.isActive }
      return lhs.updatedAt > rhs.updatedAt
    }
  }

  private func playSound(_ cue: OlloAgentSoundCue) {
    guard cue.isEnabled(in: userDefaults) else { return }
    if let soundPlayer {
      soundPlayer(cue)
    } else if enableLiveSideEffects {
      OlloAgentSoundPlayer.shared.play(cue)
    }
  }

  private func playApprovalPromptIfNeeded(
    interaction: OlloAgentPendingInteraction,
    hadPreviousInteraction: Bool,
    dedupKey: String? = nil
  ) {
    guard case .approval = interaction.kind else { return }
    guard !hadPreviousInteraction else { return }
    let key = dedupKey ?? interaction.id
    guard soundedInteractionIDs.insert(key).inserted else { return }
    playSound(.approvalPrompt)
  }

  private func showNotice(_ message: String) {
    lastActionNotice = message
    noticeClearTask?.cancel()
    noticeClearTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(2.8))
      guard !Task.isCancelled else { return }
      self?.lastActionNotice = nil
    }
  }
}
