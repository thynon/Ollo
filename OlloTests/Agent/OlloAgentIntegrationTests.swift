import Foundation
import XCTest

@testable import Ollo

final class OlloAgentIntegrationTests: XCTestCase {
  func testTextCleanerAndSessionDisplayFormatting() {
    let raw = """
      <USER_REQUEST>
      持续空运行 10 分钟什么都不做
      </USER_REQUEST>
      <ADDITIONAL_METADATA>
      The current local time is: 2026-12-14T18:58:25+08:00.
      </ADDITIONAL_METADATA>
      """
    XCTAssertEqual(OlloAgentTextCleaner.cleanUserPrompt(raw), "持续空运行 10 分钟什么都不做")
    XCTAssertEqual(OlloAgentTextCleaner.workspaceName(from: "/Users/example/Documents/demo-app"), "demo-app")
    XCTAssertEqual(
      OlloAgentTextCleaner.compactToolLabel(name: "run_command", args: ["CommandLine": "sleep 600"]),
      "sleep 600"
    )
    XCTAssertEqual(
      OlloAgentTextCleaner.compactToolLabel(name: "edit_file", args: ["Path": "/tmp/Demo.swift"]),
      "edit_file Demo.swift"
    )

    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let session = OlloAgentSession(
      id: UUID().uuidString.lowercased(),
      provider: .antigravity,
      workspaceName: "demo-app",
      title: "持续空运行 10 分钟什么都不做",
      lastUserPrompt: "持续空运行 10 分钟什么都不做",
      modelName: "gemini-4",
      phase: .runningTool(name: "run_command", detail: "sleep"),
      startedAt: now.addingTimeInterval(-30),
      updatedAt: now.addingTimeInterval(-20)
    )
    XCTAssertEqual(session.displayTitle, "demo-app · 持续空运行 10 分钟什么都不做")
    XCTAssertEqual(session.promptLineText, "你: 持续空运行 10 分钟什么都不做")
    XCTAssertEqual(session.activeToolCodeLabel, "sleep")
    XCTAssertEqual(session.relativeTimeLabel(now: now), "<1m")
  }

  func testHooksInstallerPreservesExistingEntriesAndUninstallsCleanly() throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("ollo-hooks-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let hooksURL = tempDir.appendingPathComponent("hooks.json")
    let supportDir = tempDir.appendingPathComponent("support", isDirectory: true)
    let existing = """
      {
        "ledge-antigravity": {
          "enabled": true,
          "Stop": [{ "type": "command", "command": "echo keep" }]
        }
      }
      """
    try existing.write(to: hooksURL, atomically: true, encoding: .utf8)

    let installer = OlloAntigravityHooksInstaller(
      hooksFileURL: hooksURL,
      supportDirectoryURL: supportDir,
      socketPath: tempDir.appendingPathComponent("ag.sock").path,
      executablePath: "/Applications/Ollo.app/Contents/MacOS/Ollo"
    )

    _ = try installer.writeRoute(token: "tok-123")
    try installer.install()
    XCTAssertTrue(installer.isInstalled())
    XCTAssertTrue(FileManager.default.fileExists(atPath: installer.backupFileURL.path))

    let installedObj = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(contentsOf: hooksURL)) as? [String: Any]
    )
    XCTAssertNotNil(installedObj["ledge-antigravity"])
    let olloGroup = try XCTUnwrap(installedObj[OlloAntigravityHooksInstaller.hookGroupKey] as? [String: Any])
    XCTAssertEqual(olloGroup["enabled"] as? Bool, true)
    let preToolUse = try XCTUnwrap(olloGroup["PreToolUse"] as? [[String: Any]])
    XCTAssertEqual(preToolUse.first?["matcher"] as? String, "*")

    try installer.uninstall()
    XCTAssertFalse(installer.isInstalled())
    let remainingObj = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(contentsOf: hooksURL)) as? [String: Any]
    )
    XCTAssertNotNil(remainingObj["ledge-antigravity"])
    XCTAssertNil(remainingObj[OlloAntigravityHooksInstaller.hookGroupKey])
  }

  func testUnixSocketServerValidatesTokenAndReceivesHookMessage() throws {
    let socketPath = "/tmp/ollo-test-\(UUID().uuidString.prefix(8)).sock"
    defer { unlink(socketPath) }

    let expectation = expectation(description: "Valid hook message delivered")
    var received: [OlloAgentHookMessage] = []
    let server = OlloAgentSocketServer(socketPath: socketPath, token: "secret-token") { msg in
      received.append(msg)
      expectation.fulfill()
    }
    try server.start()
    defer { server.stop() }

    let badMessage = OlloAgentHookMessage(
      token: "wrong-token",
      provider: "antigravity",
      event: "PreToolUse",
      conversationId: UUID().uuidString,
      workspacePath: "/tmp/demo",
      transcriptPath: nil,
      modelName: "gemini",
      lastUserInput: "hi",
      toolName: "run_command",
      toolSummary: "sleep",
      toolError: nil,
      stepIdx: 1,
      invocationNum: 0,
      terminationReason: nil,
      fullyIdle: nil,
      error: nil,
      timestamp: Date().timeIntervalSince1970
    )
    var badFrame = try JSONEncoder().encode(badMessage)
    badFrame.append(0x0A)
    XCTAssertFalse(OlloAgentHookCLI.sendFrame(badFrame, toSocketAt: socketPath, timeoutMs: 250))

    let goodMessage = OlloAgentHookMessage(
      token: "secret-token",
      provider: "antigravity",
      event: "PreToolUse",
      conversationId: "00000000-0000-4000-8000-000000000001",
      workspacePath: "/Users/example/Documents/Ollo",
      transcriptPath: nil,
      modelName: "gemini-4",
      lastUserInput: "检查进度",
      toolName: "run_command",
      toolSummary: "sleep 600",
      toolError: nil,
      stepIdx: 5,
      invocationNum: 0,
      terminationReason: nil,
      fullyIdle: nil,
      error: nil,
      timestamp: Date().timeIntervalSince1970
    )
    var goodFrame = try JSONEncoder().encode(goodMessage)
    goodFrame.append(0x0A)
    XCTAssertTrue(OlloAgentHookCLI.sendFrame(goodFrame, toSocketAt: socketPath, timeoutMs: 300))

    wait(for: [expectation], timeout: 2.0)
    XCTAssertEqual(received.count, 1)
    XCTAssertEqual(received.first?.toolSummary, "sleep 600")
  }

  func testTranscriptReaderExtractsPromptFocusStepsReplyAndParentLineage() throws {
    let tempFile = FileManager.default.temporaryDirectory
      .appendingPathComponent("ollo-transcript-\(UUID().uuidString).jsonl")
    defer { try? FileManager.default.removeItem(at: tempFile) }

    let parentUUID = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
    let jsonl = """
      {"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"2026-12-14T10:34:59Z","content":"[Message] timestamp=2026-12-14T10:34:59Z sender=\(parentUUID) content=subtask"}
      {"step_index":1,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-14T10:35:00Z","content":"<USER_REQUEST>\\n帮我跑一下测试\\n</USER_REQUEST>"}
      {"step_index":2,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-14T10:35:02Z","model":"gemini-4-neon","content":"测试已经全部通过！","tool_calls":[{"name":"update_focus","args":{"focus":"运行单元测试"}},{"name":"update_steps","args":{"steps":[{"title":"编译","status":"done"},{"title":"测试","status":"in_progress"},{"title":"汇报","status":"pending"}]}}]}
      """
    try jsonl.write(to: tempFile, atomically: true, encoding: .utf8)

    let snapshot = OlloAntigravityHistoryReader.readTranscriptSnapshot(at: tempFile)
    XCTAssertEqual(snapshot.parentFromSystemMessage, parentUUID)
    XCTAssertEqual(snapshot.latestUserPrompt, "帮我跑一下测试")
    XCTAssertEqual(snapshot.latestFocus, "运行单元测试")
    XCTAssertEqual(snapshot.latestModelName, "gemini-4-neon")
    XCTAssertEqual(snapshot.latestReply, "测试已经全部通过！")
    XCTAssertEqual(snapshot.planProgress?.completed, 1)
    XCTAssertEqual(snapshot.planProgress?.inProgress, 1)
    XCTAssertEqual(snapshot.planProgress?.pending, 1)
  }

  func testDesktopBridgeParsesApprovalQuestionAndConversationURL() throws {
    let convID = try XCTUnwrap(UUID(uuidString: "00000000-0000-4000-8000-000000000001"))

    XCTAssertTrue(
      OlloAntigravityDesktopBridge.matchesConversationURL(
        URL(string: "https://127.0.0.1:51234/c/00000000-0000-4000-8000-000000000001"),
        conversationID: convID
      )
    )
    XCTAssertFalse(
      OlloAntigravityDesktopBridge.matchesConversationURL(
        URL(string: "https://example.com:51234/c/00000000-0000-4000-8000-000000000001"),
        conversationID: convID
      )
    )

    // 1. Inline Runtime Permission Card
    let inlineControls: [OlloAXControlSnapshot] = [
      .init(index: 0, role: "AXStaticText", label: "Runtime permission", value: "Runtime permission", isEnabled: true, isSelected: false, domIdentifier: nil),
      .init(index: 1, role: "AXStaticText", label: "Allow running command?", value: "Allow running command?", isEnabled: true, isSelected: false, domIdentifier: nil),
      .init(index: 2, role: "AXTextArea", label: "Edit permission target", value: "rm -rf build", isEnabled: true, isSelected: false, domIdentifier: nil),
      .init(index: 3, role: "AXRadioGroup", label: "Permission approval scope", value: nil, isEnabled: true, isSelected: false, domIdentifier: nil),
      .init(index: 4, role: "AXRadioButton", label: "Allow once", value: nil, isEnabled: true, isSelected: true, domIdentifier: nil),
      .init(index: 5, role: "AXButton", label: "Deny", value: nil, isEnabled: true, isSelected: false, domIdentifier: nil),
      .init(index: 6, role: "AXButton", label: "Allow once", value: nil, isEnabled: true, isSelected: false, domIdentifier: nil),
    ]
    let inlineCard = try XCTUnwrap(
      OlloAntigravityDesktopBridge.parseInlinePermission(controls: inlineControls, conversationID: convID)
    )
    if case let .approval(scope, targetText, allowIdx, denyIdx) = inlineCard.kind {
      XCTAssertEqual(scope, .once)
      XCTAssertTrue(targetText.contains("rm -rf build"))
      XCTAssertEqual(allowIdx, 6)
      XCTAssertEqual(denyIdx, 5)
    } else {
      XCTFail("Expected inline approval card")
    }

    // 2. Single-choice + write-in Question Card
    let questionControls: [OlloAXControlSnapshot] = [
      .init(index: 0, role: "AXButton", label: "Collapse questionnaire", value: nil, isEnabled: true, isSelected: false, domIdentifier: nil),
      .init(index: 1, role: "AXStaticText", label: "选择部署方式", value: "选择部署方式", isEnabled: true, isSelected: false, domIdentifier: nil),
      .init(index: 2, role: "AXRadioGroup", label: "", value: nil, isEnabled: true, isSelected: false, domIdentifier: nil),
      .init(index: 3, role: "AXRadioButton", label: "本地运行", value: nil, isEnabled: true, isSelected: false, domIdentifier: "ask-opt-0-0"),
      .init(index: 4, role: "AXRadioButton", label: "云端发布", value: nil, isEnabled: true, isSelected: false, domIdentifier: "ask-opt-0-1"),
      .init(index: 5, role: "AXRadioButton", label: "Other", value: nil, isEnabled: true, isSelected: false, domIdentifier: "ask-opt-0-__write_in__"),
      .init(index: 6, role: "AXTextArea", label: "Other", value: "", isEnabled: true, isSelected: false, domIdentifier: nil),
      .init(index: 7, role: "AXButton", label: "Submit", value: nil, isEnabled: true, isSelected: false, domIdentifier: nil),
    ]
    let questionCard = try XCTUnwrap(
      OlloAntigravityDesktopBridge.parseSingleChoiceQuestion(controls: questionControls, conversationID: convID)
    )
    if case let .question(title, options, writeInIdx, fieldIdx, submitIdx) = questionCard.kind {
      XCTAssertEqual(title, "选择部署方式")
      XCTAssertEqual(options.map(\.label), ["本地运行", "云端发布"])
      XCTAssertEqual(writeInIdx, 5)
      XCTAssertEqual(fieldIdx, 6)
      XCTAssertEqual(submitIdx, 7)
    } else {
      XCTFail("Expected question card")
    }
  }

  @MainActor
  func testAgentStoreTracksSessionLifecycleAndArchive() {
    let suite = "app.ollo.tests.agent.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    var fakeNow = Date(timeIntervalSince1970: 1_700_000_020)
    let store = OlloAgentStore(
      userDefaults: defaults,
      enableLiveSideEffects: false,
      nowProvider: { fakeNow }
    )
    store.isAntigravityEnabled = true

    let sessionID = "00000000-0000-4000-8000-000000000001"

    // 1. SessionStart only caches metadata and does NOT open a visible card yet.
    store.handleHookEvent(
      makeHook(
        event: "SessionStart",
        sessionID: sessionID,
        workspacePath: "/Users/example/Documents/demo-app",
        modelName: "gemini-4",
        timestamp: 1_700_000_000
      )
    )
    XCTAssertTrue(store.visibleSessions.isEmpty)

    // 2. First PreInvocation opens the card, inheriting cached workspace/model.
    store.handleHookEvent(
      makeHook(
        event: "PreInvocation",
        sessionID: sessionID,
        lastUserInput: "持续空运行 10 分钟什么都不做",
        stepIdx: 0,
        invocationNum: 0,
        timestamp: 1_700_000_002
      )
    )
    XCTAssertEqual(store.visibleSessions.count, 1)
    let firstTurnID = store.visibleSessions.first?.turnID
    XCTAssertEqual(store.visibleSessions.first?.phase, .thinking)
    XCTAssertEqual(store.visibleSessions.first?.displayTitle, "demo-app · 持续空运行 10 分钟什么都不做")

    // 3. Repeated PreInvocation in the same active turn keeps the same turnID & startedAt.
    store.handleHookEvent(
      makeHook(
        event: "PreInvocation",
        sessionID: sessionID,
        stepIdx: 1,
        invocationNum: 1,
        timestamp: 1_700_000_004
      )
    )
    XCTAssertEqual(store.visibleSessions.first?.turnID, firstTurnID)

    // 4. Parallel PreToolUse: completing one tool keeps the other active until all finish.
    store.handleHookEvent(
      makeHook(
        event: "PreToolUse",
        sessionID: sessionID,
        toolCallId: "call-1",
        toolName: "run_command",
        toolSummary: "sleep",
        stepIdx: 2,
        timestamp: 1_700_000_005
      )
    )
    store.handleHookEvent(
      makeHook(
        event: "PreToolUse",
        sessionID: sessionID,
        toolCallId: "call-2",
        toolName: "read_file",
        toolSummary: "read_file README.md",
        stepIdx: 3,
        timestamp: 1_700_000_006
      )
    )
    XCTAssertEqual(store.visibleSessions.first?.activeToolCodeLabel, "read_file README.md")

    store.handleHookEvent(
      makeHook(
        event: "PostToolUse",
        sessionID: sessionID,
        toolCallId: "call-2",
        toolName: "read_file",
        stepIdx: 3,
        timestamp: 1_700_000_007
      )
    )
    XCTAssertEqual(store.visibleSessions.first?.activeToolCodeLabel, "sleep")

    store.handleHookEvent(
      makeHook(
        event: "PostToolUse",
        sessionID: sessionID,
        toolCallId: "call-1",
        toolName: "run_command",
        stepIdx: 2,
        timestamp: 1_700_000_008
      )
    )
    XCTAssertEqual(store.visibleSessions.first?.phase, .thinking)

    // 5. Stop with fullyIdle=false is ignored while background tasks remain.
    store.handleHookEvent(
      makeHook(
        event: "Stop",
        sessionID: sessionID,
        terminationReason: "NO_TOOL_CALL",
        fullyIdle: false,
        timestamp: 1_700_000_009
      )
    )
    XCTAssertEqual(store.visibleSessions.first?.phase, .thinking)

    // 6. Archiving hides the current turn; same-turn Stop does NOT resurrect it.
    store.archiveSession(id: sessionID)
    XCTAssertTrue(store.visibleSessions.isEmpty)

    store.handleHookEvent(
      makeHook(
        event: "Stop",
        sessionID: sessionID,
        terminationReason: "NO_TOOL_CALL",
        fullyIdle: true,
        timestamp: 1_700_000_010
      )
    )
    XCTAssertTrue(store.visibleSessions.isEmpty)
    XCTAssertEqual(store.sessions.first?.phase, .completed)
    XCTAssertEqual(store.sessions.first?.isTurnTerminal, true)

    // 7. Terminal tombstone: late PostToolUse cannot resurrect the ended turn.
    store.handleHookEvent(
      makeHook(
        event: "PostToolUse",
        sessionID: sessionID,
        toolCallId: "late-call",
        toolName: "read_file",
        timestamp: 1_700_000_011
      )
    )
    XCTAssertEqual(store.sessions.first?.phase, .completed)

    // 8. A brand-new turn (PreInvocation after terminal) mints a new turnID and un-archives cleanly.
    store.handleHookEvent(
      makeHook(
        event: "PreInvocation",
        sessionID: sessionID,
        lastUserInput: "开始第二轮任务",
        stepIdx: 10,
        invocationNum: 0,
        timestamp: 1_700_000_015
      )
    )
    XCTAssertEqual(store.visibleSessions.count, 1)
    XCTAssertNotEqual(store.visibleSessions.first?.turnID, firstTurnID)
    XCTAssertEqual(store.visibleSessions.first?.phase, .thinking)

    // 9. Stale (>20s) PostToolUse for an unknown session is ignored.
    fakeNow = Date(timeIntervalSince1970: 1_700_000_100)
    store.handleHookEvent(
      makeHook(
        event: "PostToolUse",
        sessionID: "11111111-2222-3333-4444-555555555555",
        toolName: "run_command",
        timestamp: 1_700_000_050
      )
    )
    XCTAssertEqual(store.visibleSessions.count, 1)
  }

  func testStopPhaseClassificationCoversAllTerminationReasons() {
    XCTAssertEqual(
      OlloAgentSessionPhase.classifyStop(terminationReason: "NO_TOOL_CALL", error: nil),
      .completed
    )
    XCTAssertEqual(
      OlloAgentSessionPhase.classifyStop(terminationReason: "USER_CANCELED", error: nil),
      .interrupted
    )
    XCTAssertEqual(
      OlloAgentSessionPhase.classifyStop(terminationReason: "MAX_INVOCATIONS", error: nil),
      .failed("max_invocations")
    )
    XCTAssertEqual(
      OlloAgentSessionPhase.classifyStop(terminationReason: "MAX_TOKEN_BUDGET_EXCEEDED", error: "quota"),
      .failed("quota")
    )
    XCTAssertEqual(
      OlloAgentSessionPhase.classifyStop(terminationReason: nil, error: "boom"),
      .failed("boom")
    )
  }

  func testDesktopBridgeParsesChineseInlinePermissionAndAutoExpandsOnce() throws {
    let convID = try XCTUnwrap(UUID(uuidString: "00000000-0000-4000-8000-000000000001"))

    let zhControls: [OlloAXControlSnapshot] = [
      .init(index: 0, role: "AXStaticText", label: "运行时权限", value: "运行时权限", isEnabled: true, isSelected: false, domIdentifier: nil),
      .init(index: 1, role: "AXStaticText", label: "是否允许执行命令？", value: "是否允许执行命令？", isEnabled: true, isSelected: false, domIdentifier: nil),
      .init(index: 2, role: "AXTextArea", label: "编辑权限目标", value: "swift test", isEnabled: true, isSelected: false, domIdentifier: nil),
      .init(index: 3, role: "AXRadioGroup", label: "权限审批范围", value: nil, isEnabled: true, isSelected: false, domIdentifier: nil),
      .init(index: 4, role: "AXRadioButton", label: "仅本次允许", value: nil, isEnabled: true, isSelected: true, domIdentifier: nil),
      .init(index: 5, role: "AXButton", label: "拒绝", value: nil, isEnabled: true, isSelected: false, domIdentifier: nil),
      .init(index: 6, role: "AXButton", label: "仅本次允许", value: nil, isEnabled: true, isSelected: false, domIdentifier: nil),
    ]
    let parsed = try XCTUnwrap(
      OlloAntigravityDesktopBridge.parseInlinePermission(controls: zhControls, conversationID: convID)
    )
    if case let .approval(scope, targetText, allowIdx, denyIdx) = parsed.kind {
      XCTAssertEqual(scope, .once)
      XCTAssertTrue(targetText.contains("swift test"))
      XCTAssertEqual(allowIdx, 6)
      XCTAssertEqual(denyIdx, 5)
    } else {
      XCTFail("Expected Chinese inline approval card")
    }

    // Exact zh-CN Antigravity 2.40.0 questionnaire approval card (full-width `No （...）` + `跳过` + `提交 ↵`).
    let zhQuestionnaireControls: [OlloAXControlSnapshot] = [
      .init(index: 0, role: "AXStaticText", label: "Allow no-op approval test?", value: "Allow no-op approval test?", isEnabled: true, isSelected: false, domIdentifier: nil),
      .init(index: 1, role: "AXTextArea", label: "编辑权限目标", value: "true", isEnabled: true, isSelected: false, domIdentifier: nil),
      .init(index: 2, role: "AXRadioGroup", label: "", value: nil, isEnabled: true, isSelected: false, domIdentifier: nil),
      .init(index: 3, role: "AXRadioButton", label: "1 是，仅本次允许", value: nil, isEnabled: true, isSelected: true, domIdentifier: nil),
      .init(index: 4, role: "AXRadioButton", label: "2 Yes, and always allow 'true' in this conversation", value: nil, isEnabled: true, isSelected: false, domIdentifier: nil),
      .init(index: 5, role: "AXRadioButton", label: "3 Yes, and always allow 'true'", value: nil, isEnabled: true, isSelected: false, domIdentifier: nil),
      .init(index: 6, role: "AXRadioButton", label: "4 No （告诉智能体改用什么方式处理）", value: nil, isEnabled: true, isSelected: false, domIdentifier: nil),
      .init(index: 7, role: "AXTextArea", label: "", value: "", isEnabled: true, isSelected: false, domIdentifier: nil),
      .init(index: 8, role: "AXButton", label: "语音输入", value: nil, isEnabled: true, isSelected: false, domIdentifier: nil),
      .init(index: 9, role: "AXButton", label: "跳过", value: nil, isEnabled: true, isSelected: false, domIdentifier: nil),
      .init(index: 10, role: "AXButton", label: "提交 ↵", value: nil, isEnabled: true, isSelected: false, domIdentifier: nil),
    ]
    let parsedQ = try XCTUnwrap(
      OlloAntigravityDesktopBridge.parseQuestionnairePermission(
        controls: zhQuestionnaireControls,
        conversationID: convID
      )
    )
    if case let .approval(scope, targetText, allowIdx, denyIdx) = parsedQ.kind {
      XCTAssertEqual(scope, .once)
      XCTAssertTrue(targetText.contains("Allow no-op approval test?"))
      XCTAssertTrue(targetText.contains("true"))
      XCTAssertEqual(allowIdx, 10)
      XCTAssertEqual(denyIdx, 9)
    } else {
      XCTFail("Expected Chinese questionnaire approval card")
    }
  }

  @MainActor
  func testObservedInteractionAutoAdmitsSessionAutoExpandsOnceAndRespectsManualCollapse() throws {
    let suite = "app.ollo.tests.autoexpand.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = OlloAgentStore(userDefaults: defaults, enableLiveSideEffects: false)
    store.isAntigravityEnabled = true
    store.autoExpandForApproval = true

    var expandedSessionIDs: [String] = []
    store.onNewPendingInteraction = { expandedSessionIDs.append($0) }

    let convUUID = try XCTUnwrap(UUID(uuidString: "00000000-0000-4000-8000-000000000001"))
    let sid = convUUID.uuidString.lowercased()
    let interaction = OlloAgentPendingInteraction(
      id: "approval-1",
      conversationID: convUUID,
      kind: .approval(scopeLabel: "仅本次允许", targetText: "echo hi", canDeny: true)
    )

    // 1. Even with no prior Hook, observing a live card auto-admits the session and triggers auto-expand once.
    store.applyObservedInteractions([sid: interaction])
    XCTAssertEqual(store.visibleSessions.count, 1)
    XCTAssertEqual(store.visibleSessions.first?.phase, .waitingApproval)
    XCTAssertEqual(expandedSessionIDs, [sid])
    XCTAssertTrue(store.shouldKeepExpandedForApproval)

    // 2. Repeated poll of the same interaction does NOT re-trigger auto-expand.
    store.applyObservedInteractions([sid: interaction])
    XCTAssertEqual(expandedSessionIDs, [sid])

    // 3. Manual collapse marks current interaction dismissed so notch stays collapsed.
    store.noteNotchCollapsed()
    XCTAssertFalse(store.shouldKeepExpandedForApproval)
    store.applyObservedInteractions([sid: interaction])
    XCTAssertEqual(expandedSessionIDs, [sid])

    // 4. A brand-new approval card triggers auto-expand again.
    let second = OlloAgentPendingInteraction(
      id: "approval-2",
      conversationID: convUUID,
      kind: .approval(scopeLabel: "仅本次允许", targetText: "ls -la", canDeny: true)
    )
    store.applyObservedInteractions([sid: second])
    XCTAssertEqual(expandedSessionIDs, [sid, sid])
    XCTAssertTrue(store.shouldKeepExpandedForApproval)
  }

  @MainActor
  func testDraggableAppBundleProvidesNativeFileURLDragPayload() {
    let appURL = OlloAntigravityDesktopBridge.currentAppBundleURL
    XCTAssertTrue(appURL.isFileURL)

    let fakeBundle = URL(
      fileURLWithPath: "/Users/example/Library/Developer/Xcode/DerivedData/Ollo-very-long-build-hash/Build/Products/Debug/Ollo.app"
    )
    let view = OlloDraggableAppBundleNSView(bundleURL: fakeBundle)
    XCTAssertEqual(view.intrinsicContentSize.width, NSView.noIntrinsicMetric)
    let dragItem = OlloDraggableAppBundleNSView.makeDraggingItem(for: fakeBundle)
    XCTAssertEqual(dragItem.item as? URL, fakeBundle)
    XCTAssertEqual(dragItem.draggingFrame.size, NSSize(width: 56, height: 56))
  }

  func testAccessibilityGuideDocksDirectlyBelowSystemSettingsAndClampsToScreen() {
    let primaryMaxY: CGFloat = 982
    let visibleFrame = CGRect(x: 0, y: 70, width: 1512, height: 874)
    // System Settings in top-left CoreGraphics coords: x=700..1415, y=100..650 -> AppKit bottom = 982 - 650 = 332.
    let settingsCGFrame = CGRect(x: 700, y: 100, width: 715, height: 550)

    let origin = OlloAccessibilityGuideLayout.panelOrigin(
      systemSettingsCGFrame: settingsCGFrame,
      primaryScreenMaxY: primaryMaxY,
      visibleFrame: visibleFrame
    )

    // Visible card sits 14 pt below System Settings bottom (332 - 14 - 110 = 208).
    XCTAssertEqual(origin.y, 208)
    XCTAssertEqual(origin.x, 1415 - OlloAccessibilityGuideLayout.panelSize.width - 12)

    // Fallback clamps safely inside visibleFrame when System Settings sits at screen bottom.
    let lowSettingsCGFrame = CGRect(x: 100, y: 400, width: 700, height: 560)
    let clampedOrigin = OlloAccessibilityGuideLayout.panelOrigin(
      systemSettingsCGFrame: lowSettingsCGFrame,
      primaryScreenMaxY: primaryMaxY,
      visibleFrame: visibleFrame
    )
    XCTAssertGreaterThanOrEqual(clampedOrigin.y, visibleFrame.minY + 12)
    XCTAssertGreaterThanOrEqual(clampedOrigin.x, visibleFrame.minX + 12)
    XCTAssertLessThanOrEqual(
      clampedOrigin.x + OlloAccessibilityGuideLayout.panelSize.width,
      visibleFrame.maxX - 12
    )
  }

  func testAgentListLayoutFitsFourRowsAndAllocatesTwoSlotsToPinnedApproval() {
    // Default 600x250 expanded notch content area (~204 pt tall).
    let compact = OlloAgentListLayoutMetrics(availableHeight: 204)
    XCTAssertEqual(compact.rowHeight, 48)
    XCTAssertTrue(compact.usesCompactRowLayout)
    XCTAssertEqual(
      compact.approvalCardHeight,
      compact.rowHeight * 2 + OlloAgentListLayoutMetrics.rowSpacing
    )
    XCTAssertEqual(
      compact.remainingViewportHeight,
      compact.rowHeight * 2 + OlloAgentListLayoutMetrics.rowSpacing
    )
    let totalUsed =
      OlloAgentListLayoutMetrics.verticalPadding * 2
      + compact.approvalCardHeight
      + OlloAgentListLayoutMetrics.rowSpacing
      + compact.remainingViewportHeight
    XCTAssertLessThanOrEqual(totalUsed, compact.availableHeight)

    // Scroll activates only beyond 4 normal sessions, or beyond 3 total sessions when approval is pinned.
    XCTAssertFalse(compact.requiresScrolling(sessionCount: 4, hasPinnedApproval: false))
    XCTAssertTrue(compact.requiresScrolling(sessionCount: 5, hasPinnedApproval: false))
    XCTAssertFalse(compact.requiresScrolling(sessionCount: 3, hasPinnedApproval: true))
    XCTAssertTrue(compact.requiresScrolling(sessionCount: 4, hasPinnedApproval: true))

    // Taller expanded height switches smoothly back to spacious 3-line rows.
    let spacious = OlloAgentListLayoutMetrics(availableHeight: 280)
    XCTAssertFalse(spacious.usesCompactRowLayout)
    XCTAssertGreaterThanOrEqual(spacious.rowHeight, 60)
  }

  func testCodexHooksInstallerAppendsWithoutReorderingAndUninstallsCleanly() throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("ollo-codex-hooks-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

    let hooksURL = tempDir.appendingPathComponent("hooks.json")
    let supportDir = tempDir.appendingPathComponent("support", isDirectory: true)
    let routeURL = supportDir.appendingPathComponent("route.json")

    let initialJSON = """
      {
        "hooks": {
          "PermissionRequest": [
            { "hooks": [{ "type": "command", "command": "/opt/other/hook-a", "timeout": 10 }] },
            { "hooks": [{ "type": "command", "command": "/opt/other/hook-b", "timeout": 20 }] }
          ],
          "Stop": [
            { "hooks": [{ "type": "command", "command": "/opt/other/stop-a", "timeout": 2 }] }
          ]
        }
      }
      """
    try Data(initialJSON.utf8).write(to: hooksURL)

    let installer = OlloCodexHooksInstaller(
      hooksFileURL: hooksURL,
      supportDirectoryURL: supportDir,
      routeFileURL: routeURL,
      executablePath: "/Applications/Ollo.app/Contents/MacOS/Ollo"
    )

    try installer.install()
    XCTAssertTrue(installer.isInstalled())
    XCTAssertTrue(FileManager.default.fileExists(atPath: installer.backupFileURL.path))

    // Idempotent second install must not duplicate Ollo entries.
    try installer.install()

    let root = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(contentsOf: hooksURL)) as? [String: Any]
    )
    let hooks = try XCTUnwrap(root["hooks"] as? [String: Any])
    let permGroups = try XCTUnwrap(hooks["PermissionRequest"] as? [[String: Any]])
    XCTAssertEqual(permGroups.count, 3)

    // Existing indices 0 & 1 MUST stay untouched in exact order.
    let firstCmd = ((permGroups[0]["hooks"] as? [[String: Any]])?.first?["command"] as? String)
    let secondCmd = ((permGroups[1]["hooks"] as? [[String: Any]])?.first?["command"] as? String)
    let olloEntry = (permGroups[2]["hooks"] as? [[String: Any]])?.first
    XCTAssertEqual(firstCmd, "/opt/other/hook-a")
    XCTAssertEqual(secondCmd, "/opt/other/hook-b")
    XCTAssertEqual(olloEntry?["timeout"] as? Int, 60)
    XCTAssertTrue((olloEntry?["command"] as? String)?.contains(OlloCodexHooksInstaller.ownerMarker) == true)

    try installer.uninstall()
    XCTAssertFalse(installer.isInstalled())

    let afterRoot = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(contentsOf: hooksURL)) as? [String: Any]
    )
    let afterHooks = try XCTUnwrap(afterRoot["hooks"] as? [String: Any])
    let afterPermGroups = try XCTUnwrap(afterHooks["PermissionRequest"] as? [[String: Any]])
    XCTAssertEqual(afterPermGroups.count, 2)
    XCTAssertEqual(
      (afterPermGroups[0]["hooks"] as? [[String: Any]])?.first?["command"] as? String,
      "/opt/other/hook-a"
    )
  }

  func testCodexHistoryReaderParsesSessionIndexAndRolloutMetadata() throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("ollo-codex-history-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let sessionID = "00000000-0000-4000-8000-000000000002"
    let sessionsDir = tempDir.appendingPathComponent("sessions/2026/12/14", isDirectory: true)
    try FileManager.default.createDirectory(at: sessionsDir, withIntermediateDirectories: true)

    let indexLine = """
      {"id":"\(sessionID)","thread_name":"适配 Codex 会话功能","updated_at":"2026-12-14T12:06:06Z"}
      """
    try Data((indexLine + "\n").utf8).write(to: tempDir.appendingPathComponent("session_index.jsonl"))

    let rolloutLines = [
      #"{"type":"session_meta","payload":{"id":"\#(sessionID)","cwd":"/Users/example/Documents/Ollo"}}"#,
      #"{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"请帮我检查 Codex 接入"}]}}"#,
      #"{"type":"token_usage_record","payload":{"model":"gpt-5.3-codex"}}"#,
      #"{"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"已完成检查，一切正常。"}]}}"#,
    ].joined(separator: "\n") + "\n"
    let rolloutURL = sessionsDir.appendingPathComponent("rollout-2026-12-14T20-04-38-\(sessionID).jsonl")
    try Data(rolloutLines.utf8).write(to: rolloutURL)

    let metadata = OlloCodexHistoryReader.readMetadata(
      sessionID: sessionID,
      transcriptHint: nil,
      codexRoot: tempDir
    )
    XCTAssertEqual(metadata.title, "适配 Codex 会话功能")
    XCTAssertEqual(metadata.workspaceName, "Ollo")
    XCTAssertEqual(metadata.modelName, "gpt-5.3-codex")
    XCTAssertEqual(metadata.latestUserPrompt, "请帮我检查 Codex 接入")
    XCTAssertEqual(metadata.latestReply, "已完成检查，一切正常。")
  }

  @MainActor
  func testCodexLifecycleAndSynchronousHookApprovalSurvivesAntigravityAXScan() throws {
    let suite = "app.ollo.tests.codex.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = OlloAgentStore(userDefaults: defaults, enableLiveSideEffects: false)
    store.isAntigravityEnabled = true
    store.isCodexEnabled = true
    store.enablesInNotchApproval = true
    store.autoExpandForApproval = true

    var expandedIDs: [String] = []
    store.onNewPendingInteraction = { expandedIDs.append($0) }

    let sid = "00000000-0000-4000-8000-000000000002"
    store.handleHookEvent(
      OlloAgentHookMessage(
        token: "",
        provider: "codex",
        event: "UserPromptSubmit",
        conversationId: sid,
        turnId: "turn-codex-1",
        workspacePath: "/Users/example/Documents/Ollo",
        transcriptPath: nil,
        modelName: "gpt-5.3-codex",
        lastUserInput: "运行测试",
        toolName: nil,
        toolSummary: nil,
        toolError: nil,
        stepIdx: nil,
        invocationNum: nil,
        terminationReason: nil,
        fullyIdle: nil,
        error: nil,
        timestamp: Date().timeIntervalSince1970
      )
    )
    XCTAssertEqual(store.visibleSessions.count, 1)
    XCTAssertEqual(store.visibleSessions.first?.provider, .codex)
    XCTAssertEqual(store.visibleSessions.first?.workspaceName, "Ollo")

    var deliveredBehavior: String?
    store.handleHookApprovalRequest(
      OlloAgentHookMessage(
        token: "",
        provider: "codex",
        event: "PermissionRequest",
        conversationId: sid,
        turnId: "turn-codex-1",
        workspacePath: "/Users/example/Documents/Ollo",
        transcriptPath: nil,
        modelName: nil,
        lastUserInput: nil,
        toolName: "Bash",
        toolSummary: "swift test",
        toolError: nil,
        approvalRequestId: "req-1",
        approvalTarget: "swift test",
        stepIdx: nil,
        invocationNum: nil,
        terminationReason: nil,
        fullyIdle: nil,
        error: nil,
        timestamp: Date().timeIntervalSince1970
      ),
      respond: { deliveredBehavior = $0 }
    )
    XCTAssertEqual(store.visibleSessions.first?.phase, .waitingApproval)
    XCTAssertEqual(expandedIDs, [sid])

    // Empty Antigravity AX scan must NOT clear Codex's pending hook approval!
    store.applyObservedInteractions([:])
    XCTAssertNotNil(store.visibleSessions.first?.pendingInteraction)

    store.respondToApproval(sessionID: sid, allow: true)
    XCTAssertEqual(deliveredBehavior, "allow")
    XCTAssertNil(store.visibleSessions.first?.pendingInteraction)
    XCTAssertEqual(store.visibleSessions.first?.phase, .thinking)

    // Stop populates final response immediately, and SessionEnd removes the session.
    store.handleHookEvent(
      OlloAgentHookMessage(
        token: "",
        provider: "codex",
        event: "Stop",
        conversationId: sid,
        turnId: "turn-codex-1",
        workspacePath: nil,
        transcriptPath: nil,
        modelName: nil,
        lastUserInput: nil,
        finalAssistantMessage: "测试全部通过。",
        toolName: nil,
        toolSummary: nil,
        toolError: nil,
        stepIdx: nil,
        invocationNum: nil,
        terminationReason: nil,
        fullyIdle: true,
        error: nil,
        timestamp: Date().timeIntervalSince1970
      )
    )
    XCTAssertEqual(store.visibleSessions.first?.phase, .completed)
    XCTAssertEqual(store.visibleSessions.first?.finalResponse, "测试全部通过。")

    store.handleHookEvent(
      OlloAgentHookMessage(
        token: "",
        provider: "codex",
        event: "SessionEnd",
        conversationId: sid,
        workspacePath: nil,
        transcriptPath: nil,
        modelName: nil,
        lastUserInput: nil,
        toolName: nil,
        toolSummary: nil,
        toolError: nil,
        stepIdx: nil,
        invocationNum: nil,
        terminationReason: nil,
        fullyIdle: nil,
        error: nil,
        timestamp: Date().timeIntervalSince1970
      )
    )
    XCTAssertTrue(store.visibleSessions.isEmpty)
  }

  @MainActor
  func testCodexRolloutScannerDetectsActiveTurnAndPermissionCallWithoutHooks() throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("ollo-codex-live-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let now = Date()
    let comps = Calendar.current.dateComponents([.year, .month, .day], from: now)
    let dayDir = tempDir
      .appendingPathComponent("sessions", isDirectory: true)
      .appendingPathComponent(String(format: "%04d", comps.year ?? 2026), isDirectory: true)
      .appendingPathComponent(String(format: "%02d", comps.month ?? 12), isDirectory: true)
      .appendingPathComponent(String(format: "%02d", comps.day ?? 14), isDirectory: true)
    try FileManager.default.createDirectory(at: dayDir, withIntermediateDirectories: true)

    let sid = "00000000-0000-4000-8000-000000000003"
    let isoNow = ISO8601DateFormatter().string(from: now)
    let rollout = [
      #"{"timestamp":"\#(isoNow)","type":"session_meta","payload":{"id":"\#(sid)","cwd":"/Users/example/Documents/Codex/demo-workspace"}}"#,
      #"{"timestamp":"\#(isoNow)","type":"event_msg","payload":{"type":"task_started","turn_id":"turn-live-1"}}"#,
      #"{"timestamp":"\#(isoNow)","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"触发一次审批，我测试一下功能"}]}}"#,
      #"{"timestamp":"\#(isoNow)","type":"response_item","payload":{"type":"custom_tool_call","call_id":"call_perm_1","name":"exec","input":"await tools.permissions__request_permissions({permissions:{file_system:{write:[\"/Users/Shared/codex-approval-test\"]}}})"}}"#,
      #"{"timestamp":"\#(isoNow)","type":"token_usage_record","payload":{"model":"gpt-6.2-sol"}}"#,
    ].joined(separator: "\n") + "\n"
    let fileURL = dayDir.appendingPathComponent("rollout-2026-12-14T20-57-04-\(sid).jsonl")
    try Data(rollout.utf8).write(to: fileURL)

    let states = OlloCodexHistoryReader.scanRecentRollouts(maxAge: 300, codexRoot: tempDir, now: now)
    XCTAssertEqual(states.count, 1)
    let first = try XCTUnwrap(states.first)
    XCTAssertEqual(first.sessionID, sid)
    XCTAssertTrue(first.isTurnActive)
    XCTAssertTrue(first.isWaitingPermissionCall)
    XCTAssertEqual(first.pendingPermissionCallID, "call_perm_1")
    XCTAssertTrue(first.pendingPermissionTarget?.contains("codex-approval-test") == true)
    XCTAssertEqual(first.modelName, "gpt-6.2-sol")
    XCTAssertEqual(first.workspaceName, "demo-workspace")

    let suite = "app.ollo.tests.codexrollout.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = OlloAgentStore(userDefaults: defaults, enableLiveSideEffects: false)
    store.isCodexEnabled = true
    store.enablesInNotchApproval = true
    store.autoExpandForApproval = true
    var expandedIDs: [String] = []
    store.onNewPendingInteraction = { expandedIDs.append($0) }

    // Even with NO AX card (Codex occluded in background), rollout immediately surfaces the approval card once!
    store.applyCodexRolloutStates(states, desktopApprovalCard: nil)

    XCTAssertEqual(store.codexConnectionStatus, .connected)
    XCTAssertEqual(store.visibleSessions.count, 1)
    XCTAssertEqual(store.visibleSessions.first?.provider, .codex)
    XCTAssertEqual(store.visibleSessions.first?.phase, .waitingApproval)
    XCTAssertEqual(store.visibleSessions.first?.pendingInteraction?.id, "codex-rollout-call_perm_1")
    XCTAssertEqual(expandedIDs, [sid])

    // When Codex comes to foreground and AX captures the live button, upgrading the card does NOT re-pop the notch.
    let dummyAX = AXUIElementCreateSystemWide()
    let axCard = OlloCodexLiveApprovalCard(
      id: "codex-ax-live-1",
      windowTitle: "触发一次审批",
      scopeLabel: "允许一次",
      targetText: "允许 ChatGPT 编辑 codex-approval-test 的内容吗？",
      appPID: 1234,
      windowElement: dummyAX,
      allowButton: dummyAX,
      denyButton: dummyAX
    )
    store.applyCodexRolloutStates(states, desktopApprovalCard: axCard)
    XCTAssertEqual(store.visibleSessions.first?.pendingInteraction?.id, "codex-ax-live-1")
    XCTAssertEqual(expandedIDs, [sid])
  }

  func testCodexIPCProtocolParsesSnapshotRequestsAndBuildsResponses() throws {
    let convID = "00000000-0000-4000-8000-000000000003"
    let state: [String: Any] = [
      "id": convID,
      "requests": [
        [
          "id": 42,
          "method": "item/permissions/requestApproval",
          "completed": false,
          "params": [
            "threadId": convID,
            "reason": "申请共享目录下测试路径的写入权限",
            "permissions": [
              "fileSystem": [
                "write": ["/Users/Shared/Codex-Approval-Test"]
              ]
            ],
          ],
        ],
        [
          "id": "q-1",
          "method": "item/tool/requestUserInput",
          "completed": false,
          "params": [
            "threadId": convID,
            "questions": [
              [
                "id": "env_choice",
                "question": "请选择部署环境",
                "options": [
                  ["label": "测试环境"],
                  ["label": "生产环境"],
                ],
              ]
            ],
          ],
        ],
      ],
    ]

    let parsed = OlloCodexIPCProtocol.parseSnapshotRequests(
      conversationState: state,
      conversationID: convID,
      ownerClientID: "desktop-owner-1"
    )
    XCTAssertEqual(parsed.count, 2)

    let permReq = parsed[0]
    XCTAssertEqual(permReq.requestID, .integer(42))
    XCTAssertEqual(permReq.scopeLabel, "允许一次")
    XCTAssertTrue(permReq.targetText.contains("/Users/Shared/Codex-Approval-Test"))

    let allowRPC = try XCTUnwrap(OlloCodexIPCProtocol.approvalRPC(for: permReq, allow: true))
    XCTAssertEqual(allowRPC.method, "thread-follower-permissions-request-approval-response")
    let allowResp = try XCTUnwrap(allowRPC.params["response"] as? [String: Any])
    XCTAssertEqual(allowResp["scope"] as? String, "turn")
    let allowPerms = try XCTUnwrap(allowResp["permissions"] as? [String: Any])
    XCTAssertNotNil(allowPerms["fileSystem"])

    let denyRPC = try XCTUnwrap(OlloCodexIPCProtocol.approvalRPC(for: permReq, allow: false))
    let denyResp = try XCTUnwrap(denyRPC.params["response"] as? [String: Any])
    let denyPerms = try XCTUnwrap(denyResp["permissions"] as? [String: Any])
    XCTAssertTrue(denyPerms.isEmpty)

    let qReq = parsed[1]
    let qRPC = try XCTUnwrap(OlloCodexIPCProtocol.questionAnswerRPC(for: qReq, answer: "测试环境"))
    XCTAssertEqual(qRPC.method, "thread-follower-submit-user-input")
    let answers = try XCTUnwrap((qRPC.params["response"] as? [String: Any])?["answers"] as? [String: Any])
    let entry = try XCTUnwrap(answers["env_choice"] as? [String: Any])
    XCTAssertEqual(entry["answers"] as? [String], ["测试环境"])
  }

  func testCodexIPCClientMockSocketEndToEndFollowAndApprove() throws {
    let socketPath = "/tmp/ollo-codex-ipc-\(UUID().uuidString.prefix(8)).sock"
    unlink(socketPath)
    defer { unlink(socketPath) }

    let listenFD = socket(AF_UNIX, SOCK_STREAM, 0)
    XCTAssertGreaterThanOrEqual(listenFD, 0)
    defer { close(listenFD) }

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
    _ = socketPath.withCString { cstr in
      withUnsafeMutablePointer(to: &addr.sun_path.0) { dst in
        strncpy(dst, cstr, maxLen - 1)
      }
    }
    let bindOK = withUnsafePointer(to: &addr) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    XCTAssertEqual(bindOK, 0)
    XCTAssertEqual(listen(listenFD, 4), 0)

    let convID = "00000000-0000-4000-8000-000000000003"
    let snapshotReceived = expectation(description: "Received IPC permission snapshot")
    let approvalDelivered = expectation(description: "Mock server received approval RPC")
    var capturedRequest: OlloCodexIPCPendingRequest?
    var serverReceivedDecisionMethod: String?
    var serverReceivedScope: String?

    let serverQueue = DispatchQueue(label: "app.ollo.test.codex.mockserver")
    serverQueue.async {
      let clientFD = accept(listenFD, nil, nil)
      guard clientFD >= 0 else { return }
      defer { close(clientFD) }

      func send(_ obj: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
          let framed = OlloCodexIPCFraming.encode(data)
        else { return }
        framed.withUnsafeBytes { raw in
          guard let base = raw.baseAddress else { return }
          var total = 0
          while total < raw.count {
            let n = write(clientFD, base.advanced(by: total), raw.count - total)
            if n <= 0 { break }
            total += n
          }
        }
      }

      var rx = OlloCodexIPCFrameBuffer()
      var buf = [UInt8](repeating: 0, count: 65_536)
      while true {
        let n = read(clientFD, &buf, buf.count)
        if n <= 0 { break }
        guard let frames = try? rx.append(Data(buf[0..<n])) else { break }
        for frame in frames {
          guard let msg = (try? JSONSerialization.jsonObject(with: frame)) as? [String: Any],
            let type = msg["type"] as? String
          else { continue }
          if type == "request", let reqID = msg["requestId"] as? String, let method = msg["method"] as? String {
            switch method {
            case "initialize":
              send([
                "type": "response",
                "requestId": reqID,
                "resultType": "success",
                "method": method,
                "result": ["clientId": "ollo-test-client"],
              ])
            case "thread-owner-discovery":
              send([
                "type": "response",
                "requestId": reqID,
                "resultType": "success",
                "method": method,
                "handledByClientId": "codex-desktop-owner",
                "result": ["supportsUntrustedAppInput": true],
              ])
            case "thread-follower-permissions-request-approval-response":
              serverReceivedDecisionMethod = method
              let params = msg["params"] as? [String: Any]
              serverReceivedScope = (params?["response"] as? [String: Any])?["scope"] as? String
              send([
                "type": "response",
                "requestId": reqID,
                "resultType": "success",
                "method": method,
                "handledByClientId": "codex-desktop-owner",
                "result": ["ok": true],
              ])
              approvalDelivered.fulfill()
            default:
              break
            }
          } else if type == "broadcast", (msg["method"] as? String) == "thread-stream-following-changed" {
            send([
              "type": "broadcast",
              "method": "thread-stream-state-changed",
              "sourceClientId": "codex-desktop-owner",
              "version": 13,
              "targetClientIds": ["ollo-test-client"],
              "params": [
                "conversationId": convID,
                "hostId": "local",
                "change": [
                  "type": "snapshot",
                  "revision": 1,
                  "conversationState": [
                    "id": convID,
                    "requests": [
                      [
                        "id": 99,
                        "method": "item/permissions/requestApproval",
                        "completed": false,
                        "params": [
                          "threadId": convID,
                          "reason": "测试 Codex 审批弹窗",
                          "permissions": ["fileSystem": ["write": ["/Users/Shared/Codex-Approval-Test"]]],
                        ],
                      ]
                    ],
                  ],
                ],
              ],
            ])
          }
        }
      }
    }

    let client = OlloCodexIPCClient(
      socketURL: URL(fileURLWithPath: socketPath),
      onRequestsChanged: { receivedID, reqs in
        if receivedID == convID, let first = reqs.first, capturedRequest == nil {
          capturedRequest = first
          snapshotReceived.fulfill()
        }
      },
      onDiagnosticsChanged: { _ in }
    )
    client.start()
    client.syncFollowedConversations([convID])
    defer { client.stop() }

    wait(for: [snapshotReceived], timeout: 3.0)
    let pending = try XCTUnwrap(capturedRequest)
    XCTAssertEqual(pending.requestID, .integer(99))
    XCTAssertTrue(pending.targetText.contains("Codex-Approval-Test"))

    let submitDone = expectation(description: "submitApproval callback ok")
    var submitOK = false
    client.submitApproval(request: pending, allow: true) { ok in
      submitOK = ok
      submitDone.fulfill()
    }

    wait(for: [approvalDelivered, submitDone], timeout: 3.0)
    XCTAssertTrue(submitOK)
    XCTAssertEqual(serverReceivedDecisionMethod, "thread-follower-permissions-request-approval-response")
    XCTAssertEqual(serverReceivedScope, "turn")
  }

  @MainActor
  func testAgentStoreAppliesAndClearsCodexIPCApprovalAndAutoExpandsOnce() {
    let suite = "app.ollo.tests.codexipc.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = OlloAgentStore(userDefaults: defaults, enableLiveSideEffects: false)
    store.isCodexEnabled = true
    store.enablesInNotchApproval = true
    store.autoExpandForApproval = true

    var expanded: [String] = []
    store.onNewPendingInteraction = { expanded.append($0) }

    let sid = "00000000-0000-4000-8000-000000000003"
    let now = Date()
    store.applyCodexRolloutStates([
      OlloCodexRolloutSessionState(
        sessionID: sid,
        turnID: "turn-ipc-1",
        filePath: "/tmp/rollout.jsonl",
        title: "触发审批流程进行功能测试",
        workspaceName: "sample-chat-b",
        modelName: "gpt-5.3-codex",
        latestUserPrompt: "触发一下审批功能",
        latestReply: nil,
        activeToolName: nil,
        activeToolDetail: nil,
        isTurnActive: true,
        isInterrupted: false,
        isWaitingPermissionCall: true,
        startedAt: now,
        updatedAt: now
      )
    ])

    let req = OlloCodexIPCPendingRequest(
      conversationID: sid,
      ownerClientID: "codex-desktop-owner",
      requestID: .integer(7),
      method: "item/permissions/requestApproval",
      scopeLabel: "允许一次",
      targetText: "写入权限: /Users/Shared/Codex-Approval-Test",
      rawPermissionsJSON: Data(#"{"fileSystem":{"write":["/Users/Shared/Codex-Approval-Test"]}}"#.utf8),
      questionID: nil,
      questionTitle: nil,
      questionOptions: []
    )
    store.applyCodexIPCRequests(conversationID: sid, requests: [req])
    XCTAssertEqual(store.visibleSessions.first?.pendingInteraction?.id, req.fingerprint)
    XCTAssertEqual(store.visibleSessions.first?.phase, .waitingApproval)
    XCTAssertEqual(expanded, [sid])

    // Duplicate snapshot does NOT re-trigger auto-expand.
    store.applyCodexIPCRequests(conversationID: sid, requests: [req])
    XCTAssertEqual(expanded, [sid])

    // Empty snapshot clears the pending approval cleanly.
    store.applyCodexIPCRequests(conversationID: sid, requests: [])
    XCTAssertNil(store.visibleSessions.first?.pendingInteraction)
    XCTAssertEqual(store.visibleSessions.first?.phase, .thinking)
  }

  func testCodexDesktopAXBridgeParsesChineseAndEnglishPermissionCards() throws {
    let zhControls: [OlloAXControlSnapshot] = [
      .init(index: 0, role: "AXStaticText", label: "权限", value: "权限", isEnabled: true, isSelected: false, domIdentifier: nil),
      .init(index: 1, role: "AXStaticText", label: "允许 ChatGPT 编辑", value: "允许 ChatGPT 编辑", isEnabled: true, isSelected: false, domIdentifier: nil),
      .init(index: 2, role: "AXStaticText", label: "Codex-Approval-Test", value: "Codex-Approval-Test", isEnabled: true, isSelected: false, domIdentifier: nil),
      .init(index: 3, role: "AXStaticText", label: "的内容吗？", value: "的内容吗？", isEnabled: true, isSelected: false, domIdentifier: nil),
      .init(index: 4, role: "AXStaticText", label: "再次测试 Codex 审批弹窗。批准或拒绝均可，本次测试不会写入文件。", value: "再次测试 Codex 审批弹窗。批准或拒绝均可，本次测试不会写入文件。", isEnabled: true, isSelected: false, domIdentifier: nil),
      .init(index: 5, role: "AXButton", label: "拒绝 Esc", value: nil, isEnabled: true, isSelected: false, domIdentifier: nil),
      .init(index: 6, role: "AXButton", label: "允许一次 ↵", value: nil, isEnabled: true, isSelected: false, domIdentifier: nil),
    ]

    let parsed = try XCTUnwrap(OlloCodexDesktopAXBridge.parseApprovalControls(zhControls))
    XCTAssertEqual(parsed.scopeLabel, "允许一次")
    XCTAssertTrue(parsed.targetText.contains("Codex-Approval-Test"))
    XCTAssertEqual(parsed.allowIndex, 6)
    XCTAssertEqual(parsed.denyIndex, 5)

    // Canonical fingerprint must stay identical even when trailing helper lines differ between Phase 0 & Phase 1.
    let fpPhase0 = OlloCodexDesktopAXBridge.canonicalFingerprint(
      windowTitle: "触发审批流程进行功能测试",
      scopeLabel: "允许一次",
      targetText: "允许 ChatGPT 编辑 Codex-Approval-Test 的内容吗？\n再次测试 Codex 审批弹窗。"
    )
    let fpPhase1 = OlloCodexDesktopAXBridge.canonicalFingerprint(
      windowTitle: "触发审批流程进行功能测试",
      scopeLabel: "允许一次",
      targetText: "允许 ChatGPT 编辑 Codex-Approval-Test 的内容吗？"
    )
    XCTAssertEqual(fpPhase0, fpPhase1)
  }

  @MainActor
  func testCodexApprovalDedupSurvivesTransientMissesAndAntigravityPolls() {
    let suite = "app.ollo.tests.codexdedup.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = OlloAgentStore(userDefaults: defaults, enableLiveSideEffects: false)
    store.isAntigravityEnabled = true
    store.isCodexEnabled = true
    store.enablesInNotchApproval = true
    store.autoExpandForApproval = true

    var expandedCount = 0
    store.onNewPendingInteraction = { _ in expandedCount += 1 }

    let sid = "00000000-0000-4000-8000-000000000003"
    let now = Date()
    let rollout = OlloCodexRolloutSessionState(
      sessionID: sid,
      turnID: "turn-dedup-1",
      filePath: "/tmp/rollout.jsonl",
      title: "触发审批流程进行功能测试",
      workspaceName: "sample-chat-b",
      modelName: "gpt-5.3-codex",
      latestUserPrompt: "再来一次",
      latestReply: nil,
      activeToolName: nil,
      activeToolDetail: nil,
      isTurnActive: true,
      isInterrupted: false,
      isWaitingPermissionCall: true,
      startedAt: now,
      updatedAt: now
    )

    let dummyAX = AXUIElementCreateSystemWide()
    let fp = OlloCodexDesktopAXBridge.canonicalFingerprint(
      windowTitle: "触发审批流程进行功能测试",
      scopeLabel: "允许一次",
      targetText: "允许 ChatGPT 编辑 Codex-Approval-Test 的内容吗？"
    )
    let card = OlloCodexLiveApprovalCard(
      id: fp,
      windowTitle: "触发审批流程进行功能测试",
      scopeLabel: "允许一次",
      targetText: "允许 ChatGPT 编辑 Codex-Approval-Test 的内容吗？",
      appPID: 1234,
      windowElement: dummyAX,
      allowButton: dummyAX,
      denyButton: dummyAX
    )

    // 1. Initial discovery expands exactly once.
    store.applyCodexRolloutStates([rollout], desktopApprovalCard: card)
    XCTAssertEqual(expandedCount, 1)
    XCTAssertNotNil(store.visibleSessions.first?.pendingInteraction)

    // 2. Repeated polls & intervening Antigravity scans never re-expand.
    store.applyCodexRolloutStates([rollout], desktopApprovalCard: card)
    store.applyObservedInteractions([:])
    XCTAssertEqual(expandedCount, 1)

    // 3. Up to 2 transient nil AX misses must NOT clear the card or cause a re-popup when it returns.
    store.applyCodexRolloutStates([rollout], desktopApprovalCard: nil)
    store.applyCodexRolloutStates([rollout], desktopApprovalCard: nil)
    XCTAssertNotNil(store.visibleSessions.first?.pendingInteraction)
    store.applyCodexRolloutStates([rollout], desktopApprovalCard: card)
    XCTAssertEqual(expandedCount, 1)

    // 4. Manual collapse stays collapsed even after Antigravity polls & 3 misses + re-detection.
    store.noteNotchCollapsed()
    XCTAssertFalse(store.shouldKeepExpandedForApproval)
    store.applyObservedInteractions([:])
    store.applyCodexRolloutStates([rollout], desktopApprovalCard: nil)
    store.applyCodexRolloutStates([rollout], desktopApprovalCard: nil)
    store.applyCodexRolloutStates([rollout], desktopApprovalCard: nil)
    XCTAssertNil(store.visibleSessions.first?.pendingInteraction)
    store.applyCodexRolloutStates([rollout], desktopApprovalCard: card)
    XCTAssertEqual(expandedCount, 1)
    XCTAssertFalse(store.shouldKeepExpandedForApproval)

    // 5. A brand-new turn ("再来一次") with the exact same approval text MUST expand cleanly again.
    let nextTurnRollout = OlloCodexRolloutSessionState(
      sessionID: sid,
      turnID: "turn-dedup-2",
      filePath: "/tmp/rollout.jsonl",
      title: "触发审批流程进行功能测试",
      workspaceName: "sample-chat-b",
      modelName: "gpt-5.3-codex",
      latestUserPrompt: "再来一次",
      latestReply: nil,
      activeToolName: nil,
      activeToolDetail: nil,
      isTurnActive: true,
      isInterrupted: false,
      isWaitingPermissionCall: true,
      startedAt: now.addingTimeInterval(10),
      updatedAt: now.addingTimeInterval(10)
    )
    store.applyCodexRolloutStates([nextTurnRollout], desktopApprovalCard: card)
    XCTAssertEqual(expandedCount, 2)
    XCTAssertTrue(store.shouldKeepExpandedForApproval)
  }

  func testCodexRolloutExtractsReasoningCommentaryToolsAndMarkdownBlocks() throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("ollo-codex-rich-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let now = Date()
    let comps = Calendar.current.dateComponents([.year, .month, .day], from: now)
    let dayDir = tempDir
      .appendingPathComponent("sessions", isDirectory: true)
      .appendingPathComponent(String(format: "%04d", comps.year ?? 2026), isDirectory: true)
      .appendingPathComponent(String(format: "%02d", comps.month ?? 12), isDirectory: true)
      .appendingPathComponent(String(format: "%02d", comps.day ?? 15), isDirectory: true)
    try FileManager.default.createDirectory(at: dayDir, withIntermediateDirectories: true)

    let sid = "00000000-0000-4000-8000-000000000004"
    let isoNow = ISO8601DateFormatter().string(from: now)
    let rollout = [
      #"{"timestamp":"\#(isoNow)","type":"session_meta","payload":{"id":"\#(sid)","cwd":"/Users/example/Documents/Codex/sample-chat-b"}}"#,
      #"{"timestamp":"\#(isoNow)","type":"event_msg","payload":{"type":"task_started","turn_id":"turn-1"}}"#,
      #"{"timestamp":"\#(isoNow)","type":"response_item","payload":{"type":"message","id":"u1","role":"user","content":[{"type":"input_text","text":"触发审批"}]}}"#,
      #"{"timestamp":"\#(isoNow)","type":"response_item","payload":{"type":"reasoning","id":"r1","summary":[{"type":"summary_text","text":"**Planning permission check**"}]}}"#,
      #"{"timestamp":"\#(isoNow)","type":"response_item","payload":{"type":"message","id":"c1","role":"assistant","phase":"commentary","content":[{"type":"output_text","text":"我会发起第九次测试审批。"}]}}"#,
      #"{"timestamp":"\#(isoNow)","type":"response_item","payload":{"type":"custom_tool_call","call_id":"call_1","name":"exec","input":"await tools.permissions__request_permissions({permissions:{file_system:{write:[\"/Users/Shared/Codex-Approval-Test\"]}}})"}}"#,
      #"{"timestamp":"\#(isoNow)","type":"response_item","payload":{"type":"custom_tool_call_output","call_id":"call_1","output":"ok"}}"#,
      #"{"timestamp":"\#(isoNow)","type":"event_msg","payload":{"type":"task_complete","turn_id":"turn-1","last_agent_message":"第九次审批已通过。"}}"#,
    ].joined(separator: "\n") + "\n"
    let fileURL = dayDir.appendingPathComponent("rollout-2026-12-15T09-20-00-\(sid).jsonl")
    try Data(rollout.utf8).write(to: fileURL)

    let states = OlloCodexHistoryReader.scanRecentRollouts(maxAge: 300, codexRoot: tempDir, now: now)
    let parsed = try XCTUnwrap(states.first)
    XCTAssertEqual(parsed.latestFocus, "我会发起第九次测试审批。")
    XCTAssertEqual(parsed.latestReply, "第九次审批已通过。")
    XCTAssertEqual(parsed.traces.count, 3)
    XCTAssertEqual(parsed.traces[0].title, "Planning permission check")
    XCTAssertEqual(parsed.traces[1].title, "我会发起第九次测试审批。")
    XCTAssertEqual(parsed.traces[2].kind, .tool)
    XCTAssertTrue(parsed.traces[2].title.contains("Codex-Approval-Test"))

    // Verify Markdown block parser cleanly strips heading hashes & splits lists/code blocks.
    let md = """
      ### 本次改动
      - 第一项
      1. 第二项
      ```swift
      print("ok")
      ```
      普通正文
      """
    let blocks = OlloAgentMarkdownParser.parse(md)
    XCTAssertEqual(
      blocks,
      [
        .heading(level: 3, text: "本次改动"),
        .bullet(marker: "•", text: "第一项"),
        .bullet(marker: "1.", text: "第二项"),
        .codeBlock(#"print("ok")"#),
        .paragraph("普通正文"),
      ]
    )
  }

  @MainActor
  func testNewUserTurnClearsCompletedPlanProgressAndTracksLatestLiveActivity() throws {
    // 1. Transcript reader must reset completed 3/3 plan & old focus items on a new explicit USER_INPUT.
    let tempFile = FileManager.default.temporaryDirectory
      .appendingPathComponent("ollo-turn-reset-\(UUID().uuidString).jsonl")
    defer { try? FileManager.default.removeItem(at: tempFile) }

    let lines = [
      #"{"step_index":1,"type":"USER_INPUT","source":"USER_EXPLICIT","content":"<USER_REQUEST>旧任务</USER_REQUEST>"}"#,
      #"{"step_index":2,"type":"PLANNER_RESPONSE","status":"DONE","tool_calls":[{"name":"update_focus","args":{"focus":"旧阶段"}},{"name":"update_steps","args":{"steps":[{"title":"A","status":"done"},{"title":"B","status":"done"},{"title":"C","status":"done"}]}}]}"#,
      #"{"step_index":3,"type":"USER_INPUT","source":"USER_EXPLICIT","content":"<USER_REQUEST>新任务</USER_REQUEST>"}"#,
      #"{"step_index":4,"type":"PLANNER_RESPONSE","status":"DONE","tool_calls":[{"name":"update_focus","args":{"focus":"新阶段"}}]}"#,
    ].joined(separator: "\n") + "\n"
    try Data(lines.utf8).write(to: tempFile)

    let snapshot = OlloAntigravityHistoryReader.readTranscriptSnapshot(at: tempFile)
    XCTAssertEqual(snapshot.latestUserPrompt, "新任务")
    XCTAssertEqual(snapshot.latestFocus, "新阶段")
    XCTAssertNil(snapshot.planProgress)
    XCTAssertEqual(snapshot.focusItems.map(\.title), ["新阶段"])

    // 2. Live store updates third line forward in time and clears 3/3 completed plan bar.
    let suite = "app.ollo.tests.progress.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = OlloAgentStore(userDefaults: defaults, enableLiveSideEffects: false)
    store.isAntigravityEnabled = true

    let sid = "00000000-0000-4000-8000-000000000001"
    store.handleHookEvent(
      makeHook(event: "PreInvocation", sessionID: sid, lastUserInput: "测试实时进度", timestamp: 100)
    )
    store.handleHookEvent(
      makeHook(event: "PreToolUse", sessionID: sid, toolCallId: "f1", toolName: "update_focus", toolSummary: "分析问题", timestamp: 101)
    )
    XCTAssertEqual(store.visibleSessions.first?.statusLineText, "分析问题")

    // Active checklist (1/3) is shown; once all 3/3 are done, planProgress is cleared automatically.
    store.handleHookEvent(
      OlloAgentHookMessage(
        token: "", provider: "antigravity", event: "PreToolUse", conversationId: sid,
        workspacePath: nil, transcriptPath: nil, modelName: nil, lastUserInput: nil,
        toolCallId: "s1", toolName: "update_steps", toolSummary: "update_steps", toolError: nil,
        planStatuses: ["done", "in_progress", "pending"],
        stepIdx: nil, invocationNum: nil, terminationReason: nil, fullyIdle: nil, error: nil, timestamp: 102
      )
    )
    XCTAssertEqual(store.visibleSessions.first?.planProgress?.completed, 1)
    XCTAssertEqual(store.visibleSessions.first?.planProgress?.total, 3)

    store.handleHookEvent(
      OlloAgentHookMessage(
        token: "", provider: "antigravity", event: "PreToolUse", conversationId: sid,
        workspacePath: nil, transcriptPath: nil, modelName: nil, lastUserInput: nil,
        toolCallId: "s2", toolName: "update_steps", toolSummary: "update_steps", toolError: nil,
        planStatuses: ["done", "done", "done"],
        stepIdx: nil, invocationNum: nil, terminationReason: nil, fullyIdle: nil, error: nil, timestamp: 103
      )
    )
    XCTAssertNil(store.visibleSessions.first?.planProgress)

    // Tool call advances line 3; after PostToolUse returns to .thinking, line 3 stays on latest tool instead of reverting to old focus.
    store.handleHookEvent(
      makeHook(event: "PreToolUse", sessionID: sid, toolCallId: "t1", toolName: "edit_file", toolSummary: "edit_file OlloAgentStore.swift", timestamp: 104)
    )
    XCTAssertEqual(store.visibleSessions.first?.activeToolCodeLabel, "edit_file OlloAgentStore.swift")
    store.handleHookEvent(
      makeHook(event: "PostToolUse", sessionID: sid, toolCallId: "t1", toolName: "edit_file", timestamp: 105)
    )
    XCTAssertEqual(store.visibleSessions.first?.statusLineText, "edit_file OlloAgentStore.swift")
  }

  func testFastTimestampParserMatchesISO8601AndSQLiteFormats() throws {
    let z = try XCTUnwrap(OlloAntigravityHistoryReader.parseTimestamp("2026-12-15T03:34:05.250Z"))
    let plus8 = try XCTUnwrap(OlloAntigravityHistoryReader.parseTimestamp("2026-12-15T11:34:05.250+08:00"))
    let plain = try XCTUnwrap(OlloAntigravityHistoryReader.parseTimestamp("2026-12-15T03:34:05Z"))
    let sql = try XCTUnwrap(OlloAntigravityHistoryReader.parseTimestamp("2026-12-15 03:34:05"))

    XCTAssertEqual(z.timeIntervalSince1970, plus8.timeIntervalSince1970, accuracy: 0.001)
    XCTAssertEqual(z.timeIntervalSince1970 - plain.timeIntervalSince1970, 0.25, accuracy: 0.001)
    XCTAssertEqual(plain.timeIntervalSince1970, sql.timeIntervalSince1970, accuracy: 0.001)
    XCTAssertNil(OlloAntigravityHistoryReader.parseTimestamp("not-a-timestamp"))
    XCTAssertNil(OlloAntigravityHistoryReader.parseTimestamp(""))
  }

  @MainActor
  func testMutedAgentCueDoesNotPlayUntilReenabled() throws {
    let suite = "OlloMutedAgentTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var played: [OlloAgentSoundCue] = []
    let store = OlloAgentStore(
      userDefaults: defaults, enableLiveSideEffects: false, soundPlayer: { played.append($0) })
    store.isAntigravityEnabled = true
    for enabled in [false, true] {
      defaults.set(enabled, forKey: OlloAgentSoundCue.sessionError.preferenceKey)
      let id = UUID().uuidString.lowercased()
      let now = Date().timeIntervalSince1970
      store.handleHookEvent(makeHook(
        event: "UserPromptSubmit", sessionID: id, lastUserInput: "test", timestamp: now))
      store.handleHookEvent(makeHook(
        event: "Stop", sessionID: id, terminationReason: "error", fullyIdle: true,
        error: "failure", timestamp: now + 1))
      XCTAssertEqual(played, enabled ? [.sessionError] : [])
    }
  }

  @MainActor
  func testAgentSoundCuesBundledAndTriggeredOnSessionEvents() throws {
    let appBundle = Bundle(for: OlloAgentStore.self)
    for cue in OlloAgentSoundCue.allCases {
      XCTAssertNotNil(
        OlloAgentSoundPlayer.shared.resourceURL(for: cue, bundle: appBundle),
        "Missing bundled sound resource for \(cue.rawValue).wav"
      )
    }

    let suite = "OlloAgentSoundTests-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    var played: [OlloAgentSoundCue] = []
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let store = OlloAgentStore(
      userDefaults: defaults,
      enableLiveSideEffects: false,
      nowProvider: { now },
      soundPlayer: { played.append($0) }
    )
    store.isAntigravityEnabled = true
    store.isCodexEnabled = true
    store.enablesInNotchApproval = true

    // 1. Approval prompt -> approvalGranted (only on allow, not deny).
    let codexSID = UUID().uuidString.lowercased()
    var hookDecision: String?
    store.handleHookApprovalRequest(
      OlloAgentHookMessage(
        token: "",
        provider: "codex",
        event: "PermissionRequest",
        conversationId: codexSID,
        workspacePath: "/tmp/ollo",
        transcriptPath: nil,
        modelName: "gpt-5",
        lastUserInput: "run tests",
        toolName: "shell",
        toolSummary: "swift test",
        toolError: nil,
        approvalRequestId: "req-1",
        approvalTarget: "swift test",
        stepIdx: 1,
        invocationNum: 1,
        terminationReason: nil,
        fullyIdle: nil,
        error: nil,
        timestamp: now.timeIntervalSince1970
      ),
      respond: { hookDecision = $0 }
    )
    XCTAssertEqual(played, [.approvalPrompt])

    store.respondToApproval(sessionID: codexSID, allow: true)
    XCTAssertEqual(hookDecision, "allow")
    XCTAssertEqual(played, [.approvalPrompt, .approvalGranted])

    // Deny should not play approvalGranted.
    store.handleHookApprovalRequest(
      OlloAgentHookMessage(
        token: "",
        provider: "codex",
        event: "PermissionRequest",
        conversationId: codexSID,
        workspacePath: "/tmp/ollo",
        transcriptPath: nil,
        modelName: "gpt-5",
        lastUserInput: "run tests",
        toolName: "shell",
        toolSummary: "rm -rf /tmp/x",
        toolError: nil,
        approvalRequestId: "req-2",
        approvalTarget: "rm -rf /tmp/x",
        stepIdx: 2,
        invocationNum: 1,
        terminationReason: nil,
        fullyIdle: nil,
        error: nil,
        timestamp: now.timeIntervalSince1970 + 1
      ),
      respond: { hookDecision = $0 }
    )
    store.respondToApproval(sessionID: codexSID, allow: false)
    XCTAssertEqual(hookDecision, "deny")
    XCTAssertEqual(played, [.approvalPrompt, .approvalGranted, .approvalPrompt])

    // 2. Session completed (and duplicate Stop ignored).
    store.handleHookEvent(
      OlloAgentHookMessage(
        token: "",
        provider: "codex",
        event: "Stop",
        conversationId: codexSID,
        workspacePath: "/tmp/ollo",
        transcriptPath: nil,
        modelName: nil,
        lastUserInput: nil,
        toolName: nil,
        toolSummary: nil,
        toolError: nil,
        stepIdx: nil,
        invocationNum: nil,
        terminationReason: "completed",
        fullyIdle: true,
        error: nil,
        timestamp: now.timeIntervalSince1970 + 2
      )
    )
    store.handleHookEvent(
      OlloAgentHookMessage(
        token: "",
        provider: "codex",
        event: "Stop",
        conversationId: codexSID,
        workspacePath: "/tmp/ollo",
        transcriptPath: nil,
        modelName: nil,
        lastUserInput: nil,
        toolName: nil,
        toolSummary: nil,
        toolError: nil,
        stepIdx: nil,
        invocationNum: nil,
        terminationReason: "completed",
        fullyIdle: true,
        error: nil,
        timestamp: now.timeIntervalSince1970 + 3
      )
    )
    XCTAssertEqual(played, [.approvalPrompt, .approvalGranted, .approvalPrompt, .sessionCompleted])

    // 3. Session error plays sessionError; user_canceled does not.
    let agSID = UUID().uuidString.lowercased()
    store.handleHookEvent(
      makeHook(event: "UserPromptSubmit", sessionID: agSID, lastUserInput: "fix bug", timestamp: now.timeIntervalSince1970 + 4)
    )
    store.handleHookEvent(
      makeHook(event: "Stop", sessionID: agSID, terminationReason: "error", fullyIdle: true, error: "boom", timestamp: now.timeIntervalSince1970 + 5)
    )
    XCTAssertEqual(
      played,
      [.approvalPrompt, .approvalGranted, .approvalPrompt, .sessionCompleted, .sessionError]
    )

    store.handleHookEvent(
      makeHook(event: "UserPromptSubmit", sessionID: agSID, lastUserInput: "cancel me", timestamp: now.timeIntervalSince1970 + 6)
    )
    store.handleHookEvent(
      makeHook(event: "Stop", sessionID: agSID, terminationReason: "user_canceled", fullyIdle: true, timestamp: now.timeIntervalSince1970 + 7)
    )
    XCTAssertEqual(
      played,
      [.approvalPrompt, .approvalGranted, .approvalPrompt, .sessionCompleted, .sessionError]
    )

    // 4. Observed Antigravity approval plays once and does not duplicate on repeated scans; question does not play approvalPrompt.
    let agUUID = UUID()
    let agCardID = agUUID.uuidString.lowercased()
    let approval = OlloAgentPendingInteraction(
      id: "ag-approve-1",
      conversationID: agUUID,
      kind: .approval(scopeLabel: "允许一次", targetText: "ls", canDeny: true)
    )
    store.applyObservedInteractions([agCardID: approval])
    store.applyObservedInteractions([agCardID: approval])
    XCTAssertEqual(played.last, .approvalPrompt)
    XCTAssertEqual(played.count, 6)

    let qUUID = UUID()
    let question = OlloAgentPendingInteraction(
      id: "ag-question-1",
      conversationID: qUUID,
      kind: .question(title: "Choose?", options: ["A", "B"], allowsWriteIn: false)
    )
    store.applyObservedInteractions([agCardID: approval, qUUID.uuidString.lowercased(): question])
    XCTAssertEqual(played.count, 6)
  }

  @MainActor
  func testCodexRolloutBeyondTailWindowStaysActiveUntilTaskComplete() throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("ollo-codex-large-rollout-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let now = Date()
    let sid = "00000000-0000-4000-8000-000000000005"
    let turnID = "00000000-0000-4000-8000-000000000006"
    let isoNow = ISO8601DateFormatter().string(from: now)
    let fileURL = tempDir.appendingPathComponent("rollout-2026-12-16T17-50-53-\(sid).jsonl")

    // Build a >450 KB active turn so `task_started` + `user_message` fall outside the 384 KB tail window.
    var lines: [String] = [
      #"{"timestamp":"\#(isoNow)","type":"session_meta","payload":{"id":"\#(sid)","cwd":"/Users/example/Documents/Codex/sample-chat-a"}}"#,
      #"{"timestamp":"\#(isoNow)","type":"event_msg","payload":{"type":"task_started","turn_id":"\#(turnID)"}}"#,
      #"{"timestamp":"\#(isoNow)","type":"event_msg","payload":{"type":"user_message","message":"排查后台长任务状态更新问题"}}"#,
    ]
    let bigBlob = String(repeating: "x", count: 16_000)
    for i in 0..<30 {
      lines.append(
        #"{"timestamp":"\#(isoNow)","type":"response_item","payload":{"type":"custom_tool_call","call_id":"call_\#(i)","name":"exec","input":"log show"}}"#
      )
      lines.append(
        #"{"timestamp":"\#(isoNow)","type":"response_item","payload":{"type":"custom_tool_call_output","call_id":"call_\#(i)","output":"\#(bigBlob)"}}"#
      )
    }
    lines.append(
      #"{"timestamp":"\#(isoNow)","type":"response_item","payload":{"type":"custom_tool_call","call_id":"call_live","name":"exec","input":"ps aux"}}"#
    )
    let activeContent = lines.joined(separator: "\n") + "\n"
    XCTAssertGreaterThan(activeContent.utf8.count, 450 * 1024)
    try Data(activeContent.utf8).write(to: fileURL)

    let activeState = try XCTUnwrap(
      OlloCodexHistoryReader.parseRolloutFile(at: fileURL, fallbackModifiedAt: now)
    )
    XCTAssertTrue(activeState.isTurnActive)
    XCTAssertFalse(activeState.isInterrupted)
    XCTAssertEqual(activeState.turnID, turnID)
    XCTAssertEqual(activeState.latestUserPrompt, "排查后台长任务状态更新问题")
    XCTAssertEqual(activeState.activeToolName, "exec")

    let suite = "app.ollo.tests.codexlarge.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = OlloAgentStore(userDefaults: defaults, enableLiveSideEffects: false)
    store.isCodexEnabled = true

    store.applyCodexRolloutStates([activeState])
    XCTAssertEqual(store.visibleSessions.count, 1)
    XCTAssertTrue(store.visibleSessions.first?.phase.isActive == true)
    XCTAssertEqual(store.visibleSessions.first?.isTurnTerminal, false)

    // Once `task_complete` actually arrives, the same large rollout transitions cleanly to `.completed`.
    let completedLine =
      #"{"timestamp":"\#(isoNow)","type":"event_msg","payload":{"type":"task_complete","turn_id":"\#(turnID)","last_agent_message":"已定位到后台原因"}}"# + "\n"
    try Data((activeContent + completedLine).utf8).write(to: fileURL)

    let completedState = try XCTUnwrap(
      OlloCodexHistoryReader.parseRolloutFile(at: fileURL, fallbackModifiedAt: now.addingTimeInterval(2))
    )
    XCTAssertFalse(completedState.isTurnActive)
    XCTAssertEqual(completedState.turnID, turnID)
    XCTAssertEqual(completedState.latestReply, "已定位到后台原因")

    store.applyCodexRolloutStates([completedState])
    XCTAssertEqual(store.visibleSessions.first?.phase, .completed)
    XCTAssertEqual(store.visibleSessions.first?.isTurnTerminal, true)
  }

  func testClaudeHooksInstallerPreservesExistingSettingsAndThirdPartyHooks() throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("ollo-claude-installer-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let settingsURL = tempDir.appendingPathComponent("settings.json")
    let supportDir = tempDir.appendingPathComponent("support", isDirectory: true)
    let routeURL = supportDir.appendingPathComponent("route.json")

    let existingSettings: [String: Any] = [
      "enableWorkflows": true,
      "env": ["ANTHROPIC_MODEL": "claude-opus-4-6"],
      "hooks": [
        "PreToolUse": [
          [
            "matcher": "*",
            "hooks": [
              ["type": "command", "command": "/usr/local/bin/third-party-hook --source claude"]
            ],
          ]
        ]
      ],
    ]
    let existingData = try JSONSerialization.data(withJSONObject: existingSettings, options: [.prettyPrinted])
    try existingData.write(to: settingsURL)

    let installer = OlloClaudeHooksInstaller(
      settingsFileURL: settingsURL,
      supportDirectoryURL: supportDir,
      routeFileURL: routeURL,
      executablePath: "/Applications/Ollo.app/Contents/MacOS/Ollo"
    )

    try installer.install()
    XCTAssertTrue(installer.isInstalled())
    XCTAssertTrue(FileManager.default.fileExists(atPath: installer.backupFileURL.path))

    // Idempotent second install should not duplicate Ollo entries.
    try installer.install()

    let afterInstall = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL)) as? [String: Any]
    )
    XCTAssertEqual(afterInstall["enableWorkflows"] as? Bool, true)
    XCTAssertEqual((afterInstall["env"] as? [String: String])?["ANTHROPIC_MODEL"], "claude-opus-4-6")

    let hooks = try XCTUnwrap(afterInstall["hooks"] as? [String: Any])
    let preToolGroups = try XCTUnwrap(hooks["PreToolUse"] as? [[String: Any]])
    XCTAssertEqual(preToolGroups.count, 2)
    let firstCmd = ((preToolGroups[0]["hooks"] as? [[String: Any]])?.first?["command"] as? String) ?? ""
    XCTAssertTrue(firstCmd.contains("third-party-hook"))
    let secondCmd = ((preToolGroups[1]["hooks"] as? [[String: Any]])?.first?["command"] as? String) ?? ""
    XCTAssertTrue(secondCmd.contains("--provider claude"))
    XCTAssertTrue(secondCmd.contains(OlloClaudeHooksInstaller.ownerMarker))

    let permGroups = try XCTUnwrap(hooks["PermissionRequest"] as? [[String: Any]])
    let permEntry = try XCTUnwrap((permGroups.first?["hooks"] as? [[String: Any]])?.first)
    XCTAssertEqual(permEntry["timeout"] as? Int, 60)

    try installer.uninstall()
    XCTAssertFalse(installer.isInstalled())

    let afterUninstall = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL)) as? [String: Any]
    )
    XCTAssertEqual(afterUninstall["enableWorkflows"] as? Bool, true)
    let remainingHooks = try XCTUnwrap(afterUninstall["hooks"] as? [String: Any])
    let remainingPreTool = try XCTUnwrap(remainingHooks["PreToolUse"] as? [[String: Any]])
    XCTAssertEqual(remainingPreTool.count, 1)
    XCTAssertNil(remainingHooks["PermissionRequest"])
  }

  func testClaudeHistoryReaderParsesTranscriptMetadataTodoWriteAndRecentSessions() throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("ollo-claude-history-\(UUID().uuidString)", isDirectory: true)
    let projectDir = tempDir
      .appendingPathComponent("projects", isDirectory: true)
      .appendingPathComponent("-Users-example-Documents-Ollo", isDirectory: true)
    try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let sid = "00000000-0000-4000-8000-000000000007"
    let now = Date()
    let isoNow = ISO8601DateFormatter().string(from: now)
    let transcriptURL = projectDir.appendingPathComponent("\(sid).jsonl")

    let activeLines = [
      #"{"type":"user","sessionId":"\#(sid)","cwd":"/Users/example/Documents/Ollo","isSidechain":false,"timestamp":"\#(isoNow)","message":{"role":"user","content":"帮我给 Agent 接入 Claude"}}"#,
      #"{"type":"user","sessionId":"\#(sid)","cwd":"/Users/example/Documents/Ollo","isSidechain":true,"timestamp":"\#(isoNow)","message":{"role":"user","content":"子代理提示词不应覆盖主对话"}}"#,
      #"{"type":"assistant","sessionId":"\#(sid)","cwd":"/Users/example/Documents/Ollo","isSidechain":false,"timestamp":"\#(isoNow)","message":{"model":"claude-opus-5-5","stop_reason":"tool_use","content":[{"type":"text","text":"正在读取 Agent 相关代码。"},{"type":"tool_use","id":"tu_todo","name":"TodoWrite","input":{"todos":[{"status":"completed","content":"盘点接入点"},{"status":"in_progress","content":"实现 Hook"},{"status":"pending","content":"运行测试"}]}},{"type":"tool_use","id":"tu_read","name":"Read","input":{"file_path":"/Users/example/Documents/Ollo/Ollo/Agent/OlloAgentStore.swift"}}]}}"#,
    ].joined(separator: "\n") + "\n"
    try Data(activeLines.utf8).write(to: transcriptURL)

    let activeState = try XCTUnwrap(
      OlloClaudeHistoryReader.parseTranscriptFile(at: transcriptURL, fallbackModifiedAt: now)
    )
    XCTAssertEqual(activeState.sessionID, sid)
    XCTAssertEqual(activeState.workspaceName, "Ollo")
    XCTAssertEqual(activeState.modelName, "claude-opus-5-5")
    XCTAssertEqual(activeState.latestUserPrompt, "帮我给 Agent 接入 Claude")
    XCTAssertEqual(activeState.latestFocus, "正在读取 Agent 相关代码。")
    XCTAssertEqual(activeState.planProgress?.completed, 1)
    XCTAssertEqual(activeState.planProgress?.inProgress, 1)
    XCTAssertEqual(activeState.planProgress?.pending, 1)
    XCTAssertEqual(activeState.activeToolName, "Read")
    XCTAssertEqual(activeState.activeToolDetail, "Read OlloAgentStore.swift")
    XCTAssertTrue(activeState.isTurnActive)

    let doneLines = activeLines + [
      #"{"type":"user","sessionId":"\#(sid)","isSidechain":false,"timestamp":"\#(isoNow)","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"tu_read","content":"ok"}]}}"#,
      #"{"type":"assistant","sessionId":"\#(sid)","isSidechain":false,"timestamp":"\#(isoNow)","uuid":"msg-final","message":{"model":"claude-opus-5-5","stop_reason":"end_turn","content":[{"type":"text","text":"已完成 Claude 适配。"}]}}"#,
      #"{"type":"summary","sessionId":"\#(sid)","summary":"Agent 接入 Claude"}"#,
    ].joined(separator: "\n") + "\n"
    try Data(doneLines.utf8).write(to: transcriptURL)

    let meta = OlloClaudeHistoryReader.readMetadata(
      sessionID: sid,
      transcriptHint: transcriptURL.path,
      claudeRoot: tempDir
    )
    XCTAssertEqual(meta.title, "Agent 接入 Claude")
    XCTAssertEqual(meta.latestReply, "已完成 Claude 适配。")

    let scanned = OlloClaudeHistoryReader.scanRecentSessions(maxAge: 600, claudeRoot: tempDir, now: now)
    XCTAssertEqual(scanned.count, 1)
    XCTAssertFalse(scanned[0].isTurnActive)
    XCTAssertEqual(scanned[0].title, "Agent 接入 Claude")
  }

  @MainActor
  func testAgentStoreHandlesClaudeHooksApprovalAndFailureLifecycle() {
    let suite = "app.ollo.tests.claude.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    var playedCues: [OlloAgentSoundCue] = []
    let store = OlloAgentStore(
      userDefaults: defaults,
      enableLiveSideEffects: false,
      soundPlayer: { playedCues.append($0) }
    )
    store.isClaudeEnabled = true
    store.enablesInNotchApproval = true
    store.autoExpandForApproval = true

    var expandedIDs: [String] = []
    store.onNewPendingInteraction = { expandedIDs.append($0) }

    let sid = "00000000-0000-4000-8000-000000000007"
    let now = Date().timeIntervalSince1970

    func claudeMsg(
      event: String,
      prompt: String? = nil,
      toolCallId: String? = nil,
      toolName: String? = nil,
      toolSummary: String? = nil,
      toolError: String? = nil,
      planStatuses: [String]? = nil,
      approvalRequestId: String? = nil,
      approvalTarget: String? = nil,
      finalAssistantMessage: String? = nil,
      error: String? = nil,
      offset: Double = 0
    ) -> OlloAgentHookMessage {
      OlloAgentHookMessage(
        token: "",
        provider: "claude",
        event: event,
        conversationId: sid,
        workspacePath: "/Users/example/Documents/Ollo",
        transcriptPath: nil,
        modelName: "claude-opus-5-5",
        lastUserInput: prompt,
        finalAssistantMessage: finalAssistantMessage,
        toolCallId: toolCallId,
        toolName: toolName,
        toolSummary: toolSummary,
        toolError: toolError,
        planStatuses: planStatuses,
        approvalRequestId: approvalRequestId,
        approvalTarget: approvalTarget,
        stepIdx: nil,
        invocationNum: nil,
        terminationReason: nil,
        fullyIdle: nil,
        error: error,
        timestamp: now + offset
      )
    }

    store.handleHookEvent(claudeMsg(event: "UserPromptSubmit", prompt: "运行单测并修复"))
    XCTAssertEqual(store.claudeConnectionStatus, .connected)
    XCTAssertEqual(store.visibleSessions.count, 1)
    XCTAssertEqual(store.visibleSessions.first?.provider, .claude)
    XCTAssertEqual(store.visibleSessions.first?.phase, .thinking)

    store.handleHookEvent(
      claudeMsg(
        event: "PreToolUse",
        toolCallId: "tu_1",
        toolName: "TodoWrite",
        planStatuses: ["completed", "in_progress", "pending"],
        offset: 1
      )
    )
    XCTAssertEqual(store.visibleSessions.first?.planProgress?.completed, 1)
    XCTAssertEqual(store.visibleSessions.first?.planProgress?.total, 3)

    var receivedDecision: String?
    store.handleHookApprovalRequest(
      claudeMsg(
        event: "PermissionRequest",
        toolName: "Bash",
        toolSummary: "xcodebuild test",
        approvalRequestId: "req-claude-1",
        approvalTarget: "xcodebuild test -scheme Ollo",
        offset: 2
      ),
      respond: { receivedDecision = $0 }
    )
    XCTAssertEqual(store.visibleSessions.first?.phase, .waitingApproval)
    XCTAssertEqual(expandedIDs, [sid])

    store.respondToApproval(sessionID: sid, allow: true)
    XCTAssertEqual(receivedDecision, "allow")
    XCTAssertEqual(store.visibleSessions.first?.phase, .thinking)
    XCTAssertNil(store.visibleSessions.first?.pendingInteraction)

    store.handleHookEvent(
      claudeMsg(event: "PreToolUse", toolCallId: "tu_bash", toolName: "Bash", toolSummary: "swift test", offset: 3)
    )
    XCTAssertEqual(store.visibleSessions.first?.phase, .runningTool(name: "Bash", detail: "swift test"))

    store.handleHookEvent(
      claudeMsg(event: "PostToolUseFailure", toolCallId: "tu_bash", toolName: "Bash", toolError: "exit code 1", offset: 4)
    )
    XCTAssertEqual(store.visibleSessions.first?.phase, .thinking)
    XCTAssertTrue(store.visibleSessions.first?.traces.contains(where: { $0.kind == .error }) == true)

    store.handleHookEvent(
      claudeMsg(event: "Stop", finalAssistantMessage: "测试已通过", offset: 5)
    )
    XCTAssertEqual(store.visibleSessions.first?.phase, .completed)
    XCTAssertEqual(store.visibleSessions.first?.finalResponse, "测试已通过")
    XCTAssertTrue(playedCues.contains(.sessionCompleted))

    // Subsequent turn ending with StopFailure classifies as `.failed`
    store.handleHookEvent(claudeMsg(event: "UserPromptSubmit", prompt: "再次尝试", offset: 6))
    XCTAssertEqual(store.visibleSessions.first?.phase, .thinking)
    store.handleHookEvent(claudeMsg(event: "StopFailure", error: "API rate limit", offset: 7))
    XCTAssertEqual(store.visibleSessions.first?.phase, .failed("API rate limit"))
    XCTAssertTrue(playedCues.contains(.sessionError))
  }

  func testClaudeDesktopAXBridgeParsesChatURLTitleStopButtonAndModel() throws {
    let chatURL = try XCTUnwrap(URL(string: "https://claude.ai/chat/123e4567-e89b-12d3-a456-426614174000"))
    XCTAssertEqual(
      OlloClaudeDesktopAXBridge.extractChatUUID(from: chatURL),
      "123e4567-e89b-12d3-a456-426614174000"
    )
    let newURL = try XCTUnwrap(URL(string: "https://claude.ai/new"))
    XCTAssertNil(OlloClaudeDesktopAXBridge.extractChatUUID(from: newURL))
    let otherURL = try XCTUnwrap(URL(string: "https://example.com/chat/123e4567-e89b-12d3-a456-426614174000"))
    XCTAssertNil(OlloClaudeDesktopAXBridge.extractChatUUID(from: otherURL))

    XCTAssertEqual(OlloClaudeDesktopAXBridge.cleanWindowTitle("示例对话标题 - Claude"), "示例对话标题")
    XCTAssertEqual(OlloClaudeDesktopAXBridge.cleanWindowTitle("Claude"), "")

    XCTAssertTrue(OlloClaudeDesktopAXBridge.isStopGeneratingButton(label: "Stop response"))
    XCTAssertTrue(OlloClaudeDesktopAXBridge.isStopGeneratingButton(label: "停止回复"))
    XCTAssertFalse(OlloClaudeDesktopAXBridge.isStopGeneratingButton(label: "Send message"))

    XCTAssertEqual(OlloClaudeDesktopAXBridge.extractModelName(from: "Sonnet 5.5"), "Sonnet 5.5")
    XCTAssertEqual(OlloClaudeDesktopAXBridge.extractModelName(from: "Claude Opus 4.6"), "Claude Opus 4.6")
    XCTAssertNil(OlloClaudeDesktopAXBridge.extractModelName(from: "Share"))
  }

  @MainActor
  func testAgentStoreTracksClaudeDesktopChatGeneratingToCompletedLifecycle() {
    let suite = "app.ollo.tests.claudechat.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    var playedCues: [OlloAgentSoundCue] = []
    let store = OlloAgentStore(
      userDefaults: defaults,
      enableLiveSideEffects: false,
      soundPlayer: { playedCues.append($0) }
    )
    store.isClaudeEnabled = true

    let chatID = "123e4567-e89b-12d3-a456-426614174000"
    let t0 = Date()

    // Discovering an already-idle chat surfaces it without playing a completion sound.
    store.applyClaudeDesktopChatSnapshot(
      OlloClaudeDesktopChatSnapshot(
        sessionID: chatID,
        title: "示例对话标题",
        modelName: "Sonnet 5.5",
        lastUserPrompt: "hi",
        latestFocus: nil,
        latestReply: "Hi! 今天有什么我可以帮你的吗？",
        isGenerating: false,
        contentSignature: 101,
        observedAt: t0
      )
    )
    XCTAssertEqual(store.claudeConnectionStatus, .connected)
    XCTAssertEqual(store.visibleSessions.count, 1)
    XCTAssertEqual(store.visibleSessions.first?.provider, .claude)
    XCTAssertEqual(store.visibleSessions.first?.workspaceName, "Chat")
    XCTAssertEqual(store.visibleSessions.first?.phase, .completed)
    XCTAssertTrue(playedCues.isEmpty)

    // User sends a new message -> Stop button appears -> transitions to `.thinking`.
    store.applyClaudeDesktopChatSnapshot(
      OlloClaudeDesktopChatSnapshot(
        sessionID: chatID,
        title: "示例对话标题",
        modelName: "Sonnet 5.5",
        lastUserPrompt: "Hello, how is the build going?",
        latestFocus: "正在思考并回复…",
        latestReply: "Hi! 今天有什么我可以帮你的吗？",
        isGenerating: true,
        contentSignature: 102,
        observedAt: t0.addingTimeInterval(2)
      )
    )
    XCTAssertEqual(store.visibleSessions.first?.phase, .thinking)
    XCTAssertEqual(store.visibleSessions.first?.isTurnTerminal, false)
    XCTAssertEqual(store.visibleSessions.first?.lastUserPrompt, "Hello, how is the build going?")

    // Stop button disappears -> transitions to `.completed` and plays completion cue once.
    store.applyClaudeDesktopChatSnapshot(
      OlloClaudeDesktopChatSnapshot(
        sessionID: chatID,
        title: "示例对话标题",
        modelName: "Sonnet 5.5",
        lastUserPrompt: "Hello, how is the build going?",
        latestFocus: nil,
        latestReply: "Not much, just here waiting for you!",
        isGenerating: false,
        contentSignature: 103,
        observedAt: t0.addingTimeInterval(5)
      )
    )
    XCTAssertEqual(store.visibleSessions.first?.phase, .completed)
    XCTAssertEqual(store.visibleSessions.first?.isTurnTerminal, true)
    XCTAssertEqual(store.visibleSessions.first?.finalResponse, "Not much, just here waiting for you!")
    XCTAssertEqual(playedCues, [.sessionCompleted])
  }

  func testMultiProviderInstallersInstallPreserveExistingAndUninstallCleanly() throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("ollo-multi-installers-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let routeURL = tempDir.appendingPathComponent("route.json")
    let exePath = "/Applications/Ollo.app/Contents/MacOS/Ollo"

    // 1. Cursor (`~/.cursor/hooks.json`)
    let cursorURL = tempDir.appendingPathComponent(".cursor/hooks.json")
    try FileManager.default.createDirectory(at: cursorURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let cursorExisting = try JSONSerialization.data(withJSONObject: [
      "version": 1,
      "hooks": ["stop": [["command": "/usr/local/bin/custom-cursor-stop"]]],
    ])
    try cursorExisting.write(to: cursorURL)
    let cursorInstaller = OlloCursorHooksInstaller(
      hooksFileURL: cursorURL,
      supportDirectoryURL: tempDir.appendingPathComponent("support/cursor"),
      routeFileURL: routeURL,
      executablePath: exePath
    )
    try cursorInstaller.install()
    try cursorInstaller.install() // idempotent
    XCTAssertTrue(cursorInstaller.isInstalled())
    let cursorAfter = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: cursorURL)) as? [String: Any])
    XCTAssertEqual(cursorAfter["version"] as? Int, 1)
    let cursorStops = try XCTUnwrap((cursorAfter["hooks"] as? [String: Any])?["stop"] as? [[String: Any]])
    XCTAssertEqual(cursorStops.count, 2)
    try cursorInstaller.uninstall()
    XCTAssertFalse(cursorInstaller.isInstalled())
    let cursorAfterUninstall = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: cursorURL)) as? [String: Any])
    let cursorRemainingStops = try XCTUnwrap((cursorAfterUninstall["hooks"] as? [String: Any])?["stop"] as? [[String: Any]])
    XCTAssertEqual(cursorRemainingStops.count, 1)

    // 2. Windsurf (`~/.codeium/windsurf/hooks.json`)
    let windsurfURL = tempDir.appendingPathComponent(".codeium/windsurf/hooks.json")
    let windsurfInstaller = OlloWindsurfHooksInstaller(
      hooksFileURL: windsurfURL,
      supportDirectoryURL: tempDir.appendingPathComponent("support/windsurf"),
      routeFileURL: routeURL,
      executablePath: exePath
    )
    try windsurfInstaller.install()
    XCTAssertTrue(windsurfInstaller.isInstalled())
    let wsObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: windsurfURL)) as? [String: Any])
    let wsPreRun = try XCTUnwrap((wsObj["hooks"] as? [String: Any])?["pre_run_command"] as? [[String: Any]])
    XCTAssertEqual(wsPreRun.first?["show_output"] as? Bool, false)
    try windsurfInstaller.uninstall()
    XCTAssertFalse(windsurfInstaller.isInstalled())

    // 3. Gemini CLI (`~/.gemini/settings.json`)
    let geminiURL = tempDir.appendingPathComponent(".gemini/settings.json")
    try FileManager.default.createDirectory(at: geminiURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONSerialization.data(withJSONObject: ["theme": "Default"]).write(to: geminiURL)
    let geminiInstaller = OlloGeminiCLIHooksInstaller(
      settingsFileURL: geminiURL,
      supportDirectoryURL: tempDir.appendingPathComponent("support/gemini"),
      routeFileURL: routeURL,
      executablePath: exePath
    )
    try geminiInstaller.install()
    XCTAssertTrue(geminiInstaller.isInstalled())
    let geminiObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: geminiURL)) as? [String: Any])
    XCTAssertEqual(geminiObj["theme"] as? String, "Default")
    let beforeTool = try XCTUnwrap((geminiObj["hooks"] as? [String: Any])?["BeforeTool"] as? [[String: Any]])
    let beforeToolEntry = try XCTUnwrap((beforeTool.first?["hooks"] as? [[String: Any]])?.first)
    XCTAssertEqual(beforeToolEntry["timeout"] as? Int, 3000)
    try geminiInstaller.uninstall()
    XCTAssertFalse(geminiInstaller.isInstalled())
    let geminiClean = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: geminiURL)) as? [String: Any])
    XCTAssertEqual(geminiClean["theme"] as? String, "Default")
    XCTAssertNil(geminiClean["hooks"])

    // 4. OpenCode (`~/.config/opencode/plugins/ollo-agent-bridge.js`)
    let openCodeURL = tempDir.appendingPathComponent(".config/opencode/plugins/ollo-agent-bridge.js")
    let openCodeInstaller = OlloOpenCodePluginInstaller(
      pluginFileURL: openCodeURL,
      routeFileURL: routeURL,
      executablePath: exePath
    )
    try openCodeInstaller.install()
    XCTAssertTrue(openCodeInstaller.isInstalled())
    let jsSource = try String(contentsOf: openCodeURL, encoding: .utf8)
    XCTAssertTrue(jsSource.contains(OlloOpenCodePluginInstaller.ownerMarker))
    XCTAssertTrue(jsSource.contains("\"permission.ask\""))
    XCTAssertTrue(jsSource.contains("\"tool.execute.before\""))
    try openCodeInstaller.uninstall()
    XCTAssertFalse(openCodeInstaller.isInstalled())
    XCTAssertFalse(FileManager.default.fileExists(atPath: openCodeURL.path))
  }

  @MainActor
  func testHookCLINormalizesCursorWindsurfGeminiAndOpenCodePayloads() throws {
    // Cursor
    let cursorRes = try XCTUnwrap(
      OlloAgentHookCLI.normalizeHookPayload(
        [
          "conversation_id": "cursor-conv-1",
          "workspace_roots": ["/Users/example/Documents/Ollo"],
          "command": "swift test",
        ],
        provider: "cursor",
        fallbackEvent: "beforeShellExecution",
        token: "tok"
      )
    )
    XCTAssertEqual(cursorRes.message.event, "PreToolUse")
    XCTAssertEqual(cursorRes.message.toolName, "shell")
    XCTAssertEqual(cursorRes.message.toolSummary, "swift test")
    XCTAssertEqual(cursorRes.message.workspacePath, "/Users/example/Documents/Ollo")
    XCTAssertEqual(
      OlloAgentHookCLI.neutralOutputString(for: "beforeShellExecution", provider: "cursor"),
      "{\"continue\":true,\"permission\":\"allow\"}\n"
    )

    // Windsurf Cascade
    let wsRes = try XCTUnwrap(
      OlloAgentHookCLI.normalizeHookPayload(
        [
          "agent_action_name": "pre_run_command",
          "trajectory_id": "ws-traj-1",
          "execution_id": "exec-9",
          "model_name": "SWE-1.5",
          "tool_info": ["command_line": "npm run build", "cwd": "/Users/example/Documents/WebApp"],
        ],
        provider: "windsurf",
        fallbackEvent: "pre_run_command",
        token: "tok"
      )
    )
    XCTAssertEqual(wsRes.message.event, "PreToolUse")
    XCTAssertEqual(wsRes.message.conversationId, "ws-traj-1")
    XCTAssertEqual(wsRes.message.turnId, "exec-9")
    XCTAssertEqual(wsRes.message.toolName, "run_command")
    XCTAssertEqual(wsRes.message.toolSummary, "npm run build")
    XCTAssertEqual(wsRes.message.workspacePath, "/Users/example/Documents/WebApp")

    // Gemini CLI
    let geminiRes = try XCTUnwrap(
      OlloAgentHookCLI.normalizeHookPayload(
        [
          "session_id": "gem-1",
          "hook_event_name": "AfterAgent",
          "cwd": "/Users/example/Documents/Ollo",
          "prompt_response": "全部修改已完成",
        ],
        provider: "gemini-cli",
        fallbackEvent: "AfterAgent",
        token: "tok"
      )
    )
    XCTAssertEqual(geminiRes.message.event, "Stop")
    XCTAssertEqual(geminiRes.message.finalAssistantMessage, "全部修改已完成")
    XCTAssertEqual(
      OlloAgentHookCLI.neutralOutputString(for: "BeforeTool", provider: "gemini-cli"),
      "{\"decision\":\"allow\"}\n"
    )

    // OpenCode interactive approval end-to-end into OlloAgentStore
    let ocRes = try XCTUnwrap(
      OlloAgentHookCLI.normalizeHookPayload(
        [
          "session_id": "ses_abc123",
          "cwd": "/Users/example/Documents/Ollo",
          "tool_name": "bash",
          "tool_input": ["description": "Run tests", "command": "xcodebuild test"],
        ],
        provider: "opencode",
        fallbackEvent: "PermissionRequest",
        token: "tok"
      )
    )
    XCTAssertTrue(ocRes.isInteractiveApproval)
    XCTAssertEqual(ocRes.message.event, "PermissionRequest")

    let suite = "app.ollo.tests.opencode.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = OlloAgentStore(userDefaults: defaults, enableLiveSideEffects: false)
    store.setProviderEnabled(.openCode, true)
    store.enablesInNotchApproval = true

    var decision: String?
    store.handleHookApprovalRequest(ocRes.message) { decision = $0 }
    XCTAssertEqual(store.connectionStatus(for: .openCode), .connected)
    XCTAssertEqual(store.visibleSessions.first?.provider, .openCode)
    XCTAssertEqual(store.visibleSessions.first?.phase, .waitingApproval)

    store.respondToApproval(sessionID: "ses_abc123", allow: true)
    XCTAssertEqual(decision, "allow")
    XCTAssertEqual(store.visibleSessions.first?.phase, .thinking)
  }

  func testAllThirteenAdditionalProviderInstallersRoundTripCleanly() throws {
    let tempHome = FileManager.default.temporaryDirectory
      .appendingPathComponent("ollo-all-13-agents-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempHome) }

    let agInstaller = OlloAntigravityHooksInstaller(
      hooksFileURL: tempHome.appendingPathComponent(".gemini/antigravity/hooks.json"),
      supportDirectoryURL: tempHome.appendingPathComponent("support/ag"),
      socketPath: tempHome.appendingPathComponent("ollo-test.sock").path,
      executablePath: "/Applications/Ollo.app/Contents/MacOS/Ollo"
    )
    let exePath = "/Applications/Ollo.app/Contents/MacOS/Ollo"

    // Pre-seed user files to prove zero-loss preservation on install & uninstall.
    let kimiTomlURL = tempHome.appendingPathComponent(".kimi-code/config.toml")
    try FileManager.default.createDirectory(at: kimiTomlURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let originalKimiToml = "default_model = \"kimi-k2\"\n"
    try Data(originalKimiToml.utf8).write(to: kimiTomlURL)

    let copilotThirdPartyURL = tempHome.appendingPathComponent(".copilot/hooks/other-tool.json")
    try FileManager.default.createDirectory(at: copilotThirdPartyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(#"{"version":1,"hooks":{}}"#.utf8).write(to: copilotThirdPartyURL)

    let zcodeURL = tempHome.appendingPathComponent(".zcode/cli/config.json")
    try FileManager.default.createDirectory(at: zcodeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(#"{"mcpServers":{"demo":{"command":"echo"}}}"#.utf8).write(to: zcodeURL)

    let cases: [(OlloAgentProvider, OlloAgentProviderEdition)] = [
      (.grokBuild, .china),
      (.openClaw, .china),
      (.hermes, .china),
      (.pi, .china),
      (.ohMyPi, .china),
      (.minimaxCode, .china),
      (.kimiCode, .china),
      (.deepseekHarness, .china),
      (.copilotCLI, .china),
      (.workBuddy, .china),
      (.workBuddy, .international),
      (.codeBuddyCLI, .china),
      (.zcode, .china),
      (.qoderCLI, .china),
      (.qoderCLI, .international),
    ]

    for (provider, edition) in cases {
      let installer = OlloAgentInstallerFactory.makeInstaller(
        for: provider,
        edition: edition,
        antigravityInstaller: agInstaller,
        homeDirectory: tempHome,
        executablePath: exePath
      )
      XCTAssertFalse(installer.isInstalled(), "Expected clean initial state for \(provider.rawValue)/\(edition.rawValue)")
      try installer.install()
      XCTAssertTrue(installer.isInstalled(), "Expected installed after install() for \(provider.rawValue)/\(edition.rawValue)")
      try installer.install() // idempotent
      XCTAssertTrue(installer.isInstalled(), "Expected idempotent install for \(provider.rawValue)/\(edition.rawValue)")
      try installer.uninstall()
      XCTAssertFalse(installer.isInstalled(), "Expected clean uninstall for \(provider.rawValue)/\(edition.rawValue)")
    }

    // Verify all pre-existing user files remained intact.
    XCTAssertEqual(try String(contentsOf: kimiTomlURL, encoding: .utf8), originalKimiToml)
    XCTAssertTrue(FileManager.default.fileExists(atPath: copilotThirdPartyURL.path))
    let zcodeAfter = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: zcodeURL)) as? [String: Any])
    XCTAssertNotNil(zcodeAfter["mcpServers"])
    XCTAssertNil(zcodeAfter["hooks"])
  }

  @MainActor
  func testHookCLINormalizesCopilotHermesPiAndStoreEditionSwitching() throws {
    // GitHub Copilot CLI camelCase fields + JSON-string toolArgs
    let copilotTool = try XCTUnwrap(
      OlloAgentHookCLI.normalizeHookPayload(
        [
          "sessionId": "copilot-sess-1",
          "cwd": "/Users/example/Documents/Ollo",
          "toolName": "bash",
          "toolArgs": #"{"command":"git status"}"#,
        ],
        provider: "copilot-cli",
        fallbackEvent: "preToolUse",
        token: "tok"
      )
    )
    XCTAssertEqual(copilotTool.message.event, "PreToolUse")
    XCTAssertEqual(copilotTool.message.toolName, "bash")
    XCTAssertEqual(copilotTool.message.toolSummary, "git status")

    let copilotStop = try XCTUnwrap(
      OlloAgentHookCLI.normalizeHookPayload(
        ["sessionId": "copilot-sess-1", "error": "network timeout"],
        provider: "copilot-cli",
        fallbackEvent: "errorOccurred",
        token: "tok"
      )
    )
    XCTAssertEqual(copilotStop.message.event, "StopFailure")

    // Hermes snake_case lifecycle events
    let hermesPre = try XCTUnwrap(
      OlloAgentHookCLI.normalizeHookPayload(
        ["session_id": "hermes-1", "tool_name": "read_file", "tool_input": ["path": "/tmp/a.swift"]],
        provider: "hermes",
        fallbackEvent: "pre_tool_call",
        token: "tok"
      )
    )
    XCTAssertEqual(hermesPre.message.event, "PreToolUse")
    XCTAssertEqual(hermesPre.message.toolSummary, "read_file a.swift")

    // Grok Build interactive approval
    let grokApproval = try XCTUnwrap(
      OlloAgentHookCLI.normalizeHookPayload(
        ["session_id": "grok-1", "tool_name": "Bash", "tool_input": ["command": "rm -rf /tmp/test"]],
        provider: "grok-build",
        fallbackEvent: "PermissionRequest",
        token: "tok"
      )
    )
    XCTAssertTrue(grokApproval.isInteractiveApproval)

    // Store edition switching for WorkBuddy & Qoder CLI
    let suite = "app.ollo.tests.editions.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = OlloAgentStore(userDefaults: defaults, enableLiveSideEffects: false)

    XCTAssertEqual(store.edition(for: .qoderCLI), .china)
    XCTAssertTrue(store.hooksFilePath(for: .qoderCLI).contains(".qoder-cn/settings.json"))
    store.setEdition(.international, for: .qoderCLI)
    XCTAssertEqual(store.edition(for: .qoderCLI), .international)
    XCTAssertTrue(store.hooksFilePath(for: .qoderCLI).contains(".qoder/settings.json"))

    XCTAssertEqual(store.edition(for: .workBuddy), .china)
    XCTAssertTrue(store.hooksFilePath(for: .workBuddy).contains(".workbuddy/settings.json"))
    store.setEdition(.international, for: .workBuddy)
    XCTAssertEqual(store.edition(for: .workBuddy), .international)
    XCTAssertTrue(store.hooksFilePath(for: .workBuddy).contains(".workbuddy-ai/settings.json"))
  }

  private func makeHook(
    event: String,
    sessionID: String,
    workspacePath: String? = nil,
    modelName: String? = nil,
    lastUserInput: String? = nil,
    toolCallId: String? = nil,
    toolName: String? = nil,
    toolSummary: String? = nil,
    stepIdx: Int? = nil,
    invocationNum: Int? = nil,
    terminationReason: String? = nil,
    fullyIdle: Bool? = nil,
    error: String? = nil,
    timestamp: Double
  ) -> OlloAgentHookMessage {
    OlloAgentHookMessage(
      token: "",
      provider: "antigravity",
      event: event,
      conversationId: sessionID,
      workspacePath: workspacePath,
      transcriptPath: nil,
      modelName: modelName,
      lastUserInput: lastUserInput,
      toolCallId: toolCallId,
      toolName: toolName,
      toolSummary: toolSummary,
      toolError: nil,
      stepIdx: stepIdx,
      invocationNum: invocationNum,
      terminationReason: terminationReason,
      fullyIdle: fullyIdle,
      error: error,
      timestamp: timestamp
    )
  }
}
