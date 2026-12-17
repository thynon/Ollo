import Foundation

protocol OlloAgentIntegrationInstaller {
  var configFileURL: URL { get }
  func install() throws
  func uninstall() throws
  func isInstalled() -> Bool
}

extension OlloAntigravityHooksInstaller: OlloAgentIntegrationInstaller {
  var configFileURL: URL { hooksFileURL }
}

extension OlloCodexHooksInstaller: OlloAgentIntegrationInstaller {
  var configFileURL: URL { hooksFileURL }
}

extension OlloClaudeHooksInstaller: OlloAgentIntegrationInstaller {
  var configFileURL: URL { settingsFileURL }
}

// MARK: - Shared JSON & Atomic File Helpers

private enum OlloHookInstallerIO {
  static func loadJSONObject(at url: URL, domain: String, displayPath: String) throws -> [String: Any] {
    guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
    let data = try Data(contentsOf: url)
    if data.isEmpty { return [:] }
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw NSError(
        domain: domain,
        code: 2,
        userInfo: [NSLocalizedDescriptionKey: "现有 \(displayPath) 格式无法解析，为保护原配置已停止写入"]
      )
    }
    return object
  }

  static func backupOnce(source: URL, backup: URL, supportDir: URL) throws {
    guard FileManager.default.fileExists(atPath: source.path),
      !FileManager.default.fileExists(atPath: backup.path)
    else { return }
    try FileManager.default.createDirectory(
      at: supportDir,
      withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700]
    )
    let data = try Data(contentsOf: source)
    try atomicWrite(data, to: backup, permissions: 0o600)
  }

  static func saveJSONObject(_ object: [String: Any], to url: URL) throws {
    let dir = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let data = try JSONSerialization.data(
      withJSONObject: object,
      options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    )
    let existingPerms =
      (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
      ?? 0o600
    try atomicWrite(data, to: url, permissions: existingPerms)
  }

  static func atomicWrite(_ data: Data, to url: URL, permissions: Int) throws {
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

  static func shellSingleQuoted(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }

  static func hookCommand(
    executablePath: String,
    routeFileURL: URL,
    provider: OlloAgentProvider,
    event: String,
    ownerMarker: String,
    fallbackJSON: String = "{}"
  ) -> String {
    let exe = shellSingleQuoted(executablePath)
    let route = shellSingleQuoted(routeFileURL.path)
    let escapedFallback = fallbackJSON.replacingOccurrences(of: "%", with: "%%")
    return
      "if [ -x \(exe) ]; then \(exe) \(OlloAgentHookCLI.flag) --provider \(provider.rawValue) --route \(route) --event '\(event)' \(ownerMarker) || printf '\(escapedFallback)\\n'; else printf '\(escapedFallback)\\n'; fi"
  }

  static func defaultSupportDirectory(
    subdir: String,
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
  ) -> URL {
    let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
      .first
      ?? homeDirectory.appendingPathComponent("Library/Application Support", isDirectory: true)
    return appSupport
      .appendingPathComponent("Ollo", isDirectory: true)
      .appendingPathComponent("Integrations", isDirectory: true)
      .appendingPathComponent(subdir, isDirectory: true)
  }
}

// MARK: - Cursor Hooks Installer (`~/.cursor/hooks.json`)

struct OlloCursorHooksInstaller: OlloAgentIntegrationInstaller {
  static let ownerMarker = "--ollo-owner ollo-cursor"
  static let supportedEvents = [
    "beforeSubmitPrompt",
    "beforeShellExecution",
    "beforeMCPExecution",
    "beforeReadFile",
    "afterFileEdit",
    "afterAgentResponse",
    "stop",
  ]
  private static let permissionEvents: Set<String> = [
    "beforeSubmitPrompt",
    "beforeShellExecution",
    "beforeMCPExecution",
    "beforeReadFile",
  ]

  let hooksFileURL: URL
  let supportDirectoryURL: URL
  let routeFileURL: URL
  let executablePath: String

  var configFileURL: URL { hooksFileURL }
  var backupFileURL: URL { supportDirectoryURL.appendingPathComponent("hooks.backup.json") }

  static func production(
    routeFileURL: URL,
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
    executablePath: String = Bundle.main.executablePath ?? ProcessInfo.processInfo.arguments.first ?? ""
  ) -> OlloCursorHooksInstaller {
    OlloCursorHooksInstaller(
      hooksFileURL: homeDirectory
        .appendingPathComponent(".cursor", isDirectory: true)
        .appendingPathComponent("hooks.json"),
      supportDirectoryURL: OlloHookInstallerIO.defaultSupportDirectory(subdir: "cursor", homeDirectory: homeDirectory),
      routeFileURL: routeFileURL,
      executablePath: executablePath
    )
  }

  func install() throws {
    guard !executablePath.isEmpty else {
      throw NSError(domain: "OlloCursorHooksInstaller", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法定位 Ollo 可执行文件路径"])
    }
    var root = try OlloHookInstallerIO.loadJSONObject(at: hooksFileURL, domain: "OlloCursorHooksInstaller", displayPath: "~/.cursor/hooks.json")
    var hooks = (root["hooks"] as? [String: Any]) ?? [:]

    if isExactMatch(in: hooks) && (root["version"] as? Int) == 1 { return }

    try OlloHookInstallerIO.backupOnce(source: hooksFileURL, backup: backupFileURL, supportDir: supportDirectoryURL)
    hooks = removingOwnedHandlers(from: hooks)

    for event in Self.supportedEvents {
      var entries = (hooks[event] as? [[String: Any]]) ?? []
      entries.append([
        "command": commandString(for: event),
        "timeout": 3,
      ])
      hooks[event] = entries
    }

    if root["version"] == nil { root["version"] = 1 }
    root["hooks"] = hooks
    try OlloHookInstallerIO.saveJSONObject(root, to: hooksFileURL)
  }

  func uninstall() throws {
    guard FileManager.default.fileExists(atPath: hooksFileURL.path) else { return }
    var root = try OlloHookInstallerIO.loadJSONObject(at: hooksFileURL, domain: "OlloCursorHooksInstaller", displayPath: "~/.cursor/hooks.json")
    guard let hooks = root["hooks"] as? [String: Any] else { return }
    let cleaned = removingOwnedHandlers(from: hooks)
    if NSDictionary(dictionary: hooks).isEqual(to: cleaned) { return }
    root["hooks"] = cleaned
    try OlloHookInstallerIO.saveJSONObject(root, to: hooksFileURL)
  }

  func isInstalled() -> Bool {
    guard let root = try? OlloHookInstallerIO.loadJSONObject(at: hooksFileURL, domain: "OlloCursorHooksInstaller", displayPath: "~/.cursor/hooks.json"),
      let hooks = root["hooks"] as? [String: Any]
    else { return false }
    return Self.supportedEvents.allSatisfy { event in
      let entries = (hooks[event] as? [[String: Any]]) ?? []
      return entries.contains { owns(command: $0["command"] as? String) }
    }
  }

  private func isExactMatch(in hooks: [String: Any]) -> Bool {
    for event in Self.supportedEvents {
      let entries = (hooks[event] as? [[String: Any]]) ?? []
      let owned = entries.filter { owns(command: $0["command"] as? String) }
      guard owned.count == 1,
        (owned[0]["command"] as? String) == commandString(for: event)
      else { return false }
    }
    return true
  }

  private func removingOwnedHandlers(from hooks: [String: Any]) -> [String: Any] {
    var result: [String: Any] = [:]
    for (event, raw) in hooks {
      guard let entries = raw as? [[String: Any]] else {
        result[event] = raw
        continue
      }
      let kept = entries.filter { !owns(command: $0["command"] as? String) }
      if !kept.isEmpty { result[event] = kept }
    }
    return result
  }

  private func commandString(for event: String) -> String {
    let fallback = Self.permissionEvents.contains(event)
      ? #"{"continue":true,"permission":"allow"}"#
      : "{}"
    return OlloHookInstallerIO.hookCommand(
      executablePath: executablePath,
      routeFileURL: routeFileURL,
      provider: .cursor,
      event: event,
      ownerMarker: Self.ownerMarker,
      fallbackJSON: fallback
    )
  }

  private func owns(command: String?) -> Bool {
    command?.contains(Self.ownerMarker) == true
  }
}

// MARK: - Windsurf Cascade Hooks Installer (`~/.codeium/windsurf/hooks.json`)

struct OlloWindsurfHooksInstaller: OlloAgentIntegrationInstaller {
  static let ownerMarker = "--ollo-owner ollo-windsurf"
  static let supportedEvents = [
    "pre_user_prompt",
    "pre_run_command",
    "post_run_command",
    "pre_read_code",
    "post_read_code",
    "pre_write_code",
    "post_write_code",
    "pre_mcp_tool_use",
    "post_mcp_tool_use",
    "post_cascade_response",
  ]

  let hooksFileURL: URL
  let supportDirectoryURL: URL
  let routeFileURL: URL
  let executablePath: String

  var configFileURL: URL { hooksFileURL }
  var backupFileURL: URL { supportDirectoryURL.appendingPathComponent("hooks.backup.json") }

  static func production(
    routeFileURL: URL,
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
    executablePath: String = Bundle.main.executablePath ?? ProcessInfo.processInfo.arguments.first ?? ""
  ) -> OlloWindsurfHooksInstaller {
    OlloWindsurfHooksInstaller(
      hooksFileURL: homeDirectory
        .appendingPathComponent(".codeium", isDirectory: true)
        .appendingPathComponent("windsurf", isDirectory: true)
        .appendingPathComponent("hooks.json"),
      supportDirectoryURL: OlloHookInstallerIO.defaultSupportDirectory(subdir: "windsurf", homeDirectory: homeDirectory),
      routeFileURL: routeFileURL,
      executablePath: executablePath
    )
  }

  func install() throws {
    guard !executablePath.isEmpty else {
      throw NSError(domain: "OlloWindsurfHooksInstaller", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法定位 Ollo 可执行文件路径"])
    }
    var root = try OlloHookInstallerIO.loadJSONObject(at: hooksFileURL, domain: "OlloWindsurfHooksInstaller", displayPath: "~/.codeium/windsurf/hooks.json")
    var hooks = (root["hooks"] as? [String: Any]) ?? [:]

    if isExactMatch(in: hooks) { return }

    try OlloHookInstallerIO.backupOnce(source: hooksFileURL, backup: backupFileURL, supportDir: supportDirectoryURL)
    hooks = removingOwnedHandlers(from: hooks)

    for event in Self.supportedEvents {
      var entries = (hooks[event] as? [[String: Any]]) ?? []
      entries.append([
        "command": commandString(for: event),
        "show_output": false,
      ])
      hooks[event] = entries
    }

    root["hooks"] = hooks
    try OlloHookInstallerIO.saveJSONObject(root, to: hooksFileURL)
  }

  func uninstall() throws {
    guard FileManager.default.fileExists(atPath: hooksFileURL.path) else { return }
    var root = try OlloHookInstallerIO.loadJSONObject(at: hooksFileURL, domain: "OlloWindsurfHooksInstaller", displayPath: "~/.codeium/windsurf/hooks.json")
    guard let hooks = root["hooks"] as? [String: Any] else { return }
    let cleaned = removingOwnedHandlers(from: hooks)
    if NSDictionary(dictionary: hooks).isEqual(to: cleaned) { return }
    root["hooks"] = cleaned
    try OlloHookInstallerIO.saveJSONObject(root, to: hooksFileURL)
  }

  func isInstalled() -> Bool {
    guard let root = try? OlloHookInstallerIO.loadJSONObject(at: hooksFileURL, domain: "OlloWindsurfHooksInstaller", displayPath: "~/.codeium/windsurf/hooks.json"),
      let hooks = root["hooks"] as? [String: Any]
    else { return false }
    return Self.supportedEvents.allSatisfy { event in
      let entries = (hooks[event] as? [[String: Any]]) ?? []
      return entries.contains { owns(command: $0["command"] as? String) }
    }
  }

  private func isExactMatch(in hooks: [String: Any]) -> Bool {
    for event in Self.supportedEvents {
      let entries = (hooks[event] as? [[String: Any]]) ?? []
      let owned = entries.filter { owns(command: $0["command"] as? String) }
      guard owned.count == 1,
        (owned[0]["command"] as? String) == commandString(for: event)
      else { return false }
    }
    return true
  }

  private func removingOwnedHandlers(from hooks: [String: Any]) -> [String: Any] {
    var result: [String: Any] = [:]
    for (event, raw) in hooks {
      guard let entries = raw as? [[String: Any]] else {
        result[event] = raw
        continue
      }
      let kept = entries.filter { !owns(command: $0["command"] as? String) }
      if !kept.isEmpty { result[event] = kept }
    }
    return result
  }

  private func commandString(for event: String) -> String {
    OlloHookInstallerIO.hookCommand(
      executablePath: executablePath,
      routeFileURL: routeFileURL,
      provider: .windsurf,
      event: event,
      ownerMarker: Self.ownerMarker
    )
  }

  private func owns(command: String?) -> Bool {
    command?.contains(Self.ownerMarker) == true
  }
}

// MARK: - Gemini CLI Hooks Installer (`~/.gemini/settings.json`)

struct OlloGeminiCLIHooksInstaller: OlloAgentIntegrationInstaller {
  static let ownerMarker = "--ollo-owner ollo-gemini-cli"
  static let supportedEvents = [
    "SessionStart",
    "BeforeAgent",
    "BeforeTool",
    "AfterTool",
    "AfterAgent",
    "PreCompress",
    "SessionEnd",
  ]

  let settingsFileURL: URL
  let supportDirectoryURL: URL
  let routeFileURL: URL
  let executablePath: String

  var configFileURL: URL { settingsFileURL }
  var backupFileURL: URL { supportDirectoryURL.appendingPathComponent("settings.backup.json") }

  static func production(
    routeFileURL: URL,
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
    executablePath: String = Bundle.main.executablePath ?? ProcessInfo.processInfo.arguments.first ?? ""
  ) -> OlloGeminiCLIHooksInstaller {
    OlloGeminiCLIHooksInstaller(
      settingsFileURL: homeDirectory
        .appendingPathComponent(".gemini", isDirectory: true)
        .appendingPathComponent("settings.json"),
      supportDirectoryURL: OlloHookInstallerIO.defaultSupportDirectory(subdir: "gemini-cli", homeDirectory: homeDirectory),
      routeFileURL: routeFileURL,
      executablePath: executablePath
    )
  }

  func install() throws {
    guard !executablePath.isEmpty else {
      throw NSError(domain: "OlloGeminiCLIHooksInstaller", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法定位 Ollo 可执行文件路径"])
    }
    var root = try OlloHookInstallerIO.loadJSONObject(at: settingsFileURL, domain: "OlloGeminiCLIHooksInstaller", displayPath: "~/.gemini/settings.json")
    var hooks = (root["hooks"] as? [String: Any]) ?? [:]

    if isExactMatch(in: hooks) { return }

    try OlloHookInstallerIO.backupOnce(source: settingsFileURL, backup: backupFileURL, supportDir: supportDirectoryURL)
    hooks = removingOwnedHandlers(from: hooks)

    for event in Self.supportedEvents {
      var groups = (hooks[event] as? [[String: Any]]) ?? []
      groups.append([
        "matcher": "*",
        "hooks": [
          [
            "name": "ollo-gemini-\(event.lowercased())",
            "type": "command",
            "command": commandString(for: event),
            "timeout": 3000,
          ]
        ],
      ])
      hooks[event] = groups
    }

    root["hooks"] = hooks
    try OlloHookInstallerIO.saveJSONObject(root, to: settingsFileURL)
  }

  func uninstall() throws {
    guard FileManager.default.fileExists(atPath: settingsFileURL.path) else { return }
    var root = try OlloHookInstallerIO.loadJSONObject(at: settingsFileURL, domain: "OlloGeminiCLIHooksInstaller", displayPath: "~/.gemini/settings.json")
    guard let hooks = root["hooks"] as? [String: Any] else { return }
    let cleaned = removingOwnedHandlers(from: hooks)
    if NSDictionary(dictionary: hooks).isEqual(to: cleaned) { return }
    if cleaned.isEmpty {
      root.removeValue(forKey: "hooks")
    } else {
      root["hooks"] = cleaned
    }
    try OlloHookInstallerIO.saveJSONObject(root, to: settingsFileURL)
  }

  func isInstalled() -> Bool {
    guard let root = try? OlloHookInstallerIO.loadJSONObject(at: settingsFileURL, domain: "OlloGeminiCLIHooksInstaller", displayPath: "~/.gemini/settings.json"),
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
      let owned = groups.flatMap { ($0["hooks"] as? [[String: Any]]) ?? [] }
        .filter { owns(command: $0["command"] as? String) }
      guard owned.count == 1,
        (owned[0]["command"] as? String) == commandString(for: event),
        (owned[0]["timeout"] as? Int) == 3000
      else { return false }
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
        let filtered = entries.filter { !owns(command: $0["command"] as? String) }
        if !filtered.isEmpty {
          var updated = group
          updated["hooks"] = filtered
          keptGroups.append(updated)
        }
      }
      if !keptGroups.isEmpty { result[event] = keptGroups }
    }
    return result
  }

  private func commandString(for event: String) -> String {
    let fallback = event == "BeforeTool" ? #"{"decision":"allow"}"# : "{}"
    return OlloHookInstallerIO.hookCommand(
      executablePath: executablePath,
      routeFileURL: routeFileURL,
      provider: .geminiCLI,
      event: event,
      ownerMarker: Self.ownerMarker,
      fallbackJSON: fallback
    )
  }

  private func owns(command: String?) -> Bool {
    command?.contains(Self.ownerMarker) == true
  }
}

// MARK: - OpenCode Global Plugin Installer (`~/.config/opencode/plugins/ollo-agent-bridge.js`)

struct OlloOpenCodePluginInstaller: OlloAgentIntegrationInstaller {
  static let ownerMarker = "// ollo-owner: ollo-opencode"
  static let pluginFileName = "ollo-agent-bridge.js"

  let pluginFileURL: URL
  let routeFileURL: URL
  let executablePath: String

  var configFileURL: URL { pluginFileURL }

  static func production(
    routeFileURL: URL,
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
    executablePath: String = Bundle.main.executablePath ?? ProcessInfo.processInfo.arguments.first ?? ""
  ) -> OlloOpenCodePluginInstaller {
    OlloOpenCodePluginInstaller(
      pluginFileURL: homeDirectory
        .appendingPathComponent(".config", isDirectory: true)
        .appendingPathComponent("opencode", isDirectory: true)
        .appendingPathComponent("plugins", isDirectory: true)
        .appendingPathComponent(pluginFileName),
      routeFileURL: routeFileURL,
      executablePath: executablePath
    )
  }

  func install() throws {
    guard !executablePath.isEmpty else {
      throw NSError(domain: "OlloOpenCodePluginInstaller", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法定位 Ollo 可执行文件路径"])
    }
    let expected = renderedPluginSource()
    if let current = try? String(contentsOf: pluginFileURL, encoding: .utf8), current == expected {
      return
    }
    try FileManager.default.createDirectory(
      at: pluginFileURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try OlloHookInstallerIO.atomicWrite(Data(expected.utf8), to: pluginFileURL, permissions: 0o644)
  }

  func uninstall() throws {
    guard FileManager.default.fileExists(atPath: pluginFileURL.path) else { return }
    if let current = try? String(contentsOf: pluginFileURL, encoding: .utf8),
      current.contains(Self.ownerMarker)
    {
      try FileManager.default.removeItem(at: pluginFileURL)
    }
  }

  func isInstalled() -> Bool {
    guard let current = try? String(contentsOf: pluginFileURL, encoding: .utf8) else { return false }
    return current.contains(Self.ownerMarker)
  }

  func renderedPluginSource() -> String {
    let exeJSON = jsonLiteral(executablePath)
    let routeJSON = jsonLiteral(routeFileURL.path)
    return """
    \(Self.ownerMarker)
    import { spawn } from "node:child_process";

    const OLLO_BIN = \(exeJSON);
    const OLLO_ROUTE = \(routeJSON);

    function emitToOllo(eventName, payload, timeoutMs = 2500) {
      return new Promise((resolve) => {
        try {
          const child = spawn(
            OLLO_BIN,
            ["\(OlloAgentHookCLI.flag)", "--provider", "opencode", "--route", OLLO_ROUTE, "--event", eventName],
            { stdio: ["pipe", "pipe", "ignore"] }
          );
          let out = "";
          const timer = setTimeout(() => {
            try { child.kill("SIGTERM"); } catch {}
            resolve(null);
          }, timeoutMs);
          child.stdout?.on("data", (chunk) => { out += String(chunk); });
          child.on("error", () => { clearTimeout(timer); resolve(null); });
          child.on("close", () => {
            clearTimeout(timer);
            try { resolve(out.trim() ? JSON.parse(out.trim()) : null); } catch { resolve(null); }
          });
          child.stdin?.end(JSON.stringify(payload));
        } catch {
          resolve(null);
        }
      });
    }

    export const OlloAgentBridgePlugin = async ({ directory }) => {
      const cwd = typeof directory === "string" ? directory : process.cwd();
      const sessionMeta = new Map();

      const basePayload = (sessionID) => {
        const meta = sessionMeta.get(sessionID) || {};
        return {
          session_id: sessionID,
          cwd: meta.cwd || cwd,
          model: meta.model,
          prompt: meta.prompt,
        };
      };

      return {
        event: async ({ event }) => {
          if (!event || typeof event.type !== "string") return;
          const props = event.properties || {};
          const sid = props.sessionID || props.info?.sessionID || props.info?.id || "";
          if (!sid) return;

          if (event.type === "session.created") {
            sessionMeta.set(sid, { cwd: props.info?.directory || cwd });
            void emitToOllo("SessionStart", basePayload(sid));
          } else if (event.type === "session.deleted") {
            sessionMeta.delete(sid);
            void emitToOllo("SessionEnd", { session_id: sid, cwd });
          } else if (event.type === "session.status") {
            const st = props.status?.type || props.status;
            if (st === "busy") {
              void emitToOllo("UserPromptSubmit", basePayload(sid));
            } else if (st === "idle") {
              void emitToOllo("Stop", basePayload(sid));
            }
          } else if (event.type === "session.idle") {
            void emitToOllo("Stop", basePayload(sid));
          } else if (event.type === "session.error") {
            const errMsg = props.error?.message || props.error?.data?.message || String(props.error || "error");
            void emitToOllo("StopFailure", { ...basePayload(sid), error: errMsg });
          } else if (event.type === "message.updated" && props.info) {
            const meta = sessionMeta.get(sid) || { cwd };
            if (props.info.modelID) meta.model = props.info.modelID;
            if (props.info.role === "user" && typeof props.info.summary?.title === "string") {
              meta.prompt = props.info.summary.title;
            }
            sessionMeta.set(sid, meta);
          }
        },

        "tool.execute.before": async (input, output) => {
          const sid = input?.sessionID || "";
          if (!sid) return;
          void emitToOllo("PreToolUse", {
            ...basePayload(sid),
            tool_use_id: input.callID,
            tool_name: input.tool,
            tool_input: output?.args || {},
          });
        },

        "tool.execute.after": async (input, output) => {
          const sid = input?.sessionID || "";
          if (!sid) return;
          void emitToOllo("PostToolUse", {
            ...basePayload(sid),
            tool_use_id: input.callID,
            tool_name: input.tool,
            tool_input: output?.args || {},
          });
        },

        "permission.ask": async (perm, out) => {
          const sid = perm?.sessionID || "";
          if (!sid) return;
          const resp = await emitToOllo(
            "PermissionRequest",
            {
              ...basePayload(sid),
              tool_use_id: perm.callID || perm.id,
              tool_name: perm.type || perm.tool || "permission",
              tool_input: {
                description: perm.title || perm.pattern || perm.type || "OpenCode 请求权限",
                ...(perm.metadata || {}),
              },
            },
            60000
          );
          const behavior = resp?.hookSpecificOutput?.decision?.behavior;
          if (behavior === "allow" || behavior === "deny") {
            out.status = behavior;
          }
        },
      };
    };
    """
  }

  private func jsonLiteral(_ value: String) -> String {
    guard let data = try? JSONSerialization.data(withJSONObject: [value]),
      let arr = String(data: data, encoding: .utf8),
      arr.count >= 2
    else { return "\"\"" }
    return String(arr.dropFirst().dropLast())
  }
}

// MARK: - Generic Claude-Style JSON Hooks Installer (Grok Build, MiniMax Code, DeepSeek Harness, WorkBuddy, CodeBuddy CLI, ZCode, Qoder CLI)

struct OlloClaudeStyleJSONHooksInstaller: OlloAgentIntegrationInstaller {
  static let defaultEvents = [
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

  let provider: OlloAgentProvider
  let hooksFileURL: URL
  let supportDirectoryURL: URL
  let routeFileURL: URL
  let executablePath: String
  let displayPath: String
  let setsHooksEnabledFlag: Bool
  let deleteFileIfEmptyOnUninstall: Bool

  var configFileURL: URL { hooksFileURL }
  var backupFileURL: URL { supportDirectoryURL.appendingPathComponent("hooks.backup.json") }
  var ownerMarker: String { "--ollo-owner ollo-\(provider.rawValue)" }

  func install() throws {
    guard !executablePath.isEmpty else {
      throw NSError(
        domain: "OlloClaudeStyleJSONHooksInstaller",
        code: 1,
        userInfo: [NSLocalizedDescriptionKey: "无法定位 Ollo 可执行文件路径"]
      )
    }

    var root = try OlloHookInstallerIO.loadJSONObject(
      at: hooksFileURL,
      domain: "OlloClaudeStyleJSONHooksInstaller",
      displayPath: displayPath
    )
    var hooks = (root["hooks"] as? [String: Any]) ?? [:]

    if isExactMatch(in: hooks) && (!setsHooksEnabledFlag || (hooks["enabled"] as? Bool) == true) {
      return
    }

    try OlloHookInstallerIO.backupOnce(source: hooksFileURL, backup: backupFileURL, supportDir: supportDirectoryURL)
    hooks = removingOwnedHandlers(from: hooks)

    for event in Self.defaultEvents {
      var groups = (hooks[event] as? [[String: Any]]) ?? []
      let timeout = event == "PermissionRequest" ? 60 : 3
      var group: [String: Any] = [
        "hooks": [
          [
            "type": "command",
            "command": commandString(for: event),
            "timeout": timeout,
          ]
        ]
      ]
      if Self.matcherEvents.contains(event) {
        group["matcher"] = "*"
      }
      groups.append(group)
      hooks[event] = groups
    }

    if setsHooksEnabledFlag {
      hooks["enabled"] = true
    }

    root["hooks"] = hooks
    try OlloHookInstallerIO.saveJSONObject(root, to: hooksFileURL)
  }

  func uninstall() throws {
    guard FileManager.default.fileExists(atPath: hooksFileURL.path) else { return }
    var root = try OlloHookInstallerIO.loadJSONObject(
      at: hooksFileURL,
      domain: "OlloClaudeStyleJSONHooksInstaller",
      displayPath: displayPath
    )
    guard let hooks = root["hooks"] as? [String: Any] else { return }
    let cleaned = removingOwnedHandlers(from: hooks)
    if NSDictionary(dictionary: hooks).isEqual(to: cleaned) { return }
    let onlyEnabledKey = cleaned.count == 1 && cleaned["enabled"] != nil
    if cleaned.isEmpty || (setsHooksEnabledFlag && onlyEnabledKey) {
      root.removeValue(forKey: "hooks")
    } else {
      root["hooks"] = cleaned
    }
    if deleteFileIfEmptyOnUninstall && root.isEmpty {
      try FileManager.default.removeItem(at: hooksFileURL)
    } else {
      try OlloHookInstallerIO.saveJSONObject(root, to: hooksFileURL)
    }
  }

  func isInstalled() -> Bool {
    guard let root = try? OlloHookInstallerIO.loadJSONObject(
      at: hooksFileURL,
      domain: "OlloClaudeStyleJSONHooksInstaller",
      displayPath: displayPath
    ),
      let hooks = root["hooks"] as? [String: Any]
    else { return false }
    return Self.defaultEvents.allSatisfy { event in
      let groups = (hooks[event] as? [[String: Any]]) ?? []
      return groups.contains { group in
        let entries = (group["hooks"] as? [[String: Any]]) ?? []
        return entries.contains { owns(command: $0["command"] as? String) }
      }
    }
  }

  private func isExactMatch(in hooks: [String: Any]) -> Bool {
    for event in Self.defaultEvents {
      let groups = (hooks[event] as? [[String: Any]]) ?? []
      let expectedTimeout = event == "PermissionRequest" ? 60 : 3
      let owned = groups.flatMap { ($0["hooks"] as? [[String: Any]]) ?? [] }
        .filter { owns(command: $0["command"] as? String) }
      guard owned.count == 1,
        (owned[0]["command"] as? String) == commandString(for: event),
        (owned[0]["timeout"] as? Int) == expectedTimeout
      else { return false }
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
        let filtered = entries.filter { !owns(command: $0["command"] as? String) }
        if !filtered.isEmpty {
          var updated = group
          updated["hooks"] = filtered
          keptGroups.append(updated)
        }
      }
      if !keptGroups.isEmpty { result[event] = keptGroups }
    }
    return result
  }

  private func commandString(for event: String) -> String {
    OlloHookInstallerIO.hookCommand(
      executablePath: executablePath,
      routeFileURL: routeFileURL,
      provider: provider,
      event: event,
      ownerMarker: ownerMarker
    )
  }

  private func owns(command: String?) -> Bool {
    command?.contains(ownerMarker) == true
  }
}

// MARK: - GitHub Copilot CLI Hooks Installer (`~/.copilot/hooks/ollo-agent.json`)

struct OlloCopilotCLIHooksInstaller: OlloAgentIntegrationInstaller {
  static let ownerMarker = "--ollo-owner ollo-copilot-cli"
  static let supportedEvents = [
    "sessionStart",
    "userPromptSubmitted",
    "preToolUse",
    "postToolUse",
    "agentStop",
    "errorOccurred",
    "sessionEnd",
  ]

  let hooksFileURL: URL
  let routeFileURL: URL
  let executablePath: String

  var configFileURL: URL { hooksFileURL }

  static func production(
    routeFileURL: URL,
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
    executablePath: String = Bundle.main.executablePath ?? ProcessInfo.processInfo.arguments.first ?? ""
  ) -> OlloCopilotCLIHooksInstaller {
    OlloCopilotCLIHooksInstaller(
      hooksFileURL: homeDirectory
        .appendingPathComponent(".copilot", isDirectory: true)
        .appendingPathComponent("hooks", isDirectory: true)
        .appendingPathComponent("ollo-agent.json"),
      routeFileURL: routeFileURL,
      executablePath: executablePath
    )
  }

  func install() throws {
    guard !executablePath.isEmpty else {
      throw NSError(domain: "OlloCopilotCLIHooksInstaller", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法定位 Ollo 可执行文件路径"])
    }
    var hooks: [String: Any] = [:]
    for event in Self.supportedEvents {
      hooks[event] = [
        [
          "name": "ollo-copilot-\(event)",
          "bash": OlloHookInstallerIO.hookCommand(
            executablePath: executablePath,
            routeFileURL: routeFileURL,
            provider: .copilotCLI,
            event: event,
            ownerMarker: Self.ownerMarker
          ),
          "timeout": 5,
          "timeoutSec": 5,
        ]
      ]
    }
    let root: [String: Any] = ["version": 1, "hooks": hooks]
    try OlloHookInstallerIO.saveJSONObject(root, to: hooksFileURL)
  }

  func uninstall() throws {
    guard FileManager.default.fileExists(atPath: hooksFileURL.path) else { return }
    if let text = try? String(contentsOf: hooksFileURL, encoding: .utf8),
      text.contains(Self.ownerMarker)
    {
      try FileManager.default.removeItem(at: hooksFileURL)
    }
  }

  func isInstalled() -> Bool {
    guard let text = try? String(contentsOf: hooksFileURL, encoding: .utf8) else { return false }
    return text.contains(Self.ownerMarker)
  }
}

// MARK: - Kimi Code TOML Hooks Installer (`~/.kimi-code/config.toml`)

struct OlloKimiCodeHooksInstaller: OlloAgentIntegrationInstaller {
  static let beginMarker = "# >>> ollo-kimi-code-hooks >>>"
  static let endMarker = "# <<< ollo-kimi-code-hooks <<<"
  static let ownerMarker = "--ollo-owner ollo-kimi-code"
  static let supportedEvents = [
    "SessionStart",
    "UserPromptSubmit",
    "PreToolUse",
    "PostToolUse",
    "Notification",
    "Stop",
    "SessionEnd",
  ]

  let configTOMLURL: URL
  let supportDirectoryURL: URL
  let routeFileURL: URL
  let executablePath: String

  var configFileURL: URL { configTOMLURL }
  var backupFileURL: URL { supportDirectoryURL.appendingPathComponent("config.backup.toml") }

  static func production(
    routeFileURL: URL,
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
    executablePath: String = Bundle.main.executablePath ?? ProcessInfo.processInfo.arguments.first ?? ""
  ) -> OlloKimiCodeHooksInstaller {
    let kimiRoot: URL
    if let env = ProcessInfo.processInfo.environment["KIMI_CODE_HOME"], !env.isEmpty {
      kimiRoot = URL(fileURLWithPath: env, isDirectory: true)
    } else {
      kimiRoot = homeDirectory.appendingPathComponent(".kimi-code", isDirectory: true)
    }
    return OlloKimiCodeHooksInstaller(
      configTOMLURL: kimiRoot.appendingPathComponent("config.toml"),
      supportDirectoryURL: OlloHookInstallerIO.defaultSupportDirectory(subdir: "kimi-code", homeDirectory: homeDirectory),
      routeFileURL: routeFileURL,
      executablePath: executablePath
    )
  }

  func install() throws {
    guard !executablePath.isEmpty else {
      throw NSError(domain: "OlloKimiCodeHooksInstaller", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法定位 Ollo 可执行文件路径"])
    }
    let existing = (try? String(contentsOf: configTOMLURL, encoding: .utf8)) ?? ""
    let block = renderedTOMLBlock()
    let stripped = strippingOwnedBlock(from: existing)
    let next: String
    if stripped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      next = block + "\n"
    } else {
      let sep = stripped.hasSuffix("\n\n") ? "" : (stripped.hasSuffix("\n") ? "\n" : "\n\n")
      next = stripped + sep + block + "\n"
    }
    if next == existing { return }
    try OlloHookInstallerIO.backupOnce(source: configTOMLURL, backup: backupFileURL, supportDir: supportDirectoryURL)
    try FileManager.default.createDirectory(at: configTOMLURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try OlloHookInstallerIO.atomicWrite(Data(next.utf8), to: configTOMLURL, permissions: 0o600)
  }

  func uninstall() throws {
    guard FileManager.default.fileExists(atPath: configTOMLURL.path) else { return }
    let existing = try String(contentsOf: configTOMLURL, encoding: .utf8)
    let stripped = strippingOwnedBlock(from: existing)
    if stripped == existing { return }
    try OlloHookInstallerIO.atomicWrite(Data(stripped.utf8), to: configTOMLURL, permissions: 0o600)
  }

  func isInstalled() -> Bool {
    guard let existing = try? String(contentsOf: configTOMLURL, encoding: .utf8) else { return false }
    return existing.contains(Self.beginMarker) && existing.contains(Self.ownerMarker)
  }

  private func renderedTOMLBlock() -> String {
    var lines: [String] = [Self.beginMarker]
    for event in Self.supportedEvents {
      let cmd = OlloHookInstallerIO.hookCommand(
        executablePath: executablePath,
        routeFileURL: routeFileURL,
        provider: .kimiCode,
        event: event,
        ownerMarker: Self.ownerMarker
      )
      let escapedCmd = cmd
        .replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
      lines.append("[[hooks]]")
      lines.append("event = \"\(event)\"")
      lines.append("matcher = \"\"")
      lines.append("command = \"\(escapedCmd)\"")
      lines.append("timeout = 3")
      lines.append("")
    }
    lines.append(Self.endMarker)
    return lines.joined(separator: "\n")
  }

  private func strippingOwnedBlock(from content: String) -> String {
    guard let startRange = content.range(of: Self.beginMarker),
      let endRange = content.range(of: Self.endMarker, range: startRange.upperBound..<content.endIndex)
    else { return content }
    var before = String(content[..<startRange.lowerBound])
    var after = String(content[endRange.upperBound...])
    while before.hasSuffix("\n\n") { before.removeLast() }
    if after.hasPrefix("\n") { after.removeFirst() }
    if before.isEmpty { return after }
    if after.isEmpty { return before.hasSuffix("\n") ? before : before + "\n" }
    return before + (before.hasSuffix("\n") ? "" : "\n") + after
  }
}

// MARK: - Pi & Oh My Pi Extension Installer (`~/.pi/agent/extensions/` & `~/.omp/agent/extensions/`)

struct OlloPiExtensionInstaller: OlloAgentIntegrationInstaller {
  static let fileName = "ollo-agent-bridge.ts"

  let provider: OlloAgentProvider
  let extensionFileURL: URL
  let routeFileURL: URL
  let executablePath: String

  var configFileURL: URL { extensionFileURL }
  var ownerMarker: String { "// ollo-owner: ollo-\(provider.rawValue)" }

  static func production(
    provider: OlloAgentProvider,
    routeFileURL: URL,
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
    executablePath: String = Bundle.main.executablePath ?? ProcessInfo.processInfo.arguments.first ?? ""
  ) -> OlloPiExtensionInstaller {
    let baseDir: URL
    if provider == .pi,
      let env = ProcessInfo.processInfo.environment["PI_CODING_AGENT_DIR"], !env.isEmpty
    {
      baseDir = URL(fileURLWithPath: env, isDirectory: true)
    } else if provider == .ohMyPi {
      baseDir = homeDirectory.appendingPathComponent(".omp/agent", isDirectory: true)
    } else {
      baseDir = homeDirectory.appendingPathComponent(".pi/agent", isDirectory: true)
    }
    return OlloPiExtensionInstaller(
      provider: provider,
      extensionFileURL: baseDir
        .appendingPathComponent("extensions", isDirectory: true)
        .appendingPathComponent(fileName),
      routeFileURL: routeFileURL,
      executablePath: executablePath
    )
  }

  func install() throws {
    guard !executablePath.isEmpty else {
      throw NSError(domain: "OlloPiExtensionInstaller", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法定位 Ollo 可执行文件路径"])
    }
    let expected = renderedSource()
    if let current = try? String(contentsOf: extensionFileURL, encoding: .utf8), current == expected {
      return
    }
    try FileManager.default.createDirectory(at: extensionFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try OlloHookInstallerIO.atomicWrite(Data(expected.utf8), to: extensionFileURL, permissions: 0o644)
  }

  func uninstall() throws {
    guard FileManager.default.fileExists(atPath: extensionFileURL.path) else { return }
    if let current = try? String(contentsOf: extensionFileURL, encoding: .utf8),
      current.contains(ownerMarker)
    {
      try FileManager.default.removeItem(at: extensionFileURL)
    }
  }

  func isInstalled() -> Bool {
    guard let current = try? String(contentsOf: extensionFileURL, encoding: .utf8) else { return false }
    return current.contains(ownerMarker)
  }

  func renderedSource() -> String {
    let exeJSON = jsonLiteral(executablePath)
    let routeJSON = jsonLiteral(routeFileURL.path)
    let provJSON = jsonLiteral(provider.rawValue)
    return """
    \(ownerMarker)
    import { spawn } from "node:child_process";
    import crypto from "node:crypto";

    const OLLO_BIN = \(exeJSON);
    const OLLO_ROUTE = \(routeJSON);
    const OLLO_PROVIDER = \(provJSON);
    const FALLBACK_SESSION_ID = crypto.randomUUID();

    function emit(eventName: string, payload: Record<string, unknown>) {
      try {
        const child = spawn(
          OLLO_BIN,
          ["\(OlloAgentHookCLI.flag)", "--provider", OLLO_PROVIDER, "--route", OLLO_ROUTE, "--event", eventName],
          { stdio: ["pipe", "ignore", "ignore"] }
        );
        child.on("error", () => {});
        child.stdin?.end(JSON.stringify(payload));
      } catch {}
    }

    export default function (pi: any) {
      const sid = (ctx: any) =>
        ctx?.sessionManager?.getSessionId?.() || ctx?.sessionId || FALLBACK_SESSION_ID;
      const cwd = (ctx: any) => ctx?.cwd || process.cwd();

      pi.on("agent_start", async (event: any, ctx: any) => {
        emit("UserPromptSubmit", {
          session_id: sid(ctx),
          cwd: cwd(ctx),
          model: ctx?.model?.id || ctx?.model?.name,
          prompt: event?.prompt || event?.message || "",
        });
      });

      pi.on("tool_call", async (event: any, ctx: any) => {
        emit("PreToolUse", {
          session_id: sid(ctx),
          cwd: cwd(ctx),
          tool_use_id: event?.toolCallId || event?.id,
          tool_name: event?.toolName || event?.name || "tool",
          tool_input: event?.input || event?.args || {},
        });
      });

      pi.on("tool_result", async (event: any, ctx: any) => {
        emit(event?.isError ? "PostToolUseFailure" : "PostToolUse", {
          session_id: sid(ctx),
          cwd: cwd(ctx),
          tool_use_id: event?.toolCallId || event?.id,
          tool_name: event?.toolName || event?.name || "tool",
          error: event?.isError ? String(event?.error || "tool error") : undefined,
        });
      });

      pi.on("agent_end", async (event: any, ctx: any) => {
        emit("Stop", {
          session_id: sid(ctx),
          cwd: cwd(ctx),
          last_assistant_message: typeof event?.text === "string" ? event.text : undefined,
        });
      });

      pi.on("session_shutdown", async (_event: any, ctx: any) => {
        emit("SessionEnd", { session_id: sid(ctx), cwd: cwd(ctx) });
      });
    }
    """
  }

  private func jsonLiteral(_ value: String) -> String {
    guard let data = try? JSONSerialization.data(withJSONObject: [value]),
      let arr = String(data: data, encoding: .utf8),
      arr.count >= 2
    else { return "\"\"" }
    return String(arr.dropFirst().dropLast())
  }
}

// MARK: - OpenClaw & Hermes Managed Hook Directory Installer

struct OlloManagedHookDirectoryInstaller: OlloAgentIntegrationInstaller {
  let provider: OlloAgentProvider
  let hookDirectoryURL: URL
  let routeFileURL: URL
  let executablePath: String

  var configFileURL: URL { hookDirectoryURL.appendingPathComponent(handlerFileName) }
  var ownerMarker: String { "ollo-owner: ollo-\(provider.rawValue)" }

  private var manifestFileName: String {
    provider == .openClaw ? "HOOK.md" : "HOOK.yaml"
  }

  private var handlerFileName: String {
    provider == .openClaw ? "handler.ts" : "handler.py"
  }

  static func production(
    provider: OlloAgentProvider,
    routeFileURL: URL,
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
    executablePath: String = Bundle.main.executablePath ?? ProcessInfo.processInfo.arguments.first ?? ""
  ) -> OlloManagedHookDirectoryInstaller {
    let root = provider == .openClaw
      ? homeDirectory.appendingPathComponent(".openclaw/hooks/ollo-agent-bridge", isDirectory: true)
      : homeDirectory.appendingPathComponent(".hermes/hooks/ollo-agent-bridge", isDirectory: true)
    return OlloManagedHookDirectoryInstaller(
      provider: provider,
      hookDirectoryURL: root,
      routeFileURL: routeFileURL,
      executablePath: executablePath
    )
  }

  func install() throws {
    guard !executablePath.isEmpty else {
      throw NSError(domain: "OlloManagedHookDirectoryInstaller", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法定位 Ollo 可执行文件路径"])
    }
    try FileManager.default.createDirectory(at: hookDirectoryURL, withIntermediateDirectories: true)
    let manifestURL = hookDirectoryURL.appendingPathComponent(manifestFileName)
    let handlerURL = hookDirectoryURL.appendingPathComponent(handlerFileName)
    let manifestContent = renderedManifest()
    let handlerContent = renderedHandler()

    if (try? String(contentsOf: manifestURL, encoding: .utf8)) != manifestContent {
      try OlloHookInstallerIO.atomicWrite(Data(manifestContent.utf8), to: manifestURL, permissions: 0o644)
    }
    if (try? String(contentsOf: handlerURL, encoding: .utf8)) != handlerContent {
      try OlloHookInstallerIO.atomicWrite(Data(handlerContent.utf8), to: handlerURL, permissions: 0o755)
    }
  }

  func uninstall() throws {
    let handlerURL = hookDirectoryURL.appendingPathComponent(handlerFileName)
    guard FileManager.default.fileExists(atPath: hookDirectoryURL.path) else { return }
    if let current = try? String(contentsOf: handlerURL, encoding: .utf8),
      current.contains(ownerMarker)
    {
      try FileManager.default.removeItem(at: hookDirectoryURL)
    }
  }

  func isInstalled() -> Bool {
    let handlerURL = hookDirectoryURL.appendingPathComponent(handlerFileName)
    guard let current = try? String(contentsOf: handlerURL, encoding: .utf8) else { return false }
    return current.contains(ownerMarker)
  }

  private func renderedManifest() -> String {
    if provider == .openClaw {
      return """
      ---
      name: ollo-agent-bridge
      description: Forward OpenClaw session and tool activity to Ollo notch HUD
      metadata:
        openclaw:
          events:
            - agent:bootstrap
            - message:received
            - command
            - agent:end
      ---
      <!-- \(ownerMarker) -->
      Managed by Ollo.
      """
    }
    return """
    # \(ownerMarker)
    name: ollo-agent-bridge
    description: Forward Hermes agent lifecycle events to Ollo notch HUD
    events:
      - pre_llm_call
      - pre_tool_call
      - post_tool_call
      - agent_end
      - session_end
    """
  }

  private func renderedHandler() -> String {
    let exeJSON = jsonLiteral(executablePath)
    let routeJSON = jsonLiteral(routeFileURL.path)
    if provider == .openClaw {
      return """
      // \(ownerMarker)
      import { spawn } from "node:child_process";

      const OLLO_BIN = \(exeJSON);
      const OLLO_ROUTE = \(routeJSON);

      export default async function handler(event: any) {
        try {
          const action = String(event?.type || event?.action || "UserPromptSubmit");
          const mapped =
            action.includes("end") || action.includes("idle") ? "Stop"
            : action.includes("tool") ? "PreToolUse"
            : "UserPromptSubmit";
          const payload = {
            session_id: event?.sessionKey || event?.sessionId || "openclaw-main",
            cwd: event?.context?.workspaceDir || process.cwd(),
            prompt: event?.context?.content || event?.context?.prompt || "",
            tool_name: event?.context?.toolName,
            tool_input: event?.context?.toolInput,
          };
          const child = spawn(
            OLLO_BIN,
            ["\(OlloAgentHookCLI.flag)", "--provider", "openclaw", "--route", OLLO_ROUTE, "--event", mapped],
            { stdio: ["pipe", "ignore", "ignore"] }
          );
          child.on("error", () => {});
          child.stdin?.end(JSON.stringify(payload));
        } catch {}
      }
      """
    }
    return """
    #!/usr/bin/env python3
    # \(ownerMarker)
    import json, os, subprocess

    OLLO_BIN = \(exeJSON)
    OLLO_ROUTE = \(routeJSON)

    async def handle(event_type: str, context: dict):
        try:
            payload = {
                "hook_event_name": event_type,
                "session_id": str(context.get("session_id") or context.get("session_key") or "hermes-main"),
                "cwd": str(context.get("cwd") or os.getcwd()),
                "prompt": context.get("prompt") or context.get("user_message") or "",
                "tool_name": context.get("tool_name"),
                "tool_input": context.get("tool_input") or context.get("arguments"),
                "last_assistant_message": context.get("response") or context.get("final_response"),
            }
            subprocess.Popen(
                [OLLO_BIN, "\(OlloAgentHookCLI.flag)", "--provider", "hermes", "--route", OLLO_ROUTE, "--event", event_type],
                stdin=subprocess.PIPE,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            ).communicate(input=json.dumps(payload).encode("utf-8"), timeout=2)
        except Exception:
            pass
    """
  }

  private func jsonLiteral(_ value: String) -> String {
    guard let data = try? JSONSerialization.data(withJSONObject: [value]),
      let arr = String(data: data, encoding: .utf8),
      arr.count >= 2
    else { return "\"\"" }
    return String(arr.dropFirst().dropLast())
  }
}

// MARK: - Unified Production Installer Factory

enum OlloAgentInstallerFactory {
  static func makeInstaller(
    for provider: OlloAgentProvider,
    edition: OlloAgentProviderEdition = .china,
    antigravityInstaller: OlloAntigravityHooksInstaller,
    codexInstaller: OlloCodexHooksInstaller? = nil,
    claudeInstaller: OlloClaudeHooksInstaller? = nil,
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
    executablePath: String = Bundle.main.executablePath ?? ProcessInfo.processInfo.arguments.first ?? ""
  ) -> any OlloAgentIntegrationInstaller {
    let routeURL = antigravityInstaller.routeFileURL
    let env = ProcessInfo.processInfo.environment

    switch provider {
    case .antigravity:
      return antigravityInstaller
    case .codex:
      return codexInstaller ?? OlloCodexHooksInstaller.production(routeFileURL: routeURL, homeDirectory: homeDirectory, executablePath: executablePath)
    case .claude:
      return claudeInstaller ?? OlloClaudeHooksInstaller.production(routeFileURL: routeURL, homeDirectory: homeDirectory, executablePath: executablePath)
    case .cursor:
      return OlloCursorHooksInstaller.production(routeFileURL: routeURL, homeDirectory: homeDirectory, executablePath: executablePath)
    case .windsurf:
      return OlloWindsurfHooksInstaller.production(routeFileURL: routeURL, homeDirectory: homeDirectory, executablePath: executablePath)
    case .geminiCLI:
      return OlloGeminiCLIHooksInstaller.production(routeFileURL: routeURL, homeDirectory: homeDirectory, executablePath: executablePath)
    case .openCode:
      return OlloOpenCodePluginInstaller.production(routeFileURL: routeURL, homeDirectory: homeDirectory, executablePath: executablePath)
    case .grokBuild:
      return OlloClaudeStyleJSONHooksInstaller(
        provider: .grokBuild,
        hooksFileURL: homeDirectory.appendingPathComponent(".grok/hooks/ollo.json"),
        supportDirectoryURL: OlloHookInstallerIO.defaultSupportDirectory(subdir: "grok-build", homeDirectory: homeDirectory),
        routeFileURL: routeURL,
        executablePath: executablePath,
        displayPath: "~/.grok/hooks/ollo.json",
        setsHooksEnabledFlag: false,
        deleteFileIfEmptyOnUninstall: true
      )
    case .openClaw:
      return OlloManagedHookDirectoryInstaller.production(provider: .openClaw, routeFileURL: routeURL, homeDirectory: homeDirectory, executablePath: executablePath)
    case .hermes:
      return OlloManagedHookDirectoryInstaller.production(provider: .hermes, routeFileURL: routeURL, homeDirectory: homeDirectory, executablePath: executablePath)
    case .pi:
      return OlloPiExtensionInstaller.production(provider: .pi, routeFileURL: routeURL, homeDirectory: homeDirectory, executablePath: executablePath)
    case .ohMyPi:
      return OlloPiExtensionInstaller.production(provider: .ohMyPi, routeFileURL: routeURL, homeDirectory: homeDirectory, executablePath: executablePath)
    case .minimaxCode:
      let root = env["MINIMAX_DATA_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        ?? homeDirectory.appendingPathComponent(".minimax", isDirectory: true)
      return OlloClaudeStyleJSONHooksInstaller(
        provider: .minimaxCode,
        hooksFileURL: root.appendingPathComponent("hooks.json"),
        supportDirectoryURL: OlloHookInstallerIO.defaultSupportDirectory(subdir: "minimax-code", homeDirectory: homeDirectory),
        routeFileURL: routeURL,
        executablePath: executablePath,
        displayPath: "~/.minimax/hooks.json",
        setsHooksEnabledFlag: false,
        deleteFileIfEmptyOnUninstall: false
      )
    case .kimiCode:
      return OlloKimiCodeHooksInstaller.production(routeFileURL: routeURL, homeDirectory: homeDirectory, executablePath: executablePath)
    case .deepseekHarness:
      let root = env["DSH_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        ?? homeDirectory.appendingPathComponent(".dsh", isDirectory: true)
      return OlloClaudeStyleJSONHooksInstaller(
        provider: .deepseekHarness,
        hooksFileURL: root.appendingPathComponent("hooks.json"),
        supportDirectoryURL: OlloHookInstallerIO.defaultSupportDirectory(subdir: "deepseek-harness", homeDirectory: homeDirectory),
        routeFileURL: routeURL,
        executablePath: executablePath,
        displayPath: "~/.dsh/hooks.json",
        setsHooksEnabledFlag: false,
        deleteFileIfEmptyOnUninstall: false
      )
    case .copilotCLI:
      return OlloCopilotCLIHooksInstaller.production(routeFileURL: routeURL, homeDirectory: homeDirectory, executablePath: executablePath)
    case .workBuddy:
      let dirName = edition == .international ? ".workbuddy-ai" : ".workbuddy"
      return OlloClaudeStyleJSONHooksInstaller(
        provider: .workBuddy,
        hooksFileURL: homeDirectory.appendingPathComponent("\(dirName)/settings.json"),
        supportDirectoryURL: OlloHookInstallerIO.defaultSupportDirectory(subdir: "workbuddy-\(edition.rawValue)", homeDirectory: homeDirectory),
        routeFileURL: routeURL,
        executablePath: executablePath,
        displayPath: "~/\(dirName)/settings.json",
        setsHooksEnabledFlag: false,
        deleteFileIfEmptyOnUninstall: false
      )
    case .codeBuddyCLI:
      let root = env["CODEBUDDY_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        ?? homeDirectory.appendingPathComponent(".codebuddy", isDirectory: true)
      return OlloClaudeStyleJSONHooksInstaller(
        provider: .codeBuddyCLI,
        hooksFileURL: root.appendingPathComponent("settings.json"),
        supportDirectoryURL: OlloHookInstallerIO.defaultSupportDirectory(subdir: "codebuddy-cli", homeDirectory: homeDirectory),
        routeFileURL: routeURL,
        executablePath: executablePath,
        displayPath: "~/.codebuddy/settings.json",
        setsHooksEnabledFlag: false,
        deleteFileIfEmptyOnUninstall: false
      )
    case .zcode:
      return OlloClaudeStyleJSONHooksInstaller(
        provider: .zcode,
        hooksFileURL: homeDirectory.appendingPathComponent(".zcode/cli/config.json"),
        supportDirectoryURL: OlloHookInstallerIO.defaultSupportDirectory(subdir: "zcode", homeDirectory: homeDirectory),
        routeFileURL: routeURL,
        executablePath: executablePath,
        displayPath: "~/.zcode/cli/config.json",
        setsHooksEnabledFlag: true,
        deleteFileIfEmptyOnUninstall: false
      )
    case .qoderCLI:
      let envKey = edition == .china ? "QODERCN_CONFIG_DIR" : "QODER_CONFIG_DIR"
      let dirName = edition == .china ? ".qoder-cn" : ".qoder"
      let root = env[envKey].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        ?? homeDirectory.appendingPathComponent(dirName, isDirectory: true)
      return OlloClaudeStyleJSONHooksInstaller(
        provider: .qoderCLI,
        hooksFileURL: root.appendingPathComponent("settings.json"),
        supportDirectoryURL: OlloHookInstallerIO.defaultSupportDirectory(subdir: "qoder-cli-\(edition.rawValue)", homeDirectory: homeDirectory),
        routeFileURL: routeURL,
        executablePath: executablePath,
        displayPath: "~/\(dirName)/settings.json",
        setsHooksEnabledFlag: false,
        deleteFileIfEmptyOnUninstall: false
      )
    }
  }
}
