import Foundation

struct OlloClaudeSessionMetadata: Equatable, Sendable {
  var title: String?
  var workspaceName: String?
  var modelName: String?
  var latestUserPrompt: String?
  var latestFocus: String?
  var latestReply: String?
  var planProgress: OlloAgentPlanProgress?
  var traces: [OlloAgentTraceItem] = []
}

struct OlloClaudeTranscriptState: Equatable, Sendable {
  let sessionID: String
  let filePath: String
  let title: String
  let workspaceName: String
  let modelName: String
  let latestUserPrompt: String
  let latestFocus: String?
  let latestReply: String?
  let planProgress: OlloAgentPlanProgress?
  let traces: [OlloAgentTraceItem]
  let activeToolName: String?
  let activeToolDetail: String?
  let isTurnActive: Bool
  let startedAt: Date
  let updatedAt: Date
}

/// Lightweight read-only reader for Claude Code local transcripts under `~/.claude/`:
/// - Enriches hook-driven sessions with title (`summary` / `history.jsonl`), model, focus,
///   `TodoWrite` plan progress, tool traces, and final reply.
/// - Discovers recent sessions under `~/.claude/projects/*/*.jsonl` on startup.
enum OlloClaudeHistoryReader {
  private struct FileSignature: Equatable {
    let mtime: TimeInterval
    let size: UInt64
  }

  private struct TranscriptCacheEntry {
    let sig: FileSignature
    let state: OlloClaudeTranscriptState?
  }

  private struct HistoryEntry {
    let prompt: String
    let project: String?
  }

  private struct HistoryCacheEntry {
    let path: String
    let sig: FileSignature
    let entries: [String: HistoryEntry]
  }

  private static let cacheLock = NSLock()
  private static var transcriptCache: [String: TranscriptCacheEntry] = [:]
  private static var historyCache: HistoryCacheEntry?

  private static func fileSignature(atPath path: String) -> FileSignature? {
    var st = stat()
    guard stat(path, &st) == 0 else { return nil }
    let mtime = TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000.0
    return FileSignature(mtime: mtime, size: UInt64(max(0, st.st_size)))
  }

  static func defaultClaudeRoot(
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
  ) -> URL {
    if let env = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], !env.isEmpty {
      return URL(fileURLWithPath: env, isDirectory: true)
    }
    return homeDirectory.appendingPathComponent(".claude", isDirectory: true)
  }

  static func readMetadata(
    sessionID: String,
    transcriptHint: String?,
    claudeRoot: URL = defaultClaudeRoot()
  ) -> OlloClaudeSessionMetadata {
    let normalizedID = sessionID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    var metadata = OlloClaudeSessionMetadata()

    let historyMap = readRecentHistory(claudeRoot: claudeRoot)
    if let hist = historyMap[normalizedID] {
      if !hist.prompt.isEmpty {
        metadata.latestUserPrompt = hist.prompt
      }
      if let proj = hist.project {
        let ws = OlloAgentTextCleaner.workspaceName(from: proj)
        if !ws.isEmpty { metadata.workspaceName = ws }
      }
    }

    if let file = locateTranscriptFile(
      sessionID: normalizedID,
      hintPath: transcriptHint,
      claudeRoot: claudeRoot
    ),
      let state = parseTranscriptFile(at: file, fallbackModifiedAt: Date())
    {
      if !state.title.isEmpty { metadata.title = state.title }
      if !state.workspaceName.isEmpty { metadata.workspaceName = state.workspaceName }
      if !state.modelName.isEmpty { metadata.modelName = state.modelName }
      if !state.latestUserPrompt.isEmpty { metadata.latestUserPrompt = state.latestUserPrompt }
      if let focus = state.latestFocus, !focus.isEmpty { metadata.latestFocus = focus }
      if let reply = state.latestReply, !reply.isEmpty { metadata.latestReply = reply }
      if let plan = state.planProgress { metadata.planProgress = plan }
      if !state.traces.isEmpty { metadata.traces = state.traces }
    }

    return metadata
  }

  static func scanRecentSessions(
    maxAge: TimeInterval = 600,
    limit: Int = 6,
    claudeRoot: URL = defaultClaudeRoot(),
    now: Date = Date()
  ) -> [OlloClaudeTranscriptState] {
    let candidates = recentTranscriptFiles(maxAge: maxAge, limit: limit, claudeRoot: claudeRoot, now: now)
    guard !candidates.isEmpty else { return [] }

    let historyMap = readRecentHistory(claudeRoot: claudeRoot)
    var results: [OlloClaudeTranscriptState] = []

    for (fileURL, modifiedAt) in candidates {
      guard let state = parseTranscriptFile(at: fileURL, fallbackModifiedAt: modifiedAt) else {
        continue
      }
      let hist = historyMap[state.sessionID]
      let resolvedPrompt = state.latestUserPrompt.isEmpty ? (hist?.prompt ?? "") : state.latestUserPrompt
      let resolvedWorkspace = state.workspaceName.isEmpty
        ? OlloAgentTextCleaner.workspaceName(from: hist?.project)
        : state.workspaceName
      let resolvedTitle = !state.title.isEmpty ? state.title : resolvedPrompt
      guard !resolvedPrompt.isEmpty || !resolvedTitle.isEmpty else { continue }

      // Guard against stale files whose last turn ended abruptly without writing a final end_turn entry.
      let freshEnoughToBeActive = now.timeIntervalSince(modifiedAt) <= 180
      let enriched = OlloClaudeTranscriptState(
        sessionID: state.sessionID,
        filePath: state.filePath,
        title: resolvedTitle,
        workspaceName: resolvedWorkspace,
        modelName: state.modelName,
        latestUserPrompt: resolvedPrompt,
        latestFocus: state.latestFocus,
        latestReply: state.latestReply,
        planProgress: state.planProgress,
        traces: state.traces,
        activeToolName: freshEnoughToBeActive ? state.activeToolName : nil,
        activeToolDetail: freshEnoughToBeActive ? state.activeToolDetail : nil,
        isTurnActive: state.isTurnActive && freshEnoughToBeActive,
        startedAt: state.startedAt,
        updatedAt: state.updatedAt
      )
      results.append(enriched)
    }

    return results.sorted { $0.updatedAt > $1.updatedAt }
  }

  static func locateTranscriptFile(
    sessionID: String,
    hintPath: String?,
    claudeRoot: URL = defaultClaudeRoot()
  ) -> URL? {
    if let hintPath, !hintPath.isEmpty {
      let url = URL(fileURLWithPath: hintPath)
      if FileManager.default.fileExists(atPath: url.path) {
        return url
      }
    }

    let normalized = sessionID.lowercased()
    let targetName = "\(normalized).jsonl"
    let projectsRoot = claudeRoot.appendingPathComponent("projects", isDirectory: true)
    guard let projectDirs = try? FileManager.default.contentsOfDirectory(
      at: projectsRoot,
      includingPropertiesForKeys: [.isDirectoryKey],
      options: [.skipsHiddenFiles]
    ) else {
      return nil
    }
    for dir in projectDirs {
      let candidate = dir.appendingPathComponent(targetName)
      if FileManager.default.fileExists(atPath: candidate.path) {
        return candidate
      }
    }
    return nil
  }

  static func parseTranscriptFile(
    at url: URL,
    fallbackModifiedAt: Date
  ) -> OlloClaudeTranscriptState? {
    let sig = fileSignature(atPath: url.path)
    if let sig {
      cacheLock.lock()
      if let cached = transcriptCache[url.path], cached.sig == sig {
        cacheLock.unlock()
        return cached.state
      }
      cacheLock.unlock()
    }

    var sessionID = url.deletingPathExtension().lastPathComponent.lowercased()
    var title = ""
    var workspaceName = ""
    var modelName = ""
    var latestUserPrompt = ""
    var latestFocus: String?
    var latestReply: String?
    var planProgress: OlloAgentPlanProgress?
    var openTools: [(id: String, name: String, detail: String)] = []
    var traces: [OlloAgentTraceItem] = []
    var traceSequence = 0
    var startedAt: Date?
    var latestTimestamp: Date?
    var isTurnActive = false

    func appendTrace(
      kind: OlloAgentTraceItem.Kind,
      id: String? = nil,
      title: String,
      detail: String? = nil,
      timestamp: Date
    ) {
      let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !cleaned.isEmpty else { return }
      traceSequence += 1
      let itemID = id ?? "claude-trace-\(traceSequence)"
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

    guard let tail = readTailString(at: url, maxBytes: 512 * 1024) else { return nil }

    for line in tail.split(whereSeparator: \.isNewline) {
      guard let data = line.data(using: .utf8),
        let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let entryType = obj["type"] as? String
      else { continue }

      if let sid = (obj["sessionId"] as? String) ?? (obj["session_id"] as? String), !sid.isEmpty {
        sessionID = sid.lowercased()
      }
      if let cwd = obj["cwd"] as? String, !cwd.isEmpty {
        let ws = OlloAgentTextCleaner.workspaceName(from: cwd)
        if !ws.isEmpty { workspaceName = ws }
      }

      let eventTime: Date
      if let tsStr = obj["timestamp"] as? String,
        let ts = OlloAntigravityHistoryReader.parseTimestamp(tsStr)
      {
        if startedAt == nil { startedAt = ts }
        latestTimestamp = ts
        eventTime = ts
      } else {
        eventTime = latestTimestamp ?? fallbackModifiedAt
      }

      // Skip sidechain subagent records so subagent tool loops don't overwrite root prompt/status.
      if (obj["isSidechain"] as? Bool) == true {
        continue
      }

      switch entryType {
      case "summary":
        if let summary = (obj["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
          !summary.isEmpty
        {
          title = summary
        }

      case "user":
        guard let message = obj["message"] as? [String: Any] else { continue }
        let rawContent = message["content"]
        if let text = rawContent as? String {
          let cleaned = cleanClaudePrompt(text)
          if !cleaned.isEmpty {
            latestUserPrompt = cleaned
            latestFocus = nil
            latestReply = nil
            openTools.removeAll()
            isTurnActive = true
          }
        } else if let blocks = rawContent as? [[String: Any]] {
          var sawToolResult = false
          var userTextParts: [String] = []
          for block in blocks {
            let blockType = block["type"] as? String ?? ""
            if blockType == "tool_result" {
              sawToolResult = true
              if let toolUseID = block["tool_use_id"] as? String {
                openTools.removeAll { $0.id == toolUseID }
              }
              if (block["is_error"] as? Bool) == true {
                let errDetail = extractToolResultText(block["content"])
                appendTrace(
                  kind: .error,
                  id: "claude-err-\(block["tool_use_id"] as? String ?? UUID().uuidString)",
                  title: "工具调用报错",
                  detail: errDetail.map { String($0.prefix(160)) },
                  timestamp: eventTime
                )
              }
            } else if blockType == "text", let text = block["text"] as? String {
              let cleaned = cleanClaudePrompt(text)
              if !cleaned.isEmpty { userTextParts.append(cleaned) }
            }
          }
          if !sawToolResult, !userTextParts.isEmpty {
            latestUserPrompt = userTextParts.joined(separator: " ")
            latestFocus = nil
            latestReply = nil
            openTools.removeAll()
            isTurnActive = true
          } else if sawToolResult {
            isTurnActive = true
          }
        }

      case "assistant":
        guard let message = obj["message"] as? [String: Any] else { continue }
        if let model = (message["model"] as? String) ?? (obj["requestedModel"] as? String),
          !model.isEmpty
        {
          modelName = model
        }
        let stopReason = (message["stop_reason"] as? String)?.lowercased() ?? ""
        let blocks = (message["content"] as? [[String: Any]]) ?? []
        var sawToolUse = false
        var textChunks: [String] = []

        for block in blocks {
          let blockType = block["type"] as? String ?? ""
          switch blockType {
          case "tool_use":
            sawToolUse = true
            guard let name = block["name"] as? String, !name.isEmpty else { continue }
            let callID = (block["id"] as? String) ?? UUID().uuidString
            let input = block["input"] as? [String: Any]

            if name == "TodoWrite", let todos = input?["todos"] as? [[String: Any]] {
              let statuses = todos.compactMap { $0["status"] as? String }
              if statuses.count == todos.count, let progress = OlloAgentPlanProgress(statuses: statuses) {
                planProgress = progress.isAllCompleted ? nil : progress
              }
              continue
            }

            let detail = OlloAgentTextCleaner.compactToolLabel(name: name, args: input)
            if !openTools.contains(where: { $0.id == callID }) {
              openTools.append((id: callID, name: name, detail: detail))
            }
            appendTrace(
              kind: .tool,
              id: "claude-tool-\(callID)",
              title: detail,
              detail: name != detail ? name : nil,
              timestamp: eventTime
            )

          case "text":
            if let text = block["text"] as? String {
              let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
              if !trimmed.isEmpty {
                textChunks.append(trimmed)
              }
            }

          default:
            break
          }
        }

        let joinedText = textChunks.joined(separator: "\n")
        if !joinedText.isEmpty {
          let isFinalStop = stopReason == "end_turn" || stopReason == "stop_sequence"
          if isFinalStop && !sawToolUse {
            latestReply = joinedText.count > 16_000 ? String(joinedText.prefix(16_000)) + "…" : joinedText
            appendTrace(
              kind: .reply,
              id: (obj["uuid"] as? String).map { "claude-reply-\($0)" },
              title: joinedText,
              timestamp: eventTime
            )
          } else {
            let oneLine = joinedText
              .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
              .joined(separator: " ")
            if !oneLine.isEmpty {
              latestFocus = oneLine.count > 120 ? String(oneLine.prefix(120)) + "…" : oneLine
              appendTrace(
                kind: .focus,
                id: (obj["uuid"] as? String).map { "claude-focus-\($0)" },
                title: latestFocus!,
                timestamp: eventTime
              )
            }
          }
        }

        if stopReason == "end_turn" || stopReason == "stop_sequence" {
          isTurnActive = false
          openTools.removeAll()
        } else if sawToolUse || stopReason == "tool_use" {
          isTurnActive = true
        }

      case "system":
        let subtype = (obj["subtype"] as? String)?.lowercased() ?? ""
        if subtype == "stop_hook_summary" || subtype == "turn_duration" {
          isTurnActive = false
          openTools.removeAll()
        }

      default:
        break
      }
    }

    guard !sessionID.isEmpty else {
      cacheState(nil, forPath: url.path, sig: sig)
      return nil
    }

    let currentTool = openTools.last
    let state = OlloClaudeTranscriptState(
      sessionID: sessionID,
      filePath: url.path,
      title: title,
      workspaceName: workspaceName,
      modelName: modelName,
      latestUserPrompt: latestUserPrompt,
      latestFocus: latestFocus,
      latestReply: latestReply,
      planProgress: planProgress,
      traces: traces,
      activeToolName: isTurnActive ? currentTool?.name : nil,
      activeToolDetail: isTurnActive ? currentTool?.detail : nil,
      isTurnActive: isTurnActive,
      startedAt: startedAt ?? fallbackModifiedAt,
      updatedAt: latestTimestamp ?? fallbackModifiedAt
    )
    cacheState(state, forPath: url.path, sig: sig)
    return state
  }

  // MARK: - Helpers

  private static func cacheState(_ state: OlloClaudeTranscriptState?, forPath path: String, sig: FileSignature?) {
    guard let sig else { return }
    cacheLock.lock()
    if transcriptCache.count >= 48 { transcriptCache.removeAll(keepingCapacity: true) }
    transcriptCache[path] = TranscriptCacheEntry(sig: sig, state: state)
    cacheLock.unlock()
  }

  private static func recentTranscriptFiles(
    maxAge: TimeInterval,
    limit: Int,
    claudeRoot: URL,
    now: Date
  ) -> [(URL, Date)] {
    let projectsRoot = claudeRoot.appendingPathComponent("projects", isDirectory: true)
    guard let projectDirs = try? FileManager.default.contentsOfDirectory(
      at: projectsRoot,
      includingPropertiesForKeys: [.isDirectoryKey],
      options: [.skipsHiddenFiles]
    ) else {
      return []
    }

    var candidates: [(URL, Date)] = []
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey]

    for dir in projectDirs {
      guard let items = try? FileManager.default.contentsOfDirectory(
        at: dir,
        includingPropertiesForKeys: Array(keys),
        options: [.skipsHiddenFiles]
      ) else { continue }
      for item in items where item.pathExtension.lowercased() == "jsonl" {
        let stem = item.deletingPathExtension().lastPathComponent
        guard UUID(uuidString: stem) != nil else { continue }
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

  private static func readRecentHistory(claudeRoot: URL) -> [String: HistoryEntry] {
    let historyURL = claudeRoot.appendingPathComponent("history.jsonl")
    guard let sig = fileSignature(atPath: historyURL.path) else { return [:] }
    cacheLock.lock()
    if let cached = historyCache, cached.path == historyURL.path, cached.sig == sig {
      cacheLock.unlock()
      return cached.entries
    }
    cacheLock.unlock()

    guard let tail = readTailString(at: historyURL, maxBytes: 128 * 1024) else { return [:] }
    var map: [String: HistoryEntry] = [:]
    for line in tail.split(whereSeparator: \.isNewline) {
      guard let data = line.data(using: .utf8),
        let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let sid = (obj["sessionId"] as? String)?.lowercased(), !sid.isEmpty
      else { continue }
      let rawDisplay = (obj["display"] as? String) ?? ""
      let cleaned = cleanClaudePrompt(rawDisplay)
      let project = obj["project"] as? String
      if !cleaned.isEmpty || project != nil {
        map[sid] = HistoryEntry(prompt: cleaned, project: project)
      }
    }

    cacheLock.lock()
    historyCache = HistoryCacheEntry(path: historyURL.path, sig: sig, entries: map)
    cacheLock.unlock()
    return map
  }

  private static func cleanClaudePrompt(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty
      || trimmed.hasPrefix("<command-name>")
      || trimmed.hasPrefix("<local-command-")
      || trimmed.hasPrefix("<system-reminder>")
      || trimmed.hasPrefix("[Request interrupted by user")
    {
      return ""
    }
    return OlloAgentTextCleaner.cleanUserPrompt(trimmed)
  }

  private static func extractToolResultText(_ content: Any?) -> String? {
    if let str = content as? String {
      let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
      return trimmed.isEmpty ? nil : trimmed
    }
    if let blocks = content as? [[String: Any]] {
      let parts = blocks.compactMap { ($0["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
      return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
    return nil
  }

  private static func readTailString(at url: URL, maxBytes: Int) -> String? {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    guard let endOffset = try? handle.seekToEnd() else { return nil }
    let startOffset = endOffset > UInt64(maxBytes) ? endOffset - UInt64(maxBytes) : 0
    try? handle.seek(toOffset: startOffset)
    guard let data = try? handle.readToEnd(),
      var text = String(data: data, encoding: .utf8)
    else { return nil }
    if startOffset > 0, let firstNL = text.firstIndex(of: "\n") {
      text = String(text[text.index(after: firstNL)...])
    }
    return text
  }
}
