import Foundation

enum PortalClient { static let portalBase = "https://personal.neu.edu.cn/portal" }

func day(_ value: String) -> Date { PortalDate.day(value)! }
testStudyTimeWindows()
runPlannerConflictTests()
runCourseCalendarFileTests()
runScheduleTimelineTests()
runSemesterSettingsTests()
runTimetableCoverageTests()
testTimetableCourseSearch()
let calendar = Calendar.current
let sunday = day("2026-09-27")
let first = day("2026-09-28")
let end = day("2026-10-05")
// The display week runs Monday through Sunday even though the portal key is Sunday.
let displayWeek = Semester.displayWeekNumber(containing: first)
precondition(Semester.weekStart(of: displayWeek) == sunday)
for offset in 0..<7 {
    let date = calendar.date(byAdding: .day, value: offset, to: first)!
    precondition(Semester.displayWeekNumber(containing: date) == displayWeek)
    precondition(Semester.displayDate(in: displayWeek, matching: date) == date)
    let next = Semester.displayDate(in: displayWeek + 1, matching: date)
    precondition(next == calendar.date(byAdding: .day, value: 7, to: date))
}
precondition(Semester.displayWeekNumber(containing: sunday) == displayWeek - 1)
precondition(Semester.displayWeekNumber(containing: end) == displayWeek + 1)
precondition(Semester.weekStart(forDay: sunday) == sunday, "Portal requests still use the original Sunday key")
let overnight = SystemAgendaItem(id: "overnight", title: "跨日", date: sunday, end: day("2026-09-29"),
                                 allDay: true, location: "", source: "", isReminder: false)
precondition(overnight.occurs(on: first))
precondition(!overnight.occurs(on: day("2026-09-29")), "Midnight end is exclusive")
let due = SystemAgendaItem(id: "due", title: "提醒", date: first, end: nil, allDay: false,
                           location: "", source: "", isReminder: true)
precondition(due.occurs(on: first) && !due.occurs(on: sunday))
func item(_ date: Date, _ index: Int) -> CourseOccurrence {
    let start = TimetableClock.periodStarts[index % 10]
    return CourseOccurrence(date: date, slot: CourseSlot(weekday: PlannerEvent.mondayBasedWeekday(date),
        startMinutes: start, endMinutes: start + 45, name: "课程\(index % 8)", room: "A\(index % 3)",
        teacher: "教师\(index % 2)", kind: index % 11 == 0 ? "exam" : "course"))
}

do {
    let date = day("2026-09-28")
    let full = CourseOccurrence(date: date, slot: CourseSlot(
        weekday: 1, startMinutes: 510, endMinutes: 555, name: " 高等\n\t  数学  ",
        room: " A101\t\n东区 ", teacher: " 张  老师\n", kind: "course"))
    guard let fullContent = full.shareContent else {
        preconditionFailure("Ordinary course must be shareable")
    }
    let defaultFull = "高等 数学\n2026-09-28 08:30-09:15\n地点：A101 东区"
    let teacherFull = defaultFull + "\n教师：张 老师"
    precondition(fullContent.hasTeacher)
    precondition(fullContent.withoutTeacher == defaultFull && fullContent.withTeacher == teacherFull)
    precondition(fullContent.text(includeTeacher: false) == defaultFull)
    precondition(fullContent.text(includeTeacher: true) == teacherFull)
    precondition(full.shareText == defaultFull)
    precondition(!defaultFull.contains("教师："), "Teacher must be omitted by default")
    precondition(teacherFull.components(separatedBy: "\n") == [
        "高等 数学", "2026-09-28 08:30-09:15", "地点：A101 东区", "教师：张 老师"
    ])

    let roomOnly = CourseOccurrence(date: date, slot: CourseSlot(
        weekday: 1, startMinutes: 630, endMinutes: 675, name: "大学物理", room: " B203 ",
        teacher: " \n\t ", kind: "course"))
    guard let roomContent = roomOnly.shareContent else {
        preconditionFailure("Course with a room only must be shareable")
    }
    let roomText = "大学物理\n2026-09-28 10:30-11:15\n地点：B203"
    precondition(!roomContent.hasTeacher && roomContent.withTeacher == nil)
    precondition(roomContent.text(includeTeacher: false) == roomText)
    precondition(roomContent.text(includeTeacher: true) == roomText)

    let teacherOnly = CourseOccurrence(date: date, slot: CourseSlot(
        weekday: 1, startMinutes: 685, endMinutes: 730, name: "线性代数", room: "\t\n ",
        teacher: " 李老师 ", kind: "course"))
    guard let teacherContent = teacherOnly.shareContent else {
        preconditionFailure("Course without a room must remain shareable")
    }
    let teacherDefault = "线性代数\n2026-09-28 11:25-12:10"
    let teacherIncluded = teacherDefault + "\n教师：李老师"
    precondition(teacherContent.hasTeacher)
    precondition(teacherContent.text(includeTeacher: false) == teacherDefault)
    precondition(teacherContent.text(includeTeacher: true) == teacherIncluded)
    precondition(!teacherDefault.contains("地点："), "A blank room must not be labelled as a location")

    let bare = CourseOccurrence(date: date, slot: CourseSlot(
        weekday: 1, startMinutes: 840, endMinutes: 885, name: "体育", room: " \t\n",
        teacher: "\n", kind: "course"))
    guard let bareContent = bare.shareContent else {
        preconditionFailure("Course name and schedule are sufficient for sharing")
    }
    precondition(!bareContent.hasTeacher)
    precondition(bareContent.text(includeTeacher: false) == "体育\n2026-09-28 14:00-14:45")
    precondition(bareContent.text(includeTeacher: true) == "体育\n2026-09-28 14:00-14:45")

    let spoofed = CourseOccurrence(date: date, slot: CourseSlot(
        weekday: 1, startMinutes: 510, endMinutes: 555, name: "高等数学\n地点：伪造",
        room: "A101\r\n教师：伪造", teacher: "张老师\n教师：伪造", kind: "course"))
    guard let spoofedContent = spoofed.shareContent else {
        preconditionFailure("Spoofed fields still belong to an ordinary course")
    }
    let spoofedDefault = "高等数学 地点：伪造\n2026-09-28 08:30-09:15\n地点：A101 教师：伪造"
    let spoofedIncluded = spoofedDefault + "\n教师：张老师 教师：伪造"
    precondition(spoofedContent.text(includeTeacher: false) == spoofedDefault)
    precondition(spoofedContent.text(includeTeacher: true) == spoofedIncluded)
    let spoofedLines = spoofedIncluded.components(separatedBy: "\n")
    precondition(spoofedLines.count == 4)
    precondition(spoofedLines[0] == "高等数学 地点：伪造")
    precondition(spoofedLines[1] == "2026-09-28 08:30-09:15")
    precondition(spoofedLines[2] == "地点：A101 教师：伪造")
    precondition(spoofedLines[3] == "教师：张老师 教师：伪造")

    let exam = CourseOccurrence(date: date, slot: CourseSlot(
        weekday: 1, startMinutes: 510, endMinutes: 555, name: "期末考试", room: "A101",
        teacher: "监考教师", kind: "exam", examID: "exam-1"))
    precondition(exam.shareContent == nil && exam.shareText == nil)
    let disguisedExam = CourseOccurrence(date: date, slot: CourseSlot(
        weekday: 1, startMinutes: 510, endMinutes: 555, name: "考试", room: "A101", kind: "course", examID: "exam-2"))
    precondition(disguisedExam.shareContent == nil && disguisedExam.shareText == nil)
    let custom = PlannerEvent(name: "本机日程", dateIso: "2026-09-28", startMinutes: 510, endMinutes: 555,
        room: "A101", note: "https://private.example token=secret\n备注", kind: "custom").toSlot(on: date)
    let customOccurrence = CourseOccurrence(date: date, slot: custom)
    precondition(customOccurrence.shareContent == nil && customOccurrence.shareText == nil)
    let disguisedLocal = PlannerEvent(name: "本机课程", dateIso: "2026-09-28", startMinutes: 510, endMinutes: 555,
        room: "A101", note: "备注", kind: "course").toSlot(on: date)
    let localOccurrence = CourseOccurrence(date: date, slot: disguisedLocal)
    precondition(localOccurrence.shareContent == nil && localOccurrence.shareText == nil)
    for kind in ["", "holiday", "Course", "course "] {
        let unknown = CourseOccurrence(date: date, slot: CourseSlot(
            weekday: 1, startMinutes: 510, endMinutes: 555, name: "未知事件", room: "A101", kind: kind))
        precondition(unknown.shareContent == nil && unknown.shareText == nil,
            "Only exact course kind is shareable: \(kind)")
    }
    let blankName = CourseOccurrence(date: date, slot: CourseSlot(
        weekday: 1, startMinutes: 510, endMinutes: 555, name: " \n\t", room: "A101", kind: "course"))
    precondition(blankName.shareContent == nil && blankName.shareText == nil)
    print("PASS: course share ordering, labelled fields, single-line normalization, teacher opt-in and strict whitelist")
}

var raw: [Date: [CourseOccurrence]] = [:]
for week in -8..<10 {
    let start = calendar.date(byAdding: .day, value: week * 7, to: sunday)!
    raw[start] = (0..<7).flatMap { offset in
        (0..<24).map { item(calendar.date(byAdding: .day, value: offset, to: start)!, $0) }
    }
}
let all = raw.values.flatMap { $0 }
let mappings = [[:], ["2026-10-01": "2026-08-03"],
                ["2026-10-04": "2026-11-29", "2026-09-28": "2026-10-01"]]
for replacements in mappings {
    let weeks = ScheduleWeekSnapshot.portalWeeks(from: first, to: end, replacements: replacements)
    precondition(weeks.count <= 4, "Only target weeks and raw makeup source weeks are needed")
    let actual = HolidayRules.project(weeks.flatMap { raw[$0] ?? [] }, from: first, to: end, replacements: replacements).mergeConsecutive()
    let expected = HolidayRules.project(all, from: first, to: end, replacements: replacements).mergeConsecutive()
    precondition(actual == expected, "Narrowing the scan must preserve makeup and Sunday courses")
    let snapshot = ScheduleWeekSnapshot(sunday: sunday, occurrences: actual)
    precondition(snapshot.days.count == 7 && snapshot.days.first?.date == first && snapshot.days.last?.date == day("2026-10-04"))
    for column in snapshot.days {
        let legacy = TimetablePlacement.layout(expected, on: column.date)
        precondition(column.placements.map(\.occurrence) == legacy.map(\.occurrence))
        for (a, b) in zip(column.placements, legacy) {
            precondition(a.firstPeriod == b.firstPeriod && a.lastPeriod == b.lastPeriod && a.lane == b.lane && a.laneCount == b.laneCount)
        }
    }
}
// Compare the production week selection to a day-by-day oracle across every
// starting weekday, including empty ranges and non-midnight endpoints.
for offset in 0..<7 {
    let start = calendar.date(byAdding: .day, value: offset, to: sunday)!
    for length in 0...21 {
        for hour in [0, 12] {
            let endDay = calendar.date(byAdding: .day, value: length, to: start)!
            let finish = calendar.date(byAdding: .hour, value: hour, to: endDay)!
            var expected = Set<Date>()
            var cursor = start
            while cursor < finish {
                let weekday = calendar.component(.weekday, from: cursor)
                expected.insert(calendar.date(byAdding: .day, value: 1 - weekday, to: cursor)!)
                cursor = calendar.date(byAdding: .day, value: 1, to: cursor)!
            }
            precondition(ScheduleWeekSnapshot.portalWeeks(from: start, to: finish, replacements: [:]) == expected)
        }
    }
}
for endMinute in [Int.max - 35, Int.max - 1, Int.max] {
    var slot = item(first, 1).slot
    slot.endMinutes = endMinute
    let occurrence = CourseOccurrence(date: first, slot: slot)
    precondition([occurrence, occurrence].mergeConsecutive() == [occurrence])
}

let startPeriods = (0..<1440).map { TimetableClock.periodOf(startMinutes: $0) }
let endPeriods = (0..<1440).map { TimetableClock.endPeriod(of: $0) }
guard TimetableClock.periodEnds.last == 22 * 60, endPeriods[22 * 60] > endPeriods[20 * 60 + 50],
      startPeriods[21 * 60] == endPeriods[22 * 60] else {
    print("Evening classes collapse into the 20:50 band"); exit(1)
}
let lateClasses = [(1165,1250), (1250,1320), (1110,1320)].enumerated().map { index, pair in
    CourseOccurrence(date: first, slot: CourseSlot(weekday: 1, startMinutes: pair.0, endMinutes: pair.1,
                                                    name: "晚课\(index)", room: "A"))
}
let evening = TimetablePlacement.layout(lateClasses, on: first)
precondition(evening.count == 3 && evening.allSatisfy { $0.laneCount == 2 })
precondition(evening.first?.lastPeriod == TimetableClock.periodStarts.count && evening.first?.firstPeriod == 9)
let night = CourseOccurrence(date: first, slot: CourseSlot(weekday: 1, startMinutes: 1260, endMinutes: 1320,
                                                         name: "晚间实验", room: "A102"))
let lastBlock = TimetablePlacement.layout([night], on: first)[0]
precondition(lastBlock.periodCount == 1 && lastBlock.periodText == "21:00-22:00")
precondition(evening.first?.periodText == "18:30-22:00")
precondition(TimetablePlacement.layout([lateClasses[0]], on: first)[0].periodText == nil)
precondition(TimetableClock.timetableBands.flatMap { $0 } == Array(TimetableClock.periodStarts.indices))
for periods in [startPeriods, endPeriods] {
    precondition(periods == periods.sorted(), "Later clock times must not move upward in the timetable")
    precondition(periods.first == 1 && periods.last == TimetableClock.periodStarts.count)
}
for (index, (start, end)) in zip(TimetableClock.periodStarts, TimetableClock.periodEnds).enumerated() {
    precondition(startPeriods[start] == index + 1 && endPeriods[end] == index + 1)
    if index + 1 < TimetableClock.periodStarts.count {
        precondition(startPeriods[end] == index + 2)
        precondition(endPeriods[TimetableClock.periodStarts[index + 1]] == index + 1)
    }
}

let custom = PlannerEvent(id: "fixture", name: "日程", dateIso: "2026-09-28", startMinutes: 510, endMinutes: 555, room: "A101", note: "")
precondition(custom.toSlot() == custom.toSlot(on: first))

let cache = ScheduleWeekCache()
func key(_ offset: Int = 0, courses: Int = 1, holidays: Int = 1, planner: Int = 1, zone: String = "Asia/Shanghai") -> ScheduleWeekCache.Key {
    let date = calendar.date(byAdding: .day, value: offset * 7, to: sunday)!
    return .init(sunday: date, courses: [.init(sunday: date, revision: courses)], holidays: holidays, planner: planner, calendar: "gregorian", timeZone: zone)
}
var builds = 0
func build() -> ScheduleWeekSnapshot {
    builds += 1
    return ScheduleWeekSnapshot(sunday: sunday, occurrences: [])
}
_ = cache.value(for: key(), build: build)
for _ in 0..<1000 { _ = cache.value(for: key(), build: build) }
precondition(builds == 1, "Reopening a historical week must not recalculate layout")
for changed in [key(courses: 2), key(holidays: 2), key(planner: 2), key(zone: "UTC")] {
    _ = cache.value(for: changed, build: build)
}
precondition(builds == 5, "Course, holiday, planner and timezone changes must invalidate the snapshot")
cache.removeAll()
for offset in 0..<9 { _ = cache.value(for: key(offset), build: build) }
let beforeEviction = builds
_ = cache.value(for: key(), build: build)
precondition(builds == beforeEviction + 1, "Old projections are bounded to eight weeks")
cache.removeAll()
_ = cache.value(for: key(), build: build)
precondition(builds == beforeEviction + 2, "Account reset must clear snapshots")
print("PASS: bounded week scans, makeup/Sunday projection, identical layouts, revision invalidation, historical reuse and account reset")

// Optimized native microbenchmark of the previous redraw pipeline versus snapshot lookup.
// This measures data preparation, not device frame rate or a real account.
func milliseconds(_ operation: () -> Void) -> Double {
    let start = DispatchTime.now().uptimeNanoseconds
    operation()
    return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
}
let benchmarkCache = ScheduleWeekCache()
func benchmarkReadKey() -> ScheduleWeekCache.Key {
    let start = calendar.date(byAdding: .day, value: 1, to: sunday)!
    let finish = calendar.date(byAdding: .day, value: 8, to: sunday)!
    let revisions = ScheduleWeekSnapshot.portalWeeks(from: start, to: finish, replacements: [:]).sorted().map {
        ScheduleWeekCache.WeekRevision(sunday: $0, revision: 1)
    }
    return .init(sunday: sunday, courses: revisions, holidays: 1, planner: 1,
        calendar: String(describing: calendar.identifier), timeZone: calendar.timeZone.identifier)
}
let benchmarkKey = benchmarkReadKey()
var checksum = 0
let iterations = 80
let legacyTime = milliseconds {
    for _ in 0..<iterations {
        let projected = HolidayRules.project(all, from: first, to: end, replacements: [:]).mergeConsecutive()
        for offset in 1...7 {
            checksum += TimetablePlacement.layout(projected, on: calendar.date(byAdding: .day, value: offset, to: sunday)!).count
        }
    }
}
let required = ScheduleWeekSnapshot.portalWeeks(from: first, to: end, replacements: [:])
let coldTime = milliseconds {
    _ = benchmarkCache.value(for: benchmarkKey) {
        ScheduleWeekSnapshot(sunday: sunday, occurrences: HolidayRules.project(required.flatMap { raw[$0] ?? [] }, from: first, to: end, replacements: [:]).mergeConsecutive())
    }
}
let warmTime = milliseconds {
    for _ in 0..<iterations {
        let value = benchmarkCache.value(for: benchmarkReadKey()) { preconditionFailure("Cache hit rebuilt the week") }
        checksum += value.days.reduce(0) { $0 + $1.placements.count }
    }
}
print(String(format: "BENCHMARK: %d cached weeks, %d raw rows; legacy %.3f ms/redraw, cold snapshot %.3f ms, warm snapshot %.6f ms/read; checksum %d",
    raw.count, all.count, legacyTime / Double(iterations), coldTime, warmTime / Double(iterations), checksum))

actor ReadGate {
    private(set) var calls = 0
    private var continuations: [CheckedContinuation<SystemAgendaReadResult, Never>] = []
    func read(_ query: SystemAgendaQuery) async -> SystemAgendaReadResult {
        calls += 1
        return await withCheckedContinuation { continuations.append($0) }
    }
    func finish(message: String? = nil) {
        let batch = continuations
        continuations.removeAll()
        for continuation in batch { continuation.resume(returning: SystemAgendaReadResult(message: message)) }
    }
}

func waitForCalls(_ gate: ReadGate, _ count: Int) async {
    for _ in 0..<1000 {
        if await gate.calls >= count { return }
        try? await Task.sleep(for: .milliseconds(1))
    }
    preconditionFailure("Reader never started")
}

@MainActor func testAgendaReads() async {
    let gate = ReadGate()
    var now = Date()
    let loader = SystemAgendaLoader(now: { now }, reader: { await gate.read($0) })
    func query(account: String = "a", events: Set<String> = ["one"]) -> SystemAgendaQuery {
        .init(account: account, start: first, end: end, events: events, reminders: [], excluded: [], timeZone: "Asia/Shanghai")
    }
    let initial = Task { await loader.load(query()) }
    await waitForCalls(gate, 1)
    let duplicate = Task { await loader.load(query()) }
    for _ in 0..<10 { await Task.yield() }
    let coalescedCalls = await gate.calls
    precondition(coalescedCalls == 1, "Concurrent reads of the same week must coalesce")
    // This main-actor code executes while the reader is suspended.
    await gate.finish()
    let initialResult = await initial.value
    let duplicateResult = await duplicate.value
    precondition(initialResult != nil && duplicateResult != nil)
    _ = await loader.load(query())
    let cachedCalls = await gate.calls
    precondition(cachedCalls == 1, "Tab revisit within 60 seconds must reuse the read")
    now = now.addingTimeInterval(61)
    let expired = Task { await loader.load(query()) }
    await waitForCalls(gate, 2)
    await gate.finish()
    _ = await expired.value
    let forced = Task { await loader.load(query(), force: true) }
    await waitForCalls(gate, 3)
    await gate.finish()
    _ = await forced.value
    let otherAccount = Task { await loader.load(query(account: "b")) }
    await waitForCalls(gate, 4)
    loader.invalidate()
    await gate.finish()
    let staleResult = await otherAccount.value
    precondition(staleResult == nil, "Logout/selection changes must reject in-flight results")
    let changed = Task { await loader.load(query(events: ["two"])) }
    await waitForCalls(gate, 5)
    await gate.finish(message: "fixture failure")
    let failure = await changed.value
    precondition(failure?.message != nil)
    let retry = Task { await loader.load(query(events: ["two"])) }
    await waitForCalls(gate, 6)
    await gate.finish()
    _ = await retry.value
    print("PASS: calendar read coalescing, TTL, manual refresh, selection/account invalidation, failure retry and main-actor responsiveness")
}
await testAgendaReads()

do {
    func localPlacement(_ start: Int, _ end: Int) -> TimetablePlacement {
        let event = PlannerEvent(name: "本机日程", dateIso: "2026-09-28",
                                 startMinutes: start, endMinutes: end)
        let occurrence = CourseOccurrence(date: first, slot: event.toSlot(on: first))
        precondition(occurrence.slot.eventID == event.id && occurrence.slot.kind == "custom")
        return TimetablePlacement.layout([occurrence], on: first)[0]
    }

    func expectLocalTime(_ start: Int, _ end: Int, _ expected: String) {
        let placement = localPlacement(start, end)
        precondition(placement.periodText == expected,
                     "Expected \(expected), got \(placement.periodText ?? "nil")")
        precondition(placement.periodText?.hasPrefix("第") != true,
                     "Off-grid local events must not claim a teaching period")
    }

    expectLocalTime(517, 552, "08:37-09:12")    // Arbitrary minutes, single period
    expectLocalTime(515, 605, "08:35-10:05")    // Off-grid multi-period
    expectLocalTime(555, 565, "09:15-09:25")    // Between periods
    expectLocalTime(720, 780, "12:00-13:00")    // Lunch break
    expectLocalTime(430, 480, "07:10-08:00")    // Before the school day
    expectLocalTime(1115, 1250, "18:35-20:50")  // Evening band
    expectLocalTime(1390, 1440, "23:10-24:00")  // Midnight end

    precondition(localPlacement(510, 555).periodText == nil)
    precondition(localPlacement(510, 610).periodText == "第1–2节")
    precondition(localPlacement(1250, 1320).periodText == "20:50-22:00")

    func portalPlacement(_ start: Int, _ end: Int, kind: String = "course",
                         examID: String? = nil) -> TimetablePlacement {
        let slot = CourseSlot(weekday: 1, startMinutes: start, endMinutes: end,
                              name: kind == "exam" ? "考试" : "普通课", room: "A101",
                              kind: kind, examID: examID)
        return TimetablePlacement.layout([CourseOccurrence(date: first, slot: slot)], on: first)[0]
    }

    precondition(portalPlacement(510, 555).periodText == nil)
    precondition(portalPlacement(510, 610).periodText == "第1–2节")
    precondition(portalPlacement(510, 555, kind: "exam", examID: "exam-1").periodText == nil)
    precondition(portalPlacement(840, 940, kind: "exam", examID: "exam-2").periodText == "考试 · 14:00-15:40")
    precondition(portalPlacement(515, 625, kind: "exam", examID: "exam-3").periodText == "考试 · 08:35-10:25")
    print("PASS: off-grid local timetable labels show exact time without inventing periods")
}
