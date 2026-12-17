import Darwin
import Foundation

/// Preserves JSON-RPC string vs integer request IDs required by Codex Desktop IPC.
enum OlloCodexIPCRequestID: Hashable, Sendable {
  case string(String)
  case integer(Int64)

  init?(jsonValue: Any?) {
    if let s = jsonValue as? String, !s.isEmpty {
      self = .string(s)
    } else if let n = jsonValue as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
      self = .integer(n.int64Value)
    } else {
      return nil
    }
  }

  var jsonObject: Any {
    switch self {
    case let .string(s): s
    case let .integer(n): NSNumber(value: n)
    }
  }

  var stableKey: String {
    switch self {
    case let .string(s): "s:\(s)"
    case let .integer(n): "i:\(n)"
    }
  }
}

struct OlloCodexIPCPendingRequest: Equatable, Sendable {
  let conversationID: String
  let ownerClientID: String
  let requestID: OlloCodexIPCRequestID
  let method: String
  let scopeLabel: String
  let targetText: String
  let rawPermissionsJSON: Data?
  let questionID: String?
  let questionTitle: String?
  let questionOptions: [String]

  var fingerprint: String {
    "codex-ipc|\(conversationID)|\(method)|\(requestID.stableKey)"
  }

  func toPendingInteraction() -> OlloAgentPendingInteraction {
    let convUUID = UUID(uuidString: conversationID) ?? UUID()
    if method == "item/tool/requestUserInput", let qTitle = questionTitle {
      return OlloAgentPendingInteraction(
        id: fingerprint,
        conversationID: convUUID,
        kind: .question(title: qTitle, options: questionOptions, allowsWriteIn: true)
      )
    }
    return OlloAgentPendingInteraction(
      id: fingerprint,
      conversationID: convUUID,
      kind: .approval(scopeLabel: scopeLabel, targetText: targetText, canDeny: true)
    )
  }
}

struct OlloCodexIPCDiagnostics: Equatable, Sendable {
  let updatedAt: Date
  let socketExists: Bool
  let isConnected: Bool
  let followedCount: Int
  let pendingRequestCount: Int
  let lastError: String?

  var summaryLine: String {
    if isConnected {
      if pendingRequestCount > 0 {
        return "IPC 已连接 · 监听 \(followedCount) 个会话 · \(pendingRequestCount) 条待审批"
      }
      return "IPC 已连接 · 监听 \(followedCount) 个会话 · 当前无待审批"
    }
    if !socketExists {
      return "未发现 ~/.codex/ipc/ipc.sock（请确认 Codex 桌面端已启动）"
    }
    if let lastError, !lastError.isEmpty {
      return "IPC 重连中（\(lastError)）"
    }
    return "IPC 连接中…"
  }
}

// MARK: - 4-byte Little-Endian Length-Prefixed Framing

enum OlloCodexIPCFraming {
  static let maxFrameBytes = 32 * 1024 * 1024

  static func encode(_ payload: Data) -> Data? {
    guard !payload.isEmpty, payload.count <= maxFrameBytes else { return nil }
    var len = UInt32(payload.count).littleEndian
    var framed = Data(bytes: &len, count: 4)
    framed.append(payload)
    return framed
  }
}

struct OlloCodexIPCFrameBuffer {
  private var buffer = Data()

  mutating func append(_ chunk: Data) throws -> [Data] {
    guard buffer.count + chunk.count <= OlloCodexIPCFraming.maxFrameBytes * 2 else {
      buffer.removeAll()
      throw NSError(domain: "OlloCodexIPC", code: 1, userInfo: [NSLocalizedDescriptionKey: "帧缓冲超限"])
    }
    buffer.append(chunk)
    var frames: [Data] = []
    while buffer.count >= 4 {
      let b0 = UInt32(buffer[buffer.startIndex])
      let b1 = UInt32(buffer[buffer.startIndex + 1]) << 8
      let b2 = UInt32(buffer[buffer.startIndex + 2]) << 16
      let b3 = UInt32(buffer[buffer.startIndex + 3]) << 24
      let length = Int(b0 | b1 | b2 | b3)
      guard length > 0, length <= OlloCodexIPCFraming.maxFrameBytes else {
        buffer.removeAll()
        throw NSError(domain: "OlloCodexIPC", code: 2, userInfo: [NSLocalizedDescriptionKey: "帧长度异常"])
      }
      guard buffer.count >= 4 + length else { break }
      let start = buffer.index(buffer.startIndex, offsetBy: 4)
      let end = buffer.index(start, offsetBy: length)
      frames.append(Data(buffer[start..<end]))
      buffer.removeFirst(4 + length)
    }
    return frames
  }
}

// MARK: - Request Projection & Response Builders

enum OlloCodexIPCProtocol {
  static let supportedMethods: Set<String> = [
    "item/permissions/requestApproval",
    "item/commandExecution/requestApproval",
    "item/fileChange/requestApproval",
    "item/tool/requestUserInput",
  ]

  static func parseSnapshotRequests(
    conversationState: [String: Any],
    conversationID: String,
    ownerClientID: String
  ) -> [OlloCodexIPCPendingRequest] {
    guard let rawRequests = conversationState["requests"] as? [[String: Any]] else {
      return []
    }
    var result: [OlloCodexIPCPendingRequest] = []
    for raw in rawRequests {
      if (raw["completed"] as? Bool) == true { continue }
      guard let method = raw["method"] as? String,
        supportedMethods.contains(method),
        let reqID = OlloCodexIPCRequestID(jsonValue: raw["id"]),
        let params = raw["params"] as? [String: Any]
      else { continue }

      if let threadId = params["threadId"] as? String,
        threadId.lowercased() != conversationID.lowercased()
      {
        continue
      }

      switch method {
      case "item/permissions/requestApproval":
        let permsObj = params["permissions"] as? [String: Any]
        let rawPermsData = permsObj.flatMap {
          try? JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys])
        }
        let targetText = formatPermissionsTarget(params: params)
        result.append(
          OlloCodexIPCPendingRequest(
            conversationID: conversationID,
            ownerClientID: ownerClientID,
            requestID: reqID,
            method: method,
            scopeLabel: "允许一次",
            targetText: targetText,
            rawPermissionsJSON: rawPermsData,
            questionID: nil,
            questionTitle: nil,
            questionOptions: []
          )
        )

      case "item/commandExecution/requestApproval":
        let command = (params["command"] as? String) ?? ""
        let reason = (params["reason"] as? String) ?? ""
        let cwd = (params["cwd"] as? String) ?? ""
        let target = [reason, command, cwd].filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
          .joined(separator: "\n")
        result.append(
          OlloCodexIPCPendingRequest(
            conversationID: conversationID,
            ownerClientID: ownerClientID,
            requestID: reqID,
            method: method,
            scopeLabel: "允许执行",
            targetText: target.isEmpty ? "请求执行命令" : target,
            rawPermissionsJSON: nil,
            questionID: nil,
            questionTitle: nil,
            questionOptions: []
          )
        )

      case "item/fileChange/requestApproval":
        let reason = (params["reason"] as? String) ?? ""
        let grantRoot = (params["grantRoot"] as? String) ?? ""
        let target = [reason, grantRoot].filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
          .joined(separator: "\n")
        result.append(
          OlloCodexIPCPendingRequest(
            conversationID: conversationID,
            ownerClientID: ownerClientID,
            requestID: reqID,
            method: method,
            scopeLabel: "允许修改",
            targetText: target.isEmpty ? "请求修改工作区文件" : target,
            rawPermissionsJSON: nil,
            questionID: nil,
            questionTitle: nil,
            questionOptions: []
          )
        )

      case "item/tool/requestUserInput":
        guard let questions = params["questions"] as? [[String: Any]],
          let first = questions.first,
          let qID = first["id"] as? String, !qID.isEmpty,
          let qTitle = first["question"] as? String, !qTitle.isEmpty
        else { continue }
        let options = (first["options"] as? [[String: Any]] ?? [])
          .compactMap { $0["label"] as? String }
          .filter { !$0.isEmpty }
        result.append(
          OlloCodexIPCPendingRequest(
            conversationID: conversationID,
            ownerClientID: ownerClientID,
            requestID: reqID,
            method: method,
            scopeLabel: "提交回答",
            targetText: qTitle,
            rawPermissionsJSON: nil,
            questionID: qID,
            questionTitle: qTitle,
            questionOptions: options
          )
        )

      default:
        break
      }
    }
    return result
  }

  static func approvalRPC(
    for request: OlloCodexIPCPendingRequest,
    allow: Bool
  ) -> (method: String, params: [String: Any])? {
    switch request.method {
    case "item/permissions/requestApproval":
      let permissionsValue: Any
      if allow,
        let rawData = request.rawPermissionsJSON,
        let decoded = try? JSONSerialization.jsonObject(with: rawData)
      {
        permissionsValue = decoded
      } else {
        permissionsValue = [String: Any]()
      }
      return (
        method: "thread-follower-permissions-request-approval-response",
        params: [
          "conversationId": request.conversationID,
          "requestId": request.requestID.jsonObject,
          "response": [
            "permissions": permissionsValue,
            "scope": "turn",
          ],
        ]
      )

    case "item/commandExecution/requestApproval":
      return (
        method: "thread-follower-command-approval-decision",
        params: [
          "conversationId": request.conversationID,
          "requestId": request.requestID.jsonObject,
          "decision": allow ? "accept" : "decline",
        ]
      )

    case "item/fileChange/requestApproval":
      return (
        method: "thread-follower-file-approval-decision",
        params: [
          "conversationId": request.conversationID,
          "requestId": request.requestID.jsonObject,
          "decision": allow ? "accept" : "decline",
        ]
      )

    default:
      return nil
    }
  }

  static func questionAnswerRPC(
    for request: OlloCodexIPCPendingRequest,
    answer: String
  ) -> (method: String, params: [String: Any])? {
    guard request.method == "item/tool/requestUserInput",
      let qID = request.questionID, !qID.isEmpty
    else { return nil }
    return (
      method: "thread-follower-submit-user-input",
      params: [
        "conversationId": request.conversationID,
        "requestId": request.requestID.jsonObject,
        "response": [
          "answers": [
            qID: ["answers": [answer]]
          ]
        ],
      ]
    )
  }

  static func patchesAffectPendingState(_ patches: [[String: Any]]) -> Bool {
    for patch in patches {
      guard let path = patch["path"] as? [Any], let first = path.first as? String else {
        return true
      }
      if ["requests", "threadRuntimeStatus", "status"].contains(first) {
        return true
      }
    }
    return false
  }

  private static func formatPermissionsTarget(params: [String: Any]) -> String {
    var lines: [String] = []
    if let perms = params["permissions"] as? [String: Any] {
      let fs = (perms["fileSystem"] as? [String: Any]) ?? (perms["file_system"] as? [String: Any])
      if let writes = fs?["write"] as? [String], !writes.isEmpty {
        lines.append("写入权限: " + writes.joined(separator: ", "))
      }
      if let reads = fs?["read"] as? [String], !reads.isEmpty {
        lines.append("读取权限: " + reads.joined(separator: ", "))
      }
      if let net = perms["network"] {
        if let enabled = net as? Bool, enabled {
          lines.append("网络访问权限")
        } else if let dict = net as? [String: Any], !dict.isEmpty {
          lines.append("网络权限请求")
        }
      }
    }
    if let reason = (params["reason"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
      !reason.isEmpty
    {
      lines.append(reason)
    }
    if lines.isEmpty, let cwd = params["cwd"] as? String, !cwd.isEmpty {
      lines.append(cwd)
    }
    return lines.isEmpty ? "请求额外系统/文件权限" : lines.joined(separator: "\n")
  }
}

// MARK: - Live Follower Client for `~/.codex/ipc/ipc.sock`

final class OlloCodexIPCClient {
  private let queue = DispatchQueue(label: "app.ollo.codex.ipc", qos: .utility)
  private let socketURL: URL
  private let onRequestsChanged: (String, [OlloCodexIPCPendingRequest]) -> Void
  private let onDiagnosticsChanged: (OlloCodexIPCDiagnostics) -> Void

  private var isRunning = false
  private var isConnected = false
  private var socketFD: Int32 = -1
  private var readSource: DispatchSourceRead?
  private var reconnectWorkItem: DispatchWorkItem?
  private var clientID: String = ""
  private var frameBuffer = OlloCodexIPCFrameBuffer()

  private var followedIDs: Set<String> = []
  private var ownersByConversation: [String: String] = [:]
  private var requestsByConversation: [String: [OlloCodexIPCPendingRequest]] = [:]
  private var pendingRPCs: [String: (Result<[String: Any], Error>) -> Void] = [:]
  private var inFlightDiscoveries: Set<String> = []
  private var lastDiscoveryAttemptAt: [String: Date] = [:]
  private var pendingPatchRefreshItems: [String: DispatchWorkItem] = [:]
  private var lastError: String?
  private var missingSocketBackoffSeconds: Double = 2.0
  private var lastPublishedDiagSignature: (Bool, Bool, Int, Int, String?)?

  init(
    codexRoot: URL = OlloCodexHistoryReader.defaultCodexRoot(),
    socketURL: URL? = nil,
    onRequestsChanged: @escaping (String, [OlloCodexIPCPendingRequest]) -> Void,
    onDiagnosticsChanged: @escaping (OlloCodexIPCDiagnostics) -> Void
  ) {
    self.socketURL = socketURL ?? codexRoot.appendingPathComponent("ipc/ipc.sock")
    self.onRequestsChanged = onRequestsChanged
    self.onDiagnosticsChanged = onDiagnosticsChanged
  }

  deinit {
    stop()
  }

  func start() {
    queue.async { [weak self] in
      guard let self, !self.isRunning else { return }
      self.isRunning = true
      self.connectIfNeeded()
    }
  }

  func stop() {
    queue.async { [weak self] in
      guard let self else { return }
      self.isRunning = false
      self.reconnectWorkItem?.cancel()
      self.reconnectWorkItem = nil
      self.teardownConnection(clearFollows: true)
    }
  }

  func syncFollowedConversations(_ conversationIDs: Set<String>) {
    let normalized = Set(conversationIDs.map { $0.lowercased() }.filter { !$0.isEmpty })
    queue.async { [weak self] in
      guard let self else { return }
      let added = normalized.subtracting(self.followedIDs)
      let removed = self.followedIDs.subtracting(normalized)
      self.followedIDs = normalized

      for id in removed {
        self.pendingPatchRefreshItems.removeValue(forKey: id)?.cancel()
        self.lastDiscoveryAttemptAt.removeValue(forKey: id)
        if let owner = self.ownersByConversation.removeValue(forKey: id), self.isConnected {
          self.sendFollowBroadcast(conversationID: id, ownerClientID: owner, following: false)
        }
        if self.requestsByConversation.removeValue(forKey: id) != nil {
          self.onRequestsChanged(id, [])
        }
      }

      if self.isConnected {
        let now = Date()
        for id in added {
          self.discoverAndFollow(conversationID: id)
        }
        // Retry owner discovery for followed sessions whose desktop owner wasn't ready yet.
        for id in normalized where !added.contains(id) && self.ownersByConversation[id] == nil {
          if let last = self.lastDiscoveryAttemptAt[id], now.timeIntervalSince(last) < 2.5 {
            continue
          }
          self.discoverAndFollow(conversationID: id)
        }
        self.publishDiagnostics()
      } else if self.isRunning, !normalized.isEmpty {
        self.missingSocketBackoffSeconds = 2.0
        self.connectIfNeeded()
      }
    }
  }

  func refreshAllSnapshots() {
    queue.async { [weak self] in
      guard let self else { return }
      guard self.isConnected else {
        if self.isRunning {
          self.missingSocketBackoffSeconds = 2.0
          self.connectIfNeeded()
        }
        return
      }
      for id in self.followedIDs {
        if let owner = self.ownersByConversation[id] {
          self.sendFollowBroadcast(conversationID: id, ownerClientID: owner, following: true)
        } else {
          self.discoverAndFollow(conversationID: id)
        }
      }
    }
  }

  func submitApproval(
    request: OlloCodexIPCPendingRequest,
    allow: Bool,
    completion: @escaping (Bool) -> Void
  ) {
    guard let rpc = OlloCodexIPCProtocol.approvalRPC(for: request, allow: allow) else {
      completion(false)
      return
    }
    queue.async { [weak self] in
      guard let self, self.isConnected else {
        completion(false)
        return
      }
      self.sendRequest(
        method: rpc.method,
        version: 1,
        targetClientID: request.ownerClientID,
        params: rpc.params
      ) { [weak self] result in
        switch result {
        case let .success(envelope):
          let res = envelope["result"] as? [String: Any]
          let ok = (res?["ok"] as? Bool) == true
          if ok, let self {
            self.sendFollowBroadcast(
              conversationID: request.conversationID,
              ownerClientID: request.ownerClientID,
              following: true
            )
          }
          completion(ok)
        case .failure:
          completion(false)
        }
      }
    }
  }

  func submitQuestionAnswer(
    request: OlloCodexIPCPendingRequest,
    answer: String,
    completion: @escaping (Bool) -> Void
  ) {
    guard let rpc = OlloCodexIPCProtocol.questionAnswerRPC(for: request, answer: answer) else {
      completion(false)
      return
    }
    queue.async { [weak self] in
      guard let self, self.isConnected else {
        completion(false)
        return
      }
      self.sendRequest(
        method: rpc.method,
        version: 1,
        targetClientID: request.ownerClientID,
        params: rpc.params
      ) { [weak self] result in
        switch result {
        case let .success(envelope):
          let res = envelope["result"] as? [String: Any]
          let ok = (res?["ok"] as? Bool) == true
          if ok, let self {
            self.sendFollowBroadcast(
              conversationID: request.conversationID,
              ownerClientID: request.ownerClientID,
              following: true
            )
          }
          completion(ok)
        case .failure:
          completion(false)
        }
      }
    }
  }

  // MARK: - Socket Transport (queue-isolated)

  private func connectIfNeeded() {
    guard isRunning, socketFD < 0 else { return }
    let path = socketURL.path
    guard FileManager.default.fileExists(atPath: path) else {
      lastError = nil
      publishDiagnostics()
      let delay = missingSocketBackoffSeconds
      missingSocketBackoffSeconds = min(30.0, missingSocketBackoffSeconds * 2.0)
      scheduleReconnect(delaySeconds: delay)
      return
    }
    missingSocketBackoffSeconds = 2.0

    var addr = sockaddr_un()
    let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path)
    guard path.utf8.count < maxPathLen else {
      lastError = "IPC 路径过长"
      publishDiagnostics()
      return
    }

    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else {
      lastError = "创建 socket 失败"
      publishDiagnostics()
      scheduleReconnect(delaySeconds: 2.0)
      return
    }

    var noSigPipe: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

    addr.sun_family = sa_family_t(AF_UNIX)
    _ = path.withCString { cstr in
      withUnsafeMutablePointer(to: &addr.sun_path.0) { dst in
        strncpy(dst, cstr, maxPathLen - 1)
      }
    }

    let connected = withUnsafePointer(to: &addr) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
        connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard connected == 0 else {
      close(fd)
      lastError = "连接 Codex IPC 失败"
      publishDiagnostics()
      scheduleReconnect(delaySeconds: 15.0)
      return
    }

    var peerUID: uid_t = 0
    var peerGID: gid_t = 0
    guard getpeereid(fd, &peerUID, &peerGID) == 0, peerUID == getuid() else {
      close(fd)
      lastError = "IPC 归属校验失败"
      publishDiagnostics()
      return
    }

    let flags = fcntl(fd, F_GETFL, 0)
    if flags >= 0 {
      _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
    }

    socketFD = fd
    frameBuffer = OlloCodexIPCFrameBuffer()
    lastError = nil

    let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
    source.setEventHandler { [weak self] in
      self?.readAvailableBytes()
    }
    source.setCancelHandler {
      close(fd)
    }
    readSource = source
    source.resume()

    sendRequest(
      method: "initialize",
      version: 0,
      targetClientID: nil,
      params: ["clientType": "ollo"]
    ) { [weak self] result in
      guard let self else { return }
      switch result {
      case let .success(envelope):
        if let res = envelope["result"] as? [String: Any],
          let assignedID = res["clientId"] as? String,
          !assignedID.isEmpty
        {
          self.clientID = assignedID
          self.isConnected = true
          self.lastError = nil
          self.publishDiagnostics()
          for id in self.followedIDs {
            self.discoverAndFollow(conversationID: id)
          }
        } else {
          self.lastError = "握手返回无效"
          self.teardownConnection(clearFollows: false)
          self.scheduleReconnect(delaySeconds: 2.0)
        }
      case let .failure(error):
        self.lastError = error.localizedDescription
        self.teardownConnection(clearFollows: false)
        self.scheduleReconnect(delaySeconds: 2.0)
      }
    }
  }

  private func readAvailableBytes() {
    guard socketFD >= 0 else { return }
    var buf = [UInt8](repeating: 0, count: 65_536)
    while socketFD >= 0 {
      let n = read(socketFD, &buf, buf.count)
      if n > 0 {
        let chunk = Data(buf[0..<n])
        do {
          let frames = try frameBuffer.append(chunk)
          for frame in frames {
            handleInboundFrame(frame)
          }
        } catch {
          lastError = error.localizedDescription
          teardownConnection(clearFollows: false)
          scheduleReconnect(delaySeconds: 2.0)
          return
        }
      } else if n == 0 {
        lastError = nil
        teardownConnection(clearFollows: false)
        scheduleReconnect(delaySeconds: 1.5)
        return
      } else {
        if errno == EAGAIN || errno == EWOULDBLOCK { break }
        lastError = "读取中断"
        teardownConnection(clearFollows: false)
        scheduleReconnect(delaySeconds: 1.5)
        return
      }
    }
  }

  private func handleInboundFrame(_ data: Data) {
    guard let msg = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
      let type = msg["type"] as? String
    else { return }

    switch type {
    case "response":
      guard let reqID = msg["requestId"] as? String,
        let callback = pendingRPCs.removeValue(forKey: reqID)
      else { return }
      if (msg["resultType"] as? String) == "success" {
        callback(.success(msg))
      } else {
        let err = (msg["error"] as? String) ?? "RPC rejected"
        callback(.failure(NSError(domain: "OlloCodexIPC", code: 3, userInfo: [NSLocalizedDescriptionKey: err])))
      }

    case "client-discovery-request":
      if let reqID = msg["requestId"] as? String {
        writeJSON([
          "type": "client-discovery-response",
          "requestId": reqID,
          "response": ["canHandle": false],
        ])
      }

    case "request":
      if let reqID = msg["requestId"] as? String {
        writeJSON([
          "type": "response",
          "requestId": reqID,
          "resultType": "error",
          "error": "no-handler-for-request",
        ])
      }

    case "broadcast":
      if let targets = msg["targetClientIds"] as? [String], !targets.contains(clientID) {
        return
      }
      handleBroadcast(msg)

    default:
      break
    }
  }

  private func handleBroadcast(_ msg: [String: Any]) {
    guard isConnected, let method = msg["method"] as? String else { return }
    if method == "ipc-connection-reset" {
      teardownConnection(clearFollows: false)
      scheduleReconnect(delaySeconds: 1.0)
      return
    }
    if method == "client-status-changed",
      let params = msg["params"] as? [String: Any],
      (params["status"] as? String) == "disconnected",
      let peer = params["clientId"] as? String,
      ownersByConversation.values.contains(peer)
    {
      teardownConnection(clearFollows: false)
      scheduleReconnect(delaySeconds: 1.0)
      return
    }
    guard let params = msg["params"] as? [String: Any],
      let rawConvID = params["conversationId"] as? String
    else { return }
    let convID = rawConvID.lowercased()
    guard followedIDs.contains(convID) else { return }

    if method == "thread-stream-following-status-requested" {
      discoverAndFollow(conversationID: convID)
      return
    }

    guard method == "thread-stream-state-changed",
      let source = msg["sourceClientId"] as? String,
      let change = params["change"] as? [String: Any],
      let changeType = change["type"] as? String
    else { return }

    ownersByConversation[convID] = source

    if changeType == "snapshot",
      let state = change["conversationState"] as? [String: Any]
    {
      pendingPatchRefreshItems.removeValue(forKey: convID)?.cancel()
      let parsed = OlloCodexIPCProtocol.parseSnapshotRequests(
        conversationState: state,
        conversationID: convID,
        ownerClientID: source
      )
      requestsByConversation[convID] = parsed
      publishDiagnostics()
      onRequestsChanged(convID, parsed)
    } else if changeType == "patches",
      let patches = change["patches"] as? [[String: Any]],
      OlloCodexIPCProtocol.patchesAffectPendingState(patches)
    {
      schedulePatchSnapshotRefresh(conversationID: convID, ownerClientID: source)
    }
  }

  private func schedulePatchSnapshotRefresh(conversationID: String, ownerClientID: String) {
    guard pendingPatchRefreshItems[conversationID] == nil else { return }
    let item = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.pendingPatchRefreshItems.removeValue(forKey: conversationID)
      guard self.isConnected, self.followedIDs.contains(conversationID) else { return }
      let owner = self.ownersByConversation[conversationID] ?? ownerClientID
      self.sendFollowBroadcast(conversationID: conversationID, ownerClientID: owner, following: true)
    }
    pendingPatchRefreshItems[conversationID] = item
    queue.asyncAfter(deadline: .now() + 0.25, execute: item)
  }

  private func discoverAndFollow(conversationID: String) {
    guard isConnected, !inFlightDiscoveries.contains(conversationID) else { return }
    inFlightDiscoveries.insert(conversationID)
    lastDiscoveryAttemptAt[conversationID] = Date()
    sendRequest(
      method: "thread-owner-discovery",
      version: 1,
      targetClientID: nil,
      params: ["conversationId": conversationID, "hostId": "local"]
    ) { [weak self] result in
      guard let self else { return }
      self.inFlightDiscoveries.remove(conversationID)
      guard self.isConnected, self.followedIDs.contains(conversationID) else { return }
      if case let .success(envelope) = result,
        let ownerID = envelope["handledByClientId"] as? String,
        !ownerID.isEmpty
      {
        self.ownersByConversation[conversationID] = ownerID
        self.sendFollowBroadcast(conversationID: conversationID, ownerClientID: ownerID, following: true)
        self.publishDiagnostics()
      }
    }
  }

  private func sendFollowBroadcast(conversationID: String, ownerClientID: String, following: Bool) {
    writeJSON([
      "type": "broadcast",
      "method": "thread-stream-following-changed",
      "sourceClientId": clientID,
      "version": 1,
      "targetClientIds": [ownerClientID],
      "params": [
        "conversationId": conversationID,
        "hostId": "local",
        "following": following,
      ],
    ])
  }

  private func sendRequest(
    method: String,
    version: Int,
    targetClientID: String?,
    params: [String: Any],
    completion: @escaping (Result<[String: Any], Error>) -> Void
  ) {
    let reqID = UUID().uuidString
    var payload: [String: Any] = [
      "type": "request",
      "requestId": reqID,
      "sourceClientId": clientID,
      "version": version,
      "method": method,
      "params": params,
    ]
    if let targetClientID {
      payload["targetClientId"] = targetClientID
    }
    pendingRPCs[reqID] = completion
    queue.asyncAfter(deadline: .now() + 5.0) { [weak self] in
      guard let callback = self?.pendingRPCs.removeValue(forKey: reqID) else { return }
      callback(.failure(NSError(domain: "OlloCodexIPC", code: 4, userInfo: [NSLocalizedDescriptionKey: "IPC 请求超时"])))
    }
    writeJSON(payload)
  }

  private func writeJSON(_ object: [String: Any]) {
    guard socketFD >= 0,
      let json = try? JSONSerialization.data(withJSONObject: object),
      let framed = OlloCodexIPCFraming.encode(json)
    else { return }
    let fd = socketFD
    _ = framed.withUnsafeBytes { raw -> Bool in
      guard let base = raw.baseAddress else { return false }
      var total = 0
      while total < raw.count {
        let n = write(fd, base.advanced(by: total), raw.count - total)
        if n > 0 {
          total += n
        } else if errno == EAGAIN || errno == EWOULDBLOCK {
          usleep(1000)
        } else {
          return false
        }
      }
      return true
    }
  }

  private func teardownConnection(clearFollows: Bool) {
    isConnected = false
    clientID = ""
    ownersByConversation.removeAll()
    inFlightDiscoveries.removeAll()
    lastDiscoveryAttemptAt.removeAll()
    for item in pendingPatchRefreshItems.values { item.cancel() }
    pendingPatchRefreshItems.removeAll()
    frameBuffer = OlloCodexIPCFrameBuffer()

    let callbacks = pendingRPCs.values
    pendingRPCs.removeAll()
    let err = NSError(domain: "OlloCodexIPC", code: 5, userInfo: [NSLocalizedDescriptionKey: "IPC 连接断开"])
    for cb in callbacks { cb(.failure(err)) }

    if let source = readSource {
      readSource = nil
      socketFD = -1
      source.cancel()
    } else if socketFD >= 0 {
      close(socketFD)
      socketFD = -1
    }

    let previousConversations = Array(requestsByConversation.keys)
    requestsByConversation.removeAll()
    for convID in previousConversations {
      onRequestsChanged(convID, [])
    }

    if clearFollows {
      followedIDs.removeAll()
    }
    publishDiagnostics()
  }

  private func scheduleReconnect(delaySeconds: Double) {
    guard isRunning else { return }
    reconnectWorkItem?.cancel()
    let item = DispatchWorkItem { [weak self] in
      self?.connectIfNeeded()
    }
    reconnectWorkItem = item
    queue.asyncAfter(deadline: .now() + delaySeconds, execute: item)
  }

  private func publishDiagnostics() {
    let pendingCount = requestsByConversation.values.reduce(0) { $0 + $1.count }
    let exists = FileManager.default.fileExists(atPath: socketURL.path)
    let sig = (exists, isConnected, followedIDs.count, pendingCount, lastError)
    if let last = lastPublishedDiagSignature, last == sig {
      return
    }
    lastPublishedDiagSignature = sig
    let diag = OlloCodexIPCDiagnostics(
      updatedAt: Date(),
      socketExists: exists,
      isConnected: isConnected,
      followedCount: followedIDs.count,
      pendingRequestCount: pendingCount,
      lastError: lastError
    )
    onDiagnosticsChanged(diag)
  }
}
