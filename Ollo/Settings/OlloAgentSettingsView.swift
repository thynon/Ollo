import AppKit
import SwiftUI

struct OlloAgentSettingsView: View {
  @ObservedObject var store: OlloAgentStore = .shared
  @State private var didCopyDiagnostics = false
  @Environment(\.colorScheme) private var colorScheme

  private var isDark: Bool { colorScheme == .dark }

  var body: some View {
    OlloSettingsPageContainer(
      title: "Agent 接入",
      trailingBadge: store.overallConnectionStatus.shortTitle
    ) {
      OlloSettingsGroup("本机应用") {
        ForEach(Array(OlloAgentProvider.allCases.enumerated()), id: \.element.id) { index, provider in
          if index > 0 {
            OlloSettingsRowDivider(leadingInset: 54)
          }
          providerHeaderRow(for: provider)
        }
      }
      OlloSettingsGroup("审批与问答") {
        OlloSettingsRow("岛内审批与问答", "checkmark.bubble") {
          Toggle("岛内审批与问答", isOn: $store.enablesInNotchApproval)
            .labelsHidden()
            .disabled(!store.anyIntegrationEnabled)
            .accessibilityIdentifier("AntigravityApprovalToggle")
        }
        OlloSettingsRowDivider()
        OlloSettingsRow("收到审批时自动展开", "arrow.down.forward.and.arrow.up.backward", .orange) {
          Toggle("收到审批时自动展开", isOn: $store.autoExpandForApproval)
            .labelsHidden()
            .disabled(!store.anyIntegrationEnabled || !store.enablesInNotchApproval)
            .accessibilityIdentifier("AntigravityAutoExpandToggle")
        }
      }
      OlloSettingsGroup("Hook 与插件配置") {
        let providers = hookConfigProviders
        ForEach(Array(providers.enumerated()), id: \.element.id) { index, provider in
          if index > 0 {
            OlloSettingsRowDivider(leadingInset: 54)
          }
          hooksFileRow(for: provider, showsRecheck: index == 0)
        }
      }
      OlloSettingsGroup("实时诊断") { diagnosticsCardContent }
    }
    .onAppear {
      store.refreshAccessibilityStatus()
      if store.anyIntegrationEnabled {
        store.runDiagnosticScanNow()
      }
    }
  }

  private var hookConfigProviders: [OlloAgentProvider] {
    let activeOrInstalled = OlloAgentProvider.allCases.filter {
      store.isProviderEnabled($0) || $0.isInstalled
    }
    return activeOrInstalled.isEmpty ? [.antigravity, .codex, .claude] : activeOrInstalled
  }

  private func providerHeaderRow(for provider: OlloAgentProvider) -> some View {
    let status = store.connectionStatus(for: provider)
    let edition = store.edition(for: provider)
    return VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 12) {
        OlloAgentProviderIconView(provider: provider, size: 30)

        VStack(alignment: .leading, spacing: 3) {
          HStack(spacing: 6) {
            Text(provider.displayName(for: edition))
              .font(.system(size: 13.5, weight: .semibold))
            statusBadge(for: status)
          }
          Text(statusDetailText(for: provider, status: status))
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }

        Spacer(minLength: 10)

        Toggle(
          "启用 \(provider.displayName(for: edition)) 接入",
          isOn: Binding(
            get: { store.isProviderEnabled(provider) },
            set: { store.setProviderEnabled(provider, $0) }
          )
        )
        .labelsHidden()
        .toggleStyle(.switch)
        .controlSize(.small)
        .accessibilityIdentifier("\(provider.displayName)IntegrationToggle")
      }

      if provider.supportsEditionToggle {
        Picker(
          "版本",
          selection: Binding(
            get: { store.edition(for: provider) },
            set: { store.setEdition($0, for: provider) }
          )
        ) {
          ForEach(OlloAgentProviderEdition.allCases) { item in
            Text(item.title).tag(item)
          }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .padding(.leading, 42)
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 11)
  }

  private var diagnosticsCardContent: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .top, spacing: 12) {
        VStack(alignment: .leading, spacing: 5) {
          diagnosticRow(
            label: "Hook 通道",
            value: hookDiagnosticText
          )
          diagnosticRow(
            label: "Antigravity AX",
            value: store.lastDesktopScan?.summaryLine ?? "尚未扫描"
          )
          if store.isCodexEnabled {
            diagnosticRow(
              label: "Codex 桌面",
              value: store.lastCodexDesktopScan?.summaryLine ?? "尚未扫描"
            )
            if let codexScan = store.lastCodexDesktopScan, !codexScan.sampleButtonLabels.isEmpty {
              diagnosticRow(
                label: "Codex 按钮",
                value: codexScan.sampleButtonLabels.joined(separator: " · "),
                monospaced: true
              )
            }
            if let ipc = store.lastCodexIPCDiagnostics, ipc.isConnected {
              diagnosticRow(
                label: "Codex IPC",
                value: ipc.summaryLine
              )
            }
          }
          if store.isClaudeEnabled {
            diagnosticRow(
              label: "Claude 桌面",
              value: store.lastClaudeDesktopScan?.summaryLine ?? "尚未扫描"
            )
            if let claudeScan = store.lastClaudeDesktopScan, !claudeScan.webAreaURLs.isEmpty {
              diagnosticRow(
                label: "Claude 页面",
                value: claudeScan.webAreaURLs.joined(separator: "  |  "),
                monospaced: true
              )
            }
          }
          if let scan = store.lastDesktopScan, !scan.webAreaURLs.isEmpty {
            diagnosticRow(
              label: "已发现页面",
              value: scan.webAreaURLs.joined(separator: "  |  "),
              monospaced: true
            )
          }
          if let scan = store.lastDesktopScan, !scan.sampleButtonLabels.isEmpty {
            diagnosticRow(
              label: "候选控件",
              value: scan.sampleButtonLabels.joined(separator: " · "),
              monospaced: true
            )
          }
        }

        Spacer(minLength: 8)

        HStack(spacing: 6) {
          Button("立即检测") {
            store.runDiagnosticScanNow()
          }
          .controlSize(.small)

          Button(didCopyDiagnostics ? "已复制" : "复制诊断") {
            let report = store.diagnosticReportText()
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(report, forType: .string)
            didCopyDiagnostics = true
            Task { @MainActor in
              try? await Task.sleep(for: .seconds(1.5))
              didCopyDiagnostics = false
            }
          }
          .controlSize(.small)
        }
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 11)
  }

  private func diagnosticRow(label: String, value: String, monospaced: Bool = false) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Text(label)
        .font(.system(size: 11.5, weight: .semibold))
        .foregroundStyle(.secondary)
        .frame(width: 78, alignment: .leading)
      Text(value)
        .font(monospaced ? .system(size: 11, design: .monospaced) : .system(size: 12))
        .foregroundStyle(.primary)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private static let hookTimeFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "HH:mm:ss"
    return formatter
  }()

  private var hookDiagnosticText: String {
    if let event = store.lastHookEventName, let at = store.lastHookEventAt {
      return "累计收到 \(store.totalHooksReceived) 条 · 最近 \(event) (\(Self.hookTimeFormatter.string(from: at)))"
    }
    return "暂无 Hook 事件"
  }

  private func hooksFileRow(for provider: OlloAgentProvider, showsRecheck: Bool) -> some View {
    HStack(spacing: 14) {
      ZStack {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .fill(Color.primary.opacity(isDark ? 0.08 : 0.06))
        Image(systemName: provider == .openCode ? "puzzlepiece.extension" : "doc.text")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(.secondary)
      }
      .frame(width: 30, height: 30)

      VStack(alignment: .leading, spacing: 3) {
        Text(provider.configDisplayName)
          .font(.system(size: 13, weight: .semibold))
        Text(store.hooksFilePath(for: provider))
          .font(.system(size: 11, design: .monospaced))
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
      }

      Spacer(minLength: 10)

      HStack(spacing: 6) {
        if showsRecheck {
          Button("检查连接") {
            store.recheckConnection()
          }
          .controlSize(.small)
          .disabled(!store.anyIntegrationEnabled)
        }

        Button("在访达中显示") {
          store.revealHooksFileInFinder(for: provider)
        }
        .controlSize(.small)
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 10)
  }

  private func statusBadge(for status: OlloAgentConnectionStatus) -> some View {
    let color: Color = switch status {
    case .connected: .green
    case .waitingForSession: .blue
    case .configuring: .secondary
    case .disabled: .secondary
    case .error: .orange
    }
    return Text(status.shortTitle)
      .font(.system(size: 11, weight: .medium))
      .foregroundStyle(color)
      .padding(.horizontal, 7)
      .padding(.vertical, 2)
      .background(Capsule(style: .continuous).fill(color.opacity(0.14)))
  }

  private func statusDetailText(
    for provider: OlloAgentProvider,
    status: OlloAgentConnectionStatus
  ) -> String {
    let count = store.visibleSessions.filter { $0.provider == provider }.count
    if case let .error(reason) = status { return reason }
    if status == .disabled && !provider.isInstalled {
      return "未检测到本机安装 · 可手动开启"
    }
    return "\(count) 个会话"
  }
}
