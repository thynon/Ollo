import Foundation
import SQLite3

struct OlloAntigravitySummaryRecord: Equatable, Sendable {
  let conversationID: String
  let title: String
  let preview: String
  let workspaceName: String
  let parentConversationID: String?
  let agentName: String?
  let isActive: Bool
  let lastModifiedAt: Date
}

struct OlloAntigravityTranscriptSnapshot: Equatable, Sendable {
  var latestUserPrompt: String?
  var latestFocus: String?
  var planProgress: OlloAgentPlanProgress?
  var latestReply: String?
  var latestModelName: String?
  var focusItems: [OlloAgentTraceItem] = []
  var parentFromSystemMessage: String?
}

enum OlloAntigravityHistoryReader {
  static let clientDirectories = ["antigravity", "antigravity-cli", "antigravity-ide"]

  private struct FileSignature: Equatable {
    let mtime: TimeInterval
    let size: UInt64
  }

  private struct SummaryCacheKey: Hashable {
    let dbPath: String
    let conversationID: String
  }

  private struct SummaryCacheEntry {
    let dbSig: FileSignature
    let walSig: FileSignature?
    let record: OlloAntigravitySummaryRecord?
  }

  private struct TranscriptCacheKey: Hashable {
    let path: String
    let minimumStep: Int?
    let maxTailBytes: Int
  }

  private struct TranscriptCacheEntry {
    let sig: FileSignature
    let snapshot: OlloAntigravityTranscriptSnapshot
  }

  private static let cacheLock = NSLock()
  private static var summaryCache: [SummaryCacheKey: SummaryCacheEntry] = [:]
  private static var transcriptCache: [TranscriptCacheKey: TranscriptCacheEntry] = [:]
  private static let userInputMarker = Data("\"USER_INPUT\"".utf8)
  private static let plannerResponseMarker = Data("\"PLANNER_RESPONSE\"".utf8)

  private static func fileSignature(atPath path: String) -> FileSignature? {
    var st = stat()
    guard stat(path, &st) == 0 else { return nil }
    let mtime = TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000.0
    return FileSignature(mtime: mtime, size: UInt64(max(0, st.st_size)))
  }

  static func defaultGeminiRoot() -> URL {
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini", isDirectory: true)
  }

  // MARK: - SQLite Summaries

  static func readSummary(
    conversationID: String,
    geminiRoot: URL = defaultGeminiRoot()
  ) -> OlloAntigravitySummaryRecord? {
    for dir in clientDirectories {
      let dbURL = geminiRoot
        .appendingPathComponent(dir, isDirectory: true)
        .appendingPathComponent("conversation_summaries.db")
      if let record = querySummary(databaseURL: dbURL, conversationID: conversationID) {
        return record
      }
    }
    return nil
  }

  static func recentRootSessions(
    limit: Int = 6,
    maxAge: TimeInterval = 3600,
    geminiRoot: URL = defaultGeminiRoot()
  ) -> [OlloAntigravitySummaryRecord] {
    let dbURL = geminiRoot
      .appendingPathComponent("antigravity", isDirectory: true)
      .appendingPathComponent("conversation_summaries.db")

    let sql = """
      SELECT conversation_id, title, preview, workspace_uris, parent_conversation_id,
             agent_name, not_fully_idle, last_modified_time
      FROM conversation_summaries
      WHERE (parent_conversation_id IS NULL OR trim(parent_conversation_id) = '')
        AND killed = 0
      ORDER BY last_modified_time DESC
      LIMIT ?
      """

    let now = Date()
    return openReadOnly(databaseURL: dbURL) { db -> [OlloAntigravitySummaryRecord] in
      var stmt: OpaquePointer?
      defer { sqlite3_finalize(stmt) }
      guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
      sqlite3_bind_int(stmt, 1, Int32(max(1, limit)))

      var records: [OlloAntigravitySummaryRecord] = []
      while sqlite3_step(stmt) == SQLITE_ROW {
        guard let record = decodeSummaryRow(stmt) else { continue }
        if record.isActive || now.timeIntervalSince(record.lastModifiedAt) <= maxAge {
          records.append(record)
        }
      }
      return records
    } ?? []
  }

  private static func querySummary(databaseURL: URL, conversationID: String) -> OlloAntigravitySummaryRecord? {
    guard let dbSig = fileSignature(atPath: databaseURL.path) else { return nil }
    let walSig = fileSignature(atPath: databaseURL.path + "-wal")
    let cacheKey = SummaryCacheKey(dbPath: databaseURL.path, conversationID: conversationID.lowercased())

    cacheLock.lock()
    if let cached = summaryCache[cacheKey], cached.dbSig == dbSig, cached.walSig == walSig {
      cacheLock.unlock()
      return cached.record
    }
    cacheLock.unlock()

    let sql = """
      SELECT conversation_id, title, preview, workspace_uris, parent_conversation_id,
             agent_name, not_fully_idle, last_modified_time
      FROM conversation_summaries
      WHERE conversation_id IN (?1, lower(?1), upper(?1))
      LIMIT 1
      """

    let result = openReadOnly(databaseURL: databaseURL) { db -> OlloAntigravitySummaryRecord? in
      var stmt: OpaquePointer?
      defer { sqlite3_finalize(stmt) }
      guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
      var record: OlloAntigravitySummaryRecord?
      conversationID.withCString { cstr in
        sqlite3_bind_text(stmt, 1, cstr, -1, nil)
        if sqlite3_step(stmt) == SQLITE_ROW {
          record = decodeSummaryRow(stmt)
        }
      }
      if var existing = record, existing.parentConversationID == nil {
        if let parent = queryAuxParent(db: db, conversationID: conversationID) {
          existing = OlloAntigravitySummaryRecord(
            conversationID: existing.conversationID,
            title: existing.title,
            preview: existing.preview,
            workspaceName: existing.workspaceName,
            parentConversationID: parent,
            agentName: existing.agentName,
            isActive: existing.isActive,
            lastModifiedAt: existing.lastModifiedAt
          )
        }
        return existing
      }
      return record
    }

    cacheLock.lock()
    if summaryCache.count >= 64 { summaryCache.removeAll(keepingCapacity: true) }
    summaryCache[cacheKey] = SummaryCacheEntry(dbSig: dbSig, walSig: walSig, record: result)
    cacheLock.unlock()
    return result
  }

  private static func queryAuxParent(db: OpaquePointer?, conversationID: String) -> String? {
    let sql = "SELECT trim(parent_id) FROM conversation_parents WHERE conversation_id IN (?1, lower(?1), upper(?1)) LIMIT 1"
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
    var parent: String?
    conversationID.withCString { cstr in
      sqlite3_bind_text(stmt, 1, cstr, -1, nil)
      if sqlite3_step(stmt) == SQLITE_ROW, let text = columnText(stmt, 0), !text.isEmpty {
        parent = text.lowercased()
      }
    }
    return parent
  }

  private static func decodeSummaryRow(_ stmt: OpaquePointer?) -> OlloAntigravitySummaryRecord? {
    guard let id = columnText(stmt, 0), !id.isEmpty else { return nil }
    let title = (columnText(stmt, 1) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let preview = (columnText(stmt, 2) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let workspacesRaw = columnText(stmt, 3) ?? ""
    let workspaceName = extractWorkspaceName(from: workspacesRaw)
    let rawParent = (columnText(stmt, 4) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let parentID = rawParent.isEmpty ? nil : rawParent.lowercased()
    let rawAgent = (columnText(stmt, 5) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let agentName = rawAgent.isEmpty ? nil : rawAgent
    let isActive = sqlite3_column_int(stmt, 6) != 0
    let dateString = columnText(stmt, 7) ?? ""
    let modified = parseTimestamp(dateString) ?? Date()

    return OlloAntigravitySummaryRecord(
      conversationID: id.lowercased(),
      title: title.isEmpty ? preview : title,
      preview: preview,
      workspaceName: workspaceName,
      parentConversationID: parentID,
      agentName: agentName,
      isActive: isActive,
      lastModifiedAt: modified
    )
  }

  private static func extractWorkspaceName(from raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    if trimmed.hasPrefix("["),
      let data = trimmed.data(using: .utf8),
      let list = try? JSONSerialization.jsonObject(with: data) as? [String],
      let first = list.first
    {
      return OlloAgentTextCleaner.workspaceName(from: first)
    }
    let firstToken = trimmed.split(separator: ",").first.map(String.init) ?? trimmed
    return OlloAgentTextCleaner.workspaceName(from: firstToken)
  }

  private static func openReadOnly<T>(databaseURL: URL, body: (OpaquePointer?) -> T?) -> T? {
    guard FileManager.default.fileExists(atPath: databaseURL.path) else { return nil }
    let hasWAL = FileManager.default.fileExists(atPath: databaseURL.path + "-wal")
    let openTarget = hasWAL ? databaseURL.path : (databaseURL.absoluteString + "?immutable=1")
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    guard
      sqlite3_open_v2(
        openTarget,
        &db,
        SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX,
        nil
      ) == SQLITE_OK
    else {
      return nil
    }
    return body(db)
  }

  private static func columnText(_ stmt: OpaquePointer?, _ index: Int32) -> String? {
    guard let ptr = sqlite3_column_text(stmt, index) else { return nil }
    return String(cString: ptr)
  }

  // MARK: - Transcript JSONL Reader

  static func locateTranscriptFile(
    conversationID: String,
    hintPath: String?,
    geminiRoot: URL = defaultGeminiRoot()
  ) -> URL? {
    if let hintPath, !hintPath.isEmpty {
      let hinted = URL(fileURLWithPath: hintPath)
      let fullCandidate = hinted.deletingLastPathComponent().appendingPathComponent("transcript_full.jsonl")
      if FileManager.default.fileExists(atPath: fullCandidate.path) {
        return fullCandidate
      }
      if FileManager.default.fileExists(atPath: hinted.path) {
        return hinted
      }
    }

    guard UUID(uuidString: conversationID) != nil else { return nil }
    let normalized = conversationID.lowercased()
    for dir in clientDirectories {
      let logsDir = geminiRoot
        .appendingPathComponent(dir, isDirectory: true)
        .appendingPathComponent("brain", isDirectory: true)
        .appendingPathComponent(normalized, isDirectory: true)
        .appendingPathComponent(".system_generated", isDirectory: true)
        .appendingPathComponent("logs", isDirectory: true)
      let full = logsDir.appendingPathComponent("transcript_full.jsonl")
      if FileManager.default.fileExists(atPath: full.path) { return full }
      let compact = logsDir.appendingPathComponent("transcript.jsonl")
      if FileManager.default.fileExists(atPath: compact.path) { return compact }
    }
    return nil
  }

  static func readTranscriptSnapshot(
    at fileURL: URL,
    minimumStep: Int? = nil,
    maxTailBytes: Int = 2 * 1024 * 1024
  ) -> OlloAntigravityTranscriptSnapshot {
    let sig = fileSignature(atPath: fileURL.path)
    let cacheKey = TranscriptCacheKey(path: fileURL.path, minimumStep: minimumStep, maxTailBytes: maxTailBytes)
    if let sig {
      cacheLock.lock()
      if let cached = transcriptCache[cacheKey], cached.sig == sig {
        cacheLock.unlock()
        return cached.snapshot
      }
      cacheLock.unlock()
    }

    var snapshot = OlloAntigravityTranscriptSnapshot()
    guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return snapshot }
    defer { try? handle.close() }

    // Peek step 0 for parent subagent lineage if present.
    if let headData = try? handle.read(upToCount: 4096),
      let newline = headData.firstIndex(of: 0x0A),
      let firstRow = try? JSONSerialization.jsonObject(with: headData[..<newline]) as? [String: Any],
      firstRow["step_index"] as? Int == 0
    {
      snapshot.parentFromSystemMessage = extractParentUUID(fromSystemRow: firstRow)
    }

    let fileSize = sig.map { Int($0.size) } ?? ((try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int) ?? 0)
    let startOffset = fileSize > maxTailBytes ? UInt64(fileSize - maxTailBytes) : 0
    try? handle.seek(toOffset: startOffset)
    guard let tailData = try? handle.readToEnd(), !tailData.isEmpty else { return snapshot }

    let rawLines = tailData.split(separator: 0x0A)
    let linesToParse = startOffset > 0 ? rawLines.dropFirst() : rawLines[...]

    var focusItems: [OlloAgentTraceItem] = []

    for lineData in linesToParse {
      // Skip tool outputs & system rows before paying JSONSerialization cost.
      guard lineData.range(of: plannerResponseMarker) != nil || lineData.range(of: userInputMarker) != nil else {
        continue
      }
      guard let row = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
        let type = row["type"] as? String
      else { continue }

      if type == "USER_INPUT", row["source"] as? String == "USER_EXPLICIT",
        let content = row["content"] as? String
      {
        let cleaned = OlloAgentTextCleaner.cleanUserPrompt(content)
        if !cleaned.isEmpty {
          snapshot.latestUserPrompt = cleaned
          // A new explicit user prompt starts a fresh turn: never bleed previous turns' plans/focus/replies.
          snapshot.latestFocus = nil
          snapshot.planProgress = nil
          snapshot.latestReply = nil
          focusItems.removeAll()
        }
        continue
      }

      guard type == "PLANNER_RESPONSE", row["status"] as? String == "DONE" else { continue }
      if let model = row["model"] as? String, !model.isEmpty {
        snapshot.latestModelName = model
      }

      let stepIndex = row["step_index"] as? Int ?? 0
      if let minimumStep, stepIndex < minimumStep { continue }

      if let calls = row["tool_calls"] as? [[String: Any]] {
        var parsedTimestamp: Date?
        for (idx, call) in calls.enumerated() {
          let name = call["name"] as? String ?? ""
          let args = call["args"] as? [String: Any]

          if name == "update_focus", let focus = args?["focus"] as? String {
            let clean = focus.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !clean.isEmpty {
              snapshot.latestFocus = clean
              let ts = parsedTimestamp ?? (parseTimestamp(row["created_at"] as? String ?? "") ?? Date())
              parsedTimestamp = ts
              focusItems.append(
                OlloAgentTraceItem(
                  id: "focus-\(stepIndex)-\(idx)",
                  kind: .focus,
                  title: clean,
                  detail: nil,
                  timestamp: ts
                )
              )
            }
          } else if name == "update_steps",
            let steps = args?["steps"] as? [[String: Any]]
          {
            let statuses = steps.compactMap { $0["status"] as? String }
            if statuses.count == steps.count, let progress = OlloAgentPlanProgress(statuses: statuses) {
              snapshot.planProgress = progress
            }
          }
        }
      }

      if let content = row["content"] as? String {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
          snapshot.latestReply = trimmed.count > 16_000 ? String(trimmed.prefix(16_000)) + "…" : trimmed
        }
      }
    }

    snapshot.focusItems = Array(focusItems.suffix(12))
    if let sig {
      cacheLock.lock()
      if transcriptCache.count >= 24 { transcriptCache.removeAll(keepingCapacity: true) }
      transcriptCache[cacheKey] = TranscriptCacheEntry(sig: sig, snapshot: snapshot)
      cacheLock.unlock()
    }
    return snapshot
  }

  private static func extractParentUUID(fromSystemRow row: [String: Any]) -> String? {
    guard row["type"] as? String == "SYSTEM_MESSAGE",
      let content = row["content"] as? String,
      let range = content.range(of: "sender=")
    else { return nil }
    let tail = content[range.upperBound...]
    let candidate = String(tail.prefix { !$0.isWhitespace && !$0.isNewline })
    return UUID(uuidString: candidate)?.uuidString.lowercased()
  }

  /// Zero-allocation thread-safe parser for ISO-8601 (`YYYY-MM-DD[T ]HH:MM:SS[.fff][Z|±HH:MM]`)
  /// and SQLite UTC timestamps. Avoids per-call `ISO8601DateFormatter`/`DateFormatter` instantiation.
  static func parseTimestamp(_ value: String) -> Date? {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.utf8.count >= 19 else { return nil }

    return trimmed.utf8.withContiguousStorageIfAvailable { bytes -> Date? in
      parseTimestampBytes(bytes)
    } ?? Array(trimmed.utf8).withUnsafeBufferPointer { bytes -> Date? in
      parseTimestampBytes(bytes)
    }
  }

  private static func parseTimestampBytes(_ b: UnsafeBufferPointer<UInt8>) -> Date? {
    let n = b.count
    guard n >= 19,
      b[4] == 0x2D, b[7] == 0x2D,
      (b[10] == 0x54 || b[10] == 0x74 || b[10] == 0x20),
      b[13] == 0x3A, b[16] == 0x3A
    else { return nil }

    @inline(__always)
    func digit(_ i: Int) -> Int? {
      let c = b[i]
      guard c >= 0x30 && c <= 0x39 else { return nil }
      return Int(c - 0x30)
    }

    @inline(__always)
    func two(_ i: Int) -> Int? {
      guard let d0 = digit(i), let d1 = digit(i + 1) else { return nil }
      return d0 * 10 + d1
    }

    guard let y0 = digit(0), let y1 = digit(1), let y2 = digit(2), let y3 = digit(3),
      let month = two(5), let day = two(8),
      let hour = two(11), let minute = two(14), let second = two(17),
      (1...12).contains(month), (1...31).contains(day),
      (0...23).contains(hour), (0...59).contains(minute), (0...60).contains(second)
    else { return nil }

    let year = y0 * 1000 + y1 * 100 + y2 * 10 + y3
    var idx = 19
    var fracSeconds: Double = 0
    if idx < n, b[idx] == 0x2E {
      idx += 1
      var scale = 0.1
      while idx < n, let d = digit(idx) {
        fracSeconds += Double(d) * scale
        scale *= 0.1
        idx += 1
      }
    }

    var tzOffsetSeconds = 0
    if idx < n {
      let tzChar = b[idx]
      if tzChar == 0x5A || tzChar == 0x7A {
        // UTC 'Z'
      } else if tzChar == 0x2B || tzChar == 0x2D {
        let sign = (tzChar == 0x2B) ? 1 : -1
        idx += 1
        if idx + 2 <= n, let tzH = two(idx) {
          idx += 2
          if idx < n, b[idx] == 0x3A { idx += 1 }
          let tzM = (idx + 2 <= n) ? (two(idx) ?? 0) : 0
          tzOffsetSeconds = sign * (tzH * 3600 + tzM * 60)
        }
      }
    }

    var t = tm()
    t.tm_year = Int32(year - 1900)
    t.tm_mon = Int32(month - 1)
    t.tm_mday = Int32(day)
    t.tm_hour = Int32(hour)
    t.tm_min = Int32(minute)
    t.tm_sec = Int32(second)
    let epoch = timegm(&t)
    return Date(timeIntervalSince1970: Double(epoch - tzOffsetSeconds) + fracSeconds)
  }
}
