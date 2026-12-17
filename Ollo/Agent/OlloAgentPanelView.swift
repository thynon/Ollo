import AppKit
import SwiftUI

struct OlloAgentListLayoutMetrics: Equatable {
  static let maxVisibleSlots = 4
  static let approvalSlotSpan = 2
  static let regularSlotsWithApproval = maxVisibleSlots - approvalSlotSpan
  static let verticalPadding: CGFloat = 2
  static let rowSpacing: CGFloat = 2
  static let minRowHeight: CGFloat = 44

  let availableHeight: CGFloat
  let rowHeight: CGFloat
  let approvalCardHeight: CGFloat
  let remainingViewportHeight: CGFloat
  let usesCompactRowLayout: Bool

  init(availableHeight: CGFloat) {
    let clamped = max(availableHeight, Self.minRowHeight * CGFloat(Self.maxVisibleSlots))
    self.availableHeight = clamped
    let usableHeight = clamped - Self.verticalPadding * 2
    let totalGaps = Self.rowSpacing * CGFloat(Self.maxVisibleSlots - 1)
    let resolvedRowHeight = max(
      Self.minRowHeight,
      floor((usableHeight - totalGaps) / CGFloat(Self.maxVisibleSlots))
    )
    self.rowHeight = resolvedRowHeight
    self.approvalCardHeight =
      resolvedRowHeight * CGFloat(Self.approvalSlotSpan)
      + Self.rowSpacing * CGFloat(Self.approvalSlotSpan - 1)
    self.remainingViewportHeight =
      resolvedRowHeight * CGFloat(Self.regularSlotsWithApproval)
      + Self.rowSpacing * CGFloat(Self.regularSlotsWithApproval - 1)
    self.usesCompactRowLayout = resolvedRowHeight < 60
  }

  func requiresScrolling(sessionCount: Int, hasPinnedApproval: Bool) -> Bool {
    if hasPinnedApproval {
      return sessionCount > (1 + Self.regularSlotsWithApproval)
    }
    return sessionCount > Self.maxVisibleSlots
  }
}

struct OlloAgentPanelView: View {
  @ObservedObject var store: OlloAgentStore

  var body: some View {
    ZStack(alignment: .bottom) {
      if let selected = store.selectedSession {
        OlloAgentSessionDetailView(
          session: selected,
          store: store,
          onBack: { store.selectSession(nil) }
        )
        .transition(.opacity)
      } else {
        sessionListContent
          .transition(.opacity)
      }

      if let notice = store.lastActionNotice {
        Text(notice)
          .font(.system(size: 11, weight: .medium))
          .foregroundStyle(.white)
          .padding(.horizontal, 10)
          .padding(.vertical, 5)
          .background(
            Capsule(style: .continuous)
              .fill(Color(white: 0.16).opacity(0.95))
              .overlay {
                Capsule(style: .continuous)
                  .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.6)
              }
          )
          .padding(.bottom, 6)
          .allowsHitTesting(false)
          .transition(.opacity.combined(with: .move(edge: .bottom)))
      }
    }
    .animation(.easeOut(duration: 0.16), value: store.selectedSessionID)
    .animation(.easeOut(duration: 0.16), value: store.lastActionNotice)
  }

  @ViewBuilder
  private var sessionListContent: some View {
    let sessions = store.visibleSessions
    if sessions.isEmpty {
      emptyStateView
    } else {
      GeometryReader { proxy in
        let metrics = OlloAgentListLayoutMetrics(availableHeight: proxy.size.height)
        let pinnedApprovalSession = sessions.first(where: { $0.pendingInteraction != nil })
        let remainingSessions =
          if let pinned = pinnedApprovalSession {
            sessions.filter { $0.id != pinned.id }
          } else {
            sessions
          }
        let needsScroll = metrics.requiresScrolling(
          sessionCount: sessions.count,
          hasPinnedApproval: pinnedApprovalSession != nil
        )

        TimelineView(.periodic(from: .now, by: 30)) { context in
          VStack(spacing: OlloAgentListLayoutMetrics.rowSpacing) {
            if let pinned = pinnedApprovalSession, let pending = pinned.pendingInteraction {
              OlloAgentPinnedInteractionCard(
                session: pinned,
                pending: pending,
                store: store,
                height: metrics.approvalCardHeight,
                onOpenDetail: { store.selectSession(pinned.id) }
              )
              .frame(height: metrics.approvalCardHeight)
            }

            if !remainingSessions.isEmpty {
              ScrollView(.vertical, showsIndicators: needsScroll) {
                LazyVStack(spacing: OlloAgentListLayoutMetrics.rowSpacing) {
                  ForEach(remainingSessions) { session in
                    OlloAgentSessionRow(
                      session: session,
                      now: context.date,
                      rowHeight: metrics.rowHeight,
                      isCompact: metrics.usesCompactRowLayout,
                      onSelect: { store.selectSession(session.id) },
                      onArchive: { store.archiveSession(id: session.id) }
                    )
                  }
                }
              }
              .scrollDisabled(!needsScroll)
              .frame(
                maxHeight: pinnedApprovalSession != nil
                  ? metrics.remainingViewportHeight
                  : .infinity,
                alignment: .top
              )
            }
          }
          .padding(.horizontal, 4)
          .padding(.vertical, OlloAgentListLayoutMetrics.verticalPadding)
          .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
        }
      }
    }
  }

  private var emptyStateView: some View {
    VStack(spacing: 8) {
      HStack(spacing: 8) {
        let providers = store.anyIntegrationEnabled
          ? OlloAgentProvider.allCases.filter { store.isProviderEnabled($0) }
          : Array(OlloAgentProvider.allCases.prefix(5))
        ForEach(providers) { provider in
          OlloAgentProviderIconView(provider: provider, size: 26)
            .opacity(store.isProviderEnabled(provider) ? 0.92 : 0.45)
        }
      }

      Text(emptyHeadline)
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(Color.white.opacity(0.86))

      Text(emptySubheadline)
        .font(.system(size: 11.5))
        .foregroundStyle(Color.white.opacity(0.46))
        .lineLimit(1)

      if !store.anyIntegrationEnabled || !store.overallConnectionStatus.isHealthy {
        Button {
          OlloSettingsWindowController.shared.showWindow(section: .integrations)
        } label: {
          Text(store.anyIntegrationEnabled ? "检查连接设置" : "前往启用 Agent 接入")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Color(red: 0.46, green: 0.72, blue: 1.0))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(
              Capsule(style: .continuous)
                .fill(Color(red: 0.24, green: 0.46, blue: 0.92).opacity(0.18))
            )
        }
        .buttonStyle(.plain)
        .padding(.top, 2)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var emptyHeadline: String {
    switch store.overallConnectionStatus {
    case .disabled: "Agent 接入已停用"
    case .configuring: "正在配置 Agent 接入…"
    case .waitingForSession, .connected: "等待 Agent 会话"
    case .error: "Agent 接入需要检查"
    }
  }

  private var emptySubheadline: String {
    switch store.overallConnectionStatus {
    case .disabled: "在设置 → Agent 接入中开启任意本机 Agent 即可实时追踪"
    case .configuring: "正在写入 Hook 配置并启动本地监听"
    case .waitingForSession, .connected: "在已接入的 Agent 中发起对话后，这里将实时显示"
    case let .error(message): message
    }
  }
}

// MARK: - Pinned 2-Slot Inline Approval / Question Card

private struct OlloAgentPinnedInteractionCard: View {
  let session: OlloAgentSession
  let pending: OlloAgentPendingInteraction
  @ObservedObject var store: OlloAgentStore
  let height: CGFloat
  let onOpenDetail: () -> Void

  @State private var selectedOption: String?

  private var cardShape: RoundedRectangle {
    RoundedRectangle(cornerRadius: 12, style: .continuous)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 6) {
        OlloAgentProviderIconView(
          provider: session.provider,
          size: 17,
          showsAttentionDot: true
        )

        Text(headerBadgeText)
          .font(.system(size: 10.5, weight: .semibold))
          .foregroundStyle(Color(red: 1.0, green: 0.78, blue: 0.38))
          .padding(.horizontal, 6)
          .frame(height: 17)
          .background(
            Capsule(style: .continuous)
              .fill(Color(red: 1.0, green: 0.72, blue: 0.28).opacity(0.18))
          )

        Text(session.displayTitle)
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(.white)
          .lineLimit(1)
          .truncationMode(.tail)

        Spacer(minLength: 6)

        Button(action: onOpenDetail) {
          HStack(spacing: 2) {
            Text("详情")
              .font(.system(size: 10.5, weight: .medium))
            Image(systemName: "chevron.right")
              .font(.system(size: 9, weight: .semibold))
          }
          .foregroundStyle(Color.white.opacity(0.62))
        }
        .buttonStyle(.plain)
      }

      switch pending.kind {
      case let .approval(scopeLabel, targetText, canDeny):
        ScrollView(.vertical, showsIndicators: false) {
          Text(targetText)
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(Color.white.opacity(0.88))
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(
          RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(Color.black.opacity(0.42))
        )

        HStack(spacing: 7) {
          Button {
            store.respondToApproval(sessionID: session.id, allow: true)
          } label: {
            Text(pending.isSubmitting ? "提交中…" : scopeLabel)
              .font(.system(size: 11, weight: .semibold))
              .foregroundStyle(.white)
              .padding(.horizontal, 10)
              .frame(height: 22)
              .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                  .fill(Color(red: 0.22, green: 0.52, blue: 0.98))
              )
          }
          .buttonStyle(.plain)
          .disabled(pending.isSubmitting)

          if canDeny {
            Button {
              store.respondToApproval(sessionID: session.id, allow: false)
            } label: {
              Text("拒绝")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color(red: 0.98, green: 0.56, blue: 0.54))
                .padding(.horizontal, 9)
                .frame(height: 22)
                .background(
                  RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(red: 0.85, green: 0.25, blue: 0.25).opacity(0.22))
                )
            }
            .buttonStyle(.plain)
            .disabled(pending.isSubmitting)
          }

          if let feedback = pending.feedback {
            Text(feedback)
              .font(.system(size: 10.5))
              .foregroundStyle(Color(red: 1.0, green: 0.65, blue: 0.45))
              .lineLimit(1)
              .truncationMode(.tail)
          }

          Spacer(minLength: 4)

          Button {
            store.jumpToSession(id: session.id)
          } label: {
            Text("原端处理")
              .font(.system(size: 10.5))
              .foregroundStyle(Color.white.opacity(0.56))
          }
          .buttonStyle(.plain)
        }

      case let .question(title, options, allowsWriteIn):
        VStack(alignment: .leading, spacing: 4) {
          Text(title)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Color.white.opacity(0.86))
            .lineLimit(1)
            .truncationMode(.tail)

          if !options.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
              HStack(spacing: 5) {
                ForEach(options, id: \.self) { option in
                  let isPicked = selectedOption == option
                  Button {
                    selectedOption = option
                  } label: {
                    Text(option)
                      .font(.system(size: 10.5, weight: isPicked ? .semibold : .regular))
                      .foregroundStyle(isPicked ? .white : Color.white.opacity(0.82))
                      .lineLimit(1)
                      .padding(.horizontal, 8)
                      .frame(height: 20)
                      .background(
                        Capsule(style: .continuous)
                          .fill(
                            isPicked
                              ? Color(red: 0.24, green: 0.50, blue: 0.96).opacity(0.55)
                              : Color.white.opacity(0.08)
                          )
                      )
                  }
                  .buttonStyle(.plain)
                }
              }
            }
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)

        HStack(spacing: 7) {
          Button {
            if let picked = selectedOption {
              store.submitQuestionAnswer(sessionID: session.id, answer: picked)
            }
          } label: {
            Text(pending.isSubmitting ? "提交中…" : "确认提交")
              .font(.system(size: 11, weight: .semibold))
              .foregroundStyle(.white)
              .padding(.horizontal, 10)
              .frame(height: 22)
              .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                  .fill(
                    selectedOption == nil
                      ? Color.white.opacity(0.14)
                      : Color(red: 0.22, green: 0.52, blue: 0.98)
                  )
              )
          }
          .buttonStyle(.plain)
          .disabled(selectedOption == nil || pending.isSubmitting)

          if allowsWriteIn {
            Button(action: onOpenDetail) {
              Text("自定义回答…")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.76))
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(
                  RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.white.opacity(0.08))
                )
            }
            .buttonStyle(.plain)
          }

          Spacer(minLength: 4)

          Button {
            store.jumpToSession(id: session.id)
          } label: {
            Text("前往原题")
              .font(.system(size: 10.5))
              .foregroundStyle(Color.white.opacity(0.56))
          }
          .buttonStyle(.plain)
        }
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 7)
    .frame(maxWidth: .infinity, maxHeight: height, alignment: .topLeading)
    .background(
      cardShape
        .fill(Color(red: 1.0, green: 0.72, blue: 0.28).opacity(0.09))
        .overlay {
          cardShape.strokeBorder(
            Color(red: 1.0, green: 0.72, blue: 0.28).opacity(0.32),
            lineWidth: 0.9
          )
        }
    )
    .onChange(of: pending.id) { _, _ in
      selectedOption = nil
    }
    .accessibilityIdentifier("OlloAgentPinnedApprovalCard.\(session.id)")
  }

  private var headerBadgeText: String {
    switch pending.kind {
    case .approval: "待审批"
    case .question: "待回答"
    }
  }
}

// MARK: - Single Session Row (Matches Reference Layout)

struct OlloAgentSessionRow: View {
  let session: OlloAgentSession
  let now: Date
  var rowHeight: CGFloat? = nil
  var isCompact: Bool = false
  let onSelect: () -> Void
  let onArchive: () -> Void

  @State private var isHovered = false
  @State private var isArchiveHovered = false

  private var rowShape: RoundedRectangle {
    RoundedRectangle(cornerRadius: isCompact ? 11 : 14, style: .continuous)
  }

  private var badgeHeight: CGFloat { isCompact ? 16 : 20 }

  var body: some View {
    HStack(alignment: .center, spacing: isCompact ? 10 : 12) {
      OlloAgentProviderIconView(
        provider: session.provider,
        size: isCompact ? 30 : 34,
        showsAttentionDot: session.pendingInteraction != nil
      )

      VStack(alignment: .leading, spacing: isCompact ? 1.5 : 4) {
        // Line 1: 标题 + 提供商/时间徽章
        HStack(alignment: .center, spacing: 6) {
          Text(session.displayTitle)
            .font(.system(size: isCompact ? 12 : 13.5, weight: .semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .truncationMode(.tail)

          Spacer(minLength: 8)

          Text(session.provider.shortLabel)
            .font(.system(size: isCompact ? 9.5 : 10.5, weight: .semibold))
            .foregroundStyle(session.provider.badgeTint)
            .padding(.horizontal, isCompact ? 6 : 7)
            .frame(height: badgeHeight)
            .background(
              RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(session.provider.badgeBackground)
            )

          trailingBadgeSlot
        }

        // Line 2: 我发的消息内容
        Text(session.promptLineText)
          .font(.system(size: isCompact ? 10.5 : 12, weight: .regular))
          .foregroundStyle(Color.white.opacity(0.66))
          .lineLimit(1)
          .truncationMode(.tail)

        // Line 3: 正在进行的任务 / 状态
        statusLine
      }
    }
    .padding(.horizontal, isCompact ? 10 : 12)
    .padding(.vertical, isCompact ? 2 : 9)
    .frame(maxWidth: .infinity, minHeight: rowHeight, maxHeight: rowHeight, alignment: .leading)
    .background {
      rowShape
        .fill(isHovered ? Color.white.opacity(0.055) : Color.clear)
        .overlay {
          if isHovered {
            rowShape
              .strokeBorder(Color.white.opacity(0.09), lineWidth: 1)
          }
        }
    }
    .contentShape(rowShape)
    .onTapGesture {
      onSelect()
    }
    .onHover { hovering in
      withAnimation(.easeOut(duration: 0.14)) {
        isHovered = hovering
      }
      if !hovering {
        isArchiveHovered = false
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("\(session.displayTitle)，\(session.statusLineText)")
    .accessibilityIdentifier("OlloAgentSessionRow.\(session.id)")
  }

  @ViewBuilder
  private var trailingBadgeSlot: some View {
    if isHovered {
      Button {
        onArchive()
      } label: {
        Image(systemName: "archivebox.fill")
          .font(.system(size: isCompact ? 10 : 10.5, weight: .semibold))
          .foregroundStyle(.white)
          .frame(width: isCompact ? 26 : 28, height: badgeHeight)
          .background(
            RoundedRectangle(cornerRadius: 5.5, style: .continuous)
              .fill(Color.white.opacity(isArchiveHovered ? 0.24 : 0.15))
          )
          .contentShape(RoundedRectangle(cornerRadius: 5.5, style: .continuous))
      }
      .buttonStyle(.plain)
      .onHover { isArchiveHovered = $0 }
      .help("归档此会话")
      .accessibilityLabel("归档会话")
      .accessibilityIdentifier("OlloAgentArchiveButton.\(session.id)")
    } else {
      Text(session.relativeTimeLabel(now: now))
        .font(.system(size: isCompact ? 10 : 10.5, weight: .medium, design: .monospaced))
        .foregroundStyle(Color.white.opacity(0.54))
        .padding(.horizontal, isCompact ? 6 : 7)
        .frame(minWidth: isCompact ? 28 : 32)
        .frame(height: badgeHeight)
        .background(
          RoundedRectangle(cornerRadius: 5.5, style: .continuous)
            .fill(Color.white.opacity(0.08))
        )
    }
  }

  @ViewBuilder
  private var statusLine: some View {
    let fontSize: CGFloat = isCompact ? 10.5 : 12
    HStack(spacing: 5) {
      if session.pendingInteraction != nil {
        Circle()
          .fill(Color(red: 1.0, green: 0.76, blue: 0.36))
          .frame(width: 5.5, height: 5.5)
        Text(session.statusLineText)
          .font(.system(size: fontSize, weight: .medium))
          .foregroundStyle(Color(red: 1.0, green: 0.78, blue: 0.42))
          .lineLimit(1)
          .truncationMode(.tail)
      } else if let toolLabel = session.activeToolCodeLabel {
        Text(toolLabel)
          .font(.system(size: fontSize, weight: .medium, design: .monospaced))
          .foregroundStyle(Color(red: 0.35, green: 0.62, blue: 1.0))
          .lineLimit(1)
          .truncationMode(.middle)
      } else {
        Text(session.statusLineText)
          .font(.system(size: fontSize, weight: .regular))
          .foregroundStyle(statusColor)
          .lineLimit(1)
          .truncationMode(.tail)
      }

      if session.phase.isActive,
        let plan = session.planProgress,
        plan.total > 0,
        !plan.isAllCompleted
      {
        Text("· \(plan.completed)/\(plan.total)")
          .font(.system(size: 10, weight: .medium, design: .monospaced))
          .foregroundStyle(Color.white.opacity(0.38))
          .fixedSize()
      }

      if !session.subagents.isEmpty {
        Text("· \(session.subagents.count) 子任务")
          .font(.system(size: 10, weight: .medium))
          .foregroundStyle(Color.white.opacity(0.38))
          .fixedSize()
      }
    }
  }

  private var statusColor: Color {
    switch session.phase {
    case .completed:
      Color(red: 0.46, green: 0.84, blue: 0.60).opacity(0.86)
    case .failed, .interrupted:
      Color(red: 0.96, green: 0.48, blue: 0.46).opacity(0.90)
    case .waitingApproval, .waitingAnswer:
      Color(red: 1.0, green: 0.78, blue: 0.42)
    default:
      Color.white.opacity(0.46)
    }
  }
}

// MARK: - Detail, In-Notch Approval & Q&A View

private struct OlloAgentSessionDetailView: View {
  let session: OlloAgentSession
  @ObservedObject var store: OlloAgentStore
  let onBack: () -> Void

  @State private var selectedOption: String?
  @State private var customAnswerText: String = ""
  @FocusState private var isCustomFieldFocused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      headerBar

      ScrollView(.vertical, showsIndicators: true) {
        VStack(alignment: .leading, spacing: 8) {
          if let pending = session.pendingInteraction {
            interactionCard(pending)
          }

          if session.phase.isActive,
            let plan = session.planProgress,
            plan.total > 0,
            !plan.isAllCompleted
          {
            planProgressBar(plan)
          }

          if !session.subagents.isEmpty {
            subagentsBar
          }

          if session.phase == .completed, let reply = session.finalResponse, !reply.isEmpty {
            finalResponseCard(reply)
            let historyTraces = filteredExecutionTraces(excludingFinalReply: reply)
            if !historyTraces.isEmpty {
              executionHistoryCard(historyTraces)
            }
          } else {
            progressTimelineCard
          }
        }
        .padding(.horizontal, 6)
        .padding(.bottom, 6)
      }
    }
    .padding(.top, 2)
    .onChange(of: isCustomFieldFocused) { _, focused in
      store.isEditingTextInput = focused
    }
    .onChange(of: session.pendingInteraction?.id) { _, _ in
      selectedOption = nil
      customAnswerText = ""
      isCustomFieldFocused = false
    }
    .onDisappear {
      store.isEditingTextInput = false
    }
  }

  private var headerBar: some View {
    HStack(spacing: 6) {
      Button(action: onBack) {
        HStack(spacing: 3) {
          Image(systemName: "chevron.left")
            .font(.system(size: 10.5, weight: .semibold))
          Text("返回")
            .font(.system(size: 11, weight: .medium))
        }
        .foregroundStyle(Color.white.opacity(0.76))
        .padding(.horizontal, 7)
        .frame(height: 22)
        .background(
          RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color.white.opacity(0.08))
        )
      }
      .buttonStyle(.plain)

      OlloAgentProviderIconView(provider: session.provider, size: 17)

      Text(session.displayTitle)
        .font(.system(size: 12.5, weight: .semibold))
        .foregroundStyle(.white)
        .lineLimit(1)
        .truncationMode(.tail)

      Spacer(minLength: 6)

      Button {
        store.jumpToSession(id: session.id)
      } label: {
        HStack(spacing: 3) {
          Image(systemName: "arrow.up.forward.app")
            .font(.system(size: 10, weight: .semibold))
          Text("前往对话")
            .font(.system(size: 11, weight: .medium))
        }
        .foregroundStyle(Color(red: 0.46, green: 0.72, blue: 1.0))
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(
          RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color(red: 0.24, green: 0.46, blue: 0.92).opacity(0.20))
        )
      }
      .buttonStyle(.plain)
      .help("跳转回 \(session.provider.displayName) 原会话")

      Button {
        store.archiveSession(id: session.id)
      } label: {
        Image(systemName: "archivebox.fill")
          .font(.system(size: 10.5, weight: .semibold))
          .foregroundStyle(Color.white.opacity(0.76))
          .frame(width: 24, height: 22)
          .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
              .fill(Color.white.opacity(0.08))
          )
      }
      .buttonStyle(.plain)
      .help("归档此会话")
    }
    .padding(.horizontal, 6)
  }

  @ViewBuilder
  private func interactionCard(_ pending: OlloAgentPendingInteraction) -> some View {
    let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
    VStack(alignment: .leading, spacing: 8) {
      switch pending.kind {
      case let .approval(scopeLabel, targetText, canDeny):
        HStack(spacing: 6) {
          Image(systemName: "exclamationmark.shield.fill")
            .font(.system(size: 11.5))
            .foregroundStyle(Color(red: 1.0, green: 0.76, blue: 0.36))
          Text("待确认权限 · \(scopeLabel)")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color(red: 1.0, green: 0.80, blue: 0.46))
          Spacer()
        }

        ScrollView(.vertical, showsIndicators: true) {
          Text(targetText)
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(Color.white.opacity(0.88))
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
        }
        .frame(maxHeight: 68)
        .padding(7)
        .background(
          RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(Color.black.opacity(0.45))
        )

        if let feedback = pending.feedback {
          Text(feedback)
            .font(.system(size: 11))
            .foregroundStyle(Color(red: 1.0, green: 0.65, blue: 0.45))
        }

        HStack(spacing: 8) {
          Button {
            store.respondToApproval(sessionID: session.id, allow: true)
          } label: {
            Text(pending.isSubmitting ? "提交中…" : scopeLabel)
              .font(.system(size: 11.5, weight: .semibold))
              .foregroundStyle(.white)
              .padding(.horizontal, 11)
              .frame(height: 24)
              .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                  .fill(Color(red: 0.22, green: 0.52, blue: 0.98))
              )
          }
          .buttonStyle(.plain)
          .disabled(pending.isSubmitting)

          if canDeny {
            Button {
              store.respondToApproval(sessionID: session.id, allow: false)
            } label: {
              Text("拒绝")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color(red: 0.98, green: 0.56, blue: 0.54))
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(
                  RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color(red: 0.85, green: 0.25, blue: 0.25).opacity(0.20))
                )
            }
            .buttonStyle(.plain)
            .disabled(pending.isSubmitting)
          }

          Spacer()

          Button {
            store.jumpToSession(id: session.id)
          } label: {
            Text("原端处理")
              .font(.system(size: 11))
              .foregroundStyle(Color.white.opacity(0.58))
          }
          .buttonStyle(.plain)
        }

      case let .question(title, options, allowsWriteIn):
        HStack(spacing: 6) {
          Image(systemName: "questionmark.bubble.fill")
            .font(.system(size: 11.5))
            .foregroundStyle(Color(red: 1.0, green: 0.76, blue: 0.36))
          Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .fixedSize(horizontal: false, vertical: true)
        }

        VStack(alignment: .leading, spacing: 4) {
          ForEach(options, id: \.self) { option in
            let isPicked = selectedOption == option && customAnswerText.isEmpty
            Button {
              selectedOption = option
              customAnswerText = ""
              isCustomFieldFocused = false
            } label: {
              HStack(spacing: 6) {
                Image(systemName: isPicked ? "largecircle.fill.circle" : "circle")
                  .font(.system(size: 11))
                  .foregroundStyle(isPicked ? Color(red: 0.42, green: 0.68, blue: 1.0) : Color.white.opacity(0.4))
                Text(option)
                  .font(.system(size: 11.5))
                  .foregroundStyle(isPicked ? .white : Color.white.opacity(0.82))
                  .frame(maxWidth: .infinity, alignment: .leading)
                  .multilineTextAlignment(.leading)
              }
              .padding(.horizontal, 8)
              .padding(.vertical, 5)
              .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                  .fill(isPicked ? Color(red: 0.24, green: 0.48, blue: 0.94).opacity(0.26) : Color.white.opacity(0.05))
              )
            }
            .buttonStyle(.plain)
          }
        }

        if allowsWriteIn {
          TextField("或者直接输入自定义回答…", text: $customAnswerText)
            .textFieldStyle(.plain)
            .font(.system(size: 11.5))
            .foregroundStyle(.white)
            .focused($isCustomFieldFocused)
            .onChange(of: customAnswerText) { _, newValue in
              if !newValue.isEmpty {
                selectedOption = nil
              }
            }
            .onTapGesture {
              NSApp.windows.first(where: { $0 is OlloNotchWindow })?.makeKey()
              isCustomFieldFocused = true
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
              RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.black.opacity(0.45))
                .overlay {
                  RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(
                      isCustomFieldFocused ? Color(red: 0.42, green: 0.68, blue: 1.0).opacity(0.7) : Color.white.opacity(0.12),
                      lineWidth: 0.8
                    )
                }
            )
        }

        if let feedback = pending.feedback {
          Text(feedback)
            .font(.system(size: 11))
            .foregroundStyle(Color(red: 1.0, green: 0.65, blue: 0.45))
        }

        let effectiveAnswer = customAnswerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          ? (selectedOption ?? "")
          : customAnswerText.trimmingCharacters(in: .whitespacesAndNewlines)

        HStack(spacing: 8) {
          Button {
            store.submitQuestionAnswer(sessionID: session.id, answer: effectiveAnswer)
          } label: {
            Text(pending.isSubmitting ? "提交中…" : "确认并提交")
              .font(.system(size: 11.5, weight: .semibold))
              .foregroundStyle(.white)
              .padding(.horizontal, 11)
              .frame(height: 24)
              .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                  .fill(
                    effectiveAnswer.isEmpty
                      ? Color.white.opacity(0.12)
                      : Color(red: 0.22, green: 0.52, blue: 0.98)
                  )
              )
          }
          .buttonStyle(.plain)
          .disabled(effectiveAnswer.isEmpty || pending.isSubmitting)

          Spacer()

          Button {
            store.jumpToSession(id: session.id)
          } label: {
            Text("前往原题")
              .font(.system(size: 11))
              .foregroundStyle(Color.white.opacity(0.58))
          }
          .buttonStyle(.plain)
        }
      }
    }
    .padding(10)
    .background(
      shape
        .fill(Color(red: 1.0, green: 0.72, blue: 0.28).opacity(0.08))
        .overlay {
          shape.strokeBorder(Color(red: 1.0, green: 0.72, blue: 0.28).opacity(0.28), lineWidth: 0.8)
        }
    )
  }

  private func planProgressBar(_ plan: OlloAgentPlanProgress) -> some View {
    HStack(spacing: 8) {
      Text("任务进度")
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(Color.white.opacity(0.58))

      GeometryReader { proxy in
        ZStack(alignment: .leading) {
          Capsule().fill(Color.white.opacity(0.10))
          Capsule()
            .fill(Color(red: 0.36, green: 0.62, blue: 1.0))
            .frame(width: max(4, proxy.size.width * plan.fraction))
        }
      }
      .frame(height: 4.5)

      Text("\(plan.completed)/\(plan.total)")
        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
        .foregroundStyle(Color.white.opacity(0.55))
    }
    .padding(.horizontal, 9)
    .padding(.vertical, 6)
    .background(
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .fill(Color.white.opacity(0.045))
    )
  }

  private var subagentsBar: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 6) {
        ForEach(session.subagents) { child in
          HStack(spacing: 5) {
            Circle()
              .fill(child.phase.isActive ? Color(red: 0.36, green: 0.62, blue: 1.0) : Color(red: 0.45, green: 0.84, blue: 0.60))
              .frame(width: 5, height: 5)
            Text(child.role)
              .font(.system(size: 10.5, weight: .medium))
              .foregroundStyle(Color.white.opacity(0.82))
              .lineLimit(1)
          }
          .padding(.horizontal, 8)
          .padding(.vertical, 4)
          .background(
            Capsule(style: .continuous)
              .fill(Color.white.opacity(0.06))
          )
        }
      }
    }
  }

  private func finalResponseCard(_ reply: String) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 5) {
        Image(systemName: "checkmark.circle.fill")
          .font(.system(size: 11))
          .foregroundStyle(Color(red: 0.46, green: 0.84, blue: 0.60))
        Text("最终回复")
          .font(.system(size: 11.5, weight: .semibold))
          .foregroundStyle(Color.white.opacity(0.85))
        Spacer()
        if !session.modelName.isEmpty {
          Text(session.modelName)
            .font(.system(size: 10, design: .monospaced))
            .foregroundStyle(Color.white.opacity(0.42))
        }
      }

      if !session.lastUserPrompt.isEmpty {
        Text("你: \(session.lastUserPrompt)")
          .font(.system(size: 11))
          .foregroundStyle(Color.white.opacity(0.54))
          .lineLimit(2)
          .frame(maxWidth: .infinity, alignment: .leading)
      }

      OlloAgentMarkdownView(text: reply)
    }
    .padding(10)
    .background(
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .fill(Color.white.opacity(0.045))
        .overlay {
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(Color.white.opacity(0.07), lineWidth: 0.6)
        }
    )
  }

  private func filteredExecutionTraces(excludingFinalReply reply: String) -> [OlloAgentTraceItem] {
    let trimmedReply = reply.trimmingCharacters(in: .whitespacesAndNewlines)
    var items = session.traces
    if let last = items.last, last.kind == .reply,
      last.title.trimmingCharacters(in: .whitespacesAndNewlines) == trimmedReply
    {
      items.removeLast()
    }
    return Array(items.reversed().prefix(16))
  }

  private func executionHistoryCard(_ items: [OlloAgentTraceItem]) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 5) {
        Image(systemName: "list.bullet.rectangle.portrait")
          .font(.system(size: 10.5))
          .foregroundStyle(Color.white.opacity(0.54))
        Text("执行过程与记录")
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(Color.white.opacity(0.72))
        Spacer()
        Text("\(items.count) 条")
          .font(.system(size: 10, design: .monospaced))
          .foregroundStyle(Color.white.opacity(0.40))
      }

      VStack(alignment: .leading, spacing: 5) {
        ForEach(items) { item in
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: traceIcon(for: item.kind))
              .font(.system(size: 9.5))
              .foregroundStyle(traceColor(for: item.kind))
              .frame(width: 12)
            Text(item.title)
              .font(
                item.kind == .tool
                  ? .system(size: 11, weight: .medium, design: .monospaced)
                  : .system(size: 11.5)
              )
              .foregroundStyle(
                item.kind == .tool
                  ? Color(red: 0.42, green: 0.68, blue: 1.0)
                  : (item.kind == .reply ? Color.white.opacity(0.84) : Color.white.opacity(0.74))
              )
              .lineLimit(item.kind == .reply ? 3 : 2)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(10)
    .background(
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .fill(Color.white.opacity(0.035))
        .overlay {
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(Color.white.opacity(0.06), lineWidth: 0.6)
        }
    )
  }

  private var progressTimelineCard: some View {
    VStack(alignment: .leading, spacing: 6) {
      if !session.lastUserPrompt.isEmpty {
        Text("你: \(session.lastUserPrompt)")
          .font(.system(size: 11.5))
          .foregroundStyle(Color.white.opacity(0.66))
          .lineLimit(2)
      }

      if session.traces.isEmpty {
        Text(session.statusLineText)
          .font(.system(size: 11.5))
          .foregroundStyle(Color.white.opacity(0.48))
      } else {
        VStack(alignment: .leading, spacing: 4) {
          ForEach(session.traces.reversed().prefix(16)) { item in
            HStack(alignment: .firstTextBaseline, spacing: 6) {
              Image(systemName: traceIcon(for: item.kind))
                .font(.system(size: 9.5))
                .foregroundStyle(traceColor(for: item.kind))
                .frame(width: 12)
              Text(item.title)
                .font(
                  item.kind == .tool
                    ? .system(size: 11, weight: .medium, design: .monospaced)
                    : .system(size: 11.5)
                )
                .foregroundStyle(
                  item.kind == .tool
                    ? Color(red: 0.42, green: 0.68, blue: 1.0)
                    : Color.white.opacity(0.80)
                )
                .lineLimit(item.kind == .reply ? 3 : 2)
            }
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(10)
    .background(
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .fill(Color.white.opacity(0.045))
        .overlay {
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(Color.white.opacity(0.07), lineWidth: 0.6)
        }
    )
  }

  private func traceIcon(for kind: OlloAgentTraceItem.Kind) -> String {
    switch kind {
    case .focus: "sparkles"
    case .tool: "terminal"
    case .reply: "text.bubble"
    case .error: "exclamationmark.triangle"
    }
  }

  private func traceColor(for kind: OlloAgentTraceItem.Kind) -> Color {
    switch kind {
    case .focus: Color.white.opacity(0.55)
    case .tool: Color(red: 0.36, green: 0.62, blue: 1.0)
    case .reply: Color(red: 0.46, green: 0.84, blue: 0.60)
    case .error: Color(red: 0.96, green: 0.48, blue: 0.46)
    }
  }
}

// MARK: - Block Markdown Renderer

enum OlloAgentMarkdownBlock: Equatable {
  case heading(level: Int, text: String)
  case bullet(marker: String, text: String)
  case codeBlock(String)
  case paragraph(String)
}

enum OlloAgentMarkdownParser {
  static func parse(_ markdown: String) -> [OlloAgentMarkdownBlock] {
    var blocks: [OlloAgentMarkdownBlock] = []
    var paragraphLines: [String] = []
    var inCodeBlock = false
    var codeLines: [String] = []

    func flushParagraph() {
      let joined = paragraphLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
      if !joined.isEmpty {
        blocks.append(.paragraph(joined))
      }
      paragraphLines.removeAll()
    }

    for rawLine in markdown.components(separatedBy: .newlines) {
      let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

      if trimmed.hasPrefix("```") {
        if inCodeBlock {
          let code = codeLines.joined(separator: "\n")
          if !code.isEmpty { blocks.append(.codeBlock(code)) }
          codeLines.removeAll()
          inCodeBlock = false
        } else {
          flushParagraph()
          inCodeBlock = true
        }
        continue
      }

      if inCodeBlock {
        codeLines.append(rawLine)
        continue
      }

      if trimmed.isEmpty {
        flushParagraph()
        continue
      }

      if let heading = parseHeading(trimmed) {
        flushParagraph()
        blocks.append(.heading(level: heading.level, text: heading.text))
        continue
      }

      if let listItem = parseListItem(trimmed) {
        flushParagraph()
        blocks.append(.bullet(marker: listItem.marker, text: listItem.text))
        continue
      }

      paragraphLines.append(trimmed)
    }

    if inCodeBlock, !codeLines.isEmpty {
      blocks.append(.codeBlock(codeLines.joined(separator: "\n")))
    } else {
      flushParagraph()
    }
    return blocks
  }

  private static func parseHeading(_ line: String) -> (level: Int, text: String)? {
    let hashes = line.prefix(while: { $0 == "#" })
    guard (1...6).contains(hashes.count) else { return nil }
    let rest = line.dropFirst(hashes.count)
    guard rest.first == " " else { return nil }
    let title = rest.trimmingCharacters(in: .whitespaces)
    return title.isEmpty ? nil : (hashes.count, title)
  }

  private static func parseListItem(_ line: String) -> (marker: String, text: String)? {
    if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") {
      let content = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
      return content.isEmpty ? nil : ("•", content)
    }
    let digits = line.prefix(while: \.isNumber)
    if !digits.isEmpty, digits.count <= 3 {
      let rest = line.dropFirst(digits.count)
      if rest.hasPrefix(". ") {
        let content = String(rest.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        return content.isEmpty ? nil : ("\(digits).", content)
      }
    }
    return nil
  }
}

private struct OlloAgentMarkdownView: View {
  let text: String

  var body: some View {
    let blocks = OlloAgentMarkdownParser.parse(text)
    VStack(alignment: .leading, spacing: 5) {
      ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
        switch block {
        case let .heading(level, title):
          inlineText(title)
            .font(.system(size: level <= 2 ? 12.5 : 12, weight: .semibold))
            .foregroundStyle(Color.white.opacity(0.94))
            .padding(.top, 2)
            .frame(maxWidth: .infinity, alignment: .leading)

        case let .bullet(marker, content):
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(marker)
              .font(.system(size: 11, weight: .semibold))
              .foregroundStyle(Color.white.opacity(0.55))
              .frame(minWidth: marker == "•" ? 8 : 16, alignment: .leading)
            inlineText(content)
              .font(.system(size: 11.5))
              .foregroundStyle(Color.white.opacity(0.84))
              .frame(maxWidth: .infinity, alignment: .leading)
          }

        case let .codeBlock(code):
          ScrollView(.horizontal, showsIndicators: false) {
            Text(code)
              .font(.system(size: 10.5, design: .monospaced))
              .foregroundStyle(Color.white.opacity(0.86))
              .textSelection(.enabled)
          }
          .padding(7)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
              .fill(Color.black.opacity(0.42))
          )

        case let .paragraph(content):
          inlineText(content)
            .font(.system(size: 12))
            .foregroundStyle(Color.white.opacity(0.84))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    }
    .textSelection(.enabled)
  }

  private func inlineText(_ source: String) -> Text {
    if let attributed = try? AttributedString(
      markdown: source,
      options: AttributedString.MarkdownParsingOptions(
        interpretedSyntax: .inlineOnlyPreservingWhitespace
      )
    ) {
      return Text(attributed)
    }
    return Text(source)
  }
}

// MARK: - Software Icon Component

struct OlloAgentProviderIconView: View {
  let provider: OlloAgentProvider
  let size: CGFloat
  var showsAttentionDot: Bool = false

  var body: some View {
    ZStack(alignment: .bottomTrailing) {
      if let nsImage = provider.applicationIcon() {
        Image(nsImage: nsImage)
          .resizable()
          .interpolation(.high)
          .aspectRatio(contentMode: .fit)
          .frame(width: size, height: size)
          .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
      } else {
        RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
          .fill(
            LinearGradient(
              colors: provider.fallbackGradientColors,
              startPoint: .topLeading,
              endPoint: .bottomTrailing
            )
          )
          .overlay {
            Image(systemName: provider.fallbackSymbolName)
              .font(.system(size: size * 0.46, weight: .semibold))
              .foregroundStyle(.white)
          }
          .frame(width: size, height: size)
      }

      if showsAttentionDot {
        Circle()
          .fill(Color(red: 1.0, green: 0.76, blue: 0.32))
          .frame(width: 9, height: 9)
          .overlay {
            Circle().strokeBorder(Color.black, lineWidth: 1.5)
          }
          .offset(x: 2, y: 2)
      }
    }
  }
}
