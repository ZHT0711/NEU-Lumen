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
    ["courseDesc": "下午场", "examDate": date, "examTimeDescription": "下午 2:00 至 4:00"],
    ["courseDesc": "下午起止", "examDate": date, "examTimeDescription": "下午2:00-下午4:00"],
    ["courseDesc": "日期列含开考时间", "examDate": "2026-12-01 14:00:00", "endTime": "16:00:00"],
    ["courseDesc": "完整开考时间", "examTimeDescription": "2026-12-01 14:00", "endTime": "16:00"],
    ["courseDesc": "完整交卷时间", "startTime": "14:00", "endTime": "2026-12-01 16:00"],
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
precondition(early.first?.timetableOccurrence?.slot.timeText == "08:30-10:30")
precondition(early.first?.timeText == "08:30–10:30")
precondition(complete.first { $0.title == "日期列含开考时间" }?.timeText == "14:00–16:00")
let uncertain = try read([
    ["courseDesc": "仅公布入场时间", "examDate": date, "examTimeDescription": "入场 13:20-13:40，考试时间待定"],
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
let calendarWeek = CalendarWeekExport([occurrence], start: monday, end: followingMonday)
precondition(calendarWeek.items.count == 1 && calendarWeek.items[0].start == start && calendarWeek.items[0].end == end)
precondition(calendarWeek.lookup.contains(next[0].start!), "A rescheduled exam must be found across weeks")
let partial = CalendarWeekExport([pending[0].timetableOccurrence!], start: monday, end: followingMonday)
precondition(partial.items.isEmpty)
let digest = String(repeating: "a", count: 64)
let examURL = URL(string: "lumen-course://a/exam/" + digest)!
let courseURL = URL(string: "lumen-course://a/" + digest)!
precondition(!partial.permitsRemoval(examURL, account: "a", at: start))
precondition(!partial.permitsRemoval(courseURL, account: "b", at: start))
precondition(!partial.permitsRemoval(courseURL, account: "a", at: followingMonday))
precondition(partial.permitsRemoval(courseURL, account: "a", at: start))
precondition(CalendarWeekExport([occurrence, occurrence], start: monday, end: followingMonday).items.isEmpty)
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
    bridge.syncExams(first)
    check("enabled", ["event", "commit"])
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
    let empty = CalendarWeekExport([], start: localDay.addingTimeInterval(-86400), end: localDay.addingTimeInterval(6 * 86400))
    await bridge.sync(empty, events: true, reminders: false, alarmMinutes: -1)
    check("disabled then manual without a clock", ["commit"])
    precondition(store.eventsList.count == 1)
    let week = CalendarWeekExport([later[0].timetableOccurrence!], start: localDay, end: localDay.addingTimeInterval(7 * 86400))
    await bridge.sync(week, events: true, reminders: true, alarmMinutes: 10)
    check("manual in Pacific time", ["event", "commit", "fetch", "reminder", "commit"])
    precondition(store.eventsList.count == 1 && store.remindersList.count == 1)
    precondition(saved.startDate == later[0].start && store.remindersList[0].dueDateComponents?.date == later[0].start)
    store.duringFetch = { bridge.activate(account: "owner B"); bridge.activate(account: "owner A") }
    await bridge.sync(week, events: true, reminders: true, alarmMinutes: 10)
    check("A-B-A while suspended", ["event", "commit", "fetch"])
    precondition(!bridge.busy && bridge.message == nil)
    store.duringFetch = nil
    bridge.setAutomaticExams(true)
    let another = try read([["courseDesc": "另一场考试", "examDate": later[0].dateText,
                             "startTime": "14:00", "endTime": "16:00", "taskId": "two"]])
    let withdrawn = ExamCalendarBatch(current: another, previous: later, now: Date())
    saved.notes = "用户添加的备注"
    bridge.syncExams(withdrawn)
    check("protect edited event", ["event", "commit"])
    precondition(store.eventsList.contains { $0 === saved })
    bridge.syncExams(ExamCalendarBatch(current: later, previous: another, now: Date()))
    check("withdraw unchanged event", ["removeEvent", "commit"])
    precondition(store.eventsList.count == 1 && store.eventsList.first === saved)
    precondition(saved.notes == "用户添加的备注")
    print("Exam calendar: opt-in, denial, replay, updates, manual export and account-switch ordering passed with in-memory stores")
}
try await checkCalendarWrites()

@MainActor
func checkExamSettings() async {
    let repo = ExamSettingsFixture()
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
