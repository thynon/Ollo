import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum OlloExternalFileDropOutcome {
  case addedToTray
  case sentViaAirDrop
  case openedConverter
}

/// Main expanded-state Files tab ("文件托盘"):
/// - Dashed drop zone with empty placeholder or horizontal file tile strip
/// - Hover `×` per-item remove, click-to-select blue checkmarks, bottom-right select-all + trash capsule
/// - Native single/multi-file drag-out & right-click context menu
/// - Inline rename, format conversion picker, and recent-history restore overlay
struct OlloFilesPanelView: View {
  @ObservedObject var store: OlloFileTrayStore
  let reduceMotion: Bool

  @State private var isDropTargeted = false

  var body: some View {
    ZStack(alignment: .bottom) {
      dashedContainer

      if let notice = store.lastStatusNotice {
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
          .padding(.bottom, 8)
          .allowsHitTesting(false)
          .transition(.opacity.combined(with: .move(edge: .bottom)))
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
    .animation(reduceMotion ? .none : .easeOut(duration: 0.18), value: store.lastStatusNotice)
    .animation(reduceMotion ? .none : .easeOut(duration: 0.18), value: store.showsHistory)
    .animation(reduceMotion ? .none : .easeOut(duration: 0.18), value: store.renamingItemID)
    .animation(reduceMotion ? .none : .easeOut(duration: 0.18), value: store.convertingURLs)
  }

  private var dashedContainer: some View {
    let accentBlue = Color(red: 0.16, green: 0.54, blue: 1.0)
    let borderColor = isDropTargeted ? accentBlue.opacity(0.90) : Color.white.opacity(0.17)
    let fillColor = isDropTargeted ? accentBlue.opacity(0.10) : Color.white.opacity(0.025)

    return ZStack(alignment: .bottomTrailing) {
      RoundedRectangle(cornerRadius: 18, style: .continuous)
        .fill(fillColor)
        .overlay {
          RoundedRectangle(cornerRadius: 18, style: .continuous)
            .strokeBorder(
              borderColor,
              style: StrokeStyle(lineWidth: 1.5, dash: [7, 5])
            )
        }

      Group {
        if !store.convertingURLs.isEmpty && store.actionStyle == .classicInline {
          OlloFileConversionBar(store: store)
        } else if let renamingID = store.renamingItemID,
          let item = store.items.first(where: { $0.id == renamingID })
        {
          OlloFileRenameBar(item: item, store: store)
        } else if store.showsHistory {
          OlloFileHistoryOverlay(store: store)
        } else if store.items.isEmpty {
          emptyPlaceholder
        } else {
          populatedTrayStrip
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)

      if !store.items.isEmpty
        && !store.showsHistory
        && store.renamingItemID == nil
        && (store.convertingURLs.isEmpty || store.actionStyle == .floatingPanel)
      {
        bottomRightActionPill
          .padding(.trailing, 12)
          .padding(.bottom, 10)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
      Task { @MainActor in
        let urls = await OlloDroppedFileLoader.loadFileURLs(from: providers)
        _ = store.addFiles(urls)
      }
      return true
    }
    .animation(reduceMotion ? .none : .easeOut(duration: 0.16), value: isDropTargeted)
  }

  private var emptyPlaceholder: some View {
    VStack(spacing: 7) {
      Image(systemName: "tray")
        .font(.system(size: 23, weight: .regular))
        .foregroundStyle(isDropTargeted ? Color(red: 0.35, green: 0.68, blue: 1.0) : Color.white.opacity(0.45))

      Text("文件托盘")
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(isDropTargeted ? Color(red: 0.50, green: 0.78, blue: 1.0) : Color.white.opacity(0.45))
    }
    .allowsHitTesting(false)
    .accessibilityIdentifier("OlloFilesEmptyPlaceholder")
  }

  @ViewBuilder
  private var populatedTrayStrip: some View {
    let row = HStack(alignment: .top, spacing: 14) {
      ForEach(store.items) { item in
        OlloFileTrayTileView(
          item: item,
          thumbnail: store.previewImage(for: item.url),
          isSelected: store.selectedIDs.contains(item.id),
          reduceMotion: reduceMotion,
          dragURLsProvider: { store.targetURLs(for: item) },
          previewImageProvider: { store.previewImage(for: $0) },
          onToggleSelect: { store.toggleSelection(id: item.id) },
          onCopy: { store.copyToPasteboard(for: item) },
          onOpen: { store.openFile(item) },
          onRevealInFinder: { store.revealInFinder(item) },
          onRename: { store.beginRename(id: item.id) },
          onRemove: { store.removeItem(id: item.id) },
          onAirDrop: { store.sendViaAirDrop(urls: store.targetURLs(for: item)) },
          onDraggingChanged: { store.isDraggingOut = $0 },
          onMenuVisibilityChanged: { store.isPresentingModalUI = $0 }
        )
      }
    }
    .padding(.leading, 18)
    .padding(.trailing, 96)
    .padding(.top, 16)
    .padding(.bottom, 10)

    if store.items.count > 6 {
      ScrollView(.horizontal, showsIndicators: false) {
        row
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    } else {
      row
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
  }

  private var bottomRightActionPill: some View {
    HStack(spacing: 4) {
      OlloTrayCapsuleIconButton(
        systemName: store.allSelected ? "checkmark" : "checkmark.circle",
        isActiveBlue: store.allSelected,
        helpText: store.allSelected ? "取消全选" : "全选",
        accessibilityLabel: store.allSelected ? "取消全选" : "全选"
      ) {
        store.toggleSelectAll()
      }

      OlloTrayCapsuleIconButton(
        systemName: "trash",
        isActiveBlue: false,
        isDestructiveHover: true,
        helpText: store.selectedIDs.isEmpty ? "清空托盘" : "移除已选（\(store.selectedIDs.count)）",
        accessibilityLabel: store.selectedIDs.isEmpty ? "清空托盘" : "移除已选"
      ) {
        store.removeSelectedOrAll()
      }
    }
    .padding(.horizontal, 5)
    .padding(.vertical, 4)
    .background(
      Capsule(style: .continuous)
        .fill(Color(white: 0.08).opacity(0.92))
        .overlay {
          Capsule(style: .continuous)
            .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
        }
    )
    .accessibilityIdentifier("OlloFilesBatchActionPill")
  }
}

private struct OlloTrayCapsuleIconButton: View {
  let systemName: String
  let isActiveBlue: Bool
  var isDestructiveHover: Bool = false
  let helpText: String
  let accessibilityLabel: String
  let action: () -> Void

  @State private var isHovered = false

  var body: some View {
    Button(action: action) {
      ZStack {
        if isActiveBlue {
          Circle()
            .fill(Color(red: 0.08, green: 0.50, blue: 1.0))
        } else if isHovered {
          Circle()
            .fill(
              isDestructiveHover
                ? Color.red.opacity(0.22)
                : Color.white.opacity(0.12)
            )
        }

        Image(systemName: systemName)
          .font(.system(size: isActiveBlue ? 11 : 13.5, weight: isActiveBlue ? .bold : .medium))
          .foregroundStyle(
            isActiveBlue
              ? Color.white
              : (isHovered && isDestructiveHover
                ? Color(red: 1.0, green: 0.44, blue: 0.42)
                : Color.white.opacity(isHovered ? 0.96 : 0.72))
          )
      }
      .frame(width: 26, height: 26)
      .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .onHover { isHovered = $0 }
    .help(helpText)
    .accessibilityLabel(accessibilityLabel)
  }
}

private struct OlloFileTrayTileView: View {
  let item: OlloFileTrayItem
  let thumbnail: NSImage
  let isSelected: Bool
  let reduceMotion: Bool
  let dragURLsProvider: () -> [URL]
  let previewImageProvider: (URL) -> NSImage
  let onToggleSelect: () -> Void
  let onCopy: () -> Void
  let onOpen: () -> Void
  let onRevealInFinder: () -> Void
  let onRename: () -> Void
  let onRemove: () -> Void
  let onAirDrop: () -> Void
  let onDraggingChanged: (Bool) -> Void
  let onMenuVisibilityChanged: (Bool) -> Void

  @State private var isHovered = false
  @State private var isDragging = false
  @State private var isMenuOpen = false

  private let thumbWidth: CGFloat = 62
  private let thumbHeight: CGFloat = 46

  private var needsNativeOverlay: Bool {
    isHovered || isDragging || isMenuOpen
  }

  var body: some View {
    VStack(spacing: 6) {
      ZStack {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
          .fill(Color.white.opacity(0.06))
          .overlay {
            Image(nsImage: thumbnail)
              .resizable()
              .scaledToFit()
              .frame(maxWidth: thumbWidth - 4, maxHeight: thumbHeight - 4)
              .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
          }
          .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
              .strokeBorder(
                isSelected
                  ? Color(red: 0.14, green: 0.54, blue: 1.0)
                  : Color.white.opacity(isHovered ? 0.30 : 0.12),
                lineWidth: isSelected ? 1.5 : 0.75
              )
          }
          .frame(width: thumbWidth, height: thumbHeight)
          .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
          .onTapGesture {
            onToggleSelect()
          }

        // Mount AppKit NSView only while hovered/dragging/menu-open so open/close blur stays pure Metal GPU.
        if needsNativeOverlay {
          OlloFileTrayTileInteractionOverlay(
            item: item,
            dragURLsProvider: dragURLsProvider,
            previewImageProvider: previewImageProvider,
            onToggleSelect: onToggleSelect,
            onCopy: onCopy,
            onOpen: onOpen,
            onRevealInFinder: onRevealInFinder,
            onRename: onRename,
            onRemove: onRemove,
            onAirDrop: onAirDrop,
            onDraggingChanged: { dragging in
              isDragging = dragging
              onDraggingChanged(dragging)
            },
            onMenuVisibilityChanged: { visible in
              isMenuOpen = visible
              onMenuVisibilityChanged(visible)
            }
          )
          .frame(width: thumbWidth, height: thumbHeight)
        }
      }
      .frame(width: thumbWidth, height: thumbHeight)
      .overlay(alignment: .bottomLeading) {
        if isSelected {
          ZStack {
            Circle()
              .fill(Color(red: 0.08, green: 0.50, blue: 1.0))
            Image(systemName: "checkmark")
              .font(.system(size: 8.5, weight: .bold))
              .foregroundStyle(.white)
          }
          .frame(width: 17, height: 17)
          .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
          .offset(x: -5, y: 5)
          .allowsHitTesting(false)
          .transition(.scale(scale: 0.7).combined(with: .opacity))
        }
      }
      .overlay(alignment: .topTrailing) {
        if isHovered {
          Button(action: onRemove) {
            ZStack {
              Circle()
                .fill(Color.white)
              Image(systemName: "xmark")
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(.black)
            }
            .frame(width: 17, height: 17)
            .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
          }
          .buttonStyle(.plain)
          .offset(x: 6, y: -6)
          .help("从托盘移除")
          .accessibilityLabel("从托盘移除 \(item.displayName)")
          .transition(.scale(scale: 0.75).combined(with: .opacity))
        }
      }

      Text(item.displayName)
        .font(.system(size: 10.5, weight: .medium))
        .foregroundStyle(Color.white.opacity(isSelected ? 1.0 : 0.88))
        .multilineTextAlignment(.center)
        .lineLimit(2)
        .truncationMode(.middle)
        .frame(width: thumbWidth + 6, alignment: .top)
        .allowsHitTesting(false)
    }
    .frame(width: thumbWidth + 8)
    .onHover { hovering in
      withAnimation(reduceMotion ? .none : .easeOut(duration: 0.14)) {
        isHovered = hovering
      }
    }
    .animation(reduceMotion ? .none : .easeOut(duration: 0.14), value: isSelected)
  }
}

// MARK: - Inline Rename, Conversion & History Overlays

private struct OlloFileRenameBar: View {
  let item: OlloFileTrayItem
  @ObservedObject var store: OlloFileTrayStore

  @State private var draftName: String
  @FocusState private var isFocused: Bool

  init(item: OlloFileTrayItem, store: OlloFileTrayStore) {
    self.item = item
    self.store = store
    _draftName = State(initialValue: item.displayName)
  }

  var body: some View {
    VStack(spacing: 10) {
      HStack(spacing: 8) {
        Image(nsImage: store.previewImage(for: item.url))
          .resizable()
          .scaledToFit()
          .frame(width: 24, height: 24)
        Text("重命名文件")
          .font(.system(size: 12.5, weight: .semibold))
          .foregroundStyle(.white)
        Spacer(minLength: 0)
      }

      HStack(spacing: 8) {
        TextField("输入新文件名", text: $draftName)
          .textFieldStyle(.plain)
          .font(.system(size: 12.5))
          .foregroundStyle(.white)
          .padding(.horizontal, 10)
          .padding(.vertical, 6)
          .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
              .fill(Color.white.opacity(0.09))
              .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                  .strokeBorder(Color(red: 0.16, green: 0.54, blue: 1.0).opacity(0.75), lineWidth: 1)
              }
          )
          .focused($isFocused)
          .onSubmit {
            _ = store.renameItem(id: item.id, to: draftName)
          }

        Button("取消") {
          store.cancelRename()
        }
        .buttonStyle(.plain)
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(Color.white.opacity(0.72))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Capsule(style: .continuous).fill(Color.white.opacity(0.08)))

        Button("保存") {
          _ = store.renameItem(id: item.id, to: draftName)
        }
        .buttonStyle(.plain)
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Capsule(style: .continuous).fill(Color(red: 0.08, green: 0.50, blue: 1.0)))
      }
    }
    .padding(.horizontal, 20)
    .onAppear {
      isFocused = true
    }
  }
}

private struct OlloFileConversionBar: View {
  @ObservedObject var store: OlloFileTrayStore

  private var formats: [OlloFileConversionFormat] {
    OlloFileConverter.availableFormats(for: store.convertingURLs)
  }

  private var headerTitle: String {
    if store.convertingURLs.count == 1, let first = store.convertingURLs.first {
      return "转换「\(first.lastPathComponent)」"
    }
    return "转换 \(store.convertingURLs.count) 个文件"
  }

  var body: some View {
    VStack(spacing: 12) {
      HStack(spacing: 8) {
        Image(systemName: "arrow.triangle.2.circlepath")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(Color(red: 0.30, green: 0.66, blue: 1.0))

        Text(headerTitle)
          .font(.system(size: 12.5, weight: .semibold))
          .foregroundStyle(.white)
          .lineLimit(1)
          .truncationMode(.middle)

        Spacer(minLength: 0)

        Button("取消") {
          store.cancelConversion()
        }
        .buttonStyle(.plain)
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(Color.white.opacity(0.68))
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Capsule(style: .continuous).fill(Color.white.opacity(0.08)))
        .disabled(store.isConverting)
      }

      if store.isConverting {
        HStack(spacing: 8) {
          ProgressView()
            .controlSize(.small)
          Text("正在转换…")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Color.white.opacity(0.78))
        }
      } else {
        HStack(spacing: 8) {
          ForEach(formats) { format in
            Button {
              store.performConversion(to: format)
            } label: {
              Text(format.title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(
                  RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(red: 0.08, green: 0.24, blue: 0.46))
                    .overlay {
                      RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color(red: 0.22, green: 0.58, blue: 1.0).opacity(0.45), lineWidth: 0.8)
                    }
                )
            }
            .buttonStyle(.plain)
          }
        }
      }
    }
    .padding(.horizontal, 20)
  }
}

private struct OlloFileHistoryOverlay: View {
  @ObservedObject var store: OlloFileTrayStore

  var body: some View {
    VStack(spacing: 8) {
      HStack {
        Text("最近移除的文件")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(Color.white.opacity(0.85))
        Spacer(minLength: 0)
        if !store.history.isEmpty {
          Button("清空") {
            store.clearHistory()
          }
          .buttonStyle(.plain)
          .font(.system(size: 11, weight: .medium))
          .foregroundStyle(Color.white.opacity(0.58))
        }
        Button("返回") {
          store.showsHistory = false
        }
        .buttonStyle(.plain)
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(Color(red: 0.34, green: 0.68, blue: 1.0))
        .padding(.leading, 8)
      }
      .padding(.horizontal, 16)
      .padding(.top, 10)

      if store.history.isEmpty {
        Spacer(minLength: 0)
        Text("暂无历史记录")
          .font(.system(size: 12))
          .foregroundStyle(Color.white.opacity(0.42))
        Spacer(minLength: 0)
      } else {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 10) {
            ForEach(store.history) { item in
              Button {
                store.restoreFromHistory(item)
              } label: {
                VStack(spacing: 4) {
                  Image(nsImage: store.previewImage(for: item.url))
                    .resizable()
                    .scaledToFit()
                    .frame(width: 44, height: 34)
                    .padding(4)
                    .background(
                      RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.white.opacity(0.06))
                    )
                  Text(item.displayName)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.82))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(width: 58)
                }
              }
              .buttonStyle(.plain)
              .help("点击恢复到文件托盘")
            }
          }
          .padding(.horizontal, 16)
          .padding(.bottom, 10)
        }
      }
    }
  }
}

// MARK: - External File Drag 3-Card Drop Target Overlay

/// Shown automatically when the user drags files from Finder/Desktop over the collapsed notch:
/// 1. 文件托盘 (dashed card; previews latest tray item when populated)
/// 2. 隔空投送 (AirDrop)
/// 3. 转换 (Quick format conversion)
struct OlloFileExternalDropView: View {
  @ObservedObject var store: OlloFileTrayStore
  let reduceMotion: Bool
  let onDropAccepted: () -> Void
  let onDropCompleted: (OlloExternalFileDropOutcome) -> Void

  @State private var isTrayTargeted = false
  @State private var isAirDropTargeted = false
  @State private var isConvertTargeted = false

  var body: some View {
    HStack(spacing: 12) {
      trayCard
      airDropCard
      convertCard
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .accessibilityIdentifier("OlloFileExternalDropView")
  }

  private var trayCard: some View {
    let highlightBlue = Color(red: 0.16, green: 0.56, blue: 1.0)

    return ZStack {
      RoundedRectangle(cornerRadius: 18, style: .continuous)
        .fill(isTrayTargeted ? highlightBlue.opacity(0.16) : Color.white.opacity(0.03))
        .overlay {
          RoundedRectangle(cornerRadius: 18, style: .continuous)
            .strokeBorder(
              isTrayTargeted ? highlightBlue : Color.white.opacity(0.20),
              style: StrokeStyle(lineWidth: 1.5, dash: [7, 5])
            )
        }

      HStack(spacing: 10) {
        VStack(alignment: .leading, spacing: 6) {
          Image(systemName: "tray")
            .font(.system(size: 20, weight: .regular))
            .foregroundStyle(isTrayTargeted ? highlightBlue : Color.white.opacity(0.55))

          Text("文件托盘")
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(isTrayTargeted ? Color(red: 0.45, green: 0.78, blue: 1.0) : Color.white.opacity(0.58))
        }

        if let latest = store.items.last {
          Image(nsImage: store.previewImage(for: latest.url))
            .resizable()
            .scaledToFit()
            .frame(width: 36, height: 28)
            .padding(3)
            .background(
              RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.white.opacity(0.08))
            )
        }
      }
      .padding(.horizontal, 14)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .scaleEffect(isTrayTargeted && !reduceMotion ? 1.02 : 1.0)
    .animation(reduceMotion ? .none : .easeOut(duration: 0.14), value: isTrayTargeted)
    .onDrop(of: [.fileURL], isTargeted: $isTrayTargeted) { providers in
      onDropAccepted()
      Task { @MainActor in
        let urls = await OlloDroppedFileLoader.loadFileURLs(from: providers)
        _ = store.addFiles(urls)
        onDropCompleted(.addedToTray)
      }
      return true
    }
  }

  private var airDropCard: some View {
    solidActionDropCard(
      title: "隔空投送",
      isTargeted: isAirDropTargeted,
      icon: {
        OlloAirDropGlyph(
          color: isAirDropTargeted
            ? Color(red: 0.42, green: 0.78, blue: 1.0)
            : Color(red: 0.24, green: 0.62, blue: 1.0)
        )
        .frame(width: 22, height: 20)
      }
    )
    .onDrop(of: [.fileURL], isTargeted: $isAirDropTargeted) { providers in
      onDropAccepted()
      Task { @MainActor in
        let urls = await OlloDroppedFileLoader.loadFileURLs(from: providers)
        onDropCompleted(.sentViaAirDrop)
        store.sendViaAirDrop(urls: urls)
      }
      return true
    }
  }

  private var convertCard: some View {
    solidActionDropCard(
      title: "转换",
      isTargeted: isConvertTargeted,
      icon: {
        Image(systemName: "arrow.triangle.2.circlepath")
          .font(.system(size: 19, weight: .semibold))
          .foregroundStyle(
            isConvertTargeted
              ? Color(red: 0.42, green: 0.78, blue: 1.0)
              : Color(red: 0.24, green: 0.62, blue: 1.0)
          )
      }
    )
    .onDrop(of: [.fileURL], isTargeted: $isConvertTargeted) { providers in
      onDropAccepted()
      Task { @MainActor in
        let urls = await OlloDroppedFileLoader.loadFileURLs(from: providers)
        guard !urls.isEmpty else {
          onDropCompleted(.addedToTray)
          return
        }
        store.beginConversion(for: urls)
        onDropCompleted(.openedConverter)
      }
      return true
    }
  }

  private func solidActionDropCard<Icon: View>(
    title: String,
    isTargeted: Bool,
    @ViewBuilder icon: () -> Icon
  ) -> some View {
    ZStack(alignment: .leading) {
      RoundedRectangle(cornerRadius: 18, style: .continuous)
        .fill(
          isTargeted
            ? Color(red: 0.08, green: 0.27, blue: 0.52)
            : Color(red: 0.04, green: 0.13, blue: 0.24).opacity(0.92)
        )
        .overlay {
          RoundedRectangle(cornerRadius: 18, style: .continuous)
            .strokeBorder(
              isTargeted
                ? Color(red: 0.28, green: 0.66, blue: 1.0).opacity(0.75)
                : Color(red: 0.20, green: 0.50, blue: 0.85).opacity(0.18),
              lineWidth: isTargeted ? 1.5 : 0.75
            )
        }

      VStack(alignment: .leading, spacing: 8) {
        icon()
        Text(title)
          .font(.system(size: 13.5, weight: .medium))
          .foregroundStyle(
            isTargeted
              ? Color(red: 0.60, green: 0.84, blue: 1.0)
              : Color(red: 0.32, green: 0.64, blue: 0.96)
          )
      }
      .padding(.leading, 18)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .scaleEffect(isTargeted && !reduceMotion ? 1.02 : 1.0)
    .animation(reduceMotion ? .none : .easeOut(duration: 0.14), value: isTargeted)
  }
}

/// Crisp concentric open-ring AirDrop glyph matching macOS AirDrop iconography.
private struct OlloAirDropGlyph: View {
  let color: Color

  var body: some View {
    Canvas { context, size in
      let center = CGPoint(x: size.width * 0.5, y: size.height * 0.54)
      let radii: [CGFloat] = [size.height * 0.45, size.height * 0.30, size.height * 0.15]
      for radius in radii {
        var path = Path()
        path.addArc(
          center: center,
          radius: radius,
          startAngle: .degrees(132),
          endAngle: .degrees(408),
          clockwise: false
        )
        context.stroke(
          path,
          with: .color(color),
          style: StrokeStyle(lineWidth: 1.75, lineCap: .round)
        )
      }
      let dotRect = CGRect(x: center.x - 1.5, y: center.y - 1.5, width: 3, height: 3)
      context.fill(Path(ellipseIn: dotRect), with: .color(color))
    }
  }
}

// MARK: - Detached Apple Liquid Glass Action Window Below Bottom Dock

private extension View {
  @ViewBuilder
  func olloLiquidGlassPlatter(cornerRadius: CGFloat) -> some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    if #available(macOS 26.0, *) {
      self.glassEffect(.regular, in: shape)
    } else {
      self
        .background(.ultraThinMaterial, in: shape)
        .overlay {
          shape.strokeBorder(
            LinearGradient(
              colors: [Color.white.opacity(0.42), Color.white.opacity(0.12)],
              startPoint: .top,
              endPoint: .bottom
            ),
            lineWidth: 0.85
          )
        }
        .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
    }
  }
}

/// Floating Apple Liquid Glass post-staging action window centered below the bottom function dock
/// when `OlloFileTrayActionStyle.floatingPanel` is active on the expanded Files tab.
struct OlloFilesFloatingActionPanel: View {
  @ObservedObject var store: OlloFileTrayStore
  let reduceMotion: Bool
  @Environment(\.colorScheme) private var colorScheme

  private let cornerRadius: CGFloat = 24
  private var isDark: Bool { colorScheme == .dark }
  private var glyphPrimaryColor: Color {
    isDark ? Color.white.opacity(0.95) : Color.black.opacity(0.84)
  }

  private var captionText: String {
    if !store.convertingURLs.isEmpty {
      if store.convertingURLs.count == 1, let first = store.convertingURLs.first {
        return "选择目标格式 · \(first.lastPathComponent)"
      }
      return "选择目标格式 · 共 \(store.convertingURLs.count) 个文件"
    }
    if store.items.isEmpty {
      return "先将文件拖入上方托盘，或直接拖到下方执行操作"
    }
    if !store.selectedIDs.isEmpty {
      return "已选 \(store.selectedIDs.count) 个文件 · 点击下方功能或拖入单个文件"
    }
    return "暂存 \(store.items.count) 个文件 · 点击直接处理，或将文件拖到下方"
  }

  var body: some View {
    VStack(spacing: 12) {
      HStack(spacing: 6) {
        Text(captionText)
          .font(.system(size: 11.5, weight: .medium))
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)

        if !store.convertingURLs.isEmpty && !store.isConverting {
          Spacer(minLength: 4)
          Button("返回") {
            store.cancelConversion()
          }
          .buttonStyle(.plain)
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(Color.accentColor)
          .padding(.horizontal, 9)
          .padding(.vertical, 3)
          .background(
            Capsule(style: .continuous)
              .fill(Color.primary.opacity(isDark ? 0.12 : 0.07))
          )
        }
      }
      .padding(.horizontal, 18)

      if !store.convertingURLs.isEmpty {
        floatingConversionPicker
      } else {
        actionTilesRow
      }
    }
    .padding(.vertical, 13)
    .frame(
      width: OlloNotchGeometry.filesFloatingPanelWidth,
      height: OlloNotchGeometry.filesFloatingPanelHeight
    )
    .olloLiquidGlassPlatter(cornerRadius: cornerRadius)
    .animation(reduceMotion ? .none : .easeOut(duration: 0.16), value: store.convertingURLs)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("文件快捷操作悬浮窗")
    .accessibilityIdentifier("OlloFilesFloatingActionPanel")
  }

  private var actionTilesRow: some View {
    let hasStagedFiles = !store.items.isEmpty

    return HStack(spacing: 16) {
      OlloFloatingFileActionTile(
        title: "隔空投送",
        isEnabled: hasStagedFiles,
        accentTint: Color(red: 0.16, green: 0.56, blue: 1.0),
        reduceMotion: reduceMotion,
        icon: {
          OlloAirDropGlyph(color: glyphPrimaryColor)
            .frame(width: 24, height: 22)
        },
        onTap: {
          let targets = store.activeActionURLs
          guard !targets.isEmpty else {
            store.showNotice("请先拖入文件到托盘")
            return
          }
          store.sendViaAirDrop(urls: targets)
        },
        onDropURLs: { urls in
          _ = store.addFiles(urls)
          store.sendViaAirDrop(urls: urls)
        }
      )

      OlloFloatingFileActionTile(
        title: "格式转换",
        isEnabled: hasStagedFiles,
        accentTint: Color(red: 0.30, green: 0.52, blue: 1.0),
        reduceMotion: reduceMotion,
        icon: {
          Image(systemName: "arrow.triangle.2.circlepath")
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(.primary)
        },
        onTap: {
          let targets = store.activeActionURLs
          guard !targets.isEmpty else {
            store.showNotice("请先拖入文件到托盘")
            return
          }
          store.beginConversion(for: targets)
        },
        onDropURLs: { urls in
          _ = store.addFiles(urls)
          store.beginConversion(for: urls)
        }
      )

      OlloFloatingFileActionTile(
        title: "拷贝文件",
        isEnabled: hasStagedFiles,
        accentTint: Color.accentColor,
        reduceMotion: reduceMotion,
        icon: {
          Image(systemName: "doc.on.doc")
            .font(.system(size: 19, weight: .medium))
            .foregroundStyle(.primary)
        },
        onTap: {
          let targets = store.activeActionURLs
          guard !targets.isEmpty else {
            store.showNotice("请先拖入文件到托盘")
            return
          }
          store.copyURLsToPasteboard(targets)
        },
        onDropURLs: { urls in
          _ = store.addFiles(urls)
          store.copyURLsToPasteboard(urls)
        }
      )

      OlloFloatingFileActionTile(
        title: "Finder 显示",
        isEnabled: hasStagedFiles,
        accentTint: Color.accentColor,
        reduceMotion: reduceMotion,
        icon: {
          Image(systemName: "folder")
            .font(.system(size: 19, weight: .medium))
            .foregroundStyle(.primary)
        },
        onTap: {
          let targets = store.activeActionURLs
          guard !targets.isEmpty else {
            store.showNotice("请先拖入文件到托盘")
            return
          }
          store.revealURLsInFinder(targets)
        },
        onDropURLs: { urls in
          _ = store.addFiles(urls)
          store.revealURLsInFinder(urls)
        }
      )
    }
    .padding(.horizontal, 18)
  }

  private var floatingConversionPicker: some View {
    let formats = OlloFileConverter.availableFormats(for: store.convertingURLs)

    return Group {
      if store.isConverting {
        HStack(spacing: 8) {
          ProgressView()
            .controlSize(.small)
          Text("正在转换并写入托盘…")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        HStack(spacing: 8) {
          ForEach(formats) { format in
            Button {
              store.performConversion(to: format)
            } label: {
              VStack(spacing: 4) {
                Image(systemName: format == .zip ? "doc.zipper" : "doc.badge.gearshape")
                  .font(.system(size: 16, weight: .medium))
                  .foregroundStyle(.primary)
                Text(format.title)
                  .font(.system(size: 11.5, weight: .semibold))
                  .foregroundStyle(.primary)
              }
              .frame(maxWidth: .infinity)
              .frame(height: 64)
              .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                  .fill(Color.primary.opacity(isDark ? 0.10 : 0.055))
                  .overlay {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                      .strokeBorder(
                        Color.white.opacity(isDark ? 0.20 : 0.55),
                        lineWidth: 0.75
                      )
                  }
              )
            }
            .buttonStyle(.plain)
          }
        }
        .padding(.horizontal, 18)
      }
    }
    .frame(height: 82)
  }
}

private struct OlloFloatingFileActionTile<Icon: View>: View {
  let title: String
  let isEnabled: Bool
  let accentTint: Color
  let reduceMotion: Bool
  @ViewBuilder let icon: () -> Icon
  let onTap: () -> Void
  let onDropURLs: ([URL]) -> Void

  @Environment(\.colorScheme) private var colorScheme
  @State private var isHovered = false
  @State private var isDropTargeted = false

  private var isDark: Bool { colorScheme == .dark }

  var body: some View {
    let highlighted = isHovered || isDropTargeted
    let wellFill: Color =
      if isDropTargeted {
        accentTint.opacity(isDark ? 0.34 : 0.22)
      } else if isHovered {
        Color.primary.opacity(isDark ? 0.14 : 0.09)
      } else {
        Color.primary.opacity(isEnabled ? (isDark ? 0.08 : 0.05) : (isDark ? 0.045 : 0.03))
      }

    let rimStroke: Color =
      if isDropTargeted {
        accentTint.opacity(0.88)
      } else {
        Color.white.opacity(
          highlighted
            ? (isDark ? 0.34 : 0.75)
            : (isDark ? 0.16 : 0.48)
        )
      }

    Button(action: onTap) {
      VStack(spacing: 7) {
        ZStack {
          RoundedRectangle(cornerRadius: 15, style: .continuous)
            .fill(wellFill)
            .overlay {
              RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(rimStroke, lineWidth: isDropTargeted ? 1.5 : 0.8)
            }
            .frame(width: 56, height: 52)

          icon()
            .opacity(isEnabled || highlighted ? 0.96 : 0.45)
        }

        Text(title)
          .font(.system(size: 11.5, weight: .medium))
          .foregroundStyle(.primary.opacity(isEnabled || highlighted ? 0.88 : 0.45))
          .lineLimit(1)
      }
      .frame(maxWidth: .infinity)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .scaleEffect(highlighted && !reduceMotion ? 1.04 : 1.0)
    .onHover { isHovered = $0 }
    .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
      Task { @MainActor in
        let urls = await OlloDroppedFileLoader.loadFileURLs(from: providers)
        guard !urls.isEmpty else { return }
        onDropURLs(urls)
      }
      return true
    }
    .animation(reduceMotion ? .none : .easeOut(duration: 0.14), value: highlighted)
  }
}
