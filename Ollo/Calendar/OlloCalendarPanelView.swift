import AppKit
import SwiftUI

struct OlloCalendarPanelView: View {
  @ObservedObject var store: OlloCalendarStore

  @State private var draftTitle = ""
  @State private var draftIsAllDay = true
  @State private var draftStartTime = OlloCalendarPanelView.defaultStartTime()
  @State private var draftEndTime = OlloCalendarPanelView.defaultEndTime()
  @State private var createErrorMessage: String?
  @State private var hoveredDayKey: OlloCalendarDayKey?
  @State private var isHoveringCreateButton = false
  @State private var isHoveringHeaderPlus = false
  @State private var isHoveringHeaderExpand = false
  @State private var isHoveringMonthLabel = false
  @FocusState private var isTitleFocused: Bool

  private static let coralRed = Color(red: 1.0, green: 0.40, blue: 0.37)
  private static let weekNumberColor = Color(red: 0.68, green: 0.32, blue: 0.30)
  private static let createPillFill = Color(red: 0.24, green: 0.11, blue: 0.11)
  private static let createPillHoverFill = Color(red: 0.32, green: 0.14, blue: 0.14)
  private static let weekdayHeaders = ["日", "一", "二", "三", "四", "五", "六"]

  var body: some View {
    GeometryReader { proxy in
      let width = max(280, proxy.size.width)
      let height = max(120, proxy.size.height)
      let hPad: CGFloat = width < 460 ? 10 : 16
      let vPad: CGFloat = height < 150 ? 6 : 10
      let columnGap: CGFloat = width < 460 ? 12 : 20
      let innerWidth = max(240, width - hPad * 2)
      let innerHeight = max(100, height - vPad * 2)
      let leftWidth = floor((innerWidth - columnGap) * 0.47)
      let rightWidth = max(140, innerWidth - columnGap - leftWidth)

      HStack(alignment: .top, spacing: columnGap) {
        leftAgendaColumn(width: leftWidth, height: innerHeight)
          .frame(width: leftWidth, height: innerHeight, alignment: .topLeading)

        rightMonthGridColumn(width: rightWidth, height: innerHeight)
          .frame(width: rightWidth, height: innerHeight, alignment: .top)
      }
      .padding(.horizontal, hPad)
      .padding(.vertical, vPad)
      .frame(width: proxy.size.width, height: proxy.size.height, alignment: .center)
    }
    .onAppear {
      store.refreshAuthorizationStatus()
    }
    .onChange(of: store.isCreatingEvent) { _, creating in
      if creating {
        draftTitle = ""
        draftIsAllDay = true
        draftStartTime = Self.defaultStartTime()
        draftEndTime = Self.defaultEndTime()
        createErrorMessage = nil
        DispatchQueue.main.async {
          isTitleFocused = true
        }
      } else {
        isTitleFocused = false
        createErrorMessage = nil
      }
    }
  }

  // MARK: - Left Column (Selected Date Header + Agenda / Create Form)

  @ViewBuilder
  private func leftAgendaColumn(width: CGFloat, height: CGFloat) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      selectedDateHeader

      switch store.authorizationState {
      case .notDetermined:
        permissionPromptView(
          message: "授权后即可查看日程并快速新建活动",
          buttonTitle: "允许访问日历"
        ) {
          store.requestAccess()
        }

      case .denied:
        permissionPromptView(
          message: "系统日历访问权限未开启",
          buttonTitle: "打开系统设置"
        ) {
          store.openCalendarPrivacySettings()
        }

      case .authorized:
        if store.isCreatingEvent {
          createEventInlineForm
        } else {
          agendaScrollContent
        }
      }
    }
  }

  private var selectedDateHeader: some View {
    let cal = Calendar.current
    let day = cal.component(.day, from: store.selectedDate)
    let weekday = Self.chineseWeekday(for: store.selectedDate, calendar: cal)
    let weekOfYear = Self.isoWeekOfYear(for: store.selectedDate)

    return HStack(alignment: .firstTextBaseline, spacing: 6) {
      Text(weekday)
        .font(.system(size: 13.5, weight: .semibold))
        .foregroundStyle(Self.coralRed)
      Text("\(day)日")
        .font(.system(size: 14, weight: .bold))
        .foregroundStyle(.white)
        .monospacedDigit()
      Text("W\(weekOfYear)")
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(Self.weekNumberColor)
        .monospacedDigit()
      Spacer(minLength: 0)
    }
    .lineLimit(1)
  }

  private var agendaScrollContent: some View {
    let partition = store.partition
    let selectedDayEvents = partition.allDay + partition.timed
    let upcoming = store.upcomingGroups

    return ScrollView(.vertical, showsIndicators: false) {
      VStack(alignment: .leading, spacing: 10) {
        if selectedDayEvents.isEmpty {
          HStack(alignment: .center, spacing: 8) {
            Text("无活动")
              .font(.system(size: 12.5, weight: .medium))
              .foregroundStyle(Color.white.opacity(0.45))

            Spacer(minLength: 4)

            createEventPillButton
          }
          .padding(.top, 2)
        } else {
          VStack(alignment: .leading, spacing: 6) {
            ForEach(selectedDayEvents) { event in
              eventCard(event)
            }
          }
        }

        if !upcoming.isEmpty {
          VStack(alignment: .leading, spacing: 8) {
            ForEach(upcoming.prefix(4)) { group in
              VStack(alignment: .leading, spacing: 5) {
                Text(Self.upcomingGroupHeader(for: group.date))
                  .font(.system(size: 11, weight: .medium))
                  .foregroundStyle(Color.white.opacity(0.42))

                ForEach(group.events) { event in
                  eventCard(event)
                }
              }
            }
          }
          .padding(.top, selectedDayEvents.isEmpty ? 4 : 6)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.bottom, 4)
    }
  }

  private var createEventPillButton: some View {
    Button {
      store.isCreatingEvent = true
    } label: {
      HStack(spacing: 4) {
        Image(systemName: "plus")
          .font(.system(size: 10, weight: .bold))
        Text("新建活动")
          .font(.system(size: 11.5, weight: .semibold))
      }
      .foregroundStyle(Self.coralRed)
      .padding(.horizontal, 10)
      .padding(.vertical, 4.5)
      .background(
        Capsule(style: .continuous)
          .fill(isHoveringCreateButton ? Self.createPillHoverFill : Self.createPillFill)
      )
      .contentShape(Capsule(style: .continuous))
    }
    .buttonStyle(.plain)
    .onHover { isHoveringCreateButton = $0 }
    .accessibilityIdentifier("OlloCalendarNewEventButton")
  }

  private func eventCard(_ event: OlloCalendarEvent) -> some View {
    let accent = event.calendarColor.swiftUIColor
    let subtitle = Self.eventTimeLabel(for: event)

    return Button {
      store.openCalendarApp(at: event.startDate)
    } label: {
      HStack(alignment: .center, spacing: 8) {
        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
          .fill(accent)
          .frame(width: 3)
          .padding(.vertical, 3)

        VStack(alignment: .leading, spacing: 2) {
          Text(event.title)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(accent.opacity(0.96))
            .lineLimit(1)
            .truncationMode(.tail)

          HStack(spacing: 6) {
            Text(subtitle)
              .font(.system(size: 11, weight: .medium))
              .foregroundStyle(accent.opacity(0.76))
              .monospacedDigit()

            if let location = event.location, !location.isEmpty {
              Text("· \(location)")
                .font(.system(size: 10.5))
                .foregroundStyle(Color.white.opacity(0.45))
                .lineLimit(1)
                .truncationMode(.tail)
            }
          }
        }

        Spacer(minLength: 0)
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 6.5)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .fill(accent.opacity(0.16))
      )
      .overlay {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .strokeBorder(accent.opacity(0.20), lineWidth: 0.5)
      }
      .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
    .buttonStyle(.plain)
    .help("在「日历」中查看：\(event.title)")
  }

  private var createEventInlineForm: some View {
    VStack(alignment: .leading, spacing: 8) {
      TextField("活动标题", text: $draftTitle)
        .textFieldStyle(.plain)
        .font(.system(size: 12.5, weight: .medium))
        .foregroundStyle(.white)
        .focused($isTitleFocused)
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
          RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(Color.white.opacity(0.09))
        )
        .overlay {
          RoundedRectangle(cornerRadius: 7, style: .continuous)
            .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
        }
        .onSubmit {
          submitNewEvent()
        }

      HStack(spacing: 8) {
        Toggle(isOn: $draftIsAllDay) {
          Text("全天")
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(Color.white.opacity(0.78))
        }
        .toggleStyle(.switch)
        .controlSize(.mini)

        if !draftIsAllDay {
          Spacer(minLength: 4)
          DatePicker("", selection: $draftStartTime, displayedComponents: .hourAndMinute)
            .labelsHidden()
            .datePickerStyle(.compact)
            .controlSize(.mini)
            .colorScheme(.dark)
          Text("-")
            .font(.system(size: 11))
            .foregroundStyle(Color.white.opacity(0.45))
          DatePicker("", selection: $draftEndTime, displayedComponents: .hourAndMinute)
            .labelsHidden()
            .datePickerStyle(.compact)
            .controlSize(.mini)
            .colorScheme(.dark)
        }
      }

      if let createErrorMessage {
        Text(createErrorMessage)
          .font(.system(size: 10.5))
          .foregroundStyle(Self.coralRed)
          .lineLimit(1)
      }

      HStack(spacing: 6) {
        Spacer(minLength: 0)
        Button("取消") {
          store.isCreatingEvent = false
        }
        .buttonStyle(.plain)
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(Color.white.opacity(0.65))
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(
          Capsule(style: .continuous)
            .fill(Color.white.opacity(0.08))
        )

        Button("创建") {
          submitNewEvent()
        }
        .buttonStyle(.plain)
        .font(.system(size: 11.5, weight: .semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 11)
        .padding(.vertical, 4)
        .background(
          Capsule(style: .continuous)
            .fill(Self.coralRed)
        )
      }
    }
    .padding(9)
    .background(
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .fill(Color.white.opacity(0.06))
    )
    .overlay {
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
    }
  }

  private func permissionPromptView(
    message: String,
    buttonTitle: String,
    action: @escaping () -> Void
  ) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(message)
        .font(.system(size: 12))
        .foregroundStyle(Color.white.opacity(0.55))
        .fixedSize(horizontal: false, vertical: true)

      Button(action: action) {
        Text(buttonTitle)
          .font(.system(size: 11.5, weight: .semibold))
          .foregroundStyle(Self.coralRed)
          .padding(.horizontal, 10)
          .padding(.vertical, 5)
          .background(
            Capsule(style: .continuous)
              .fill(Self.createPillFill)
          )
      }
      .buttonStyle(.plain)
    }
    .padding(.top, 4)
  }

  // MARK: - Right Column (Month Controls + Weekday Header + Date Grid)

  private func rightMonthGridColumn(width: CGFloat, height: CGFloat) -> some View {
    let grid = OlloCalendarMonthGrid.build(for: store.displayedMonth)
    let todayKey = OlloCalendarDayKey(date: Date())
    let selectedKey = OlloCalendarDayKey(date: store.selectedDate)
    let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: 7)

    let headerHeight: CGFloat = 24
    let weekdayHeight: CGFloat = 18
    let availableGridHeight = max(72, height - headerHeight - weekdayHeight - 10)
    let rowHeight = max(18, min(28, floor(availableGridHeight / CGFloat(grid.rowCount))))
    let circleSize = min(22, max(18, rowHeight - 4))

    return VStack(spacing: 5) {
      // Top control bar: < > on left, +  ⤢  12月 on right
      HStack(spacing: 6) {
        HStack(spacing: 2) {
          monthChevronButton(systemName: "chevron.left", help: "上个月") {
            store.navigateMonth(by: -1)
          }
          monthChevronButton(systemName: "chevron.right", help: "下个月") {
            store.navigateMonth(by: 1)
          }
        }

        Spacer(minLength: 4)

        circleIconButton(
          systemName: "plus",
          isHovered: $isHoveringHeaderPlus,
          help: "新建活动"
        ) {
          if store.authorizationState == .notDetermined {
            store.requestAccess()
          } else if store.authorizationState == .authorized {
            store.isCreatingEvent.toggle()
          } else {
            store.openCalendarPrivacySettings()
          }
        }

        circleIconButton(
          systemName: "arrow.up.left.and.arrow.down.right",
          isHovered: $isHoveringHeaderExpand,
          help: "在系统「日历」中打开"
        ) {
          store.openCalendarApp(at: store.selectedDate)
        }

        Button {
          store.resetToToday()
        } label: {
          Text(Self.monthTitle(year: grid.year, month: grid.month))
            .font(.system(size: 13.5, weight: .bold))
            .foregroundStyle(isHoveringMonthLabel ? Self.coralRed.opacity(0.85) : Self.coralRed)
            .monospacedDigit()
            .padding(.leading, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHoveringMonthLabel = $0 }
        .help("回到今天")
      }
      .frame(height: headerHeight)

      // Weekday header row
      LazyVGrid(columns: columns, spacing: 0) {
        ForEach(Array(Self.weekdayHeaders.enumerated()), id: \.offset) { idx, label in
          let isWeekend = idx == 0 || idx == 6
          Text(label)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Color.white.opacity(isWeekend ? 0.42 : 0.88))
            .frame(maxWidth: .infinity, minHeight: weekdayHeight)
        }
      }

      // Day matrix
      LazyVGrid(columns: columns, spacing: 0) {
        ForEach(grid.cells) { cell in
          dayCellView(
            cell: cell,
            todayKey: todayKey,
            selectedKey: selectedKey,
            rowHeight: rowHeight,
            circleSize: circleSize
          )
        }
      }
    }
  }

  @ViewBuilder
  private func dayCellView(
    cell: OlloCalendarMonthGrid.DayCell,
    todayKey: OlloCalendarDayKey,
    selectedKey: OlloCalendarDayKey,
    rowHeight: CGFloat,
    circleSize: CGFloat
  ) -> some View {
    if let date = cell.date, let dayNumber = cell.dayNumber, let dayKey = cell.dayKey {
      let isSelected = dayKey == selectedKey
      let isToday = dayKey == todayKey
      let hasEvents = store.eventDayKeysInDisplayedMonth.contains(dayKey)
      let isHovered = hoveredDayKey == dayKey

      Button {
        store.selectDate(date)
      } label: {
        VStack(spacing: 1.5) {
          ZStack {
            if isSelected {
              Circle()
                .fill(Self.coralRed)
                .frame(width: circleSize, height: circleSize)
            } else if isToday {
              Circle()
                .strokeBorder(Self.coralRed.opacity(0.75), lineWidth: 1)
                .frame(width: circleSize, height: circleSize)
            } else if isHovered {
              Circle()
                .fill(Color.white.opacity(0.10))
                .frame(width: circleSize, height: circleSize)
            }

            Text("\(dayNumber)")
              .font(.system(size: 12, weight: isSelected || isToday ? .bold : .semibold))
              .foregroundStyle(
                isSelected
                  ? Color.white
                  : (isToday
                    ? Self.coralRed
                    : Color.white.opacity(cell.isWeekend ? 0.48 : 0.94))
              )
              .monospacedDigit()
          }
          .frame(height: circleSize)

          Circle()
            .fill(hasEvents ? Color.white.opacity(isSelected ? 0.72 : 0.48) : Color.clear)
            .frame(width: 3, height: 3)
        }
        .frame(maxWidth: .infinity, minHeight: rowHeight, maxHeight: rowHeight)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .onHover { hovering in
        if hovering {
          hoveredDayKey = dayKey
        } else if hoveredDayKey == dayKey {
          hoveredDayKey = nil
        }
      }
    } else {
      Color.clear
        .frame(maxWidth: .infinity, minHeight: rowHeight, maxHeight: rowHeight)
    }
  }

  private func monthChevronButton(
    systemName: String,
    help: String,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: systemName)
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(Color.white.opacity(0.45))
        .frame(width: 20, height: 20)
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .help(help)
  }

  private func circleIconButton(
    systemName: String,
    isHovered: Binding<Bool>,
    help: String,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: systemName)
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(.white)
        .frame(width: 22, height: 22)
        .background(
          Circle()
            .fill(Color.white.opacity(isHovered.wrappedValue ? 0.24 : 0.14))
        )
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .onHover { isHovered.wrappedValue = $0 }
    .help(help)
  }

  // MARK: - Actions & Formatting

  private func submitNewEvent() {
    let result = store.createEvent(
      title: draftTitle,
      date: store.selectedDate,
      isAllDay: draftIsAllDay,
      startTime: draftStartTime,
      endTime: draftEndTime
    )
    switch result {
    case .success:
      createErrorMessage = nil
      store.isCreatingEvent = false
    case .failure(let error):
      createErrorMessage = error.localizedDescription
    }
  }

  private static func chineseWeekday(for date: Date, calendar: Calendar = .current) -> String {
    let idx = max(1, min(7, calendar.component(.weekday, from: date))) - 1
    return "周\(weekdayHeaders[idx])"
  }

  private static func isoWeekOfYear(for date: Date) -> Int {
    var iso = Calendar(identifier: .iso8601)
    iso.timeZone = Calendar.current.timeZone
    return iso.component(.weekOfYear, from: date)
  }

  private static func monthTitle(year: Int, month: Int, now: Date = Date()) -> String {
    let currentYear = Calendar.current.component(.year, from: now)
    if year == currentYear {
      return "\(month)月"
    }
    return "\(year)年\(month)月"
  }

  private static func upcomingGroupHeader(for date: Date, now: Date = Date()) -> String {
    let cal = Calendar.current
    let year = cal.component(.year, from: date)
    let month = cal.component(.month, from: date)
    let day = cal.component(.day, from: date)
    let weekday = chineseWeekday(for: date, calendar: cal)
    let currentYear = cal.component(.year, from: now)
    if year == currentYear {
      return "\(month)月\(day)日 \(weekday)"
    }
    return "\(year)年\(month)月\(day)日 \(weekday)"
  }

  private static func eventTimeLabel(for event: OlloCalendarEvent) -> String {
    if event.isAllDay {
      return "全天"
    }
    return "\(timeFormatter.string(from: event.startDate)) - \(timeFormatter.string(from: event.endDate))"
  }

  private static let timeFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "HH:mm"
    return formatter
  }()

  private static func defaultStartTime() -> Date {
    let cal = Calendar.current
    let now = Date()
    let hour = cal.component(.hour, from: now)
    return cal.date(bySettingHour: min(22, hour + 1), minute: 0, second: 0, of: now) ?? now
  }

  private static func defaultEndTime() -> Date {
    defaultStartTime().addingTimeInterval(3600)
  }
}
