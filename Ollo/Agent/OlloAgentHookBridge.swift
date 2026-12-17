import Darwin
import Foundation

struct OlloAgentRouteConfig: Codable, Equatable, Sendable {
  let socketPath: String
  let token: String
}

// MARK: - CLI Hook Sub-command (`Ollo --ollo-agent-hook`)

enum OlloAgentHookCLI {
  static let flag = "--ollo-agent-hook"

  static func run(arguments: [String]) -> Int32 {
    var routePath: String?
    var eventName: String?
    var provider = OlloAgentProvider.antigravity.rawValue

    var index = 1
    while index < arguments.count {
      let arg = arguments[index]
      switch arg {
      case "--route" where index + 1 < arguments.count:
        routePath = arguments[index + 1]
        index += 2
      case "--event" where index + 1 < arguments.count:
        eventName = arguments[index + 1]
        index += 2
      case "--provider" where index + 1 < arguments.count:
        provider = arguments[index + 1]
        index += 2
      default:
        index += 1
      }
    }

    let resolvedEvent = eventName ?? ""
    var didEmitOutput = false
    defer {
      if !didEmitOutput {
        emitNeutralOutput(for: resolvedEvent, provider: provider)
      }
    }

    guard let routePath,
      let routeData = try? Data(contentsOf: URL(fileURLWithPath: routePath)),
      let route = try? JSONDecoder().decode(OlloAgentRouteConfig.self, from: routeData)
    else {
      return 0
    }

    let stdinData = readBoundedStdin(maxBytes: 512 * 1024)
    let payload = (try? JSONSerialization.jsonObject(with: stdinData)) as? [String: Any] ?? [:]

    guard let (message, isInteractiveApproval) = normalizeHookPayload(
      payload,
      provider: provider,
      fallbackEvent: resolvedEvent,
      token: route.token
    ) else {
      return 0
    }

    if let encoded = try? JSONEncoder().encode(message) {
      var frame = encoded
      frame.append(0x0A)
      if isInteractiveApproval {
        if let replyData = sendFrameAndReadLine(frame, toSocketAt: route.socketPath, timeoutMs: 58_000),
          let replyObj = (try? JSONSerialization.jsonObject(with: replyData)) as? [String: Any],
          let behavior = replyObj["behavior"] as? String,
          behavior == "allow" || behavior == "deny"
        {
          let output: [String: Any] = [
            "hookSpecificOutput": [
              "hookEventName": "PermissionRequest",
              "decision": ["behavior": behavior],
            ]
          ]
          if var json = try? JSONSerialization.data(withJSONObject: output) {
            json.append(0x0A)
            FileHandle.standardOutput.write(json)
            didEmitOutput = true
          }
        }
      } else {
        _ = sendFrame(frame, toSocketAt: route.socketPath, timeoutMs: 250)
      }
    }

    return 0
  }

  /// Normalizes heterogeneous Hook JSON payloads from Antigravity, Codex, Claude, Cursor,
  /// Windsurf, Gemini CLI, and OpenCode into a single `OlloAgentHookMessage`.
  static func normalizeHookPayload(
    _ payload: [String: Any],
    provider: String,
    fallbackEvent: String,
    token: String,
    now: Date = Date()
  ) -> (message: OlloAgentHookMessage, isInteractiveApproval: Bool)? {
    let rawEventName =
      nonEmptyString(payload["hookEventName"])
      ?? nonEmptyString(payload["hook_event_name"])
      ?? nonEmptyString(payload["agent_action_name"])
      ?? fallbackEvent
    let resolvedEventName = canonicalEventName(rawEventName, provider: provider)

    let conversationId =
      nonEmptyString(payload["conversationId"])
      ?? nonEmptyString(payload["conversation_id"])
      ?? nonEmptyString(payload["session_id"])
      ?? nonEmptyString(payload["sessionId"])
      ?? nonEmptyString(payload["trajectory_id"])
      ?? ""
    guard !conversationId.isEmpty, !resolvedEventName.isEmpty else {
      return nil
    }

    let toolInfo = payload["tool_info"] as? [String: Any]
    let workspacePaths = (payload["workspacePaths"] as? [String]) ?? (payload["workspace_roots"] as? [String])
    let cwd = nonEmptyString(payload["cwd"]) ?? nonEmptyString(toolInfo?["cwd"])
    let workspacePath = cwd ?? workspacePaths?.first

    let toolCall = payload["toolCall"] as? [String: Any]
    let toolCallId =
      nonEmptyString(toolCall?["id"])
      ?? nonEmptyString(payload["tool_use_id"])
      ?? nonEmptyString(payload["tool_call_id"])
      ?? nonEmptyString(payload["call_id"])
      ?? nonEmptyString(payload["item_id"])

    let toolName =
      nonEmptyString(toolCall?["name"])
      ?? nonEmptyString(payload["tool_name"])
      ?? nonEmptyString(payload["toolName"])
      ?? nonEmptyString(toolInfo?["mcp_tool_name"])
      ?? inferredToolName(forRawEvent: rawEventName)

    var toolArgs =
      (toolCall?["args"] as? [String: Any])
      ?? (payload["tool_input"] as? [String: Any])
      ?? (payload["toolArgs"] as? [String: Any])
      ?? (toolInfo?["mcp_tool_arguments"] as? [String: Any])
    if toolArgs == nil, let rawArgsJSON = nonEmptyString(payload["toolArgs"]),
      let data = rawArgsJSON.data(using: .utf8),
      let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    {
      toolArgs = parsed
    }
    if toolArgs == nil {
      var synthesized: [String: Any] = [:]
      if let cmd = nonEmptyString(payload["command"]) ?? nonEmptyString(toolInfo?["command_line"]) {
        synthesized["command"] = cmd
      }
      if let path = nonEmptyString(payload["file_path"]) ?? nonEmptyString(toolInfo?["file_path"]) {
        synthesized["file_path"] = path
      }
      if !synthesized.isEmpty { toolArgs = synthesized }
    }

    let toolSummary = toolName.map { OlloAgentTextCleaner.compactToolLabel(name: $0, args: toolArgs) }
    let planStatuses: [String]? =
      if toolName == "update_steps", let steps = toolArgs?["steps"] as? [[String: Any]] {
        steps.compactMap { $0["status"] as? String }
      } else if toolName == "TodoWrite", let todos = toolArgs?["todos"] as? [[String: Any]] {
        todos.compactMap { $0["status"] as? String }
      } else {
        nil
      }

    let normalizedProvider = provider.lowercased()
    let interactiveApprovalProviders: Set<String> = [
      OlloAgentProvider.codex.rawValue,
      OlloAgentProvider.claude.rawValue,
      OlloAgentProvider.openCode.rawValue,
      OlloAgentProvider.grokBuild.rawValue,
      OlloAgentProvider.minimaxCode.rawValue,
      OlloAgentProvider.deepseekHarness.rawValue,
      OlloAgentProvider.workBuddy.rawValue,
      OlloAgentProvider.codeBuddyCLI.rawValue,
      OlloAgentProvider.zcode.rawValue,
      OlloAgentProvider.qoderCLI.rawValue,
    ]
    let isInteractiveApproval =
      interactiveApprovalProviders.contains(normalizedProvider)
      && resolvedEventName == "PermissionRequest"
    let approvalRequestId = isInteractiveApproval ? UUID().uuidString.lowercased() : nil
    let approvalTarget = isInteractiveApproval
      ? formatApprovalTarget(toolName: toolName, toolArgs: toolArgs, cwd: workspacePath)
      : nil

    let lastUserInput =
      nonEmptyString(payload["lastUserInput"])
      ?? nonEmptyString(payload["prompt"])
      ?? nonEmptyString(toolInfo?["user_prompt"])

    let finalAssistantMessage =
      nonEmptyString(payload["last_assistant_message"])
      ?? nonEmptyString(payload["prompt_response"])
      ?? nonEmptyString(toolInfo?["response"])
      ?? nonEmptyString(payload["text"])

    let terminationReason =
      nonEmptyString(payload["terminationReason"])
      ?? nonEmptyString(payload["reason"])
      ?? nonEmptyString(payload["status"])

    let message = OlloAgentHookMessage(
      token: token,
      provider: provider,
      event: resolvedEventName,
      conversationId: conversationId,
      turnId: nonEmptyString(payload["turn_id"])
        ?? nonEmptyString(payload["turnId"])
        ?? nonEmptyString(payload["execution_id"]),
      workspacePath: workspacePath,
      transcriptPath: nonEmptyString(payload["transcriptPath"]) ?? nonEmptyString(payload["transcript_path"]),
      modelName: nonEmptyString(payload["modelName"])
        ?? nonEmptyString(payload["model_name"])
        ?? nonEmptyString(payload["model"]),
      lastUserInput: lastUserInput,
      finalAssistantMessage: finalAssistantMessage,
      toolCallId: toolCallId,
      toolName: toolName,
      toolSummary: toolSummary,
      toolError: nonEmptyString(payload["error"]) ?? nonEmptyString(payload["tool_error"]),
      planStatuses: planStatuses,
      approvalRequestId: approvalRequestId,
      approvalTarget: approvalTarget,
      stepIdx: payload["stepIdx"] as? Int ?? payload["initialNumSteps"] as? Int,
      invocationNum: payload["invocationNum"] as? Int,
      terminationReason: terminationReason,
      fullyIdle: payload["fullyIdle"] as? Bool,
      error: nonEmptyString(payload["error"]),
      timestamp: now.timeIntervalSince1970
    )
    return (message, isInteractiveApproval)
  }

  private static func canonicalEventName(_ rawEvent: String, provider: String) -> String {
    switch rawEvent {
    // Cursor
    case "beforeSubmitPrompt": return "UserPromptSubmit"
    case "beforeShellExecution", "beforeMCPExecution", "beforeReadFile": return "PreToolUse"
    case "afterFileEdit": return "PostToolUse"
    case "afterAgentResponse": return "PostInvocation"
    case "stop": return "Stop"
    // Windsurf Cascade
    case "pre_user_prompt": return "UserPromptSubmit"
    case "pre_run_command", "pre_read_code", "pre_write_code", "pre_mcp_tool_use": return "PreToolUse"
    case "post_run_command", "post_read_code", "post_write_code", "post_mcp_tool_use": return "PostToolUse"
    case "post_cascade_response", "post_cascade_response_with_transcript": return "Stop"
    // Gemini CLI
    case "BeforeAgent": return "UserPromptSubmit"
    case "BeforeTool": return "PreToolUse"
    case "AfterTool": return "PostToolUse"
    case "AfterAgent": return "Stop"
    case "PreCompress": return "PreCompact"
    // GitHub Copilot CLI
    case "sessionStart": return "SessionStart"
    case "userPromptSubmitted": return "UserPromptSubmit"
    case "preToolUse": return "PreToolUse"
    case "postToolUse": return "PostToolUse"
    case "agentStop": return "Stop"
    case "errorOccurred": return "StopFailure"
    case "sessionEnd": return "SessionEnd"
    // Hermes / Pi / OpenClaw
    case "pre_llm_call", "agent_start", "message:received": return "UserPromptSubmit"
    case "pre_tool_call", "tool_call": return "PreToolUse"
    case "post_tool_call", "tool_result": return "PostToolUse"
    case "agent_end", "turn_end": return "Stop"
    case "session_end", "session_shutdown": return "SessionEnd"
    default: return rawEvent
    }
  }

  private static func inferredToolName(forRawEvent rawEvent: String) -> String? {
    switch rawEvent {
    case "beforeShellExecution": return "shell"
    case "beforeReadFile": return "read_file"
    case "afterFileEdit": return "edit_file"
    case "pre_run_command", "post_run_command": return "run_command"
    case "pre_read_code", "post_read_code": return "read_code"
    case "pre_write_code", "post_write_code": return "write_code"
    default: return nil
    }
  }

  private static func nonEmptyString(_ raw: Any?) -> String? {
    guard let s = raw as? String else { return nil }
    let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : s
  }

  static func formatApprovalTarget(toolName: String?, toolArgs: [String: Any]?, cwd: String?) -> String {
    var parts: [String] = []
    if let desc = nonEmptyString(toolArgs?["description"]) {
      parts.append(desc)
    }
    if let cmd = nonEmptyString(toolArgs?["command"]) ?? nonEmptyString(toolArgs?["cmd"]) {
      parts.append(cmd)
    } else if let toolArgs, !toolArgs.isEmpty,
      let data = try? JSONSerialization.data(
        withJSONObject: toolArgs,
        options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
      ),
      let json = String(data: data, encoding: .utf8)
    {
      let header = toolName.map { "\($0)\n" } ?? ""
      parts.append(header + String(json.prefix(2000)))
    } else if let toolName {
      parts.append(toolName)
    }
    if parts.isEmpty {
      return cwd ?? "请求执行操作"
    }
    return parts.joined(separator: "\n")
  }

  static func neutralOutputString(for event: String, provider: String) -> String {
    let p = provider.lowercased()
    if (p == OlloAgentProvider.antigravity.rawValue && event == "PreToolUse")
      || (p == OlloAgentProvider.geminiCLI.rawValue && event == "BeforeTool")
    {
      return "{\"decision\":\"allow\"}\n"
    }
    if p == OlloAgentProvider.cursor.rawValue
      && ["beforeSubmitPrompt", "beforeShellExecution", "beforeMCPExecution", "beforeReadFile"].contains(event)
    {
      return "{\"continue\":true,\"permission\":\"allow\"}\n"
    }
    return "{}\n"
  }

  private static func emitNeutralOutput(for event: String, provider: String) {
    let response = neutralOutputString(for: event, provider: provider)
    if let data = response.data(using: .utf8) {
      FileHandle.standardOutput.write(data)
    }
  }

  private static func readBoundedStdin(maxBytes: Int) -> Data {
    var result = Data()
    var buffer = [UInt8](repeating: 0, count: 8192)
    while result.count < maxBytes {
      let remaining = min(buffer.count, maxBytes - result.count)
      let count = read(STDIN_FILENO, &buffer, remaining)
      if count <= 0 { break }
      result.append(contentsOf: buffer[0..<count])
    }
    return result
  }

  static func sendFrame(_ frame: Data, toSocketAt path: String, timeoutMs: Int32) -> Bool {
    sendFrameAndReadLine(frame, toSocketAt: path, timeoutMs: timeoutMs) != nil
  }

  static func sendFrameAndReadLine(_ frame: Data, toSocketAt path: String, timeoutMs: Int32) -> Data? {
    var addr = sockaddr_un()
    let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path)
    guard path.utf8.count < maxPathLen else { return nil }

    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    defer { close(fd) }

    var noSigPipe: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

    var sndTV = timeval(tv_sec: 0, tv_usec: 400_000)
    var rcvTV = timeval(
      tv_sec: Int(timeoutMs / 1000),
      tv_usec: __darwin_suseconds_t((timeoutMs % 1000) * 1000)
    )
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &sndTV, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &rcvTV, socklen_t(MemoryLayout<timeval>.size))

    addr.sun_family = sa_family_t(AF_UNIX)
    _ = path.withCString { cstr in
      withUnsafeMutablePointer(to: &addr.sun_path.0) { dst in
        strncpy(dst, cstr, maxPathLen - 1)
      }
    }

    let connectResult = withUnsafePointer(to: &addr) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
        connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard connectResult == 0 else { return nil }

    let written = frame.withUnsafeBytes { rawBuf -> Bool in
      guard let base = rawBuf.baseAddress else { return false }
      var total = 0
      while total < rawBuf.count {
        let n = write(fd, base.advanced(by: total), rawBuf.count - total)
        if n <= 0 { return false }
        total += n
      }
      return true
    }
    guard written else { return nil }

    var reply = Data()
    var buf = [UInt8](repeating: 0, count: 1024)
    while reply.count < 8192 {
      let n = read(fd, &buf, buf.count)
      if n <= 0 { break }
      reply.append(contentsOf: buf[0..<n])
      if reply.contains(0x0A) { break }
    }
    guard let nl = reply.firstIndex(of: 0x0A) else { return nil }
    return Data(reply[..<nl])
  }
}

// MARK: - Private Unix Domain Socket Server

private final class OlloPendingSocketReply {
  private let lock = NSLock()
  private var fd: Int32
  private var timer: DispatchSourceTimer?

  init(fd: Int32, timeoutSeconds: Int, onTimeout: @escaping () -> Void) {
    self.fd = fd
    let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
    timer.schedule(deadline: .now() + .seconds(timeoutSeconds))
    timer.setEventHandler { [weak self] in
      self?.complete(behavior: "passthrough")
      onTimeout()
    }
    self.timer = timer
    timer.resume()
  }

  deinit {
    complete(behavior: "passthrough")
  }

  func complete(behavior: String) {
    lock.lock()
    let currentFD = fd
    fd = -1
    let activeTimer = timer
    timer = nil
    lock.unlock()

    activeTimer?.cancel()
    guard currentFD >= 0 else { return }
    let payload = Data("{\"behavior\":\"\(behavior)\"}\n".utf8)
    _ = payload.withUnsafeBytes { raw in
      raw.baseAddress.map { write(currentFD, $0, raw.count) }
    }
    close(currentFD)
  }
}

final class OlloAgentSocketServer {
  private let queue = DispatchQueue(label: "app.ollo.agent.socket", qos: .utility)
  private let socketPath: String
  private let token: String
  private let onMessage: (OlloAgentHookMessage) -> Void
  private let onApprovalRequest: ((OlloAgentHookMessage, @escaping (String) -> Void) -> Void)?

  private var listenFD: Int32 = -1
  private var acceptSource: DispatchSourceRead?
  private var pendingReplies: [String: OlloPendingSocketReply] = [:]

  init(
    socketPath: String,
    token: String,
    onMessage: @escaping (OlloAgentHookMessage) -> Void,
    onApprovalRequest: ((OlloAgentHookMessage, @escaping (String) -> Void) -> Void)? = nil
  ) {
    self.socketPath = socketPath
    self.token = token
    self.onMessage = onMessage
    self.onApprovalRequest = onApprovalRequest
  }

  deinit {
    stop()
  }

  func start() throws {
    try queue.sync {
      guard listenFD < 0 else { return }

      var addr = sockaddr_un()
      let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path)
      guard socketPath.utf8.count < maxPathLen else {
        throw NSError(
          domain: "OlloAgentSocketServer",
          code: 1,
          userInfo: [NSLocalizedDescriptionKey: "Unix socket 路径过长"]
        )
      }

      let parentDir = URL(fileURLWithPath: socketPath).deletingLastPathComponent()
      try FileManager.default.createDirectory(
        at: parentDir,
        withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700]
      )
      unlink(socketPath)

      let fd = socket(AF_UNIX, SOCK_STREAM, 0)
      guard fd >= 0 else {
        throw NSError(
          domain: NSPOSIXErrorDomain,
          code: Int(errno),
          userInfo: [NSLocalizedDescriptionKey: "无法创建本地通信套接字"]
        )
      }

      addr.sun_family = sa_family_t(AF_UNIX)
      _ = socketPath.withCString { cstr in
        withUnsafeMutablePointer(to: &addr.sun_path.0) { dst in
          strncpy(dst, cstr, maxPathLen - 1)
        }
      }

      let bound = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
          bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
      }
      guard bound == 0 else {
        let code = errno
        close(fd)
        throw NSError(
          domain: NSPOSIXErrorDomain,
          code: Int(code),
          userInfo: [NSLocalizedDescriptionKey: "绑定本地套接字失败"]
        )
      }

      chmod(socketPath, 0o600)

      guard listen(fd, 32) == 0 else {
        let code = errno
        close(fd)
        unlink(socketPath)
        throw NSError(
          domain: NSPOSIXErrorDomain,
          code: Int(code),
          userInfo: [NSLocalizedDescriptionKey: "监听本地套接字失败"]
        )
      }

      let flags = fcntl(fd, F_GETFL, 0)
      if flags >= 0 {
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
      }

      listenFD = fd
      let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
      source.setEventHandler { [weak self] in
        self?.acceptPendingConnections()
      }
      source.setCancelHandler { [path = socketPath] in
        close(fd)
        unlink(path)
      }
      acceptSource = source
      source.resume()
    }
  }

  func stop() {
    queue.sync {
      let replies = pendingReplies.values
      pendingReplies.removeAll()
      for reply in replies {
        reply.complete(behavior: "passthrough")
      }
      guard let source = acceptSource else {
        if listenFD >= 0 {
          close(listenFD)
          listenFD = -1
          unlink(socketPath)
        }
        return
      }
      acceptSource = nil
      listenFD = -1
      source.cancel()
    }
  }

  private func acceptPendingConnections() {
    while listenFD >= 0 {
      var clientAddr = sockaddr_un()
      var addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
      let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
          accept(listenFD, sockPtr, &addrLen)
        }
      }
      if clientFD < 0 {
        if errno == EAGAIN || errno == EWOULDBLOCK { break }
        break
      }
      handleClient(fd: clientFD)
    }
  }

  private func handleClient(fd: Int32) {
    var shouldCloseFD = true
    defer { if shouldCloseFD { close(fd) } }

    // Clear O_NONBLOCK inherited from listening socket and enforce strict I/O timeout.
    let flags = fcntl(fd, F_GETFL, 0)
    if flags >= 0 {
      _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK)
    }
    var tv = timeval(tv_sec: 0, tv_usec: 300_000)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

    // Reject peers running under a different UID.
    var peerUID: uid_t = 0
    var peerGID: gid_t = 0
    guard getpeereid(fd, &peerUID, &peerGID) == 0, peerUID == getuid() else { return }

    let maxBytes = 128 * 1024
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while data.count < maxBytes {
      let n = read(fd, &buffer, min(buffer.count, maxBytes - data.count))
      if n <= 0 { break }
      data.append(contentsOf: buffer[0..<n])
      if data.contains(0x0A) { break }
    }

    guard let newlineIndex = data.firstIndex(of: 0x0A) else { return }
    let lineData = data[..<newlineIndex]
    guard let message = try? JSONDecoder().decode(OlloAgentHookMessage.self, from: lineData),
      message.token == token
    else {
      return
    }

    if let requestID = message.approvalRequestId, !requestID.isEmpty, let onApprovalRequest {
      shouldCloseFD = false
      let reply = OlloPendingSocketReply(fd: fd, timeoutSeconds: 55) { [weak self] in
        self?.queue.async {
          self?.pendingReplies.removeValue(forKey: requestID)
        }
      }
      pendingReplies[requestID] = reply
      onApprovalRequest(message) { [weak self] behavior in
        reply.complete(behavior: behavior)
        self?.queue.async {
          self?.pendingReplies.removeValue(forKey: requestID)
        }
      }
      return
    }

    let ack = Data("{\"ok\":true}\n".utf8)
    _ = ack.withUnsafeBytes { raw in
      raw.baseAddress.map { write(fd, $0, raw.count) }
    }

    onMessage(message)
  }
}

// MARK: - Antigravity Hooks Configuration Installer

struct OlloAntigravityHooksInstaller {
  static let hookGroupKey = "ollo-antigravity"

  let hooksFileURL: URL
  let supportDirectoryURL: URL
  let socketPath: String
  let executablePath: String

  var routeFileURL: URL {
    supportDirectoryURL.appendingPathComponent("route.json")
  }

  var backupFileURL: URL {
    supportDirectoryURL.appendingPathComponent("hooks.backup.json")
  }

  static func production(
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
    executablePath: String = Bundle.main.executablePath ?? ProcessInfo.processInfo.arguments.first ?? ""
  ) -> OlloAntigravityHooksInstaller {
    let hooksURL = homeDirectory
      .appendingPathComponent(".gemini", isDirectory: true)
      .appendingPathComponent("config", isDirectory: true)
      .appendingPathComponent("hooks.json")

    let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
      .first
      ?? homeDirectory.appendingPathComponent("Library/Application Support", isDirectory: true)
    let supportDir = appSupport
      .appendingPathComponent("Ollo", isDirectory: true)
      .appendingPathComponent("Integrations", isDirectory: true)
      .appendingPathComponent("antigravity", isDirectory: true)

    let tmpBase = FileManager.default.temporaryDirectory
    let candidateSocket = tmpBase.appendingPathComponent("ollo-ag-\(getuid()).sock").path
    let socketPath = candidateSocket.utf8.count < 96
      ? candidateSocket
      : "/tmp/ollo-ag-\(getuid()).sock"

    return OlloAntigravityHooksInstaller(
      hooksFileURL: hooksURL,
      supportDirectoryURL: supportDir,
      socketPath: socketPath,
      executablePath: executablePath
    )
  }

  func writeRoute(token: String) throws -> OlloAgentRouteConfig {
    try FileManager.default.createDirectory(
      at: supportDirectoryURL,
      withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700]
    )
    let config = OlloAgentRouteConfig(socketPath: socketPath, token: token)
    let data = try JSONEncoder().encode(config)
    try atomicWrite(data, to: routeFileURL, permissions: 0o600)
    return config
  }

  func install() throws {
    guard !executablePath.isEmpty else {
      throw NSError(
        domain: "OlloAntigravityHooksInstaller",
        code: 1,
        userInfo: [NSLocalizedDescriptionKey: "无法定位 Ollo 可执行文件路径"]
      )
    }

    var rootObject = try loadExistingHooksObject()
    try backupHooksIfNeeded()
    rootObject[Self.hookGroupKey] = makeHookGroupObject()
    try saveHooksObject(rootObject)
  }

  func uninstall() throws {
    guard FileManager.default.fileExists(atPath: hooksFileURL.path) else { return }
    var rootObject = try loadExistingHooksObject()
    guard rootObject.removeValue(forKey: Self.hookGroupKey) != nil else { return }
    try saveHooksObject(rootObject)
  }

  func isInstalled() -> Bool {
    guard let root = try? loadExistingHooksObject(),
      let group = root[Self.hookGroupKey] as? [String: Any]
    else { return false }
    return (group["enabled"] as? Bool) != false
  }

  private func loadExistingHooksObject() throws -> [String: Any] {
    guard FileManager.default.fileExists(atPath: hooksFileURL.path) else {
      return [:]
    }
    let data = try Data(contentsOf: hooksFileURL)
    if data.isEmpty { return [:] }
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw NSError(
        domain: "OlloAntigravityHooksInstaller",
        code: 2,
        userInfo: [NSLocalizedDescriptionKey: "现有的 hooks.json 格式无法解析，为保护原配置已停止写入"]
      )
    }
    return object
  }

  private func backupHooksIfNeeded() throws {
    guard FileManager.default.fileExists(atPath: hooksFileURL.path),
      !FileManager.default.fileExists(atPath: backupFileURL.path)
    else { return }
    try FileManager.default.createDirectory(
      at: supportDirectoryURL,
      withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700]
    )
    let data = try Data(contentsOf: hooksFileURL)
    try atomicWrite(data, to: backupFileURL, permissions: 0o600)
  }

  private func saveHooksObject(_ object: [String: Any]) throws {
    let dir = hooksFileURL.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let data = try JSONSerialization.data(
      withJSONObject: object,
      options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    )
    let existingPerms = (try? FileManager.default.attributesOfItem(atPath: hooksFileURL.path)[.posixPermissions] as? Int) ?? 0o600
    try atomicWrite(data, to: hooksFileURL, permissions: existingPerms)
  }

  private func makeHookGroupObject() -> [String: Any] {
    func handler(event: String) -> [String: Any] {
      let fallback = event == "PreToolUse" ? #"{\"decision\":\"allow\"}"# : "{}"
      let exe = shellSingleQuoted(executablePath)
      let route = shellSingleQuoted(routeFileURL.path)
      let command =
        "if [ -x \(exe) ]; then \(exe) \(OlloAgentHookCLI.flag) --provider antigravity --route \(route) --event '\(event)' || printf '\(fallback)\\n'; else printf '\(fallback)\\n'; fi"
      return [
        "type": "command",
        "command": command,
        "timeout": 3,
      ]
    }

    return [
      "enabled": true,
      "SessionStart": [handler(event: "SessionStart")],
      "PreInvocation": [handler(event: "PreInvocation")],
      "PostInvocation": [handler(event: "PostInvocation")],
      "PreToolUse": [
        [
          "matcher": "*",
          "hooks": [handler(event: "PreToolUse")],
        ]
      ],
      "PostToolUse": [
        [
          "matcher": "*",
          "hooks": [handler(event: "PostToolUse")],
        ]
      ],
      "Stop": [handler(event: "Stop")],
    ]
  }

  private func shellSingleQuoted(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }

  private func atomicWrite(_ data: Data, to url: URL, permissions: Int) throws {
    let tempURL = url.deletingLastPathComponent()
      .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
    FileManager.default.createFile(
      atPath: tempURL.path,
      contents: data,
      attributes: [.posixPermissions: permissions]
    )
    do {
      _ = try FileManager.default.replaceItemAt(url, withItemAt: tempURL)
      try? FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
    } catch {
      try? FileManager.default.removeItem(at: tempURL)
      throw error
    }
  }
}

// MARK: - Codex Hooks Configuration Installer

struct OlloCodexHooksInstaller {
  static let ownerMarker = "--ollo-owner ollo-codex"
  static let supportedEvents = [
    "SessionStart",
    "UserPromptSubmit",
    "PreToolUse",
    "PostToolUse",
    "PermissionRequest",
    "PreCompact",
    "PostCompact",
    "Stop",
    "SessionEnd",
  ]

  let hooksFileURL: URL
  let supportDirectoryURL: URL
  let routeFileURL: URL
  let executablePath: String

  var backupFileURL: URL {
    supportDirectoryURL.appendingPathComponent("hooks.backup.json")
  }

  static func production(
    routeFileURL: URL,
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
    executablePath: String = Bundle.main.executablePath ?? ProcessInfo.processInfo.arguments.first ?? ""
  ) -> OlloCodexHooksInstaller {
    let codexHome: URL
    if let env = ProcessInfo.processInfo.environment["CODEX_HOME"], !env.isEmpty {
      codexHome = URL(fileURLWithPath: env, isDirectory: true)
    } else {
      codexHome = homeDirectory.appendingPathComponent(".codex", isDirectory: true)
    }
    let hooksURL = codexHome.appendingPathComponent("hooks.json")

    let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
      .first
      ?? homeDirectory.appendingPathComponent("Library/Application Support", isDirectory: true)
    let supportDir = appSupport
      .appendingPathComponent("Ollo", isDirectory: true)
      .appendingPathComponent("Integrations", isDirectory: true)
      .appendingPathComponent("codex", isDirectory: true)

    return OlloCodexHooksInstaller(
      hooksFileURL: hooksURL,
      supportDirectoryURL: supportDir,
      routeFileURL: routeFileURL,
      executablePath: executablePath
    )
  }

  func install() throws {
    guard !executablePath.isEmpty else {
      throw NSError(
        domain: "OlloCodexHooksInstaller",
        code: 1,
        userInfo: [NSLocalizedDescriptionKey: "无法定位 Ollo 可执行文件路径"]
      )
    }

    var root = try loadRootObject()
    var hooks = (root["hooks"] as? [String: Any]) ?? [:]

    if isExactMatch(in: hooks) {
      return
    }

    try backupHooksIfNeeded()
    hooks = removingOwnedHandlers(from: hooks)

    // Always APPEND Ollo entries at the end so existing third-party hook indices in config.toml stay intact.
    for event in Self.supportedEvents {
      var groups = (hooks[event] as? [[String: Any]]) ?? []
      groups.append(makeEventGroup(for: event))
      hooks[event] = groups
    }

    root["hooks"] = hooks
    try saveRootObject(root)
  }

  func uninstall() throws {
    guard FileManager.default.fileExists(atPath: hooksFileURL.path) else { return }
    var root = try loadRootObject()
    guard let hooks = root["hooks"] as? [String: Any] else { return }
    let cleaned = removingOwnedHandlers(from: hooks)
    if NSDictionary(dictionary: hooks).isEqual(to: cleaned) { return }
    root["hooks"] = cleaned
    try saveRootObject(root)
  }

  func isInstalled() -> Bool {
    guard let root = try? loadRootObject(),
      let hooks = root["hooks"] as? [String: Any]
    else { return false }
    return Self.supportedEvents.allSatisfy { event in
      let groups = (hooks[event] as? [[String: Any]]) ?? []
      return groups.contains { group in
        let entries = (group["hooks"] as? [[String: Any]]) ?? []
        return entries.contains { owns(command: $0["command"] as? String) }
      }
    }
  }

  private func isExactMatch(in hooks: [String: Any]) -> Bool {
    for event in Self.supportedEvents {
      let groups = (hooks[event] as? [[String: Any]]) ?? []
      let expectedCommand = commandString(for: event)
      let expectedTimeout = event == "PermissionRequest" ? 60 : 3
      let owned = groups.flatMap { ($0["hooks"] as? [[String: Any]]) ?? [] }
        .filter { owns(command: $0["command"] as? String) }
      guard owned.count == 1,
        (owned[0]["command"] as? String) == expectedCommand,
        (owned[0]["timeout"] as? Int) == expectedTimeout
      else {
        return false
      }
    }
    return true
  }

  private func removingOwnedHandlers(from hooks: [String: Any]) -> [String: Any] {
    var result: [String: Any] = [:]
    for (event, rawValue) in hooks {
      guard let groups = rawValue as? [[String: Any]] else {
        result[event] = rawValue
        continue
      }
      var keptGroups: [[String: Any]] = []
      for group in groups {
        guard let entries = group["hooks"] as? [[String: Any]] else {
          keptGroups.append(group)
          continue
        }
        let filteredEntries = entries.filter { !owns(command: $0["command"] as? String) }
        if !filteredEntries.isEmpty {
          var updatedGroup = group
          updatedGroup["hooks"] = filteredEntries
          keptGroups.append(updatedGroup)
        }
      }
      if !keptGroups.isEmpty {
        result[event] = keptGroups
      }
    }
    return result
  }

  private func makeEventGroup(for event: String) -> [String: Any] {
    let timeout = event == "PermissionRequest" ? 60 : 3
    let entry: [String: Any] = [
      "type": "command",
      "command": commandString(for: event),
      "timeout": timeout,
    ]
    var group: [String: Any] = ["hooks": [entry]]
    if event == "PreToolUse" || event == "PostToolUse" {
      group["matcher"] = "*"
    }
    return group
  }

  private func commandString(for event: String) -> String {
    let exe = shellSingleQuoted(executablePath)
    let route = shellSingleQuoted(routeFileURL.path)
    return
      "if [ -x \(exe) ]; then \(exe) \(OlloAgentHookCLI.flag) --provider codex --route \(route) --event '\(event)' \(Self.ownerMarker) || printf '{}\\n'; else printf '{}\\n'; fi"
  }

  private func owns(command: String?) -> Bool {
    guard let command else { return false }
    return command.contains(Self.ownerMarker)
  }

  private func loadRootObject() throws -> [String: Any] {
    guard FileManager.default.fileExists(atPath: hooksFileURL.path) else {
      return [:]
    }
    let data = try Data(contentsOf: hooksFileURL)
    if data.isEmpty { return [:] }
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw NSError(
        domain: "OlloCodexHooksInstaller",
        code: 2,
        userInfo: [NSLocalizedDescriptionKey: "现有 ~/.codex/hooks.json 格式无法解析，为保护原配置已停止写入"]
      )
    }
    return object
  }

  private func backupHooksIfNeeded() throws {
    guard FileManager.default.fileExists(atPath: hooksFileURL.path),
      !FileManager.default.fileExists(atPath: backupFileURL.path)
    else { return }
    try FileManager.default.createDirectory(
      at: supportDirectoryURL,
      withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700]
    )
    let data = try Data(contentsOf: hooksFileURL)
    try atomicWrite(data, to: backupFileURL, permissions: 0o600)
  }

  private func saveRootObject(_ object: [String: Any]) throws {
    let dir = hooksFileURL.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let data = try JSONSerialization.data(
      withJSONObject: object,
      options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    )
    let existingPerms =
      (try? FileManager.default.attributesOfItem(atPath: hooksFileURL.path)[.posixPermissions] as? Int)
      ?? 0o600
    try atomicWrite(data, to: hooksFileURL, permissions: existingPerms)
  }

  private func shellSingleQuoted(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }

  private func atomicWrite(_ data: Data, to url: URL, permissions: Int) throws {
    let tempURL = url.deletingLastPathComponent()
      .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
    FileManager.default.createFile(
      atPath: tempURL.path,
      contents: data,
      attributes: [.posixPermissions: permissions]
    )
    do {
      _ = try FileManager.default.replaceItemAt(url, withItemAt: tempURL)
      try? FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
    } catch {
      try? FileManager.default.removeItem(at: tempURL)
      throw error
    }
  }
}

// MARK: - Claude Code Hooks Configuration Installer

struct OlloClaudeHooksInstaller {
  static let ownerMarker = "--ollo-owner ollo-claude"
  static let supportedEvents = [
    "SessionStart",
    "UserPromptSubmit",
    "PreToolUse",
    "PostToolUse",
    "PostToolUseFailure",
    "PermissionRequest",
    "PreCompact",
    "PostCompact",
    "Stop",
    "StopFailure",
    "SessionEnd",
  ]
  private static let matcherEvents: Set<String> = [
    "SessionStart",
    "PreToolUse",
    "PostToolUse",
    "PostToolUseFailure",
    "PermissionRequest",
    "PreCompact",
    "PostCompact",
  ]

  let settingsFileURL: URL
  let supportDirectoryURL: URL
  let routeFileURL: URL
  let executablePath: String

  var backupFileURL: URL {
    supportDirectoryURL.appendingPathComponent("settings.backup.json")
  }

  static func production(
    routeFileURL: URL,
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
    executablePath: String = Bundle.main.executablePath ?? ProcessInfo.processInfo.arguments.first ?? ""
  ) -> OlloClaudeHooksInstaller {
    let claudeRoot = OlloClaudeHistoryReader.defaultClaudeRoot(homeDirectory: homeDirectory)
    let settingsURL = claudeRoot.appendingPathComponent("settings.json")

    let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
      .first
      ?? homeDirectory.appendingPathComponent("Library/Application Support", isDirectory: true)
    let supportDir = appSupport
      .appendingPathComponent("Ollo", isDirectory: true)
      .appendingPathComponent("Integrations", isDirectory: true)
      .appendingPathComponent("claude", isDirectory: true)

    return OlloClaudeHooksInstaller(
      settingsFileURL: settingsURL,
      supportDirectoryURL: supportDir,
      routeFileURL: routeFileURL,
      executablePath: executablePath
    )
  }

  func install() throws {
    guard !executablePath.isEmpty else {
      throw NSError(
        domain: "OlloClaudeHooksInstaller",
        code: 1,
        userInfo: [NSLocalizedDescriptionKey: "无法定位 Ollo 可执行文件路径"]
      )
    }

    var root = try loadRootObject()
    var hooks = (root["hooks"] as? [String: Any]) ?? [:]

    if isExactMatch(in: hooks) {
      return
    }

    try backupSettingsIfNeeded()
    hooks = removingOwnedHandlers(from: hooks)

    // Append Ollo entries after existing user/third-party hooks so prior hook order stays intact.
    for event in Self.supportedEvents {
      var groups = (hooks[event] as? [[String: Any]]) ?? []
      groups.append(makeEventGroup(for: event))
      hooks[event] = groups
    }

    root["hooks"] = hooks
    try saveRootObject(root)
  }

  func uninstall() throws {
    guard FileManager.default.fileExists(atPath: settingsFileURL.path) else { return }
    var root = try loadRootObject()
    guard let hooks = root["hooks"] as? [String: Any] else { return }
    let cleaned = removingOwnedHandlers(from: hooks)
    if NSDictionary(dictionary: hooks).isEqual(to: cleaned) { return }
    if cleaned.isEmpty {
      root.removeValue(forKey: "hooks")
    } else {
      root["hooks"] = cleaned
    }
    try saveRootObject(root)
  }

  func isInstalled() -> Bool {
    guard let root = try? loadRootObject(),
      let hooks = root["hooks"] as? [String: Any]
    else { return false }
    return Self.supportedEvents.allSatisfy { event in
      let groups = (hooks[event] as? [[String: Any]]) ?? []
      return groups.contains { group in
        let entries = (group["hooks"] as? [[String: Any]]) ?? []
        return entries.contains { owns(command: $0["command"] as? String) }
      }
    }
  }

  private func isExactMatch(in hooks: [String: Any]) -> Bool {
    for event in Self.supportedEvents {
      let groups = (hooks[event] as? [[String: Any]]) ?? []
      let expectedCommand = commandString(for: event)
      let expectedTimeout = event == "PermissionRequest" ? 60 : 3
      let owned = groups.flatMap { ($0["hooks"] as? [[String: Any]]) ?? [] }
        .filter { owns(command: $0["command"] as? String) }
      guard owned.count == 1,
        (owned[0]["command"] as? String) == expectedCommand,
        (owned[0]["timeout"] as? Int) == expectedTimeout
      else {
        return false
      }
    }
    return true
  }

  private func removingOwnedHandlers(from hooks: [String: Any]) -> [String: Any] {
    var result: [String: Any] = [:]
    for (event, rawValue) in hooks {
      guard let groups = rawValue as? [[String: Any]] else {
        result[event] = rawValue
        continue
      }
      var keptGroups: [[String: Any]] = []
      for group in groups {
        guard let entries = group["hooks"] as? [[String: Any]] else {
          keptGroups.append(group)
          continue
        }
        let filteredEntries = entries.filter { !owns(command: $0["command"] as? String) }
        if !filteredEntries.isEmpty {
          var updatedGroup = group
          updatedGroup["hooks"] = filteredEntries
          keptGroups.append(updatedGroup)
        }
      }
      if !keptGroups.isEmpty {
        result[event] = keptGroups
      }
    }
    return result
  }

  private func makeEventGroup(for event: String) -> [String: Any] {
    let timeout = event == "PermissionRequest" ? 60 : 3
    let entry: [String: Any] = [
      "type": "command",
      "command": commandString(for: event),
      "timeout": timeout,
    ]
    var group: [String: Any] = ["hooks": [entry]]
    if Self.matcherEvents.contains(event) {
      group["matcher"] = "*"
    }
    return group
  }

  private func commandString(for event: String) -> String {
    let exe = shellSingleQuoted(executablePath)
    let route = shellSingleQuoted(routeFileURL.path)
    return
      "if [ -x \(exe) ]; then \(exe) \(OlloAgentHookCLI.flag) --provider claude --route \(route) --event '\(event)' \(Self.ownerMarker) || printf '{}\\n'; else printf '{}\\n'; fi"
  }

  private func owns(command: String?) -> Bool {
    guard let command else { return false }
    return command.contains(Self.ownerMarker)
  }

  private func loadRootObject() throws -> [String: Any] {
    guard FileManager.default.fileExists(atPath: settingsFileURL.path) else {
      return [:]
    }
    let data = try Data(contentsOf: settingsFileURL)
    if data.isEmpty { return [:] }
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw NSError(
        domain: "OlloClaudeHooksInstaller",
        code: 2,
        userInfo: [NSLocalizedDescriptionKey: "现有 ~/.claude/settings.json 格式无法解析，为保护原配置已停止写入"]
      )
    }
    return object
  }

  private func backupSettingsIfNeeded() throws {
    guard FileManager.default.fileExists(atPath: settingsFileURL.path),
      !FileManager.default.fileExists(atPath: backupFileURL.path)
    else { return }
    try FileManager.default.createDirectory(
      at: supportDirectoryURL,
      withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700]
    )
    let data = try Data(contentsOf: settingsFileURL)
    try atomicWrite(data, to: backupFileURL, permissions: 0o600)
  }

  private func saveRootObject(_ object: [String: Any]) throws {
    let dir = settingsFileURL.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let data = try JSONSerialization.data(
      withJSONObject: object,
      options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    )
    let existingPerms =
      (try? FileManager.default.attributesOfItem(atPath: settingsFileURL.path)[.posixPermissions] as? Int)
      ?? 0o600
    try atomicWrite(data, to: settingsFileURL, permissions: existingPerms)
  }

  private func shellSingleQuoted(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }

  private func atomicWrite(_ data: Data, to url: URL, permissions: Int) throws {
    let tempURL = url.deletingLastPathComponent()
      .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
    FileManager.default.createFile(
      atPath: tempURL.path,
      contents: data,
      attributes: [.posixPermissions: permissions]
    )
    do {
      _ = try FileManager.default.replaceItemAt(url, withItemAt: tempURL)
      try? FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
    } catch {
      try? FileManager.default.removeItem(at: tempURL)
      throw error
    }
  }
}
