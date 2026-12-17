import AppKit
import SwiftUI

private extension OlloDeskTimerDockEdge {
  var title: String {
    switch self {
    case .floating: "悬浮"
    case .bottom: "底部"
    case .left: "左侧"
    case .right: "右侧"
    }
  }
}

struct OlloTimerSettingsView: View {
  @ObservedObject var store = OlloDeskTimerStore.shared
  @ObservedObject var placement = OlloDeskTimerWindowController.shared
  @State private var stretch: CGFloat = 120

  var body: some View {
    OlloSettingsPageContainer(title: "桌面倒计时", trailingBadge: store.isEnabled ? "已开启" : "已关闭") {
      OlloSettingsGroupedCard {
        OlloSettingsRow("显示桌面倒计时", "timer", .orange) {
          Toggle("显示桌面倒计时", isOn: $store.isEnabled).labelsHidden()
        }
        OlloSettingsRowDivider()
        OlloSettingsRow("到时提示音", "bell.badge", .purple) {
          OlloChimeControl(store: store)
        }
      }
      VStack(alignment: .leading, spacing: 9) {
        OlloSettingsSectionHeader("停靠位置", trailing: placement.dockEdge.title)
        HStack(spacing: 10) {
          ForEach([OlloDeskTimerDockEdge.left, .bottom, .right, .floating], id: \.self) { edge in
            let selected = placement.dockEdge == edge
            Button { placement.place(at: edge) } label: {
              VStack(spacing: 8) {
                OlloTimerEdgePreview(edge: edge)
                HStack(spacing: 5) {
                  Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary.opacity(0.55))
                  Text(edge.title).font(.system(size: 12.5, weight: .medium))
                }
              }
              .padding(6).padding(.bottom, 4)
              .background(selected ? Color.accentColor.opacity(0.07) : Color.primary.opacity(0.025),
                          in: RoundedRectangle(cornerRadius: 14))
              .overlay {
                RoundedRectangle(cornerRadius: 14)
                  .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.09),
                                lineWidth: selected ? 1.5 : 1)
              }
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(edge.title)
            .accessibilityAddTraits(selected ? .isSelected : [])
          }
        }
      }
      OlloSettingsGroup("拉伸预览", trailing: "1 – \(OlloDeskTimerStore.maxMinutes) min") {
        VStack(spacing: 16) {
          OlloTimerStretchInk(stretchWidth: stretch, labelWidth: 84)
            .overlay {
              HStack(spacing: 7) {
                Image(systemName: "timer").foregroundStyle(.orange)
                Text("\(OlloDeskTimerStore.minutes(forDragDelta: stretch)) min").monospacedDigit()
                Spacer()
                Image(systemName: "line.3.horizontal").rotationEffect(.degrees(90))
              }
              .font(.system(size: 12, weight: .medium)).foregroundStyle(.white).padding(.horizontal, 12)
            }
            .frame(width: 126 + stretch, height: 36)
            .frame(width: 126 + OlloDeskTimerStore.maxStretchDelta, alignment: .leading)
            .accessibilityHidden(true)
          Slider(value: $stretch, in: 0...OlloDeskTimerStore.maxStretchDelta)
            .controlSize(.small).frame(maxWidth: 350)
            .accessibilityLabel("预览时长")
            .accessibilityValue("\(OlloDeskTimerStore.minutes(forDragDelta: stretch)) 分钟")
        }
        .frame(maxWidth: .infinity).padding(.vertical, 17)
      }
    }
  }
}

private struct OlloTimerEdgePreview: View {
  let edge: OlloDeskTimerDockEdge

  var body: some View {
    let contact = OlloTimerDockContact(edge: edge, clearance: edge.restingGap)
    let now = Date(timeIntervalSinceReferenceDate: 0)
    let sample = OlloDeskTimerItem(title: "", minutes: 10, now: now.addingTimeInterval(-300))
    OlloPreviewBackdrop(tint: .orange)
      .overlay(alignment: alignment) {
        OlloSideBlobEdgeShape(contact: contact).fill(.black)
          .frame(width: contact.size.width, height: contact.size.height)
          .overlay { OlloTimerDial(item: sample, now: now) }
      }
      .frame(height: 76)
      .clipShape(RoundedRectangle(cornerRadius: 9))
      .accessibilityHidden(true)
  }

  private var alignment: Alignment {
    switch edge {
    case .left: .leading
    case .right: .trailing
    case .bottom: .bottom
    case .floating: .center
    }
  }
}

private extension OlloAgentSoundCue {
  var title: String {
    switch self {
    case .approvalPrompt: "收到审批"
    case .approvalGranted: "审批通过"
    case .sessionCompleted: "任务完成"
    case .sessionError: "任务异常"
    }
  }

  var symbol: String {
    switch self {
    case .approvalPrompt: "questionmark.bubble"
    case .approvalGranted: "checkmark.shield"
    case .sessionCompleted: "checkmark.circle"
    case .sessionError: "exclamationmark.triangle"
    }
  }
}

struct OlloSoundSettingsView: View {
  @ObservedObject var timer = OlloDeskTimerStore.shared
  private let cues: [OlloAgentSoundCue] = [.approvalPrompt, .approvalGranted, .sessionCompleted, .sessionError]

  var body: some View {
    OlloSettingsPageContainer(title: "提示音") {
      OlloSettingsGroup("Agent") {
        ForEach(cues, id: \.self) { cue in
          if cue != cues.first { OlloSettingsRowDivider() }
          OlloAgentSoundRow(cue: cue)
        }
      }
      OlloSettingsGroup("桌面倒计时") {
        OlloSettingsRow("到时提示音", "timer", .orange) {
          OlloChimeControl(store: timer)
        }
      }
    }
  }
}

private struct OlloAgentSoundRow: View {
  let cue: OlloAgentSoundCue
  @AppStorage private var enabled: Bool

  init(cue: OlloAgentSoundCue) {
    self.cue = cue
    _enabled = AppStorage(wrappedValue: true, cue.preferenceKey)
  }

  var body: some View {
    OlloSettingsRow(cue.title, cue.symbol, cue == .sessionError ? .orange : .indigo) {
      OlloListenButton(title: cue.title) { OlloAgentSoundPlayer.shared.play(cue) }
      Toggle(cue.title, isOn: $enabled).labelsHidden()
    }
  }
}

private struct OlloChimeControl: View {
  @ObservedObject var store: OlloDeskTimerStore
  var body: some View {
    OlloListenButton(title: "到时提示音") { OlloDeskTimerStore.playCompletionChime() }
    Toggle("到时提示音", isOn: $store.playsCompletionChime).labelsHidden()
  }
}

private struct OlloListenButton: View {
  let title: String
  let action: () -> Void
  var body: some View {
    Button(action: action) { Label("试听", systemImage: "play.fill") }
      .accessibilityLabel("试听\(title)")
  }
}

struct OlloAboutSettingsView: View {
  private let bundle = Bundle.main
  private var buildLabel: String {
    if let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
      let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String
      return "版本 \(version)" + (build.map { " (\($0))" } ?? "")
    }
    return bundle.bundleIdentifier ?? bundle.bundleURL.lastPathComponent
  }

  var body: some View {
    OlloSettingsPageContainer(title: "关于") {
      VStack(spacing: 12) {
        OlloNotchShape(topRadius: 6, bottomRadius: 14)
          .fill(.black).frame(width: 100, height: 30)
          .shadow(color: .black.opacity(0.24), radius: 8, y: 3)
        Text("Ollo").font(.system(size: 36, weight: .semibold, design: .rounded))
        Text(buildLabel).foregroundStyle(.secondary).textSelection(.enabled)
      }
      .padding(.bottom, 32).frame(maxWidth: .infinity)
      .background(OlloPreviewBackdrop(tint: .teal))
      .clipShape(RoundedRectangle(cornerRadius: 18))
      OlloSettingsGroup("应用信息") {
        OlloSettingsRow("应用位置", "folder") {
          Text(bundle.bundleURL.path).font(.callout).lineLimit(1).truncationMode(.middle)
            .foregroundStyle(.secondary).textSelection(.enabled)
          Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([bundle.bundleURL]) }
        }
        OlloSettingsRowDivider()
        OlloSettingsRow("macOS", "desktopcomputer", .secondary) {
          Text(ProcessInfo.processInfo.operatingSystemVersionString).foregroundStyle(.secondary)
        }
        if let license = bundle.url(forResource: "MediaRemoteAdapter-LICENSE", withExtension: "txt") {
          OlloSettingsRowDivider()
          OlloSettingsRow("MediaRemoteAdapter", "doc.text", .indigo) {
            Button("开源许可") { NSWorkspace.shared.open(license) }
          }
        }
      }
    }
  }
}
