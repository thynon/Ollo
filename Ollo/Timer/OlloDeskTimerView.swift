import AppKit
import SwiftUI

private enum OlloDeskTimerComposerPhase: Equatable {
  case closed
  case stretching
  case naming
}

extension View {
  fileprivate func olloPureBlackPill<S: InsettableShape>(in shape: S) -> some View {
    self
      .background(
        shape
          .fill(Color.black)
          .overlay {
            shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
          }
      )
  }
}

// MARK: - Main Floating / Edge-Docked Timer Bar View

struct OlloDeskTimerBarView: View {
  @ObservedObject var store: OlloDeskTimerStore
  let onKeyInputNeeded: (Bool) -> Void
  let onBarDragChanged: (CGPoint) -> Void
  let onBarDragEnded: () -> Void
  var onStripWidthChanged: (CGFloat) -> Void = { _ in }

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var composerPhase: OlloDeskTimerComposerPhase = .closed
  @State private var peelProgress: CGFloat = 0
  @State private var draftMinutes: Int = 1
  @State private var draftKind: OlloDeskTimerKind = .reminder
  @State private var draftTitle: String = ""
  @State private var dragStretchWidth: CGFloat = 0
  @State private var isDraggingStretch = false
  @State private var anchorHovered = false

  private let pillHeight: CGFloat = 36
  private let itemSpacing: CGFloat = 8
  private let composerBaseWidth: CGFloat = 148

  private var isComposerOpen: Bool { composerPhase != .closed }
  private var expandsLeft: Bool { store.layout.expandsLeft }
  private var anchorItem: OlloDeskTimerItem? {
    store.items.first(where: \.isCompactCircle)
  }

  var body: some View {
    TimelineView(.periodic(from: .now, by: 1)) { context in
      let layout = store.layout
      let size = layout.contact.size
      ZStack {
        // Keep the anchor and its gesture alive when the expansion direction flips.
        anchor(now: context.date)
          .frame(width: size.width, height: size.height)
          .position(layout.center)
          .zIndex(1)

        HStack(spacing: 0) {
          composerPill(now: context.date)
            .environment(\.layoutDirection, .leftToRight)
          if store.items.count > (anchorItem == nil ? 0 : 1) {
            HStack(spacing: itemSpacing) {
              activeTimersStrip(now: context.date)
            }
            .padding(.leading, itemSpacing)
          }
        }
        .environment(\.layoutDirection, expandsLeft ? .rightToLeft : .leftToRight)
        .fixedSize()
        .onGeometryChange(for: CGFloat.self) {
          $0.size.width
        } action: {
          onStripWidthChanged($0)
        }
        .frame(width: 0, height: pillHeight, alignment: expandsLeft ? .trailing : .leading)
        .position(x: layout.center.x + (expandsLeft ? -1 : 1) * size.width / 2, y: layout.center.y)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .onChange(of: context.date) { _, tick in store.checkCompletions(at: tick) }
    }
    .environment(\.colorScheme, .dark)
    .environment(\.layoutDirection, .leftToRight)
    .animation(springAnim, value: store.items)
  }

  private var springAnim: Animation? {
    reduceMotion ? .easeInOut(duration: 0.16) : .spring(response: 0.30, dampingFraction: 0.80)
  }

  @ViewBuilder
  private func activeTimersStrip(now: Date) -> some View {
    let anchorID = anchorItem?.id
    ForEach(store.items.filter { $0.id != anchorID }) { item in
      if item.isCompactCircle {
        OlloCompactCircleTimerView(
          item: item,
          now: now,
          size: pillHeight,
          reduceMotion: reduceMotion,
          onDragChanged: onBarDragChanged,
          onDragEnded: onBarDragEnded,
          onRemove: {
            withAnimation(springAnim) {
              store.removeTimer(id: item.id)
            }
          }
        )
        .environment(\.layoutDirection, .leftToRight)
        .transition(.scale(scale: 0.78).combined(with: .opacity))
      } else {
        OlloTitledTimerPillView(
          item: item,
          now: now,
          height: pillHeight,
          reduceMotion: reduceMotion,
          onDragChanged: onBarDragChanged,
          onDragEnded: onBarDragEnded,
          onToggleComplete: {
            withAnimation(springAnim) {
              store.toggleCompleted(id: item.id)
            }
          },
          onRemove: {
            withAnimation(springAnim) {
              store.removeTimer(id: item.id)
            }
          }
        )
        .environment(\.layoutDirection, .leftToRight)
        .transition(
          .scale(scale: 0.86, anchor: expandsLeft ? .trailing : .leading).combined(with: .opacity))
      }
    }
  }

  private func composerPill(now: Date) -> some View {
    let kinematics = OlloTimerPeelKinematics(
      progress: peelProgress,
      pillHeight: pillHeight,
      targetWidth: composerPhase == .naming ? 248 : composerBaseWidth + dragStretchWidth,
      gap: itemSpacing,
      reduceMotion: reduceMotion
    )
    return OlloDeskTimerComposerPill(
      phase: $composerPhase,
      minutes: $draftMinutes,
      kind: $draftKind,
      title: $draftTitle,
      stretchWidth: $dragStretchWidth,
      isDragging: $isDraggingStretch,
      kinematics: kinematics,
      expandsLeft: expandsLeft,
      now: now,
      height: pillHeight,
      reduceMotion: reduceMotion,
      onKeyInputNeeded: onKeyInputNeeded,
      onSubmit: commitDraft
    )
    .animation(
      reduceMotion ? nil : OlloTimerStretchKinematics.recovery, value: composerPhase == .naming
    )
    .allowsHitTesting(isComposerOpen && peelProgress > 0)
  }

  private func anchor(now: Date) -> some View {
    let item = anchorItem
    let isOpen = isComposerOpen
    let layout = store.layout
    return OlloDraggableControl(
      onTap: {
        if isOpen { closeComposerWithLiquidMerge() } else { openComposerWithLiquidPeel() }
      },
      onDragChanged: onBarDragChanged,
      onDragEnded: onBarDragEnded
    ) {
      ZStack {
        OlloSideBlobEdgeShape(contact: layout.contact).fill(.black)
        if let item, !isOpen {
          OlloTimerDial(item: item, now: now)
        } else {
          Image(systemName: "plus")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .rotationEffect(.degrees(isOpen ? 45 : 0))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isOpen)
        }
      }
      .contentShape(Rectangle())
    }
    .overlay(alignment: expandsLeft ? .topLeading : .topTrailing) {
      if let item, !isOpen, anchorHovered, !layout.isDragging {
        OlloTimerDismissBadge { store.removeTimer(id: item.id) }
          .offset(x: expandsLeft ? -2 : 2, y: -3)
      }
    }
    .onHover { anchorHovered = $0 }
    .help(isOpen ? "取消新建倒计时" : "点击新建倒计时，拖动可吸附屏幕底部或两侧")
    .accessibilityLabel(isOpen ? "取消新建倒计时" : "新建倒计时")
  }

  private func openComposerWithLiquidPeel() {
    draftMinutes = 1
    draftKind = .reminder
    draftTitle = ""
    dragStretchWidth = 0
    isDraggingStretch = false
    peelProgress = 0
    composerPhase = .stretching

    let anim: Animation =
      reduceMotion
      ? .easeInOut(duration: 0.16)
      : .linear(duration: 0.34)
    withAnimation(anim) {
      peelProgress = 1
    }
  }

  private func closeComposerWithLiquidMerge() {
    onKeyInputNeeded(false)
    if reduceMotion {
      resetComposerImmediately()
      return
    }
    withAnimation(.linear(duration: 0.26)) {
      peelProgress = 0
    } completion: {
      if peelProgress <= 0.02 {
        resetComposerImmediately()
      }
    }
  }

  private func commitDraft() {
    guard peelProgress > 0 else { return }
    _ = store.addTimer(title: draftTitle, kind: draftKind, minutes: draftMinutes)
    closeComposerWithLiquidMerge()
  }

  private func resetComposerImmediately() {
    composerPhase = .closed
    peelProgress = 0
    draftTitle = ""
    dragStretchWidth = 0
    isDraggingStretch = false
    onKeyInputNeeded(false)
  }
}

/// The white dial and its three dots keep their size as the liquid changes shape.
struct OlloTimerDial: View {
  let item: OlloDeskTimerItem
  let now: Date

  var body: some View {
    let finished = item.isFinished(at: now)
    let color: Color = finished ? .orange : .white
    ZStack {
      Circle().trim(from: 0.09, to: 0.91)
        .stroke(.white.opacity(0.23), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
        .rotationEffect(.degrees(-90))
      Circle().trim(from: 0.09, to: 0.09 + 0.82 * item.remainingFraction(at: now))
        .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
        .rotationEffect(.degrees(-90))
      ForEach(-1...1, id: \.self) { dot in
        Circle().fill(color)
          .frame(width: 2.3, height: 2.3)
          .offset(x: CGFloat(dot) * 3.7, y: dot == 0 ? -11.5 : -10.8)
      }
      Text("\(item.remainingMinutes(at: now))")
        .font(.system(size: 10, weight: .bold).monospacedDigit())
        .minimumScaleFactor(0.75)
        .lineLimit(1)
        .foregroundStyle(color)
        .frame(width: 18)
    }
    .frame(width: 23, height: 23)
    .accessibilityLabel(item.formattedRemainingLabel(at: now))
  }
}

// MARK: - Draggable Control Wrapper (Distinguishes Tap vs Window Drag)

private struct OlloDraggableControl<Content: View>: View {
  let onTap: () -> Void
  let onDragChanged: (CGPoint) -> Void
  let onDragEnded: () -> Void
  @ViewBuilder let content: () -> Content

  @State private var didDrag = false
  @State private var press: CGPoint?

  var body: some View {
    content()
      .gesture(
        DragGesture(minimumDistance: 0)
          .onChanged { value in
            let mouse = NSEvent.mouseLocation
            let start =
              press
              ?? CGPoint(
                x: mouse.x - value.translation.width, y: mouse.y + value.translation.height)
            press = start
            if !didDrag, hypot(mouse.x - start.x, mouse.y - start.y) >= 4 {
              didDrag = true
            }
            if didDrag {
              onDragChanged(start)
            }
          }
          .onEnded { _ in
            if didDrag {
              onDragEnded()
            } else {
              onTap()
            }
            press = nil
            didDrag = false
          }
      )
  }
}

// MARK: - Stretch-to-Set Composer Capsule

private struct OlloDeskTimerComposerPill: View, Animatable {
  @Binding var phase: OlloDeskTimerComposerPhase
  @Binding var minutes: Int
  @Binding var kind: OlloDeskTimerKind
  @Binding var title: String
  @Binding var stretchWidth: CGFloat
  @Binding var isDragging: Bool

  var kinematics: OlloTimerPeelKinematics
  let expandsLeft: Bool
  let now: Date
  let height: CGFloat
  let reduceMotion: Bool
  let onKeyInputNeeded: (Bool) -> Void
  let onSubmit: () -> Void

  @FocusState private var isTitleFocused: Bool
  @State private var isGripHovered = false
  @State private var isResizeCursorPushed = false

  // Lay out the editor inside the current contour, including when a short pull
  // needs to grow on release. An independently animated frame can clip new controls.
  var animatableData: AnimatablePair<CGFloat, CGFloat> {
    get { .init(kinematics.progress, kinematics.targetWidth) }
    set {
      kinematics.progress = newValue.first
      kinematics.targetWidth = newValue.second
    }
  }

  var body: some View {
    let width = kinematics.capsuleWidth
    let separation = kinematics.separationDistance
    let direction: CGFloat = expandsLeft ? -1 : 1
    let alignment: Alignment = expandsLeft ? .trailing : .leading
    ZStack(alignment: alignment) {
      OlloTimerStretchInk(stretchWidth: stretchWidth, labelWidth: 123, isTracking: isDragging)
        .frame(width: width, height: height)
        .scaleEffect(x: direction, y: 1)
        .background(alignment: alignment) {
          OlloTimerInkBridge(neck: kinematics.neckThickness, recoil: kinematics.recoil)
            .fill(.black)
            .frame(width: separation, height: height)
            .offset(x: direction * (height / 2 - separation))
            .allowsHitTesting(false)
        }
        .opacity(reduceMotion ? Double(kinematics.progress) : 1)

      HStack(spacing: 7) {
        if expandsLeft && phase == .stretching {
          dragGripHandle.transition(.identity)
          Spacer(minLength: 4)
          targetClock
          durationControls
            .transition(reduceMotion ? .identity : .opacity.animation(.easeOut(duration: 0.07)))
        } else {
          durationControls
            .transition(.asymmetric(insertion: .opacity, removal: .identity))
          if phase == .stretching {
            targetClock
            Spacer(minLength: 4)
            dragGripHandle.transition(.identity)
          } else if phase == .naming {
            editorControls
              .transition(editorTransition)
          }
        }
      }
      .padding(.leading, (expandsLeft && phase == .stretching) ? 6 : 11)
      .padding(.trailing, (expandsLeft && phase == .stretching) ? 11 : 6)
      .frame(width: kinematics.targetWidth)
      .frame(width: width, alignment: alignment)
      .clipped()
      .opacity(kinematics.contentOpacity)
    }
    .frame(width: width, height: height, alignment: alignment)
    .frame(
      width: phase == .closed ? 0 : max(0, width + separation - height), height: height,
      alignment: expandsLeft ? .leading : .trailing
    )
    .opacity(kinematics.progress > 0 ? 1 : 0)
    .accessibilityHidden(phase == .closed)
    .onChange(of: phase) { _, newPhase in
      onKeyInputNeeded(newPhase == .naming)
      isTitleFocused = newPhase == .naming
    }
  }

  // Keep the readout together. When opening to the left it fades between ends
  // on release instead of travelling across the title field.
  @ViewBuilder
  private var durationControls: some View {
    leadingModeIcon

    Button {
      if phase == .naming {
        phase = .stretching
      } else {
        phase = .naming
      }
    } label: {
      Text("\(minutes) min")
        .font(.system(size: 12.5, weight: .medium).monospacedDigit())
        .foregroundStyle(Color.white.opacity(0.94))
        .fixedSize()
    }
    .buttonStyle(.plain)
  }

  private var editorTransition: AnyTransition {
    guard !reduceMotion else { return .identity }
    return .asymmetric(
      insertion: .opacity.animation(.easeInOut(duration: 0.14).delay(expandsLeft ? 0.07 : 0)),
      removal: .identity)
  }

  @ViewBuilder
  private var editorControls: some View {
    TextField(kind.placeholder, text: $title)
      .textFieldStyle(.plain)
      .font(.system(size: 12.5, weight: .regular))
      .foregroundStyle(.white)
      .focused($isTitleFocused)
      .onSubmit(onSubmit)
      .frame(maxWidth: .infinity)

    Button(action: onSubmit) {
      Image(systemName: "arrow.up")
        .font(.system(size: 11, weight: .bold))
        .foregroundStyle(Color.white.opacity(0.94))
        .frame(width: 24, height: 24)
        .background(Circle().fill(Color.white.opacity(0.16)))
    }
    .buttonStyle(.plain)
    .help("开始倒计时")
    .accessibilityLabel("开始倒计时")
  }

  @ViewBuilder
  private var targetClock: some View {
    if stretchWidth > 16 {
      let clock = OlloDeskTimerStore.formattedTargetClock(minutes: minutes, from: now)
      let visibility = OlloLiquidDockKinematics.smoothstep(16, 26, stretchWidth)
      Text(expandsLeft ? "\(clock) ·" : "· \(clock)")
        .font(.system(size: 11.5, weight: .regular).monospacedDigit())
        .foregroundStyle(Color.white.opacity(0.46 * visibility))
        .fixedSize()
        .transition(.identity)
    }
  }

  @ViewBuilder
  private var leadingModeIcon: some View {
    if phase == .naming {
      Button {
        withAnimation(reduceMotion ? .none : .spring(response: 0.24, dampingFraction: 0.80)) {
          kind = (kind == .reminder) ? .task : .reminder
        }
      } label: {
        Group {
          if kind == .reminder {
            OlloPieClockGlyph(fraction: Double(min(minutes, 60)) / 60.0)
          } else {
            Image(systemName: "checkmark.circle")
              .font(.system(size: 14.5, weight: .medium))
              .foregroundStyle(Color.white.opacity(0.84))
          }
        }
        .frame(width: 18, height: 18)
        .contentShape(Circle())
      }
      .buttonStyle(.plain)
      .help(kind == .reminder ? "切换为待办任务" : "切换为倒计时提醒")
    } else {
      OlloPieClockGlyph(fraction: Double(min(minutes, 60)) / 60.0)
        .frame(width: 18, height: 18)
    }
  }

  private var dragGripHandle: some View {
    HStack(spacing: 2.5) {
      ForEach(0..<3, id: \.self) { _ in
        Capsule(style: .continuous)
          .fill(Color.white.opacity(isGripHovered || isDragging ? 0.90 : 0.48))
          .frame(width: 1.5, height: 11)
      }
    }
    .padding(.horizontal, 8)
    .frame(height: height)
    .contentShape(Rectangle())
    .onHover { hovering in
      isGripHovered = hovering
      if hovering, !isResizeCursorPushed {
        NSCursor.resizeLeftRight.push()
        isResizeCursorPushed = true
      } else if !hovering, isResizeCursorPushed {
        NSCursor.pop()
        isResizeCursorPushed = false
      }
    }
    .onDisappear {
      if isResizeCursorPushed {
        NSCursor.pop()
        isResizeCursorPushed = false
      }
    }
    .gesture(
      DragGesture(minimumDistance: 0, coordinateSpace: .global)
        .onChanged { value in
          isDragging = true
          let signed = expandsLeft ? -value.translation.width : value.translation.width
          stretchWidth = OlloTimerStretchKinematics.width(forDragDelta: signed)
          let nextMinutes = OlloDeskTimerStore.minutes(forDragDelta: signed)
          if nextMinutes != minutes {
            minutes = nextMinutes
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
          }
        }
        .onEnded { _ in
          isDragging = false
          stretchWidth = 0
          phase = .naming
        }
    )
  }
}

// MARK: - Active Pure-Black Timer Pills (Draggable)

private struct OlloCompactCircleTimerView: View {
  let item: OlloDeskTimerItem
  let now: Date
  let size: CGFloat
  let reduceMotion: Bool
  let onDragChanged: (CGPoint) -> Void
  let onDragEnded: () -> Void
  let onRemove: () -> Void

  @State private var isHovered = false

  var body: some View {
    let finished = item.isFinished(at: now)
    let fraction = item.remainingFraction(at: now)
    let label = finished ? "0" : "\(item.remainingMinutes(at: now))"

    OlloDraggableControl(
      onTap: {},
      onDragChanged: onDragChanged,
      onDragEnded: onDragEnded
    ) {
      ZStack {
        Circle()
          .stroke(Color.white.opacity(0.14), lineWidth: 2.2)
          .padding(1.5)

        Circle()
          .trim(from: 0, to: CGFloat(fraction))
          .stroke(
            finished ? Color(red: 1.0, green: 0.72, blue: 0.28) : Color.white.opacity(0.95),
            style: StrokeStyle(lineWidth: 2.2, lineCap: .round)
          )
          .rotationEffect(.degrees(-90))
          .padding(1.5)

        Text(label)
          .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
          .foregroundStyle(finished ? Color(red: 1.0, green: 0.78, blue: 0.36) : .white)
      }
      .frame(width: size, height: size)
      .olloPureBlackPill(in: Circle())
      .shadow(color: .black.opacity(0.28), radius: 10, y: 4)
    }
    .overlay(alignment: .topTrailing) {
      if isHovered {
        OlloTimerDismissBadge(action: onRemove)
          .offset(x: 4, y: -4)
          .transition(.scale(scale: 0.75).combined(with: .opacity))
      }
    }
    .onHover { hovering in
      withAnimation(reduceMotion ? .none : .easeOut(duration: 0.14)) {
        isHovered = hovering
      }
    }
    .help(finished ? "倒计时已结束，点击右上角关闭" : "剩余 \(item.formattedRemainingLabel(at: now))（可拖动位置或吸附屏幕边缘）")
  }
}

private struct OlloTitledTimerPillView: View {
  let item: OlloDeskTimerItem
  let now: Date
  let height: CGFloat
  let reduceMotion: Bool
  let onDragChanged: (CGPoint) -> Void
  let onDragEnded: () -> Void
  let onToggleComplete: () -> Void
  let onRemove: () -> Void

  @State private var isHovered = false

  var body: some View {
    let finished = item.isFinished(at: now)

    OlloDraggableControl(
      onTap: {
        if item.kind == .task {
          onToggleComplete()
        }
      },
      onDragChanged: onDragChanged,
      onDragEnded: onDragEnded
    ) {
      HStack(spacing: 8) {
        if item.kind == .task {
          Image(systemName: item.isCompleted ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(
              item.isCompleted
                ? Color(red: 0.24, green: 0.78, blue: 0.45)
                : Color.white.opacity(0.65)
            )
        }

        Text(item.title)
          .font(.system(size: 12.5, weight: .medium))
          .frame(maxWidth: 205)
          .foregroundStyle(Color.white.opacity(item.isCompleted ? 0.45 : 0.94))
          .strikethrough(item.isCompleted)
          .lineLimit(1)

        Text(item.isCompleted ? "已完成" : item.formattedRemainingLabel(at: now))
          .font(.system(size: 11, weight: .medium).monospacedDigit())
          .foregroundStyle(
            finished && !item.isCompleted
              ? Color(red: 1.0, green: 0.78, blue: 0.36)
              : Color.white.opacity(0.76)
          )
          .padding(.horizontal, 7)
          .padding(.vertical, 3)
          .background(
            Capsule(style: .continuous)
              .fill(
                finished && !item.isCompleted
                  ? Color(red: 1.0, green: 0.68, blue: 0.22).opacity(0.22)
                  : Color.white.opacity(0.11)
              )
          )
      }
      .padding(.leading, 12)
      .padding(.trailing, 8)
      .frame(height: height)
      .olloPureBlackPill(in: Capsule(style: .continuous))
      .shadow(color: .black.opacity(0.28), radius: 10, y: 4)
    }
    .overlay(alignment: .topTrailing) {
      if isHovered {
        OlloTimerDismissBadge(action: onRemove)
          .offset(x: 4, y: -4)
          .transition(.scale(scale: 0.75).combined(with: .opacity))
      }
    }
    .onHover { hovering in
      withAnimation(reduceMotion ? .none : .easeOut(duration: 0.14)) {
        isHovered = hovering
      }
    }
  }
}

private struct OlloTimerDismissBadge: View {
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: "xmark")
        .font(.system(size: 7.5, weight: .bold))
        .foregroundStyle(.black)
        .frame(width: 15, height: 15)
        .background(Circle().fill(Color.white.opacity(0.94)))
        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
    }
    .buttonStyle(.plain)
    .help("移除倒计时")
  }
}

/// Crisp live pie-wedge clock icon matching the circular timer dial.
private struct OlloPieClockGlyph: View {
  let fraction: Double

  var body: some View {
    Canvas { context, size in
      let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
      let radius = min(size.width, size.height) * 0.44
      let clamped = min(1, max(0.04, fraction))

      let ringRect = CGRect(
        x: center.x - radius,
        y: center.y - radius,
        width: radius * 2,
        height: radius * 2
      )
      context.stroke(
        Path(ellipseIn: ringRect),
        with: .color(.white.opacity(0.80)),
        lineWidth: 1.35
      )

      var wedge = Path()
      wedge.move(to: center)
      wedge.addArc(
        center: center,
        radius: radius - 2.0,
        startAngle: .degrees(-90),
        endAngle: .degrees(-90 + 360 * clamped),
        clockwise: false
      )
      wedge.closeSubpath()
      context.fill(wedge, with: .color(.white.opacity(0.90)))
    }
  }
}
