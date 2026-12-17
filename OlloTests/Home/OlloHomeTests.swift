import XCTest

@testable import Ollo

final class OlloHomeTests: XCTestCase {
  func testHomeLayoutMetricsAdaptsAcrossDefaultCompactAndWideSizes() {
    let defaultSize = CGSize(width: 568, height: 200)
    let defaultMetrics = OlloHomeLayoutMetrics(availableSize: defaultSize)
    XCTAssertFalse(defaultMetrics.isCompactHeight)
    XCTAssertGreaterThan(defaultMetrics.musicColumnWidth, defaultMetrics.calendarColumnWidth)
    XCTAssertLessThanOrEqual(
      defaultMetrics.horizontalPadding * 2
        + defaultMetrics.musicColumnWidth
        + defaultMetrics.columnSpacing
        + defaultMetrics.calendarColumnWidth,
      defaultSize.width + 0.01
    )
    XCTAssertGreaterThanOrEqual(defaultMetrics.artworkSize, 100)
    XCTAssertLessThanOrEqual(defaultMetrics.artworkSize, 132)

    let compactSize = CGSize(width: 392, height: 114)
    let compactMetrics = OlloHomeLayoutMetrics(availableSize: compactSize)
    XCTAssertTrue(compactMetrics.isCompactHeight)
    XCTAssertLessThanOrEqual(
      compactMetrics.horizontalPadding * 2
        + compactMetrics.musicColumnWidth
        + compactMetrics.columnSpacing
        + compactMetrics.calendarColumnWidth,
      compactSize.width + 0.01
    )
    XCTAssertGreaterThanOrEqual(compactMetrics.artworkSize, 68)
    XCTAssertLessThanOrEqual(compactMetrics.artworkSize, compactMetrics.innerHeight)

    let wideSize = CGSize(width: 860, height: 300)
    let wideMetrics = OlloHomeLayoutMetrics(availableSize: wideSize)
    XCTAssertFalse(wideMetrics.isCompactHeight)
    XCTAssertEqual(wideMetrics.artworkSize, 132)
  }

  @MainActor
  func testMusicStoreEstimatesPlaybackPositionAndFormatsTime() {
    let store = OlloMusicStore(pauseGraceInterval: 1.0)
    let anchor = Date(timeIntervalSince1970: 1_700_000_000)

    store.applySnapshot(
      OlloMusicSnapshot(
        title: "Track A",
        artist: "Artist A",
        album: "Album A",
        bundleIdentifier: "com.apple.Music",
        isPlaying: true,
        artworkData: nil,
        duration: 210,
        elapsedTime: 30,
        playbackRate: 1.0,
        timestampDate: anchor,
        hasTimingInfo: true
      )
    )

    XCTAssertTrue(store.hasUsableDuration)
    XCTAssertEqual(store.estimatedPlaybackPosition(at: anchor.addingTimeInterval(15)), 45, accuracy: 0.01)
    // Clamps cleanly at track duration.
    XCTAssertEqual(store.estimatedPlaybackPosition(at: anchor.addingTimeInterval(500)), 210, accuracy: 0.01)

    // Paused snapshot holds elapsed position without advancing.
    store.applySnapshot(
      OlloMusicSnapshot(
        title: "Track A",
        artist: "Artist A",
        album: "Album A",
        bundleIdentifier: "com.apple.Music",
        isPlaying: false,
        artworkData: nil,
        duration: 210,
        elapsedTime: 62,
        playbackRate: 0,
        timestampDate: anchor.addingTimeInterval(32),
        hasTimingInfo: true
      )
    )
    XCTAssertEqual(store.estimatedPlaybackPosition(at: anchor.addingTimeInterval(90)), 62, accuracy: 0.01)

    XCTAssertEqual(OlloMusicStore.formatTime(0), "0:00")
    XCTAssertEqual(OlloMusicStore.formatTime(225), "3:45")
    XCTAssertEqual(OlloMusicStore.formatTime(3909), "1:05:09")
    XCTAssertEqual(OlloMusicStore.formatTime(-5), "--:--")
    XCTAssertEqual(OlloMusicStore.formatTime(.nan), "--:--")
    XCTAssertEqual(OlloMusicStore.formatTime(.infinity), "--:--")
  }

  func testCalendarEventPartitionSortsAndSelectsNextRelevantEvent() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let dayStart = Date(timeIntervalSince1970: 1_700_006_400) // 2023-11-15 00:00:00 UTC

    let morning = OlloCalendarEvent(
      id: "morning",
      title: "晨会",
      startDate: dayStart.addingTimeInterval(9 * 3600),
      endDate: dayStart.addingTimeInterval(10 * 3600),
      isAllDay: false,
      location: "Room A",
      calendarTitle: "工作",
      calendarColor: .defaultAccent
    )
    let afternoon = OlloCalendarEvent(
      id: "afternoon",
      title: "设计评审",
      startDate: dayStart.addingTimeInterval(14 * 3600),
      endDate: dayStart.addingTimeInterval(15 * 3600),
      isAllDay: false,
      location: nil,
      calendarTitle: "工作",
      calendarColor: .defaultAccent
    )
    let holiday = OlloCalendarEvent(
      id: "allday",
      title: "版本发布日",
      startDate: dayStart,
      endDate: dayStart.addingTimeInterval(24 * 3600),
      isAllDay: true,
      location: nil,
      calendarTitle: "团队",
      calendarColor: .defaultAccent
    )

    let partition = OlloCalendarEventPartition.partition([afternoon, holiday, morning])
    XCTAssertEqual(partition.allDay.map(\.id), ["allday"])
    XCTAssertEqual(partition.timed.map(\.id), ["morning", "afternoon"])

    let midday = dayStart.addingTimeInterval(11 * 3600)
    XCTAssertTrue(morning.isEnded(at: midday))
    XCTAssertFalse(afternoon.isEnded(at: midday))
    XCTAssertFalse(holiday.isEnded(at: midday))

    // On today at 11:00, the next relevant event should skip the ended morning meeting.
    let relevantToday = OlloCalendarEventPartition.nextRelevantTimedEventID(
      in: partition.timed,
      selectedDate: dayStart,
      now: midday,
      calendar: calendar
    )
    XCTAssertEqual(relevantToday, "afternoon")

    // On another day, it starts from the first timed event.
    let nextDay = dayStart.addingTimeInterval(24 * 3600)
    let relevantOtherDay = OlloCalendarEventPartition.nextRelevantTimedEventID(
      in: partition.timed,
      selectedDate: nextDay,
      now: midday,
      calendar: calendar
    )
    XCTAssertEqual(relevantOtherDay, "morning")
  }

  @MainActor
  func testHomeTaskStoreAddToggleClearAndPersist() {
    let suiteName = "OlloHomeTaskStoreTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let store = OlloHomeTaskStore(userDefaults: defaults)
    XCTAssertTrue(store.tasks.isEmpty)
    XCTAssertFalse(store.addTask("   "))

    XCTAssertTrue(store.addTask("回复评审意见"))
    XCTAssertTrue(store.addTask("发布新版本"))
    XCTAssertEqual(store.tasks.map(\.title), ["发布新版本", "回复评审意见"])
    XCTAssertEqual(store.pendingCount, 2)

    let firstID = store.tasks[0].id
    store.toggleTask(id: firstID)
    XCTAssertEqual(store.pendingCount, 1)
    XCTAssertTrue(store.hasCompletedTasks)

    let reloaded = OlloHomeTaskStore(userDefaults: defaults)
    XCTAssertEqual(reloaded.tasks.count, 2)
    XCTAssertEqual(reloaded.pendingCount, 1)

    reloaded.clearCompleted()
    XCTAssertEqual(reloaded.tasks.map(\.title), ["回复评审意见"])
    XCTAssertFalse(reloaded.hasCompletedTasks)
  }

  func testCalendarMonthGridBuildsSundayFirstMatrixForDecember2026() throws {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
    let dec16 = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 16)))

    let grid = OlloCalendarMonthGrid.build(for: dec16, calendar: cal)
    XCTAssertEqual(grid.year, 2026)
    XCTAssertEqual(grid.month, 12)
    XCTAssertEqual(grid.cells.count % 7, 0)
    // Dec 1, 2026 is Tuesday -> 2 leading blanks (Sun, Mon)
    XCTAssertNil(grid.cells[0].dayNumber)
    XCTAssertNil(grid.cells[1].dayNumber)
    XCTAssertEqual(grid.cells[2].dayNumber, 1)
    XCTAssertFalse(grid.cells[2].isWeekend)
    // Dec 5, 2026 is Saturday -> weekend
    XCTAssertEqual(grid.cells[6].dayNumber, 5)
    XCTAssertTrue(grid.cells[6].isWeekend)
    // Dec 6, 2026 is Sunday -> weekend
    XCTAssertEqual(grid.cells[7].dayNumber, 6)
    XCTAssertTrue(grid.cells[7].isWeekend)

    let days = grid.cells.compactMap(\.dayNumber)
    XCTAssertEqual(days, Array(1...31))
  }

  func testCalendarUpcomingGroupSortsByDateWithAllDayFirst() throws {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
    let dec22Morning = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 10)))
    let dec22AllDay = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 0)))
    let dec25AllDay = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 0)))

    let events = [
      OlloCalendarEvent(
        id: "e3", title: "圣诞节", startDate: dec25AllDay, endDate: dec25AllDay,
        isAllDay: true, location: nil, calendarTitle: "节假日", calendarColor: .defaultAccent
      ),
      OlloCalendarEvent(
        id: "e2", title: "项目周会", startDate: dec22Morning, endDate: dec22Morning.addingTimeInterval(3600),
        isAllDay: false, location: nil, calendarTitle: "工作", calendarColor: .defaultAccent
      ),
      OlloCalendarEvent(
        id: "e1", title: "冬至", startDate: dec22AllDay, endDate: dec22AllDay,
        isAllDay: true, location: nil, calendarTitle: "节假日", calendarColor: .defaultAccent
      ),
    ]

    let groups = OlloCalendarUpcomingGroup.group(events, calendar: cal)
    XCTAssertEqual(groups.count, 2)
    XCTAssertEqual(groups[0].dayKey, OlloCalendarDayKey(year: 2026, month: 12, day: 22))
    XCTAssertEqual(groups[0].events.map(\.title), ["冬至", "项目周会"])
    XCTAssertEqual(groups[1].dayKey, OlloCalendarDayKey(year: 2026, month: 12, day: 25))
    XCTAssertEqual(groups[1].events.map(\.title), ["圣诞节"])
  }
}
