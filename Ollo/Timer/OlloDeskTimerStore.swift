import AppKit
import Foundation

enum OlloDeskTimerDockEdge: String, Codable, Equatable {
  case floating
  case bottom
  case left
  case right
}

enum OlloDeskTimerKind: String, Codable, Equatable {
  case reminder
  case task

  var placeholder: String {
    switch self {
    case .reminder: "提醒事项…"
    case .task: "待办任务…"
    }
  }
}

struct OlloDeskTimerItem: Identifiable, Equatable, Codable {
  let id: UUID
  var title: String
  var kind: OlloDeskTimerKind
  let totalSeconds: TimeInterval
  let createdAt: Date
  let targetDate: Date
  var isCompleted: Bool

  init(
    id: UUID = UUID(),
    title: String,
    kind: OlloDeskTimerKind = .reminder,
    minutes: Int,
    now: Date = Date(),
    isCompleted: Bool = false
  ) {
    let clampedMinutes = max(1, minutes)
    self.id = id
    self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    self.kind = kind
    self.totalSeconds = TimeInterval(clampedMinutes * 60)
    self.createdAt = now
    self.targetDate = now.addingTimeInterval(self.totalSeconds)
    self.isCompleted = isCompleted
  }

  var isCompactCircle: Bool {
    title.isEmpty
  }

  func remainingSeconds(at now: Date) -> TimeInterval {
    max(0, targetDate.timeIntervalSince(now))
  }

  func remainingMinutes(at now: Date) -> Int {
    let remaining = remainingSeconds(at: now)
    if remaining <= 0 { return 0 }
    return Int(ceil(remaining / 60.0))
  }

  /// Fraction remaining in `0...1` (1 = just started, 0 = finished).
  func remainingFraction(at now: Date) -> Double {
    guard totalSeconds > 0 else { return 0 }
    return min(1, max(0, remainingSeconds(at: now) / totalSeconds))
  }

  func isFinished(at now: Date) -> Bool {
    remainingSeconds(at: now) <= 0
  }

  func formattedRemainingLabel(at now: Date) -> String {
    let remaining = remainingSeconds(at: now)
    if remaining <= 0 { return "已到时" }
    if remaining < 60 {
      return "\(Int(ceil(remaining)))s"
    }
    return "\(remainingMinutes(at: now)) min"
  }
}

@MainActor
final class OlloDeskTimerStore: ObservableObject {
  static let shared = OlloDeskTimerStore()

  private enum Keys {
    static let chime = "OlloDeskTimer.chime"
    static let isEnabled = "OlloDeskTimer.isEnabled"
    static let items = "OlloDeskTimer.items"
  }

  static let minMinutes = 1
  static let maxMinutes = 120
  nonisolated static let maxStretchDelta: CGFloat = 220

  @Published var layout = OlloTimerBarLayout(
    center: .zero, contact: OlloTimerDockContact(), expandsLeft: false, isDragging: false
  )

  @Published var playsCompletionChime: Bool {
    didSet { userDefaults.set(playsCompletionChime, forKey: Keys.chime) }
  }

  @Published var isEnabled: Bool {
    didSet {
      guard oldValue != isEnabled else { return }
      userDefaults.set(isEnabled, forKey: Keys.isEnabled)
      onEnabledChanged?(isEnabled)
    }
  }
  @Published private(set) var items: [OlloDeskTimerItem] = []

  var onEnabledChanged: ((Bool) -> Void)?

  private let userDefaults: UserDefaults
  private var chimedItemIDs: Set<UUID> = []

  init(userDefaults: UserDefaults = .standard) {
    self.userDefaults = userDefaults
    playsCompletionChime = userDefaults.object(forKey: Keys.chime) as? Bool ?? true
    if userDefaults.object(forKey: Keys.isEnabled) == nil {
      self.isEnabled = true
    } else {
      self.isEnabled = userDefaults.bool(forKey: Keys.isEnabled)
    }
    loadPersistedItems()
  }

  /// Smooth horizontal drag-distance -> duration mapping (`1 min ... 120 min`):
  /// Fine 1-minute resolution for the first 30 minutes (~5 pt/min), then gently accelerates
  /// so longer timers up to 2 hours stay reachable within a comfortable pull width.
  static func minutes(forDragDelta dx: CGFloat) -> Int {
    let clamped = min(max(dx, 0), maxStretchDelta)
    let linearLimit: CGFloat = 150
    if clamped <= linearLimit {
      let mins = 1 + Int((clamped / 5.0).rounded())
      return min(maxMinutes, max(minMinutes, mins))
    }
    let extra = (clamped - linearLimit) / (maxStretchDelta - linearLimit)
    let accelerated = 31 + Int((pow(extra, 1.35) * 89.0).rounded())
    return min(maxMinutes, max(minMinutes, accelerated))
  }

  static func formattedTargetClock(minutes: Int, from now: Date = Date()) -> String {
    let target = now.addingTimeInterval(TimeInterval(max(1, minutes) * 60))
    let formatter = DateFormatter()
    formatter.dateFormat = "HH:mm"
    return formatter.string(from: target)
  }

  @discardableResult
  func addTimer(
    title: String,
    kind: OlloDeskTimerKind,
    minutes: Int,
    now: Date = Date()
  ) -> OlloDeskTimerItem {
    let item = OlloDeskTimerItem(title: title, kind: kind, minutes: minutes, now: now)
    items.append(item)
    persistItems()
    return item
  }

  func removeTimer(id: UUID) {
    items.removeAll { $0.id == id }
    chimedItemIDs.remove(id)
    persistItems()
  }

  func toggleCompleted(id: UUID) {
    guard let index = items.firstIndex(where: { $0.id == id }) else { return }
    items[index].isCompleted.toggle()
    persistItems()
  }

  func checkCompletions(at now: Date) {
    for item in items where !item.isCompleted && item.isFinished(at: now) {
      if chimedItemIDs.insert(item.id).inserted, playsCompletionChime {
        Self.playCompletionChime()
      }
    }
  }

  static func playCompletionChime() {
    guard NSClassFromString("XCTestCase") == nil else { return }
    if let sound = NSSound(named: NSSound.Name("Glass")) {
      sound.play()
    } else {
      NSSound.beep()
    }
  }

  private func loadPersistedItems() {
    guard let data = userDefaults.data(forKey: Keys.items),
      let decoded = try? JSONDecoder().decode([OlloDeskTimerItem].self, from: data)
    else {
      return
    }
    let cutoff = Date().addingTimeInterval(-3600)
    items = decoded.filter { !$0.isCompleted && $0.targetDate > cutoff }
  }

  private func persistItems() {
    if let data = try? JSONEncoder().encode(items) {
      userDefaults.set(data, forKey: Keys.items)
    }
  }
}
