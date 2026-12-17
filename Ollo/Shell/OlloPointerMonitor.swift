import AppKit

@MainActor
final class OlloPointerMonitor {
  private weak var model: OlloNotchModel?
  private var localMonitor: Any?
  private var globalMonitor: Any?
  private var baselineDragChangeCount: Int

  init(model: OlloNotchModel) {
    self.model = model
    self.baselineDragChangeCount = NSPasteboard(name: .drag).changeCount
  }

  func start() {
    guard localMonitor == nil, globalMonitor == nil else { return }
    baselineDragChangeCount = NSPasteboard(name: .drag).changeCount
    let localEvents: NSEvent.EventTypeMask = [
      .mouseMoved, .leftMouseDragged, .rightMouseDragged,
      .leftMouseDown, .leftMouseUp,
    ]
    let globalEvents: NSEvent.EventTypeMask = [
      .mouseMoved, .leftMouseDragged, .rightMouseDragged,
      .leftMouseDown, .leftMouseUp,
    ]

    localMonitor = NSEvent.addLocalMonitorForEvents(matching: localEvents) { [weak self] event in
      guard let self else { return event }
      let point =
        event.window.map { $0.convertPoint(toScreen: event.locationInWindow) }
        ?? NSEvent.mouseLocation

      switch event.type {
      case .leftMouseDown:
        self.recordDragBaseline()
        if let model = self.model,
          event.window is OlloNotchWindow,
          model.containsActivePointer(point, in: model.state)
        {
          model.handlePrimaryClick(at: point)
        } else {
          self.model?.handleOutsideClick(at: point)
        }
        return event
      case .leftMouseUp:
        self.handleMouseUp()
        return event
      case .leftMouseDragged:
        self.handleDragMove(point)
        return event
      default:
        self.sendPointer(point)
        return event
      }
    }

    globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: globalEvents) { [weak self] event in
      let point = NSEvent.mouseLocation
      switch event.type {
      case .leftMouseDown:
        self?.dispatchMain {
          self?.recordDragBaseline()
          self?.model?.handleOutsideClick(at: point)
        }
      case .leftMouseUp:
        self?.dispatchMain {
          self?.handleMouseUp()
        }
      case .leftMouseDragged:
        self?.dispatchMain {
          self?.handleDragMove(point)
        }
      default:
        self?.sendPointer(point)
      }
    }

    model?.updatePointer(NSEvent.mouseLocation)
  }

  func stop() {
    if let localMonitor { NSEvent.removeMonitor(localMonitor) }
    if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
    localMonitor = nil
    globalMonitor = nil
  }

  private func recordDragBaseline() {
    baselineDragChangeCount = NSPasteboard(name: .drag).changeCount
  }

  private func hasFreshExternalFileDrag() -> Bool {
    guard !OlloFileTrayStore.shared.isDraggingOut else { return false }
    let dragPasteboard = NSPasteboard(name: .drag)
    guard dragPasteboard.changeCount != baselineDragChangeCount else { return false }
    return dragPasteboard.canReadObject(
      forClasses: [NSURL.self],
      options: [.urlReadingFileURLsOnly: true]
    )
  }

  private func handleDragMove(_ point: CGPoint) {
    guard let model else { return }
    if hasFreshExternalFileDrag() {
      if model.isExternalFileDrag {
        model.updateExternalFileDrag(at: point)
      } else if model.state != .expanded,
        model.geometry.containsExternalDragTrigger(point, hasActiveMusic: model.hasActiveMusic)
      {
        model.beginExternalFileDrag(at: point)
      }
      return
    }
    model.updatePointer(point)
  }

  private func handleMouseUp() {
    recordDragBaseline()
    if model?.isExternalFileDrag == true {
      model?.scheduleExternalFileDragEnd()
    }
  }

  private nonisolated func sendPointer(_ point: CGPoint) {
    dispatchMain {
      guard let model = self.model else { return }
      if model.isExternalFileDrag, (NSEvent.pressedMouseButtons & 1) == 0 {
        self.recordDragBaseline()
        model.scheduleExternalFileDragEnd()
        return
      }
      model.updatePointer(point)
    }
  }

  private nonisolated func dispatchMain(_ work: @escaping @MainActor () -> Void) {
    if Thread.isMainThread {
      MainActor.assumeIsolated { work() }
    } else {
      Task { @MainActor in work() }
    }
  }
}
