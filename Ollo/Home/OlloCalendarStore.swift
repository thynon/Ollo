import AppKit
import Combine
import EventKit
import SwiftUI

struct OlloCalendarColor: Equatable, Hashable {
  let red: Double
  let green: Double
  let blue: Double
  let alpha: Double

  static let defaultAccent = OlloCalendarColor(red: 0.32, green: 0.64, blue: 1.0, alpha: 1.0)

  var swiftUIColor: Color {
    Color(red: red, green: green, blue: blue, opacity: alpha)
  }

  init(red: Double, green: Double, blue: Double, alpha: Double = 1.0) {
    self.red = red
    self.green = green
    self.blue = blue
    self.alpha = alpha
  }

  init(cgColor: CGColor?) {
    guard let cgColor,
      let nsColor = NSColor(cgColor: cgColor)?.usingColorSpace(.sRGB)
    else {
      self = .defaultAccent
      return
    }
    self.red = Double(nsColor.redComponent)
    self.green = Double(nsColor.greenComponent)
    self.blue = Double(nsColor.blueComponent)
    self.alpha = Double(nsColor.alphaComponent)
  }
}

struct OlloCalendarEvent: Identifiable, Equatable {
  let id: String
  let title: String
  let startDate: Date
  let endDate: Date
  let isAllDay: Bool
  let location: String?
  let calendarTitle: String
  let calendarColor: OlloCalendarColor

  func isEnded(at referenceDate: Date = Date()) -> Bool {
    !isAllDay && endDate < referenceDate
  }
}

enum OlloCalendarAuthorizationState: Equatable {
  case notDetermined
  case authorized
  case denied

  static func from(_ status: EKAuthorizationStatus) -> OlloCalendarAuthorizationState {
    switch status {
    case .fullAccess, .authorized:
      return .authorized
    case .notDetermined:
      return .notDetermined
    case .denied, .restricted, .writeOnly:
      return .denied
    @unknown default:
      return .denied
    }
  }
}

struct OlloCalendarEventPartition: Equatable {
  let allDay: [OlloCalendarEvent]
  let timed: [OlloCalendarEvent]

  var isEmpty: Bool {
    allDay.isEmpty && timed.isEmpty
  }

  static func partition(_ events: [OlloCalendarEvent]) -> OlloCalendarEventPartition {
    var allDay: [OlloCalendarEvent] = []
    var timed: [OlloCalendarEvent] = []
    for event in events {
      if event.isAllDay {
        allDay.append(event)
      } else {
        timed.append(event)
      }
    }
    allDay.sort {
      if $0.startDate != $1.startDate { return $0.startDate < $1.startDate }
      return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
    }
    timed.sort {
      if $0.startDate != $1.startDate { return $0.startDate < $1.startDate }
      if $0.endDate != $1.endDate { return $0.endDate < $1.endDate }
      return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
    }
    return OlloCalendarEventPartition(allDay: allDay, timed: timed)
  }

  static func nextRelevantTimedEventID(
    in timed: [OlloCalendarEvent],
    selectedDate: Date,
    now: Date = Date(),
    calendar: Calendar = .current
  ) -> String? {
    guard !timed.isEmpty else { return nil }
    if calendar.isDate(selectedDate, inSameDayAs: now) {
      if let upcoming = timed.first(where: { $0.endDate > now }) {
        return upcoming.id
      }
    }
    return timed.first?.id
  }
}

struct OlloCalendarDayKey: Equatable, Hashable {
  let year: Int
  let month: Int
  let day: Int

  init(year: Int, month: Int, day: Int) {
    self.year = year
    self.month = month
    self.day = day
  }

  init(date: Date, calendar: Calendar = .current) {
    let comps = calendar.dateComponents([.year, .month, .day], from: date)
    self.year = comps.year ?? 0
    self.month = comps.month ?? 0
    self.day = comps.day ?? 0
  }
}

struct OlloCalendarUpcomingGroup: Identifiable, Equatable {
  let dayKey: OlloCalendarDayKey
  let date: Date
  let events: [OlloCalendarEvent]

  var id: OlloCalendarDayKey { dayKey }

  static func group(
    _ events: [OlloCalendarEvent],
    calendar: Calendar = .current
  ) -> [OlloCalendarUpcomingGroup] {
    guard !events.isEmpty else { return [] }
    var buckets: [OlloCalendarDayKey: (date: Date, events: [OlloCalendarEvent])] = [:]
    for event in events {
      let dayStart = calendar.startOfDay(for: event.startDate)
      let key = OlloCalendarDayKey(date: dayStart, calendar: calendar)
      if var existing = buckets[key] {
        existing.events.append(event)
        buckets[key] = existing
      } else {
        buckets[key] = (dayStart, [event])
      }
    }
    return buckets.values
      .sorted { $0.date < $1.date }
      .map { bucket in
        let sorted = bucket.events.sorted { lhs, rhs in
          if lhs.isAllDay != rhs.isAllDay { return lhs.isAllDay }
          if lhs.startDate != rhs.startDate { return lhs.startDate < rhs.startDate }
          return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
        return OlloCalendarUpcomingGroup(
          dayKey: OlloCalendarDayKey(date: bucket.date, calendar: calendar),
          date: bucket.date,
          events: sorted
        )
      }
  }
}

struct OlloCalendarMonthGrid: Equatable {
  struct DayCell: Identifiable, Equatable {
    let id: String
    let date: Date?
    let dayNumber: Int?
    let dayKey: OlloCalendarDayKey?
    let isWeekend: Bool
  }

  let monthStart: Date
  let year: Int
  let month: Int
  let cells: [DayCell]

  var rowCount: Int {
    max(1, cells.count / 7)
  }

  /// Builds a Sunday-first (`日 一 二 三 四 五 六`) month grid matching the calendar panel.
  static func build(for referenceDate: Date, calendar: Calendar = .current) -> OlloCalendarMonthGrid {
    var cal = calendar
    cal.firstWeekday = 1 // Sunday
    let comps = cal.dateComponents([.year, .month], from: referenceDate)
    let year = comps.year ?? 2026
    let month = comps.month ?? 1
    let monthStart = cal.date(from: DateComponents(year: year, month: month, day: 1)) ?? referenceDate
    let dayCount = cal.range(of: .day, in: .month, for: monthStart)?.count ?? 30
    let firstWeekday = cal.component(.weekday, from: monthStart) // 1 = Sunday ... 7 = Saturday
    let leadingBlanks = max(0, firstWeekday - 1)

    var cells: [DayCell] = []
    cells.reserveCapacity(42)
    for idx in 0..<leadingBlanks {
      cells.append(
        DayCell(
          id: "blank-head-\(year)-\(month)-\(idx)",
          date: nil,
          dayNumber: nil,
          dayKey: nil,
          isWeekend: idx == 0 || idx == 6
        )
      )
    }

    for day in 1...dayCount {
      let date = cal.date(from: DateComponents(year: year, month: month, day: day)) ?? monthStart
      let col = (leadingBlanks + day - 1) % 7
      let key = OlloCalendarDayKey(year: year, month: month, day: day)
      cells.append(
        DayCell(
          id: "\(year)-\(month)-\(day)",
          date: date,
          dayNumber: day,
          dayKey: key,
          isWeekend: col == 0 || col == 6
        )
      )
    }

    let remainder = cells.count % 7
    if remainder != 0 {
      for idx in 0..<(7 - remainder) {
        let col = (cells.count) % 7
        cells.append(
          DayCell(
            id: "blank-tail-\(year)-\(month)-\(idx)",
            date: nil,
            dayNumber: nil,
            dayKey: nil,
            isWeekend: col == 0 || col == 6
          )
        )
      }
    }

    return OlloCalendarMonthGrid(
      monthStart: monthStart,
      year: year,
      month: month,
      cells: cells
    )
  }
}

enum OlloCalendarCreateError: LocalizedError, Equatable {
  case notAuthorized
  case emptyTitle
  case noWritableCalendar
  case saveFailed(String)

  var errorDescription: String? {
    switch self {
    case .notAuthorized: "请先授权访问系统日历"
    case .emptyTitle: "请输入活动标题"
    case .noWritableCalendar: "未找到可写入的系统日历"
    case .saveFailed(let message): message
    }
  }
}

@MainActor
final class OlloCalendarStore: ObservableObject {
  static let shared = OlloCalendarStore()

  @Published private(set) var authorizationState: OlloCalendarAuthorizationState
  @Published private(set) var selectedDate: Date
  @Published private(set) var displayedMonth: Date
  @Published private(set) var events: [OlloCalendarEvent] = []
  @Published private(set) var upcomingEvents: [OlloCalendarEvent] = []
  @Published private(set) var eventDayKeysInDisplayedMonth: Set<OlloCalendarDayKey> = []
  @Published var isCreatingEvent: Bool = false

  var partition: OlloCalendarEventPartition {
    OlloCalendarEventPartition.partition(events)
  }

  var upcomingGroups: [OlloCalendarUpcomingGroup] {
    OlloCalendarUpcomingGroup.group(upcomingEvents)
  }

  private let eventStore: EKEventStore
  private var isStarted = false
  private var observers: [NSObjectProtocol] = []

  init(
    eventStore: EKEventStore = EKEventStore(),
    initialDate: Date = Date()
  ) {
    self.eventStore = eventStore
    self.selectedDate = initialDate
    self.displayedMonth = Self.monthStart(for: initialDate)
    self.authorizationState = .from(EKEventStore.authorizationStatus(for: .event))
  }

  func start() {
    guard !isStarted else { return }
    isStarted = true

    refreshAuthorizationStatus()

    let storeChanged = NotificationCenter.default.addObserver(
      forName: .EKEventStoreChanged,
      object: eventStore,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.reloadEvents()
      }
    }

    let dayChanged = NotificationCenter.default.addObserver(
      forName: .NSCalendarDayChanged,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.resetToToday()
      }
    }

    observers = [storeChanged, dayChanged]
  }

  func stop() {
    guard isStarted else { return }
    isStarted = false
    for token in observers {
      NotificationCenter.default.removeObserver(token)
    }
    observers.removeAll()
  }

  func refreshAuthorizationStatus() {
    let next = OlloCalendarAuthorizationState.from(EKEventStore.authorizationStatus(for: .event))
    authorizationState = next
    if next == .authorized {
      reloadEvents()
    } else {
      events = []
      upcomingEvents = []
      eventDayKeysInDisplayedMonth = []
    }
  }

  func requestAccess() {
    Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        let granted = try await self.eventStore.requestFullAccessToEvents()
        self.authorizationState = granted
          ? .authorized
          : .from(EKEventStore.authorizationStatus(for: .event))
        if self.authorizationState == .authorized {
          self.reloadEvents()
        }
      } catch {
        self.authorizationState = .from(EKEventStore.authorizationStatus(for: .event))
      }
    }
  }

  func selectDate(_ date: Date) {
    let cal = Calendar.current
    let targetMonth = Self.monthStart(for: date, calendar: cal)
    let monthChanged = !cal.isDate(displayedMonth, equalTo: targetMonth, toGranularity: .month)
    if cal.isDate(selectedDate, inSameDayAs: date) {
      if monthChanged {
        displayedMonth = targetMonth
        reloadMonthIndicators()
      } else if authorizationState == .authorized && events.isEmpty {
        reloadEvents()
      }
      return
    }
    selectedDate = date
    if monthChanged {
      displayedMonth = targetMonth
    }
    reloadEvents()
  }

  func navigateMonth(by monthDelta: Int) {
    let cal = Calendar.current
    guard let nextMonth = cal.date(byAdding: .month, value: monthDelta, to: displayedMonth) else {
      return
    }
    displayedMonth = Self.monthStart(for: nextMonth, calendar: cal)
    reloadMonthIndicators()
  }

  func resetToToday() {
    let today = Date()
    selectedDate = today
    displayedMonth = Self.monthStart(for: today)
    refreshAuthorizationStatus()
  }

  func noteNotchCollapsed() {
    isCreatingEvent = false
  }

  @discardableResult
  func createEvent(
    title: String,
    date: Date,
    isAllDay: Bool,
    startTime: Date,
    endTime: Date
  ) -> Result<OlloCalendarEvent, OlloCalendarCreateError> {
    guard authorizationState == .authorized else {
      return .failure(.notAuthorized)
    }
    let cleanedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleanedTitle.isEmpty else {
      return .failure(.emptyTitle)
    }
    guard let targetCalendar = eventStore.defaultCalendarForNewEvents
      ?? eventStore.calendars(for: .event).first(where: { $0.allowsContentModifications })
    else {
      return .failure(.noWritableCalendar)
    }

    let cal = Calendar.current
    let dayStart = cal.startOfDay(for: date)
    let resolvedStart: Date
    let resolvedEnd: Date
    if isAllDay {
      resolvedStart = dayStart
      resolvedEnd = cal.date(byAdding: .day, value: 1, to: dayStart)?.addingTimeInterval(-1) ?? dayStart
    } else {
      let startComps = cal.dateComponents([.hour, .minute], from: startTime)
      let endComps = cal.dateComponents([.hour, .minute], from: endTime)
      let startCandidate = cal.date(
        bySettingHour: startComps.hour ?? 9,
        minute: startComps.minute ?? 0,
        second: 0,
        of: dayStart
      ) ?? dayStart
      let endCandidate = cal.date(
        bySettingHour: endComps.hour ?? ((startComps.hour ?? 9) + 1),
        minute: endComps.minute ?? (startComps.minute ?? 0),
        second: 0,
        of: dayStart
      ) ?? startCandidate.addingTimeInterval(3600)
      resolvedStart = startCandidate
      resolvedEnd = endCandidate > startCandidate ? endCandidate : startCandidate.addingTimeInterval(1800)
    }

    let ekEvent = EKEvent(eventStore: eventStore)
    ekEvent.calendar = targetCalendar
    ekEvent.title = cleanedTitle
    ekEvent.isAllDay = isAllDay
    ekEvent.startDate = resolvedStart
    ekEvent.endDate = resolvedEnd

    do {
      try eventStore.save(ekEvent, span: .thisEvent, commit: true)
      reloadEvents()
      return .success(mapEvent(ekEvent))
    } catch {
      return .failure(.saveFailed(error.localizedDescription))
    }
  }

  func reloadEvents() {
    guard authorizationState == .authorized else {
      events = []
      upcomingEvents = []
      eventDayKeysInDisplayedMonth = []
      return
    }
    let cal = Calendar.current
    let startOfDay = cal.startOfDay(for: selectedDate)
    guard let endOfDay = cal.date(byAdding: .day, value: 1, to: startOfDay) else {
      events = []
      upcomingEvents = []
      eventDayKeysInDisplayedMonth = []
      return
    }

    let dayPredicate = eventStore.predicateForEvents(
      withStart: startOfDay,
      end: endOfDay,
      calendars: nil
    )
    let selectedEKEvents = eventStore.events(matching: dayPredicate)
    var selectedIdentifiers = Set<String>()
    events = selectedEKEvents.compactMap { ekEvent in
      // Exclude multi-day events that end exactly at midnight of startOfDay.
      if !ekEvent.isAllDay && ekEvent.endDate <= startOfDay {
        return nil
      }
      if let identifier = ekEvent.eventIdentifier {
        selectedIdentifiers.insert(identifier)
      }
      return mapEvent(ekEvent)
    }

    // Upcoming events after selectedDate (next 30 days)
    if let upcomingEnd = cal.date(byAdding: .day, value: 30, to: endOfDay) {
      let upcomingPredicate = eventStore.predicateForEvents(
        withStart: endOfDay,
        end: upcomingEnd,
        calendars: nil
      )
      let rawUpcoming = eventStore.events(matching: upcomingPredicate)
      var seenKeys = Set<String>()
      var mapped: [OlloCalendarEvent] = []
      for ekEvent in rawUpcoming {
        if !ekEvent.isAllDay && ekEvent.endDate <= endOfDay { continue }
        if let identifier = ekEvent.eventIdentifier, selectedIdentifiers.contains(identifier),
          ekEvent.startDate < endOfDay
        {
          continue
        }
        let item = mapEvent(ekEvent)
        if seenKeys.insert(item.id).inserted {
          mapped.append(item)
        }
      }
      mapped.sort { lhs, rhs in
        if lhs.startDate != rhs.startDate { return lhs.startDate < rhs.startDate }
        if lhs.isAllDay != rhs.isAllDay { return lhs.isAllDay }
        return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
      }
      upcomingEvents = Array(mapped.prefix(12))
    } else {
      upcomingEvents = []
    }

    reloadMonthIndicators()
  }

  private func reloadMonthIndicators() {
    guard authorizationState == .authorized else {
      eventDayKeysInDisplayedMonth = []
      return
    }
    let cal = Calendar.current
    let monthStart = Self.monthStart(for: displayedMonth, calendar: cal)
    guard let monthEnd = cal.date(byAdding: .month, value: 1, to: monthStart) else {
      eventDayKeysInDisplayedMonth = []
      return
    }
    let predicate = eventStore.predicateForEvents(
      withStart: monthStart,
      end: monthEnd,
      calendars: nil
    )
    let monthEvents = eventStore.events(matching: predicate)
    var keys = Set<OlloCalendarDayKey>()
    for ekEvent in monthEvents {
      guard let eventStart = ekEvent.startDate, let eventEnd = ekEvent.endDate else { continue }
      if !ekEvent.isAllDay && eventEnd <= monthStart { continue }
      let clampedStart = max(cal.startOfDay(for: eventStart), monthStart)
      let rawEnd: Date = ekEvent.isAllDay ? eventEnd : eventEnd.addingTimeInterval(-1)
      let lastDayInRange = min(
        cal.startOfDay(for: max(clampedStart, rawEnd)),
        cal.date(byAdding: .day, value: -1, to: monthEnd) ?? monthStart
      )
      var cursor = clampedStart
      while cursor <= lastDayInRange {
        keys.insert(OlloCalendarDayKey(date: cursor, calendar: cal))
        guard let next = cal.date(byAdding: .day, value: 1, to: cursor) else { break }
        cursor = next
      }
    }
    eventDayKeysInDisplayedMonth = keys
  }

  private func mapEvent(_ ekEvent: EKEvent) -> OlloCalendarEvent {
    let title = (ekEvent.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let resolvedTitle = title.isEmpty ? "无标题日程" : title
    let cleanedLocation = ekEvent.location?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let eventID =
      ekEvent.eventIdentifier
      ?? "\(resolvedTitle)-\(ekEvent.startDate.timeIntervalSince1970)"
    return OlloCalendarEvent(
      id: "\(eventID)-\(ekEvent.startDate.timeIntervalSince1970)",
      title: resolvedTitle,
      startDate: ekEvent.startDate,
      endDate: ekEvent.endDate,
      isAllDay: ekEvent.isAllDay,
      location: cleanedLocation?.isEmpty == true ? nil : cleanedLocation,
      calendarTitle: ekEvent.calendar?.title ?? "",
      calendarColor: OlloCalendarColor(cgColor: ekEvent.calendar?.cgColor)
    )
  }

  private static func monthStart(for date: Date, calendar: Calendar = .current) -> Date {
    let comps = calendar.dateComponents([.year, .month], from: date)
    return calendar.date(from: DateComponents(year: comps.year, month: comps.month, day: 1)) ?? date
  }

  func openCalendarApp(at date: Date? = nil) {
    let targetDate = date ?? selectedDate
    let interval = targetDate.timeIntervalSinceReferenceDate
    if let url = URL(string: "calshow:\(interval)"), NSWorkspace.shared.open(url) {
      return
    }
    if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") {
      NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
    }
  }

  func openCalendarPrivacySettings() {
    if let url = URL(
      string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars"
    ) {
      NSWorkspace.shared.open(url)
    }
  }
}
