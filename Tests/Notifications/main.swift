import Foundation

func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
let now = date("2026-11-14T04:00:00Z")
precondition(MathExamPortal.page(URL(string: "http://mathe.neu.edu.cn:8080/main/xkxt/chooseExam")!) == .selection)
precondition(MathExamPortal.page(URL(string: "http://mathe.neu.edu.cn:8080/main/xkxt/ViewExam")!) == .booked)
for invalid in ["http://mathe.neu.edu.cn:8080/login", "http://mathe.neu.edu.cn:8080.evil.test/main/xkxt",
                "https://mathe.neu.edu.cn/main/xkxt", "http://evil.test@mathe.neu.edu.cn:8080/main/xkxt",
                "http://mathe.neu.edu.cn.test:8080/main/xkxt", "file:///main/xkxt/chooseExam"] {
    if let url = URL(string: invalid) { precondition(MathExamPortal.page(url) == nil) }
}
let range = ["title": "高数/第一单元", "first": "2026-11-16", "last": "2026-11-19"]
let signup = MathExamPortal.events([range, range], on: .selection)
precondition(signup.count == 2 && signup.first?.kind == .first && signup.last?.kind == .last)
precondition(signup[0].date == date("2026-11-15T16:00:00Z") && !signup[0].kind.includesTime)
precondition(MathExamPortal.events([["first":"2026-11-22","last":"2026-11-19"],
    ["first":"2026-02-30","last":"2026-03-01"]], on: .selection).isEmpty)
let booked = ["title":"线性代数", "day":"2026-11-19", "start":"09:00:00", "end":"10:30", "place":"合成机房 23"]
let sessions = MathExamPortal.events([booked,booked], on: .booked)
precondition(sessions.count == 1 && sessions[0].kind == .booked && sessions[0].place == "合成机房 23")
precondition(sessions[0].suggestedFire(now: now) == date("2026-11-19T00:00:00Z"))
precondition(sessions[0].suggestedFire(now: date("2026-11-19T02:00:00Z")) == nil)
precondition(MathExamPortal.events([range,["day":"2026-11-19","start":"21:00","end":"20:00"],
    ["day":"2026-11-19","start":"10:00","end":"25:00"]], on: .booked).isEmpty)
let personalMath = CampusPersonalReminder(title: "线代机考", date: sessions[0].date, destination: MathExamPortal.destination)
precondition(personalMath.candidate.url.absoluteString == "neulumen://activity/math-exams")
print("Math appointments: trusted school paths, civil days vs. booked clocks, duplicate rows, invalid and elapsed sessions passed")
var learningSettings = CampusReminderPreferences()
func refreshPlan(_ sessions: Set<LearningPlatform>, manual: Bool = false, foreground: Bool = false) -> LearningRefreshPlan {
    LearningRefreshPlan(preferences: learningSettings, sessions: sessions, manual: manual,
                        foreground: foreground, updated: [.cg: now, .mooc: now.addingTimeInterval(-3600)], now: now)
}
precondition(!learningSettings.enabled && refreshPlan([.cg]).platforms == [.cg])
precondition(refreshPlan([.chaoxing]).platforms == [.chaoxing])
precondition(refreshPlan([]).platforms.isEmpty)
learningSettings.set(.assignment, enabled: false)
let allPlatforms = Set(LearningPlatform.allCases)
precondition(refreshPlan(allPlatforms).platforms == LearningPlatform.allCases)
precondition(refreshPlan(allPlatforms, foreground: true).platforms == [.mooc, .chaoxing])
precondition(refreshPlan(allPlatforms).summary(fresh: [.cg]).contains("学习通"))
learningSettings.background = false
precondition(refreshPlan(allPlatforms).platforms.isEmpty)
precondition(refreshPlan(allPlatforms, manual: true).platforms == LearningPlatform.allCases)
learningSettings.backgroundLearning = false
precondition(refreshPlan(allPlatforms, manual: true).platforms.isEmpty)
print("Learning sync: CG, MOOC and Chaoxing eligibility, opt-outs, stale-only catch-up and notification independence passed")
var preferences = CampusReminderPreferences()
preferences.enabled = true
func item(_ id: String, _ fire: Date, _ kind: CampusReminderKind = .course) -> CampusReminderCandidate {
    .init(id: id, kind: kind, title: id, body: "合成通知测试", fireAt: fire, destination: "course")
}
let past = item("past", now.addingTimeInterval(-1))
let soon = item("soon", now.addingTimeInterval(60))
let later = item("later", now.addingTimeInterval(3600))
let planned = CampusReminderPolicy.planned([later, past, soon, soon], preferences: preferences, now: now)
precondition(planned.map(\.id) == ["soon", "later"])
preferences.enabled = false
precondition(CampusReminderPolicy.planned([soon], preferences: preferences, now: now).isEmpty)
preferences.enabled = true; preferences.set(.course, enabled: false)
precondition(CampusReminderPolicy.planned([soon], preferences: preferences, now: now).isEmpty)
preferences.set(.course, enabled: true)
let many = (1...100).reversed().map { item(String($0), now.addingTimeInterval(Double($0) * 60)) }
precondition(CampusReminderPolicy.planned(many, preferences: preferences, now: now).count == 60)
precondition(CampusReminderPolicy.planned(many, preferences: preferences, now: now).first?.id == "1")
let distant = now.addingTimeInterval(90 * 86400)
precondition(CampusReminderPolicy.planned([item("custom", distant, .custom), item("course", distant)], preferences: preferences, now: now).map(\.id) == ["custom"])

preferences.quiet = true; preferences.quietStart = 22; preferences.quietEnd = 8
let night = date("2026-11-14T15:00:00Z") // 23:00 Shanghai
let morning = date("2026-11-15T00:00:00Z")
let quiet = CampusReminderPolicy.planned([item("grade", night, .grades), item("exam", night, .exam)], preferences: preferences, now: now)
precondition(quiet.first { $0.id == "grade" }?.fireAt == morning)
precondition(quiet.first { $0.id == "exam" }?.fireAt == night)
preferences.quietStart = 8; preferences.quietEnd = 18
let midday = date("2026-11-14T05:00:00Z")
precondition(CampusReminderPolicy.planned([item("grade", midday, .grades)], preferences: preferences, now: now).first?.fireAt == date("2026-11-14T10:00:00Z"))
preferences.quietStart = preferences.quietEnd
precondition(CampusReminderPolicy.planned([item("grade", midday, .grades)], preferences: preferences, now: now).first?.fireAt == midday)

let timed = CampusReminderPolicy.timed(id: "assignment", kind: .assignment, title: "合成作业", body: "", event: later.fireAt, lead: 15, destination: "learning")
precondition(timed.fireAt == later.fireAt.addingTimeInterval(-900) && timed.eventAt == later.fireAt)
precondition(timed.url.absoluteString == "neulumen://activity/learning")
let legacyTask = CampusReminderPolicy.timed(id: "mooc.course.1:quiz", kind: .assignment, title: "测验", body: "",
    event: later.fireAt, lead: 15, destination: "learning")
let legacyLink = CampusReminderCandidate.openURL(id: legacyTask.id, kind: nil, destination: "learning")
precondition(URLComponents(url: legacyLink, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == "mooc.course.1:quiz",
             "A delivered deadline must retain the exact assignment even without history")
precondition(legacyTask.url == legacyLink)
let snoozed = CampusPersonalReminder(title: legacyTask.title, date: later.fireAt, kind: .assignment,
                                     destination: legacyTask.snoozeDestination)
precondition(snoozed.candidate.url == legacyLink && snoozed.candidate.id != legacyTask.id)
let gradeURL = "neulumen://activity/learning?section=grades"
var grade = item("change:grades:fixture", soon.fireAt, .grades)
grade.destination = "learning"
precondition(grade.url.absoluteString == gradeURL, "A saved grade reminder should open grades")
precondition(CampusReminderCandidate.openURL(id: grade.id, kind: nil, destination: "learning").absoluteString == gradeURL,
             "An older delivered grade notification can outlive its history row")
grade.id = "personal:fixture"
precondition(grade.url.absoluteString == gradeURL, "A snoozed legacy grade reminder retains its kind")
precondition(CampusReminderCandidate.openURL(id: grade.id, kind: nil, destination: "learning") == timed.url,
             "An unrelated learning reminder should keep opening assignments")
precondition(CampusReminderCandidate.openURL(id: grade.id, kind: nil, destination: "grades").absoluteString == gradeURL,
             "New grade notifications must not depend on saved history")
var route = soon; route.destination = "mail"
precondition(route.url.absoluteString == "neulumen://activity/services?native=mail")
route.destination = "https://external.invalid"
precondition(route.url.absoluteString == "neulumen://activity/reminders")
let encoded = try JSONEncoder().encode(preferences)
let decodedPreferences = try JSONDecoder().decode(CampusReminderPreferences.self, from: encoded)
precondition(decodedPreferences == preferences)
var retained = soon; retained.sourceKey = "week:synthetic"
let offline = CampusReminderPolicy.reconciled([], previous: [retained], readySources: [], history: [], preferences: preferences, now: now)
precondition(offline == [retained], "An unread source must keep previously scheduled reminders")
var submitted = legacyTask
submitted.sourceKey = "assignment:慕课"
var unread = submitted
unread.id = "mooc.unread:1234:15"
unread.destination = "learning"
var otherPlatform = unread
otherPlatform.id = "chaoxing.course.1:quiz:1234:15"
otherPlatform.sourceKey = "assignment:学习通"
let partial = CampusReminderPolicy.reconciled([], previous: [submitted, unread, otherPlatform], readySources: [],
    confirmedAssignments: ["mooc.course.1:quiz"], history: [], preferences: preferences, now: now)
precondition(Set(partial.map(\.id)) == [unread.id, otherPlatform.id], "Cancel only the item actually refreshed")
var moved = submitted
moved.id = "mooc.course.1:quiz:2345:15"
let replaced = CampusReminderPolicy.reconciled([moved], previous: [submitted, unread], readySources: [],
    confirmedAssignments: ["mooc.course.1:quiz"], history: [], preferences: preferences, now: now)
precondition(Set(replaced.map(\.id)) == [moved.id, unread.id], "Rescheduling must not leave a stale deadline")
// The platform is still partial, but a user can change the reminder lead for a retained task.
func cgReminder(_ lead: Int) -> CampusReminderCandidate {
    var value = CampusReminderPolicy.timed(id: "cg.cached", kind: .assignment, title: "实验", body: "",
                                          event: now.addingTimeInterval(3 * 86400), lead: lead, destination: "learning")
    value.sourceKey = "assignment:NEUCSECG"
    return value
}
let revised = CampusReminderPolicy.reconciled([cgReminder(30), cgReminder(1440)], previous: [cgReminder(120), unread],
    readySources: [], confirmedAssignments: [], history: [], preferences: preferences, now: now)
precondition(revised == [unread, cgReminder(1440), cgReminder(30)], "Replacing a cached task's lead must not double its alerts")
let snoozeOnly = CampusReminderPolicy.reconciled([snoozed.candidate], previous: [submitted], readySources: [],
    confirmedAssignments: [], history: [], preferences: preferences, now: now)
precondition(snoozeOnly == [submitted, snoozed.candidate], "A personal snooze cannot supersede a platform deadline")
let updatedSource = CampusReminderPolicy.reconciled([], previous: [retained], readySources: ["week:synthetic"], history: [], preferences: preferences, now: now)
precondition(updatedSource.isEmpty, "A successfully read empty schedule must cancel obsolete reminders")
var fired = soon; fired.fireAt = now.addingTimeInterval(-1)
precondition(CampusReminderPolicy.reconciled([soon], previous: [], readySources: [], history: [fired], preferences: preferences, now: now).isEmpty)

// Assignment deadlines: urgent, same-day, next-day and deduplicated lead schedules.
var assignmentPreferences = CampusReminderPreferences()
assignmentPreferences.enabled = true
func assignmentPlan(_ deadline: Date, at time: Date = now, dayBefore: Bool = true,
                    lead: Int? = nil) -> [CampusReminderCandidate] {
    var value = assignmentPreferences
    value.assignmentDayBefore = dayBefore
    if let lead = lead { value.assignmentLead = lead }
    return CampusReminderPolicy.assignmentReminders(
        id: "mooc.course.1:quiz", title: "测验", platform: "慕课", deadline: deadline,
        deadlineText: deadline.formatted(), preferences: value, now: time
    ).sorted { $0.fireAt < $1.fireAt }
}
precondition(assignmentPreferences.assignmentLead == 120 && assignmentPreferences.assignmentDayBefore)
let nextDay = assignmentPlan(now.addingTimeInterval(25 * 3600))
precondition(nextDay.map(\.fireAt) == [now.addingTimeInterval(3600), now.addingTimeInterval(23 * 3600)])
precondition(nextDay.allSatisfy { $0.url == legacyLink && $0.sourceKey == "assignment:慕课" })
let exactDay = assignmentPlan(now.addingTimeInterval(24 * 3600))
precondition(exactDay.map(\.fireAt) == [now.addingTimeInterval(5), now.addingTimeInterval(22 * 3600)])
let sameDay = assignmentPlan(now.addingTimeInterval(4 * 3600))
precondition(sameDay.count == 1 && sameDay[0].fireAt == now.addingTimeInterval(2 * 3600))
let urgent = assignmentPlan(now.addingTimeInterval(89 * 60))
precondition(urgent.count == 1 && urgent[0].fireAt == now.addingTimeInterval(5)
             && !urgent[0].title.contains("明天"))
let closing = now.addingTimeInterval(2)
precondition(assignmentPlan(closing).map { $0.fireAt } == [closing])
precondition(assignmentPlan(now).isEmpty && assignmentPlan(now.addingTimeInterval(-60)).isEmpty)
let noDayBefore = assignmentPlan(now.addingTimeInterval(25 * 3600), dayBefore: false)
precondition(noDayBefore.count == 1 && noDayBefore[0].fireAt == now.addingTimeInterval(23 * 3600))
let sameLead = assignmentPlan(now.addingTimeInterval(48 * 3600), lead: 1440)
precondition(sameLead.count == 1 && sameLead[0].fireAt == now.addingTimeInterval(24 * 3600))
let zeroDeadline = now.addingTimeInterval(4 * 3600)
let zeroLead = assignmentPlan(zeroDeadline, lead: 0)
precondition(zeroLead.count == 1 && zeroLead[0].fireAt == zeroDeadline)
let repeatedAt = now.addingTimeInterval(10)
let repeatedSync = assignmentPlan(now.addingTimeInterval(89 * 60), at: repeatedAt)
let deduplicated = CampusReminderPolicy.reconciled(repeatedSync, previous: [], readySources: [],
    confirmedAssignments: [], history: urgent, preferences: assignmentPreferences, now: repeatedAt)
precondition(repeatedSync.count == 1 && repeatedSync[0].id == urgent[0].id
             && deduplicated.isEmpty)

// Version 1 personal reminders carried no original portal date or kind.
let oldMathJSON = #"{"id":"math.legacy","title":"机考","body":"旧备注","date":0,"kind":"custom","destination":"math-exams"}"#
let oldMath = try JSONDecoder().decode(CampusPersonalReminder.self, from: Data(oldMathJSON.utf8))
precondition(oldMath.candidate.id == "personal:math.legacy")
func personalPlan(_ records: [CampusPersonalReminder], history: [CampusReminderCandidate],
                  previous: [CampusReminderCandidate] = []) -> [CampusReminderCandidate] {
    CampusReminderPolicy.reconciled(records.map(\.candidate), previous: previous, readySources: [],
                                    history: history, preferences: preferences, now: now)
}
var rescheduled = oldMath
rescheduled.date = now.addingTimeInterval(1800)
precondition(personalPlan([oldMath], history: [oldMath.candidate]).isEmpty, "An unchanged fired reminder must stay fired")
precondition(personalPlan([rescheduled, rescheduled], history: [oldMath.candidate]) == [rescheduled.candidate],
             "One future math reminder should survive a prior firing of the same record")
precondition(personalPlan([], history: [oldMath.candidate], previous: [rescheduled.candidate]).isEmpty,
             "Deleting a rescheduled math reminder must remove its pending candidate")
var ordinary = oldMath
ordinary.destination = "reminders"
var changedOrdinary = ordinary
changedOrdinary.date = rescheduled.date
precondition(personalPlan([changedOrdinary], history: [ordinary.candidate]).isEmpty,
             "Ordinary custom reminders keep their original ID-based deduplication")
print("Reminders: source switches, chronological cap, deduplication, school quiet hours, unshifted deadlines, distant personal reminders and safe routes passed")
