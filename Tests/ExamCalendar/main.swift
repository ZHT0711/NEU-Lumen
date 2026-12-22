import Foundation

// A school-day morning exam is on the previous local day in this zone.
NSTimeZone.default = TimeZone(identifier: "America/Los_Angeles")!

// Run the production parser, timetable projection and calendar decisions without an EventKit store.
func read(_ rows: [[String: Any]], term: String = "A") throws -> [AcademicExam] {
    try AcademicServiceParser.exams(["code": 0, "datas": rows], term: term)
}

let date = "2026-12-01"
let now = AcademicQueryPolicy.schoolDate("2026-11-30")!
let start = AcademicServiceParser.examDate(day: date, time: "14:00")!
let end = AcademicServiceParser.examDate(day: date, time: "16:00")!
let complete = try read([
    ["courseDesc": "带冒号的场次", "examDate": date, "examTimeDescription": "考试时间：14：00－16：00"],
    ["courseDesc": "入场和考试", "examDate": date, "examTimeDescription": "入场 13:20-13:40，考试时间：14:00-16:00"],
    ["courseDesc": "入场前缀", "examDate": date, "examTimeDescription": "入场时间为13:20-13:40，考试时间14:00-16:00"],
    ["courseDesc": "入场后缀", "examDate": date, "examTimeDescription": "13:20-13:40（入场），14:00-16:00（考试）"],
    ["courseDesc": "相邻后缀", "examDate": date, "examTimeDescription": "13:20-13:40入场 14:00-16:00考试"],
    ["courseDesc": "考试在前", "examDate": date, "examTimeDescription": "考试时间14:00-16:00 入场时间13:20-13:40"],
    ["courseDesc": "入场待定", "examDate": date, "examTimeDescription": "考试时间14:00-16:00（入场时间待定）"],
    ["courseDesc": "入场另行通知", "examDate": date, "examTimeDescription": "14:00-16:00（入场时间另行通知）"],
    ["courseDesc": "下午场次", "examDate": date, "examTimeDescription": "下午场 2:00-4:00"],
    ["courseDesc": "下午字段", "examDate": date, "startTime": "下午2:00", "endTime": "下午4:00"],
    ["courseDesc": "下午场", "examDate": date, "examTimeDescription": "下午 2:00 至 4:00"],
    ["courseDesc": "下午起止", "examDate": date, "examTimeDescription": "下午2:00-下午4:00"],
    ["courseDesc": "日期列含开考时间", "examDate": "2026-12-01 14:00:00", "endTime": "16:00:00"],
    ["courseDesc": "完整开考时间", "examTimeDescription": "2026-12-01 14:00", "endTime": "16:00"],
    ["courseDesc": "完整交卷时间", "startTime": "14:00", "endTime": "2026-12-01 16:00"],
    ["courseDesc": "带时区的起止", "startTime": "2026-12-01T06:00:00.000Z", "endTime": "2026-12-01T16:00:00+08:00"],
    ["courseDesc": "带小数的秒", "startTime": "2026-12-01 14:00:00.0", "endTime": "2026-12-01 16:00:00.000"],
    ["courseDesc": "紧凑日期", "examTimeDescription": "20261201 14:00-16:00"]
])
for exam in complete {
    guard exam.start == start, exam.end == end, let occurrence = exam.timetableOccurrence,
          occurrence.slot.startMinutes == 840, occurrence.slot.endMinutes == 960,
          PortalDate.isoDay(occurrence.date) == date else {
        print("Failed to project \(exam.title) on the school day")
        exit(1)
    }
}
let early = try read([["courseDesc": "数字时钟", "examDate": date, "startTime": 830, "endTime": 1030]])
let utcMorning = try read([["courseDesc": "跨日时区", "startTime": "2026-11-30T23:30:00Z", "endTime": "2026-12-01T01:30:00Z"]])
precondition(utcMorning[0].dateText == date && utcMorning[0].timetableOccurrence?.slot.timeText == "07:30-09:30")
let negativeOffset = try read([["courseDesc": "负时区仅开考", "examTimeDescription": "2026-12-01T02:00:00-05:00"]])
precondition(negativeOffset[0].timetableClock?.start == 900 && negativeOffset[0].end == nil)
precondition(early.first?.timetableOccurrence?.slot.timeText == "08:30-10:30")
precondition(early.first?.timeText == "08:30–10:30")
precondition(complete.first { $0.title == "日期列含开考时间" }?.timeText == "14:00–16:00")
let uncertain = try read([
    ["courseDesc": "仅公布入场时间", "examDate": date, "examTimeDescription": "入场 13:20-13:40，考试时间待定"],
    ["courseDesc": "仅入场", "examDate": date, "examTimeDescription": "入场时间为 13:20-13:40，考试待定"],
    ["courseDesc": "仅检录", "examDate": date, "examTimeDescription": "13:20-13:40 为检录时间，考试待定"],
    ["courseDesc": "仅签到", "examDate": date, "examTimeDescription": "13:20-13:40（签到）"],
    ["courseDesc": "仅候考", "examDate": date, "examTimeDescription": "13:20-13:40 候考时间，考试待定"],
    ["courseDesc": "提示入场", "examDate": date, "examTimeDescription": "请于13:20-13:40之间入场"],
    ["courseDesc": "限时入场", "examDate": date, "examTimeDescription": "请于13:20-13:40内入场"],
    ["courseDesc": "入场说明", "examDate": date, "examTimeDescription": "13:20-13:40入场（须携带证件）"],
    ["courseDesc": "签到说明", "examDate": date, "examTimeDescription": "13:20-13:40 签到后入场"],
    ["courseDesc": "括号标注", "examDate": date, "examTimeDescription": "（入场）13:20-13:40"],
    ["courseDesc": "不可转换的分钟", "examDate": date, "startTime": "14:0٥:45", "endTime": "16:00"],
    ["courseDesc": "学校日期不同", "examDate": date, "startTime": "2026-12-01T23:30:00Z", "endTime": "2026-12-02T01:30:00Z"],
    ["courseDesc": "无效绝对日期", "startTime": "2026-02-30T06:00:00Z", "endTime": "2026-02-30T08:00:00Z"],
    ["courseDesc": "括号内的入场时间", "examDate": date, "examTimeDescription": "入场时间（13:20-13:40），考试时间待定"],
    ["courseDesc": "日期列默认午夜", "examDate": "2026-12-01 00:00:00", "endTime": "16:00:00"],
    ["courseDesc": "无效时钟", "examDate": date, "examTimeDescription": "考试时间：99:14:00-16:00"],
    ["courseDesc": "待定", "examDate": date, "examTimeDescription": "第 3 场"],
    ["courseDesc": "两个时段", "examDate": date, "examTimeDescription": "08:00-09:00 或 14:00-15:00"]
])
precondition(uncertain.allSatisfy { $0.start == nil && $0.end == nil })
do {
    _ = try read([["termCode": "B", "courseDesc": "其他学期", "examDate": date, "examTimeDescription": "14:00-16:00"]])
    fatalError("A different term was accepted as the requested term")
} catch AcademicQueryError.invalid { }

let initial = ["taskId": "one", "courseDesc": "合成考试", "examDate": date, "examTimeDescription": "14:00-16:00"]
let original = try read([initial])
var legacyRow = try JSONSerialization.jsonObject(with: JSONEncoder().encode(original[0])) as! [String: Any]
legacyRow.removeValue(forKey: "termCode")
let legacy = try JSONDecoder().decode(AcademicExam.self, from: JSONSerialization.data(withJSONObject: legacyRow))
precondition(legacy.termCode == nil && legacy.timetableOccurrence == original[0].timetableOccurrence)
precondition(ExamCalendarBatch(current: early, previous: [legacy], now: now).withdrawn.isEmpty)
let next = try read([["taskId": "one", "courseDesc": "合成考试", "examDate": "2026-12-08", "examTimeDescription": "15:00-17:00"]])
let otherTerm = try read([initial], term: "B")
let moved = ExamCalendarBatch(current: next, previous: original, now: now)
precondition(moved.previousEntries[original[0].id]?.occurrence == original[0].timetableOccurrence)
precondition(moved.scheduled.first?.start == next[0].start && moved.withdrawn.isEmpty)
precondition(ExamCalendarBatch(current: otherTerm, previous: next, now: now).withdrawn.isEmpty)
precondition(ExamCalendarBatch(current: original, previous: next, now: end).withdrawn.isEmpty)
precondition(ExamCalendarBatch(current: early, previous: next + next, now: now).withdrawn.isEmpty)
precondition(ExamCalendarBatch(current: early, previous: next, now: now).withdrawn.map(\.occurrence) == [next[0].timetableOccurrence!])
let pending = try read([["taskId": "one", "courseDesc": "合成考试", "examDate": date, "startTime": "14:00"]])
let monday = PortalDate.day("2026-11-30")!
let followingMonday = PortalDate.day("2026-12-07")!
let occurrence = original[0].timetableOccurrence!
let calendarWeek = CalendarWeekExport([occurrence], start: monday, end: followingMonday, exams: original)
precondition(calendarWeek.items.count == 1 && calendarWeek.items[0].start == start && calendarWeek.items[0].end == end)
precondition(calendarWeek.lookup.contains(next[0].start!), "A rescheduled exam must be found across weeks")
let partial = CalendarWeekExport([pending[0].timetableOccurrence!], start: monday, end: followingMonday, exams: pending)
precondition(partial.items.isEmpty)
let digest = String(repeating: "a", count: 64)
let examURL = URL(string: "lumen-course://a/exam/" + digest)!
let courseURL = URL(string: "lumen-course://a/" + digest)!
precondition(!partial.permitsRemoval(examURL, account: "a", at: start))
precondition(!partial.permitsRemoval(courseURL, account: "b", at: start))
precondition(!partial.permitsRemoval(courseURL, account: "a", at: followingMonday))
precondition(partial.permitsRemoval(courseURL, account: "a", at: start))
precondition(CalendarWeekExport([occurrence, occurrence], start: monday, end: followingMonday, exams: original).items.isEmpty)
// Distinct sittings must retain their published times even when a task ID is reused.
let overlap = try read([["taskId": "one", "courseDesc": "合成考试", "examDate": date, "examTimeDescription": "15:00-17:00"]])
let adjacent = try read([["taskId": "one", "courseDesc": "合成考试", "examDate": date, "examTimeDescription": "16:10-17:30"]])
for second in [overlap[0], adjacent[0]] {
    let sessions = [occurrence, second.timetableOccurrence!]
    let grid = [sessions[1], sessions[0], sessions[0]].mergeConsecutive()
    guard grid == sessions else {
        print("Exam grid altered the published times: \(grid.map(\.slot.timeText))")
        exit(1)
    }
    let placements = TimetablePlacement.layout(grid, on: occurrence.date)
    precondition(placements.map(\.occurrence) == sessions)
    let overlaps = sessions[1].slot.startMinutes < sessions[0].slot.endMinutes
    precondition(Set(placements.map(\.lane)).count == (overlaps ? 2 : 1))
}
precondition([occurrence, pending[0].timetableOccurrence!].mergeConsecutive().count == 2)
// Repeated service rows describe one exam only if the entire record agrees.
let repeated = original + original
let repeatedGrid = repeated.compactMap(\.timetableOccurrence).mergeConsecutive()
let repeatedBatch = ExamCalendarBatch(current: repeated, previous: original, now: now)
precondition(repeatedBatch.scheduled.map(\.exam) == original && repeatedBatch.unresolved == 0)
precondition(repeatedBatch.withdrawn.isEmpty && repeatedGrid == [occurrence])
precondition(CalendarWeekExport(repeatedGrid, start: monday, end: followingMonday, exams: repeated).items == calendarWeek.items)
precondition(ExamCalendarBatch(current: repeated, previous: early, now: now).withdrawn.isEmpty,
             "Repeated rows must not authorize deleting another exam")
let stillPending = ExamCalendarBatch(current: pending + pending, previous: early, now: now)
precondition(stillPending.scheduled.isEmpty && stillPending.unresolved == 2 && stillPending.withdrawn.isEmpty)
let pastConflict = ExamCalendarBatch(current: original + next, previous: early, now: end)
precondition(pastConflict.scheduled.isEmpty && pastConflict.unresolved == 1)

// Seats, seconds and unpublished sittings can be invisible in the weekly grid.
let otherSeat = try read([initial.merging(["examSeatNo": "42"]) { _, new in new }])
let otherRoom = try read([initial.merging(["examPlace": "A101"]) { _, new in new }])
let otherSeconds = try read([initial.merging(["startTime": "14:00:30", "endTime": "16:00"]) { _, new in new }])
let untimed = try read([["taskId": "one", "courseDesc": "合成考试", "examDate": date]])
precondition(otherSeconds[0].start != start && otherSeconds[0].timetableOccurrence == occurrence)
for conflict in [next, overlap, adjacent, pending, untimed, otherSeat, otherRoom, otherSeconds, [legacy]] {
    for rows in [original + conflict, conflict + original, repeated + conflict] {
        let grid = rows.compactMap(\.timetableOccurrence).mergeConsecutive()
        precondition(ExamCalendarBatch(current: rows, previous: [], now: now).scheduled.isEmpty)
        precondition(CalendarWeekExport(grid, start: monday, end: followingMonday, exams: rows).items.isEmpty)
        let mixed = ExamCalendarBatch(current: rows + early, previous: utcMorning, now: now)
        precondition(mixed.scheduled.map(\.exam) == early && mixed.unresolved == rows.count && mixed.withdrawn.isEmpty)
    }
}
print("Exam calendar: published clocks, school dates, term isolation, rescheduling and safe withdrawals passed")

@MainActor
func checkCalendarWrites() async throws {
    let bridge = SystemCalendarBridge()
    let store = bridge.store
    let day = Date().addingTimeInterval(20 * 86400)
    func exams(on date: Date) throws -> [AcademicExam] {
        try read([["courseDesc": "合成考试", "examDate": AcademicQueryPolicy.schoolDay(date),
                   "startTime": "08:30", "endTime": "10:30", "taskId": "one"]])
    }
    let initial = try exams(on: day)
    let later = try exams(on: day.addingTimeInterval(9 * 86400))
    let first = ExamCalendarBatch(current: initial, previous: [], now: Date())
    let moved = ExamCalendarBatch(current: later, previous: initial, now: Date())
    func check(_ label: String, _ expected: [String]) {
        precondition(store.calls == expected, "\(label) received \(store.calls)")
        store.calls.removeAll()
    }
    bridge.activate(account: "owner A")
    bridge.syncExams(first)
    check("disabled", [])
    EKEventStore.auth = .denied
    bridge.setAutomaticExams(true)
    bridge.syncExams(first)
    precondition(!bridge.automaticExams)
    check("denied", [])
    EKEventStore.auth = .fullAccess
    bridge.setAutomaticExams(true)
    bridge.syncExams(ExamCalendarBatch(current: initial + initial, previous: [], now: Date()))
    check("enabled with identical rows", ["event", "commit"])
    let saved = store.eventsList.first!
    bridge.syncExams(first)
    check("repeated", [])
    bridge.syncExams(moved)
    check("rescheduled", ["event", "commit"])
    precondition(store.eventsList.count == 1 && saved.startDate == later[0].start)
    bridge.syncExams(ExamCalendarBatch(current: [], previous: later, now: Date()))
    bridge.examReadFailed()
    check("empty and failure", [])
    bridge.activate(account: "owner B")
    precondition(!bridge.automaticExams)
    bridge.syncExams(first)
    check("other account", [])
    bridge.activate(account: "owner A")
    precondition(bridge.automaticExams)
    bridge.setAutomaticExams(false)
    let localDay = later[0].timetableOccurrence!.date
    let empty = CalendarWeekExport([], start: localDay.addingTimeInterval(-86400), end: localDay.addingTimeInterval(6 * 86400), exams: [])
    await bridge.sync(empty, events: true, reminders: false, alarmMinutes: -1) { true }
    check("disabled then manual without a clock", ["commit"])
    precondition(store.eventsList.count == 1)
    let week = CalendarWeekExport([later[0].timetableOccurrence!], start: localDay,
                                  end: localDay.addingTimeInterval(7 * 86400), exams: later + later)
    await bridge.sync(week, events: true, reminders: true, alarmMinutes: 10) { true }
    check("manual in Pacific time", ["event", "commit", "fetch", "reminder", "commit"])
    precondition(store.eventsList.count == 1 && store.remindersList.count == 1)
    precondition(saved.startDate == later[0].start && store.remindersList[0].dueDateComponents?.date == later[0].start)
    // 045cb60 used occurrence-based URLs for reminders even for official exams.
    let oldReminder = store.remindersList[0]
    let legacyLabel = TestLabels.hash(data: Data(later[0].timetableOccurrence!.id.utf8))
        .map { String(format: "%02x", $0) }.joined()
    oldReminder.url = URL(string: "lumen-course://\(bridge.accountKey)/\(legacyLabel)")
    oldReminder.isCompleted = true
    await bridge.sync(week, events: false, reminders: true, alarmMinutes: 10) { true }
    check("legacy reminder migration", ["fetch", "reminder", "commit"])
    precondition(store.remindersList.count == 1 && oldReminder.url == saved.url && oldReminder.isCompleted)
    await bridge.sync(empty, events: true, reminders: true, alarmMinutes: 10) { true }
    check("manual week without exam data", ["commit", "fetch", "commit"])
    precondition(store.eventsList.count == 1 && store.remindersList.count == 1)
    store.duringFetch = { bridge.activate(account: "owner B"); bridge.activate(account: "owner A") }
    await bridge.sync(week, events: true, reminders: true, alarmMinutes: 10) { true }
    check("A-B-A while suspended", ["event", "commit", "fetch"])
    precondition(!bridge.busy && bridge.message == nil)
    store.duringFetch = nil
    bridge.setAutomaticExams(true)
    let another = try read([["courseDesc": "另一场考试", "examDate": later[0].dateText,
                             "startTime": "14:00", "endTime": "16:00", "taskId": "two"]])
    let withdrawn = ExamCalendarBatch(current: another, previous: later, now: Date())
    precondition(saved.alarms?.count == 1)
    bridge.syncExams(withdrawn)
    check("protect manual alarm", ["event", "commit"])
    precondition(store.eventsList.contains { $0 === saved })
    saved.alarms = []
    saved.notes = "用户添加的备注"
    bridge.syncExams(withdrawn)
    check("protect edited event", [])
    precondition(store.eventsList.contains { $0 === saved })
    bridge.syncExams(ExamCalendarBatch(current: later, previous: another, now: Date()))
    check("withdraw unchanged event", ["removeEvent", "commit"])
    precondition(store.eventsList.count == 1 && store.eventsList.first === saved)
    precondition(saved.notes == "用户添加的备注")
    print("Exam calendar: opt-in, denial, replay, updates, manual export and account-switch ordering passed with in-memory stores")
}
try await checkCalendarWrites()

@MainActor
func checkWeeklyRescheduling() async throws {
    let bridge = SystemCalendarBridge()
    let store = bridge.store
    bridge.activate(account: "weekly rescheduling")
    bridge.setAutomaticExams(true)
    let day = Date().addingTimeInterval(20 * 86400)
    func session(_ date: Date, _ start: String, _ finish: String) throws -> [AcademicExam] {
        try read([["courseDesc": "同一课程", "examDate": AcademicQueryPolicy.schoolDay(date),
                   "startTime": start, "endTime": finish]])
    }
    let first = try session(day, "14:00:30", "16:00:45")
    let later = try session(day.addingTimeInterval(9 * 86400), "08:30", "10:30")
    precondition(first[0].id == later[0].id)
    let localDay = first[0].timetableOccurrence!.date
    func week(_ exams: [AcademicExam], starting start: Date) -> CalendarWeekExport {
        CalendarWeekExport(exams.compactMap(\.timetableOccurrence), start: start,
                           end: start.addingTimeInterval(7 * 86400), exams: exams)
    }
    var current = first
    let initial = week(first, starting: localDay)
    bridge.syncExams(.init(current: first, previous: [], now: Date()))
    let saved = store.eventsList[0]
    await bridge.sync(initial, events: true, reminders: true, alarmMinutes: 10) {
        week(current, starting: localDay).items == initial.items
    }
    let reminder = store.remindersList[0]
    precondition(saved.startDate == first[0].start && saved.endDate == first[0].end)
    precondition(reminder.dueDateComponents?.date == first[0].start)
    reminder.isCompleted = true
    store.calls.removeAll()
    store.duringFetch = {
        current = later
        bridge.syncExams(.init(current: later, previous: first, now: Date()))
    }
    await bridge.sync(initial, events: true, reminders: true, alarmMinutes: 10) {
        week(current, starting: localDay).items == initial.items
    }
    guard store.calls == ["event", "commit", "fetch", "event", "commit"],
          bridge.message?.contains("重新同步") == true, !bridge.busy else {
        print("Stale reminder write after a schedule change: \(store.calls)")
        exit(1)
    }
    store.duringFetch = nil
    let updated = week(current, starting: later[0].timetableOccurrence!.date)
    await bridge.sync(updated, events: true, reminders: true, alarmMinutes: 10) { true }
    precondition(store.eventsList.count == 1 && store.remindersList.count == 1)
    precondition(saved.startDate == later[0].start && reminder.dueDateComponents?.date == later[0].start)
    precondition(reminder.isCompleted)
    print("Exam calendar: precise times, rescheduling during fetch and completed reminders passed")
}
try await checkWeeklyRescheduling()

@MainActor
func checkExamSettings() async {
    let repo = ExamSettingsFixture()
    let second = overlap[0].timetableOccurrence!
    repo.academicExamCache["A"] = original + overlap
    guard repo.scheduleExam(for: second)?.exam == overlap[0] else {
        print("Second sitting opened details from the wrong exam")
        exit(1)
    }
    precondition(repo.scheduleExam(for: occurrence)?.exam == original[0])
    repo.academicExamCache["A"] = next
    precondition(repo.scheduleExam(for: occurrence) == nil, "A stale card must not open the rescheduled sitting")
    repo.academicExamCache["A"] = original + otherSeat
    precondition(repo.scheduleExam(for: occurrence) == nil, "Do not guess between conflicting seat numbers")
    repo.academicExamCache["A"] = original + original
    precondition(repo.scheduleExam(for: occurrence)?.exam == original[0])
    repo.hasCurrentLiveActivityAccount = false
    precondition(repo.scheduleExam(for: occurrence) == nil)
    repo.hasCurrentLiveActivityAccount = true
    let bridge = repo.systemCalendar
    bridge.activate(account: "settings owner")
    EKEventStore.auth = .denied
    bridge.store.duringAccess = {
        // The other settings screen turns sync off while the permission sheet is up.
        await repo.setAutomaticExamCalendar(false)
        EKEventStore.auth = .fullAccess
    }
    await repo.setAutomaticExamCalendar(true, term: "A")
    guard !bridge.automaticExams && repo.reads.isEmpty else {
        print("Delayed calendar permission overrode a newer opt-out")
        exit(1)
    }
    bridge.store.duringAccess = nil
    for state in [LoadState.loaded, .failed("offline")] {
        repo.termsState = state
        await repo.setAutomaticExamCalendar(true)
        precondition(bridge.automaticExams && repo.timetableExamStatus != nil)
        precondition(bridge.examMessage?.contains("失败") == true)
    }
    repo.academicTerms = [.init(code: "A", name: "秋季", current: true)]
    repo.termsState = .loaded
    await repo.setAutomaticExamCalendar(true)
    await repo.setAutomaticExamCalendar(true, term: "B")
    precondition(repo.reads == ["terms", "terms", "terms", "A", "B"])
    print("Exam settings: newer opt-out wins, missing terms reported and chosen term preserved")
}
await checkExamSettings()
