import Foundation

func testStudyTimeWindows() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!

    func localDate(_ day: Int, _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0) -> Date {
        var components = DateComponents()
        components.timeZone = calendar.timeZone
        components.year = 2026
        components.month = 9
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        return calendar.date(from: components)!
    }

    func window(_ start: Int, _ end: Int) -> StudyTimeWindow {
        StudyTimeWindow(startMinutes: start, endMinutes: end)
    }

    func course(
        on date: Date,
        _ start: Int,
        _ end: Int,
        kind: String = "course",
        eventID: String? = nil,
        examID: String? = nil
    ) -> CourseOccurrence {
        CourseOccurrence(date: date, slot: CourseSlot(
            weekday: PlannerEvent.mondayBasedWeekday(date),
            startMinutes: start, endMinutes: end, name: "测试", room: "",
            kind: kind, eventID: eventID, examID: examID))
    }

    func agenda(
        _ id: String,
        start: Date,
        end: Date?,
        allDay: Bool = false,
        reminder: Bool = false
    ) -> SystemAgendaItem {
        SystemAgendaItem(id: id, title: "测试", date: start, end: end,
                         allDay: allDay, location: "", source: "", isReminder: reminder)
    }

    func available(
        on date: Date,
        courses: [CourseOccurrence] = [],
        system: [SystemAgendaItem] = [],
        now: Date
    ) -> [StudyTimeWindow] {
        StudyTimeWindow.available(on: date, courses: courses, system: system,
                                  now: now, calendar: calendar)
    }

    let target = localDate(28)
    let fullDay = [window(510, 1320)]

    // Full timetable bounds, past dates, and civil-minute rounding for today.
    precondition(available(on: target, now: localDate(27, 23, 59)) == fullDay)
    precondition(available(on: localDate(27), now: localDate(28, 12)) == [])
    precondition(available(on: target, now: localDate(28, 7, 59, 59)) == fullDay)
    precondition(available(on: target, now: localDate(28, 8, 30)) == fullDay)
    precondition(available(on: target, now: localDate(28, 8, 30, 1)) == [window(511, 1320)])
    precondition(available(on: target, now: localDate(28, 21, 30)) == [window(1290, 1320)])
    precondition(available(on: target, now: localDate(28, 21, 30, 1)) == [])
    precondition(available(on: target, now: localDate(28, 22)) == [])

    // Current-minute rounding at occupied interval start, end, and timetable bounds.
    let morningBusy = [course(on: target, 510, 600)]
    precondition(available(on: target, courses: morningBusy, now: localDate(28, 8, 30)) == [
        window(600, 1320),
    ])
    precondition(available(on: target, courses: morningBusy, now: localDate(28, 8, 59, 59)) == [
        window(600, 1320),
    ])
    precondition(available(on: target, courses: morningBusy, now: localDate(28, 9, 0, 1)) == [
        window(600, 1320),
    ])
    precondition(available(on: target, now: localDate(28, 21, 59, 59)) == [])
    precondition(available(on: target, now: localDate(28, 22, 0, 1)) == [])

    // Courses, local planner entries, published exams, and another day's rows.
    let mixed = [
        course(on: target, 510, 555),
        course(on: target, 630, 675, kind: "custom", eventID: "local-1"),
        course(on: target, 685, 730, kind: "exam", examID: "published-1"),
        course(on: target, 840, 885, kind: "custom", eventID: "local-2"),
        course(on: localDate(29), 960, 1005),
    ]
    precondition(available(on: target, courses: mixed, now: localDate(27, 12)) == [
        window(555, 630), window(730, 840), window(885, 1320),
    ])

    // Overlapping and adjacent periods merge; a 30-minute gap remains, 29 does not.
    let crowded = [
        course(on: target, 510, 600),
        course(on: target, 580, 630),
        course(on: target, 630, 660),
        course(on: target, 690, 720),
    ]
    precondition(available(on: target, courses: crowded, now: localDate(27, 12)) == [
        window(660, 690), window(720, 1320),
    ])
    let almostThirty = [course(on: target, 510, 600), course(on: target, 629, 660)]
    precondition(available(on: target, courses: almostThirty, now: localDate(27, 12)) == [
        window(660, 1320),
    ])

    // Cursor traversal absorbs contained, overlapping, adjacent, and cross-source rows.
    let crossSourceCourses = [
        course(on: target, 600, 700),
        course(on: target, 650, 660),
        course(on: target, 700, 720),
        course(on: target, 750, 780),
    ]
    let crossSourceSystem = [
        agenda("overlap", start: localDate(28, 10, 50), end: localDate(28, 12, 30)),
    ]
    precondition(available(
        on: target,
        courses: crossSourceCourses,
        system: crossSourceSystem,
        now: localDate(27, 12)
    ) == [window(510, 600), window(780, 1320)])

    // Out-of-range, near-midnight, and overnight occurrences are clipped to the civil day.
    precondition(available(
        on: target,
        courses: [course(on: target, 420, 530), course(on: target, 1320, 1400)],
        now: localDate(27, 12)
    ) == [window(530, 1320)])
    precondition(available(
        on: target,
        courses: [course(on: target, 0, 30), course(on: target, 1410, 1430)],
        system: [
            agenda("early", start: localDate(27, 23, 30), end: localDate(28, 0, 15)),
            agenda("late", start: localDate(28, 23, 30), end: localDate(29, 0, 15)),
        ],
        now: localDate(27, 12)
    ) == fullDay)
    precondition(available(
        on: target,
        courses: [course(on: target, 1300, 60)],
        now: localDate(27, 12)
    ) == [window(510, 1300)])
    precondition(available(
        on: target,
        courses: [course(on: localDate(27), 540, 1980)],
        now: localDate(27, 12)
    ) == [window(540, 1320)])

    // A published end bounds an exam; an unpublished end blocks the rest of that day.
    let startOnlyExam = course(on: target, 600, 600, kind: "exam", examID: "exam-open")
    precondition(available(
        on: target,
        courses: [course(on: target, 510, 540), startOnlyExam],
        now: localDate(27, 12)
    ) == [window(540, 600)])
    let lateOpenExam = course(on: target, 1290, 1290, kind: "exam", examID: "exam-late")
    precondition(available(
        on: target,
        courses: [lateOpenExam],
        now: localDate(27, 12)
    ) == [window(510, 1290)])
    precondition(available(
        on: target,
        courses: [course(on: target, 420, 420, kind: "exam", examID: "exam-early")],
        now: localDate(27, 12)
    ) == [])
    precondition(available(
        on: target,
        courses: [course(on: localDate(27), 600, 600, kind: "exam", examID: "exam-yesterday")],
        now: localDate(27, 12)
    ) == fullDay)

    // System calendars deduct only timed, non-all-day events.
    let ignoredSystem = [
        agenda("all-day", start: localDate(28, 0), end: localDate(28, 23, 59), allDay: true),
        agenda("reminder", start: localDate(28, 9), end: localDate(28, 10), reminder: true),
        agenda("open", start: localDate(28, 9), end: nil),
    ]
    precondition(available(
        on: target,
        system: ignoredSystem + [agenda("timed", start: localDate(28, 11), end: localDate(28, 11, 30))],
        now: localDate(27, 12)
    ) == [window(510, 660), window(690, 1320)])

    let adjacentSystem = [
        agenda("first", start: localDate(28, 9), end: localDate(28, 10)),
        agenda("second", start: localDate(28, 10), end: localDate(28, 10, 30)),
        agenda("third", start: localDate(28, 11, 30), end: localDate(28, 12)),
    ]
    precondition(available(on: target, system: adjacentSystem, now: localDate(27, 12)) == [
        window(510, 540), window(630, 690), window(720, 1320),
    ])

    // Overnight system events intersect the target civil day on both sides.
    precondition(available(
        on: target,
        system: [agenda("from-yesterday", start: localDate(27, 23), end: localDate(28, 9))],
        now: localDate(27, 12)
    ) == [window(540, 1320)])
    precondition(available(
        on: target,
        system: [agenda("into-tomorrow", start: localDate(28, 21, 30), end: localDate(29, 1))],
        now: localDate(27, 12)
    ) == [window(510, 1290)])
    precondition(available(
        on: target,
        system: [agenda("long", start: localDate(27, 23), end: localDate(29, 1))],
        now: localDate(27, 12)
    ) == [])
    precondition(available(
        on: target,
        system: [
            agenda("before", start: localDate(28, 6), end: localDate(28, 8, 30)),
            agenda("after", start: localDate(28, 22), end: localDate(28, 23)),
        ],
        now: localDate(27, 12)
    ) == fullDay)

    // Civil calendar boundaries on 23-hour and 25-hour DST days.
    var newYork = Calendar(identifier: .gregorian)
    newYork.timeZone = TimeZone(identifier: "America/New_York")!
    func nyDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0, _ second: Int = 0) -> Date {
        var components = DateComponents()
        components.timeZone = newYork.timeZone
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        return newYork.date(from: components)!
    }

    let springDay = nyDate(2026, 3, 8, 12)
    precondition(StudyTimeWindow.available(
        on: springDay, courses: [], system: [],
        now: nyDate(2026, 3, 8, 8, 31, 10), calendar: newYork
    ) == [window(512, 1320)])
    let springClass = CourseOccurrence(date: springDay, slot: CourseSlot(
        weekday: 1, startMinutes: 510, endMinutes: 540, name: "测试", room: ""))
    precondition(StudyTimeWindow.available(
        on: springDay, courses: [springClass], system: [],
        now: nyDate(2026, 3, 8, 7), calendar: newYork
    ) == [window(540, 1320)])
    let springEvent = SystemAgendaItem(
        id: "spring", title: "测试", date: nyDate(2026, 3, 8, 8, 30),
        end: nyDate(2026, 3, 8, 9), allDay: false, location: "", source: "", isReminder: false)
    precondition(StudyTimeWindow.available(
        on: springDay, courses: [], system: [springEvent],
        now: nyDate(2026, 3, 7, 12), calendar: newYork
    ) == [window(540, 1320)])

    let fallDay = nyDate(2026, 11, 1, 12)
    let fallEvent = SystemAgendaItem(
        id: "fall", title: "测试", date: nyDate(2026, 11, 1, 8, 30),
        end: nyDate(2026, 11, 1, 9), allDay: false, location: "", source: "", isReminder: false)
    precondition(StudyTimeWindow.available(
        on: fallDay, courses: [], system: [fallEvent],
        now: nyDate(2026, 10, 31, 12), calendar: newYork
    ) == [window(540, 1320)])

    let morning = window(510, 630)
    let midday = localDate(12, 12)
    precondition(morning.before(localDate(11, 23), on: midday, calendar: calendar) == nil)
    precondition(morning.before(localDate(12, 8, 59, 59), on: midday, calendar: calendar) == nil)
    precondition(morning.before(localDate(12, 9), on: midday, calendar: calendar) == window(510, 540))
    precondition(morning.before(localDate(12, 9, 19, 31), on: midday, calendar: calendar) == window(510, 559))
    precondition(morning.before(localDate(13, 0), on: midday, calendar: calendar) == morning)
    print("PASS: study time windows and deadline clipping")
}
