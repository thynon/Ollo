import Foundation

struct OlloHomeTaskItem: Identifiable, Equatable, Codable {
  let id: UUID
  var title: String
  var isCompleted: Bool
  let createdAt: Date

  init(
    id: UUID = UUID(),
    title: String,
    isCompleted: Bool = false,
    createdAt: Date = Date()
  ) {
    self.id = id
    self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    self.isCompleted = isCompleted
    self.createdAt = createdAt
  }
}

@MainActor
final class OlloHomeTaskStore: ObservableObject {
  static let shared = OlloHomeTaskStore()

  private enum Keys {
    static let showsCompleted = "OlloHome.showsCompleted"
    static let pendingFirst = "OlloHome.pendingFirst"
    static let tasks = "OlloHome.tasks"
  }

  @Published private(set) var tasks: [OlloHomeTaskItem] = []
  @Published var showsCompleted: Bool {
    didSet { userDefaults.set(showsCompleted, forKey: Keys.showsCompleted) }
  }
  @Published var pendingFirst: Bool {
    didSet { userDefaults.set(pendingFirst, forKey: Keys.pendingFirst) }
  }
  @Published var isAddingTask = false

  private let userDefaults: UserDefaults

  init(userDefaults: UserDefaults = .standard) {
    self.userDefaults = userDefaults
    showsCompleted = userDefaults.object(forKey: Keys.showsCompleted) as? Bool ?? true
    pendingFirst = userDefaults.bool(forKey: Keys.pendingFirst)
    loadPersistedTasks()
  }

  var visibleTasks: [OlloHomeTaskItem] {
    if !showsCompleted { return tasks.filter { !$0.isCompleted } }
    if pendingFirst { return tasks.filter { !$0.isCompleted } + tasks.filter(\.isCompleted) }
    return tasks
  }

  var pendingCount: Int {
    tasks.reduce(into: 0) { count, item in
      if !item.isCompleted { count += 1 }
    }
  }

  var hasCompletedTasks: Bool {
    tasks.contains(where: \.isCompleted)
  }

  @discardableResult
  func addTask(_ rawTitle: String) -> Bool {
    let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    let item = OlloHomeTaskItem(title: trimmed)
    tasks.insert(item, at: 0)
    isAddingTask = false
    persistTasks()
    return true
  }

  func toggleTask(id: UUID) {
    guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
    tasks[index].isCompleted.toggle()
    persistTasks()
  }

  func removeTask(id: UUID) {
    tasks.removeAll { $0.id == id }
    persistTasks()
  }

  func clearCompleted() {
    guard hasCompletedTasks else { return }
    tasks.removeAll(where: \.isCompleted)
    persistTasks()
  }

  func noteNotchCollapsed() {
    isAddingTask = false
  }

  private func loadPersistedTasks() {
    guard let data = userDefaults.data(forKey: Keys.tasks),
      let decoded = try? JSONDecoder().decode([OlloHomeTaskItem].self, from: data)
    else {
      return
    }
    tasks = decoded
  }

  private func persistTasks() {
    if let data = try? JSONEncoder().encode(tasks) {
      userDefaults.set(data, forKey: Keys.tasks)
    }
  }
}
