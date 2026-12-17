import Foundation
import SQLite3

struct OlloCodexSessionMetadata: Equatable, Sendable {
  var title: String?
  var workspaceName: String?
  var modelName: String?
  var latestUserPrompt: String?
  var latestFocus: String?
  var latestReply: String?
  var traces: [OlloAgentTraceItem] = []
}

struct OlloCodexRolloutSessionState: Equatable, Sendable {
  let sessionID: String
  let turnID: String
  let filePath: String
  let title: String
  let workspaceName: String
  let modelName: String
  let latestUserPrompt: String
  let latestFocus: String?
  let latestReply: String?
  let traces: [OlloAgentTraceItem]
  let activeToolName: String?
  let activeToolDetail: String?
  let isTurnActive: Bool
  let isInterrupted: Bool
  let isWaitingPermissionCall: Bool
  let pendingPermissionCallID: String?
  let pendingPermissionTarget: String?
  let startedAt: Date
  let updatedAt: Date

  init(
    sessionID: String,
    turnID: String,
    filePath: String,
    title: String,
    workspaceName: String,
    modelName: String,
    latestUserPrompt: String,
    latestFocus: String? = nil,
    latestReply: String?,
    traces: [OlloAgentTraceItem] = [],
    activeToolName: String?,
    activeToolDetail: String?,
    isTurnActive: Bool,
    isInterrupted: Bool,
    isWaitingPermissionCall: Bool,
    pendingPermissionCallID: String? = nil,
    pendingPermissionTarget: String? = nil,
    startedAt: Date,
    updatedAt: Date
  ) {
    self.sessionID = sessionID
    self.turnID = turnID
    self.filePath = filePath
    self.title = title
    self.workspaceName = workspaceName
    self.modelName = modelName
    self.latestUserPrompt = latestUserPrompt
    self.latestFocus = latestFocus
    self.latestReply = latestReply
    self.traces = traces
    self.activeToolName = activeToolName
    self.activeToolDetail = activeToolDetail
    self.isTurnActive = isTurnActive
    self.isInterrupted = isInterrupted
    self.isWaitingPermissionCall = isWaitingPermissionCall
    self.pendingPermissionCallID = pendingPermissionCallID
    self.pendingPermissionTarget = pendingPermissionTarget
    self.startedAt = startedAt
    self.updatedAt = updatedAt
  }
}

/// Lightweight read-only reader & live rollout scanner for `~/.codex/`:
/// - Reads thread titles from `session_index.jsonl` and `state_5.sqlite` (`threads`).
/// - Parses active/recent `sessions/YYYY/MM/DD/rollout-*.jsonl` files in real time without
///   requiring Codex hook trust approval.
enum OlloCodexHistoryReader {
  private struct FileSignature: Equatable {
    let mtime: TimeInterval
    let size: UInt64
  }

  private struct RolloutCacheEntry {
    let sig: FileSignature
    let state: OlloCodexRolloutSessionState?
  }

  private struct IndexTitlesCacheEntry {
    let path: String
    let sig: FileSignature
    let titles: [String: String]
  }

  private struct SQLiteTitleCacheKey: Hashable {
    let dbPath: String
    let sessionID: String
  }

  private struct SQLiteTitleCacheEntry {
    let dbSig: FileSignature
    let walSig: FileSignature?
    let title: String?
  }

  private static let cacheLock = NSLock()
  private static var rolloutCache: [String: RolloutCacheEntry] = [:]
  private static var indexTitlesCache: IndexTitlesCacheEntry?
  private static var sqliteTitleCache: [SQLiteTitleCacheKey: SQLiteTitleCacheEntry] = [:]
  private static let pathRegex = try? NSRegularExpression(pattern: #""(/[^"\n\r]{2,260})""#)
  private static let reasonRegex = try? NSRegularExpression(pattern: #"(?:"reason"|reason)\s*:\s*"([^"\n\r]{2,240})""#)
  private static let taskStartedMarker = Data("\"task_started\"".utf8)
  private static let taskCompleteMarker = Data("\"task_complete\"".utf8)
  private static let turnAbortedMarker = Data("\"turn_aborted\"".utf8)

  private static func fileSignature(atPath path: String) -> FileSignature? {
    var st = stat()
    guard stat(path, &st) == 0 else { return nil }
    let mtime = TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000.0
    return FileSignature(mtime: mtime, size: UInt64(max(0, st.st_size)))
  }

  static func defaultCodexRoot() -> URL {
    if let env = ProcessInfo.processInfo.environment["CODEX_HOME"], !env.isEmpty {
      return URL(fileURLWithPath: env, isDirectory: true)
    }
    return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
  }

  /// Scans today's and yesterday's `~/.codex/sessions/YYYY/MM/DD/` rollout files modified within `maxAge`.
  static func scanRecentRollouts(
    maxAge: TimeInterval = 600,
    limit: Int = 8,
    codexRoot: URL = defaultCodexRoot(),
    now: Date = Date()
  ) -> [OlloCodexRolloutSessionState] {
    let candidateFiles = recentRolloutFiles(maxAge: maxAge, limit: limit, codexRoot: codexRoot, now: now)
    guard !candidateFiles.isEmpty else { return [] }

    let indexTitles = readRecentThreadTitles(codexRoot: codexRoot)
    var results: [OlloCodexRolloutSessionState] = []

    for (fileURL, modifiedAt) in candidateFiles {
      guard var state = parseRolloutFile(at: fileURL, fallbackModifiedAt: modifiedAt) else {
        continue
      }
      let resolvedTitle =
        indexTitles[state.sessionID]
        ?? readSQLiteThreadTitle(sessionID: state.sessionID, codexRoot: codexRoot)
        ?? (state.title.isEmpty ? state.latestUserPrompt : state.title)
      if !resolvedTitle.isEmpty && resolvedTitle != state.title {
        state = OlloCodexRolloutSessionState(
          sessionID: state.sessionID,
          turnID: state.turnID,
          filePath: state.filePath,
          title: resolvedTitle,
          workspaceName: state.workspaceName,
          modelName: state.modelName,
          latestUserPrompt: state.latestUserPrompt,
          latestFocus: state.latestFocus,
          latestReply: state.latestReply,
          traces: state.traces,
          activeToolName: state.activeToolName,
          activeToolDetail: state.activeToolDetail,
          isTurnActive: state.isTurnActive,
          isInterrupted: state.isInterrupted,
          isWaitingPermissionCall: state.isWaitingPermissionCall,
          pendingPermissionCallID: state.pendingPermissionCallID,
          pendingPermissionTarget: state.pendingPermissionTarget,
          startedAt: state.startedAt,
          updatedAt: state.updatedAt
        )
      }
      results.append(state)
    }

    return results.sorted { $0.updatedAt > $1.updatedAt }
  }

  static func readMetadata(
    sessionID: String,
    transcriptHint: String?,
    codexRoot: URL = defaultCodexRoot()
  ) -> OlloCodexSessionMetadata {
    let normalizedID = sessionID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    var metadata = OlloCodexSessionMetadata()

    if let indexTitle = readThreadTitle(sessionID: normalizedID, codexRoot: codexRoot)
      ?? readSQLiteThreadTitle(sessionID: normalizedID, codexRoot: codexRoot)
    {
      metadata.title = indexTitle
    }

    if let rolloutFile = locateRolloutFile(
      sessionID: normalizedID,
      hintPath: transcriptHint,
      codexRoot: codexRoot
    ) {
      let parsed = readRolloutSnapshot(at: rolloutFile)
      if metadata.workspaceName == nil { metadata.workspaceName = parsed.workspaceName }
      if metadata.modelName == nil { metadata.modelName = parsed.modelName }
      if metadata.latestUserPrompt == nil { metadata.latestUserPrompt = parsed.latestUserPrompt }
      if metadata.latestFocus == nil { metadata.latestFocus = parsed.latestFocus }
      if metadata.latestReply == nil { metadata.latestReply = parsed.latestReply }
      if metadata.traces.isEmpty { metadata.traces = parsed.traces }
    }

    return metadata
  }

  static func readThreadTitle(
    sessionID: String,
    codexRoot: URL = defaultCodexRoot()
  ) -> String? {
    readRecentThreadTitles(codexRoot: codexRoot)[sessionID.lowercased()]
  }

  static func locateRolloutFile(
    sessionID: String,
    hintPath: String?,
    codexRoot: URL = defaultCodexRoot()
  ) -> URL? {
    if let hintPath, !hintPath.isEmpty {
      let url = URL(fileURLWithPath: hintPath)
      if FileManager.default.fileExists(atPath: url.path) {
        return url
      }
    }

    let suffix = "-\(sessionID.lowercased()).jsonl"
    let sessionsRoot = codexRoot.appendingPathComponent("sessions", isDirectory: true)
    guard let enumerator = FileManager.default.enumerator(
      at: sessionsRoot,
      includingPropertiesForKeys: [.isRegularFileKey],
      options: [.skipsHiddenFiles]
    ) else {
      return nil
    }
    for case let fileURL as URL in enumerator {
      if fileURL.lastPathComponent.lowercased().hasSuffix(suffix) {
        return fileURL
      }
    }
    return nil
  }

  static func readRolloutSnapshot(at url: URL) -> OlloCodexSessionMetadata {
    guard let state = parseRolloutFile(at: url, fallbackModifiedAt: Date()) else {
      return OlloCodexSessionMetadata()
    }
    return OlloCodexSessionMetadata(
      title: state.title.isEmpty ? nil : state.title,
      workspaceName: state.workspaceName.isEmpty ? nil : state.workspaceName,
      modelName: state.modelName.isEmpty ? nil : state.modelName,
      latestUserPrompt: state.latestUserPrompt.isEmpty ? nil : state.latestUserPrompt,
      latestFocus: state.latestFocus,
      latestReply: state.latestReply,
      traces: state.traces
    )
  }

  static func parseRolloutFile(
    at url: URL,
    fallbackModifiedAt: Date
  ) -> OlloCodexRolloutSessionState? {
    let sig = fileSignature(atPath: url.path)
    if let sig {
      cacheLock.lock()
      if let cached = rolloutCache[url.path], cached.sig == sig {
        cacheLock.unlock()
        return cached.state
      }
      cacheLock.unlock()
    }

    var sessionID = extractSessionID(fromFilename: url.lastPathComponent) ?? ""
    var workspaceName = ""
    var modelName = ""
    var latestUserPrompt = ""
    var latestFocus: String?
    var latestReply: String?
    var activeTurnID: String?
    var lastTurnID = ""
    var isInterrupted = false
    var sawTurnLifecycleEvent = false
    var openTools: [(id: String, name: String, detail: String?, isPermissionTool: Bool, permissionTarget: String?)] = []
    var traces: [OlloAgentTraceItem] = []
    var traceSequence = 0
    var startedAt: Date?
    var latestTimestamp: Date?

    func appendTrace(kind: OlloAgentTraceItem.Kind, id: String? = nil, title: String, detail: String? = nil, timestamp: Date) {
      let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !cleaned.isEmpty else { return }
      traceSequence += 1
      let itemID = id ?? "codex-trace-\(traceSequence)"
      if traces.last?.kind == kind && traces.last?.title == cleaned { return }
      if traces.contains(where: { $0.id == itemID }) { return }
      traces.append(
        OlloAgentTraceItem(
          id: itemID,
          kind: kind,
          title: cleaned,
          detail: detail,
          timestamp: timestamp
        )
      )
      if traces.count > 24 {
        traces.removeFirst(traces.count - 24)
      }
    }

    func consume(_ obj: [String: Any]) {
      guard let entryType = obj["type"] as? String,
        let payload = obj["payload"] as? [String: Any]
      else { return }

      let eventTime: Date
      if let tsStr = obj["timestamp"] as? String, let ts = parseISO8601(tsStr) {
        if startedAt == nil { startedAt = ts }
        latestTimestamp = ts
        eventTime = ts
      } else {
        eventTime = latestTimestamp ?? fallbackModifiedAt
      }

      switch entryType {
      case "session_meta":
        if let id = (payload["id"] as? String) ?? (payload["session_id"] as? String), !id.isEmpty {
          sessionID = id.lowercased()
        }
        if let cwd = payload["cwd"] as? String, !cwd.isEmpty {
          let name = OlloAgentTextCleaner.workspaceName(from: cwd)
          if !name.isEmpty { workspaceName = name }
        }

      case "turn_context":
        if let cwd = payload["cwd"] as? String, !cwd.isEmpty {
          let name = OlloAgentTextCleaner.workspaceName(from: cwd)
          if !name.isEmpty { workspaceName = name }
        }
        if let model = payload["model"] as? String, !model.isEmpty {
          modelName = model
        }
        if let tid = payload["turn_id"] as? String, !tid.isEmpty {
          lastTurnID = tid
        }

      case "token_usage_record":
        if let model = payload["model"] as? String, !model.isEmpty {
          modelName = model
        }

      case "event_msg":
        let kind = payload["type"] as? String ?? ""
        switch kind {
        case "task_started":
          let tid = (payload["turn_id"] as? String) ?? "rollout-turn"
          activeTurnID = tid
          lastTurnID = tid
          isInterrupted = false
          sawTurnLifecycleEvent = true
          openTools.removeAll()
          latestFocus = nil
          latestReply = nil

        case "task_complete":
          if let tid = payload["turn_id"] as? String, !tid.isEmpty {
            lastTurnID = tid
          }
          if let finalMsg = (payload["last_agent_message"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !finalMsg.isEmpty
          {
            latestReply = finalMsg
          }
          activeTurnID = nil
          isInterrupted = false
          sawTurnLifecycleEvent = true
          openTools.removeAll()

        case "turn_aborted":
          if let tid = payload["turn_id"] as? String, !tid.isEmpty {
            lastTurnID = tid
          }
          activeTurnID = nil
          isInterrupted = true
          sawTurnLifecycleEvent = true
          openTools.removeAll()

        case "user_message":
          if let msg = payload["message"] as? String {
            let cleaned = cleanCodexPrompt(msg)
            if !cleaned.isEmpty { latestUserPrompt = cleaned }
          }

        case "agent_message":
          if let msg = payload["message"] as? String {
            let trimmed = msg.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { latestReply = trimmed }
          }

        default:
          break
        }

      case "response_item":
        let itemType = payload["type"] as? String ?? ""
        switch itemType {
        case "message":
          guard let role = payload["role"] as? String else { return }
          let text = extractMessageText(from: payload["content"])
          guard !text.isEmpty else { return }
          let itemID = payload["id"] as? String
          if role == "user" {
            let cleaned = cleanCodexPrompt(text)
            if !cleaned.isEmpty { latestUserPrompt = cleaned }
          } else if role == "assistant" {
            let phase = (payload["phase"] as? String)?.lowercased() ?? ""
            if phase == "commentary" {
              let cleaned = cleanCommentaryText(text)
              if !cleaned.isEmpty {
                latestFocus = cleaned
                appendTrace(kind: .focus, id: itemID, title: cleaned, timestamp: eventTime)
              }
            } else {
              latestReply = text
              appendTrace(kind: .reply, id: itemID, title: text, timestamp: eventTime)
            }
          }

        case "reasoning":
          let itemID = payload["id"] as? String
          if let summaryText = extractReasoningSummary(from: payload["summary"]) {
            latestFocus = summaryText
            appendTrace(kind: .focus, id: itemID, title: summaryText, timestamp: eventTime)
          }

        case "function_call", "custom_tool_call":
          guard let name = payload["name"] as? String, !name.isEmpty else { return }
          let callID = (payload["call_id"] as? String) ?? (payload["id"] as? String) ?? UUID().uuidString
          let rawInput = (payload["input"] as? String) ?? (payload["arguments"] as? String) ?? ""
          let isPerm = rawInput.contains("request_permissions") || name.contains("request_permission")
          let permTarget = isPerm ? extractPermissionTarget(from: rawInput) : nil
          let detail = isPerm
            ? (permTarget?.split(whereSeparator: \.isNewline).first.map(String.init) ?? "请求系统/文件权限")
            : summarizeCodexTool(name: name, rawInput: rawInput, isPermission: false)
          if !openTools.contains(where: { $0.id == callID }) {
            openTools.append(
              (id: callID, name: name, detail: detail, isPermissionTool: isPerm, permissionTarget: permTarget)
            )
          }
          appendTrace(
            kind: .tool,
            id: "codex-tool-\(callID)",
            title: detail,
            detail: name != detail ? name : nil,
            timestamp: eventTime
          )

        case "function_call_output", "custom_tool_call_output":
          if let callID = payload["call_id"] as? String {
            openTools.removeAll { $0.id == callID }
          } else if !openTools.isEmpty {
            openTools.removeLast()
          }

        default:
          break
        }

      default:
        break
      }
    }

    if let header = readHeadString(at: url, maxBytes: 16 * 1024) {
      for line in header.split(whereSeparator: \.isNewline).prefix(12) {
        guard let data = line.data(using: .utf8),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { continue }
        if (obj["type"] as? String) == "session_meta" {
          consume(obj)
        }
      }
    }

    guard let tailResult = readTailWithOffset(at: url, maxBytes: 384 * 1024) else { return nil }
    for line in tailResult.text.split(whereSeparator: \.isNewline) {
      guard let data = line.data(using: .utf8),
        let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
      else { continue }
      consume(obj)
    }

    // If the turn produced >384 KB of logs, `task_started` fell before the tail window;
    // scan backward from the tail boundary to resolve the real turn lifecycle instead of
    // misclassifying an active turn as completed.
    if !sawTurnLifecycleEvent, tailResult.firstCompleteLineOffset > 0,
      let prior = scanPreviousTurnLifecycle(
        at: url,
        beforeOffset: tailResult.firstCompleteLineOffset,
        needUserPrompt: latestUserPrompt.isEmpty
      )
    {
      switch prior.kind {
      case .started:
        let tid = prior.turnID.isEmpty ? "rollout-turn" : prior.turnID
        activeTurnID = tid
        if lastTurnID.isEmpty { lastTurnID = tid }
        isInterrupted = false
      case .completed:
        if lastTurnID.isEmpty && !prior.turnID.isEmpty { lastTurnID = prior.turnID }
        if latestReply == nil, let msg = prior.lastAgentMessage, !msg.isEmpty {
          latestReply = msg
        }
        activeTurnID = nil
        isInterrupted = false
      case .aborted:
        if lastTurnID.isEmpty && !prior.turnID.isEmpty { lastTurnID = prior.turnID }
        activeTurnID = nil
        isInterrupted = true
      }
      if latestUserPrompt.isEmpty, let prompt = prior.userPrompt, !prompt.isEmpty {
        latestUserPrompt = prompt
      }
    }

    guard !sessionID.isEmpty, (!lastTurnID.isEmpty || !latestUserPrompt.isEmpty) else {
      if let sig {
        cacheLock.lock()
        if rolloutCache.count >= 48 { rolloutCache.removeAll(keepingCapacity: true) }
        rolloutCache[url.path] = RolloutCacheEntry(sig: sig, state: nil)
        cacheLock.unlock()
      }
      return nil
    }

    let currentTool = openTools.last
    let pendingPerm = activeTurnID != nil ? openTools.last(where: \.isPermissionTool) : nil
    let parsedState = OlloCodexRolloutSessionState(
      sessionID: sessionID,
      turnID: lastTurnID.isEmpty ? "rollout-\(Int(fallbackModifiedAt.timeIntervalSince1970))" : lastTurnID,
      filePath: url.path,
      title: "",
      workspaceName: workspaceName,
      modelName: modelName,
      latestUserPrompt: latestUserPrompt,
      latestFocus: latestFocus,
      latestReply: latestReply,
      traces: traces,
      activeToolName: currentTool?.name,
      activeToolDetail: currentTool?.detail,
      isTurnActive: activeTurnID != nil,
      isInterrupted: isInterrupted,
      isWaitingPermissionCall: pendingPerm != nil,
      pendingPermissionCallID: pendingPerm?.id,
      pendingPermissionTarget: pendingPerm?.permissionTarget,
      startedAt: startedAt ?? fallbackModifiedAt,
      updatedAt: latestTimestamp ?? fallbackModifiedAt
    )
    if let sig {
      cacheLock.lock()
      if rolloutCache.count >= 48 { rolloutCache.removeAll(keepingCapacity: true) }
      rolloutCache[url.path] = RolloutCacheEntry(sig: sig, state: parsedState)
      cacheLock.unlock()
    }
    return parsedState
  }

  // MARK: - Helpers

  private static func recentRolloutFiles(
    maxAge: TimeInterval,
    limit: Int,
    codexRoot: URL,
    now: Date
  ) -> [(URL, Date)] {
    let sessionsRoot = codexRoot.appendingPathComponent("sessions", isDirectory: true)
    let calendar = Calendar.current
    var dateDirs: [URL] = []
    for dayOffset in [0, -1] {
      guard let date = calendar.date(byAdding: .day, value: dayOffset, to: now) else { continue }
      let comps = calendar.dateComponents([.year, .month, .day], from: date)
      guard let y = comps.year, let m = comps.month, let d = comps.day else { continue }
      let dir = sessionsRoot
        .appendingPathComponent(String(format: "%04d", y), isDirectory: true)
        .appendingPathComponent(String(format: "%02d", m), isDirectory: true)
        .appendingPathComponent(String(format: "%02d", d), isDirectory: true)
      if FileManager.default.fileExists(atPath: dir.path) {
        dateDirs.append(dir)
      }
    }

    var candidates: [(URL, Date)] = []
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey]
    for dir in dateDirs {
      guard let items = try? FileManager.default.contentsOfDirectory(
        at: dir,
        includingPropertiesForKeys: Array(keys),
        options: [.skipsHiddenFiles]
      ) else { continue }
      for item in items where item.pathExtension.lowercased() == "jsonl" {
        guard let values = try? item.resourceValues(forKeys: keys),
          values.isRegularFile == true,
          let mtime = values.contentModificationDate,
          now.timeIntervalSince(mtime) <= maxAge
        else { continue }
        candidates.append((item, mtime))
      }
    }

    candidates.sort { $0.1 > $1.1 }
    return Array(candidates.prefix(limit))
  }

  private static func readRecentThreadTitles(codexRoot: URL) -> [String: String] {
    let indexURL = codexRoot.appendingPathComponent("session_index.jsonl")
    guard let sig = fileSignature(atPath: indexURL.path) else { return [:] }
    cacheLock.lock()
    if let cached = indexTitlesCache, cached.path == indexURL.path, cached.sig == sig {
      cacheLock.unlock()
      return cached.titles
    }
    cacheLock.unlock()

    guard let tail = readTailString(at: indexURL, maxBytes: 128 * 1024) else { return [:] }
    var map: [String: String] = [:]
    for rawLine in tail.split(whereSeparator: \.isNewline) {
      guard let data = rawLine.data(using: .utf8),
        let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let id = (obj["id"] as? String)?.lowercased(),
        let name = (obj["thread_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
        !id.isEmpty, !name.isEmpty
      else { continue }
      map[id] = name
    }
    cacheLock.lock()
    indexTitlesCache = IndexTitlesCacheEntry(path: indexURL.path, sig: sig, titles: map)
    cacheLock.unlock()
    return map
  }

  private static func readSQLiteThreadTitle(sessionID: String, codexRoot: URL) -> String? {
    let dbURL = codexRoot.appendingPathComponent("state_5.sqlite")
    guard let dbSig = fileSignature(atPath: dbURL.path) else { return nil }
    let walSig = fileSignature(atPath: dbURL.path + "-wal")
    let cacheKey = SQLiteTitleCacheKey(dbPath: dbURL.path, sessionID: sessionID.lowercased())

    cacheLock.lock()
    if let cached = sqliteTitleCache[cacheKey], cached.dbSig == dbSig, cached.walSig == walSig {
      cacheLock.unlock()
      return cached.title
    }
    cacheLock.unlock()

    var db: OpaquePointer?
    guard sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
      let db
    else {
      if let db { sqlite3_close(db) }
      return nil
    }
    defer { sqlite3_close(db) }
    sqlite3_busy_timeout(db, 100)

    let sql = "SELECT coalesce(nullif(trim(name), ''), title) FROM threads WHERE lower(id) = lower(?) LIMIT 1"
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
    defer { sqlite3_finalize(stmt) }

    var resolved: String?
    sessionID.withCString { cstr in
      sqlite3_bind_text(stmt, 1, cstr, -1, nil)
      if sqlite3_step(stmt) == SQLITE_ROW, let ptr = sqlite3_column_text(stmt, 0) {
        let raw = String(cString: ptr).trimmingCharacters(in: .whitespacesAndNewlines)
        if !raw.isEmpty {
          resolved = cleanCodexPrompt(raw)
        }
      }
    }
    cacheLock.lock()
    if sqliteTitleCache.count >= 64 { sqliteTitleCache.removeAll(keepingCapacity: true) }
    sqliteTitleCache[cacheKey] = SQLiteTitleCacheEntry(dbSig: dbSig, walSig: walSig, title: resolved)
    cacheLock.unlock()
    return resolved
  }

  private static func extractSessionID(fromFilename filename: String) -> String? {
    guard filename.hasSuffix(".jsonl") else { return nil }
    let stem = String(filename.dropLast(".jsonl".count))
    guard stem.count >= 36 else { return nil }
    let suffix = String(stem.suffix(36))
    return UUID(uuidString: suffix)?.uuidString.lowercased()
  }

  private static func cleanCodexPrompt(_ raw: String) -> String {
    let cleaned = OlloAgentTextCleaner.cleanUserPrompt(raw)
    if cleaned.hasPrefix("# AGENTS.md")
      || cleaned.hasPrefix("<environment_context>")
      || cleaned.hasPrefix("<INSTRUCTIONS>")
      || cleaned.hasPrefix("<permissions instructions>")
    {
      return ""
    }
    return cleaned
  }

  private static func summarizeCodexTool(name: String, rawInput: String, isPermission: Bool) -> String {
    if isPermission {
      return "请求系统/文件权限"
    }
    if let data = rawInput.data(using: .utf8),
      let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    {
      return OlloAgentTextCleaner.compactToolLabel(name: name, args: dict)
    }
    let firstLine = rawInput
      .split(whereSeparator: \.isNewline)
      .first
      .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
    if !firstLine.isEmpty && firstLine.count <= 36 {
      return firstLine
    }
    if !firstLine.isEmpty {
      return String(firstLine.prefix(36)) + "…"
    }
    return name
  }

  /// Extracts a human-readable target summary from Codex's `request_permissions` tool call input
  /// (supports both JSON arguments and JS `tools.permissions__request_permissions({...})` calls).
  static func extractPermissionTarget(from rawInput: String) -> String {
    var lines: [String] = []
    let nsText = rawInput as NSString
    let fullRange = NSRange(location: 0, length: nsText.length)

    if let pathRegex = Self.pathRegex {
      var paths: [String] = []
      for match in pathRegex.matches(in: rawInput, range: fullRange) where match.numberOfRanges > 1 {
        let p = nsText.substring(with: match.range(at: 1))
        if !paths.contains(p) { paths.append(p) }
      }
      if !paths.isEmpty {
        let shortNames = paths.map { URL(fileURLWithPath: $0).lastPathComponent }
        let verb = rawInput.contains("write") ? "允许 Codex 编辑" : "允许 Codex 访问"
        lines.append("\(verb) \(shortNames.joined(separator: ", "))")
        lines.append(paths.joined(separator: "\n"))
      }
    }

    if let reasonRegex = Self.reasonRegex,
      let match = reasonRegex.firstMatch(in: rawInput, range: fullRange),
      match.numberOfRanges > 1
    {
      let reason = nsText.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
      if !reason.isEmpty {
        lines.append(reason)
      }
    }

    if lines.isEmpty, rawInput.contains("network") {
      lines.append("请求网络访问权限")
    }
    return lines.isEmpty ? "Codex 请求权限确认" : lines.joined(separator: "\n")
  }

  private static func extractReasoningSummary(from raw: Any?) -> String? {
    guard let items = raw as? [[String: Any]] else { return nil }
    let parts = items.compactMap { item -> String? in
      guard let text = item["text"] as? String else { return nil }
      var cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
      if cleaned.hasPrefix("**") && cleaned.hasSuffix("**") && cleaned.count > 4 {
        cleaned = String(cleaned.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
      }
      return cleaned.isEmpty ? nil : cleaned
    }
    let joined = parts.joined(separator: " · ")
    return joined.isEmpty ? nil : joined
  }

  private static func cleanCommentaryText(_ raw: String) -> String {
    let lines = raw
      .components(separatedBy: .newlines)
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty && !$0.hasPrefix("::") }
    return lines.joined(separator: " ")
  }

  private static func extractMessageText(from content: Any?) -> String {
    if let direct = content as? String {
      return direct.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    guard let parts = content as? [[String: Any]] else { return "" }
    var chunks: [String] = []
    for part in parts {
      let type = (part["type"] as? String) ?? ""
      guard type.isEmpty || type == "input_text" || type == "output_text" || type == "text" else {
        continue
      }
      if let text = part["text"] as? String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { chunks.append(trimmed) }
      }
    }
    return chunks.joined(separator: "\n")
  }

  private static func parseISO8601(_ raw: String) -> Date? {
    OlloAntigravityHistoryReader.parseTimestamp(raw)
  }

  private static func readHeadString(at url: URL, maxBytes: Int) -> String? {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    guard let data = try? handle.read(upToCount: maxBytes) else { return nil }
    return String(data: data, encoding: .utf8)
  }

  private struct PriorTurnLifecycle {
    enum Kind {
      case started
      case completed
      case aborted
    }
    let kind: Kind
    let turnID: String
    let lastAgentMessage: String?
    let userPrompt: String?
  }

  private static func scanPreviousTurnLifecycle(
    at url: URL,
    beforeOffset: UInt64,
    needUserPrompt: Bool
  ) -> PriorTurnLifecycle? {
    guard beforeOffset > 0, let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }

    let chunkSize: UInt64 = 512 * 1024
    let maxTrailingBytes = 2 * 1024 * 1024
    var cursor = beforeOffset
    var trailingFragment = Data()

    while cursor > 0 {
      let readSize = min(cursor, chunkSize)
      let chunkStart = cursor - readSize
      try? handle.seek(toOffset: chunkStart)
      guard let chunk = try? handle.read(upToCount: Int(readSize)), !chunk.isEmpty else { break }

      var combined = chunk
      if !trailingFragment.isEmpty {
        combined.append(trailingFragment)
      }

      let completeRegion: Data.SubSequence
      if chunkStart > 0 {
        if let firstNL = combined.firstIndex(of: 0x0A) {
          trailingFragment = Data(combined[..<firstNL])
          completeRegion = combined[combined.index(after: firstNL)...]
        } else {
          trailingFragment = combined.count <= maxTrailingBytes ? combined : Data()
          completeRegion = combined[combined.endIndex...]
        }
      } else {
        trailingFragment.removeAll(keepingCapacity: false)
        completeRegion = combined[...]
      }

      if !completeRegion.isEmpty,
        (completeRegion.range(of: taskStartedMarker) != nil
          || completeRegion.range(of: taskCompleteMarker) != nil
          || completeRegion.range(of: turnAbortedMarker) != nil)
      {
        let lines = completeRegion.split(separator: 0x0A)
        for idx in stride(from: lines.count - 1, through: 0, by: -1) {
          let lineData = lines[idx]
          guard lineData.range(of: taskStartedMarker) != nil
            || lineData.range(of: taskCompleteMarker) != nil
            || lineData.range(of: turnAbortedMarker) != nil
          else { continue }
          guard let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
            (obj["type"] as? String) == "event_msg",
            let payload = obj["payload"] as? [String: Any],
            let kindStr = payload["type"] as? String
          else { continue }

          let kind: PriorTurnLifecycle.Kind
          switch kindStr {
          case "task_started": kind = .started
          case "task_complete": kind = .completed
          case "turn_aborted": kind = .aborted
          default: continue
          }

          let turnID = (payload["turn_id"] as? String) ?? ""
          let lastMsg = (payload["last_agent_message"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

          var userPrompt: String?
          if needUserPrompt && kind == .started && idx + 1 < lines.count {
            for nextIdx in (idx + 1)..<lines.count {
              guard let nextObj = try? JSONSerialization.jsonObject(with: lines[nextIdx]) as? [String: Any],
                let entryType = nextObj["type"] as? String,
                let nextPayload = nextObj["payload"] as? [String: Any]
              else { continue }
              if entryType == "event_msg",
                (nextPayload["type"] as? String) == "user_message",
                let msg = nextPayload["message"] as? String
              {
                let cleaned = cleanCodexPrompt(msg)
                if !cleaned.isEmpty {
                  userPrompt = cleaned
                  break
                }
              } else if entryType == "response_item",
                (nextPayload["type"] as? String) == "message",
                (nextPayload["role"] as? String) == "user"
              {
                let cleaned = cleanCodexPrompt(extractMessageText(from: nextPayload["content"]))
                if !cleaned.isEmpty {
                  userPrompt = cleaned
                  break
                }
              }
            }
          }

          return PriorTurnLifecycle(
            kind: kind,
            turnID: turnID,
            lastAgentMessage: lastMsg,
            userPrompt: userPrompt
          )
        }
      }

      cursor = chunkStart
    }

    return nil
  }

  private static func readTailWithOffset(
    at url: URL,
    maxBytes: Int
  ) -> (text: String, firstCompleteLineOffset: UInt64)? {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    guard let endOffset = try? handle.seekToEnd() else { return nil }
    let startOffset = endOffset > UInt64(maxBytes) ? endOffset - UInt64(maxBytes) : 0
    try? handle.seek(toOffset: startOffset)
    guard let data = try? handle.readToEnd() else { return nil }
    if startOffset > 0, let firstNL = data.firstIndex(of: 0x0A) {
      let afterNL = data.index(after: firstNL)
      let firstCompleteOffset = startOffset + UInt64(data.distance(from: data.startIndex, to: afterNL))
      guard let text = String(data: data[afterNL...], encoding: .utf8) else { return nil }
      return (text, firstCompleteOffset)
    }
    guard let text = String(data: data, encoding: .utf8) else { return nil }
    return (text, startOffset)
  }

  private static func readTailString(at url: URL, maxBytes: Int) -> String? {
    readTailWithOffset(at: url, maxBytes: maxBytes)?.text
  }
}
