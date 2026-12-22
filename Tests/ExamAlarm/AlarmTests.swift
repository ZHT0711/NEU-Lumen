import Foundation

// Only system services and UIKit presentation are substituted by the Python runner.
final class MemoryDefaults {
    static let standard = MemoryDefaults()
    var data = [String: Data]()
    func data(forKey key: String) -> Data? { data[key] }
    func set(_ value: Data, forKey key: String) { data[key] = value }
}

@MainActor final class AlarmManager {
    enum Permission { case authorized, denied, notDetermined }
    struct Item { let id: UUID }
    static let shared = AlarmManager()
    var authorizationState = Permission.authorized
    var active = Set<UUID>()
    var cancelled = [UUID]()
    var submitted = [UUID]()
    var failCancel = false
    var duringAuthorization: (() -> Void)?
    var duringSchedule: (() -> Void)?
    var alarmUpdates: AsyncStream<Int> { AsyncStream { $0.finish() } }
    var alarms: [Item] { get throws { active.map { Item(id: $0) } } }
    func requestAuthorization() async throws -> Permission {
        duringAuthorization?()
        authorizationState = .authorized
        return authorizationState
    }
    func schedule(id: UUID, configuration: Date) async throws -> UUID {
        submitted.append(id)
        duringSchedule?()
        active.insert(id)
        return id
    }
    func cancel(id: UUID) throws {
        cancelled.append(id)
        if failCancel { throw URLError(.timedOut) }
        active.remove(id)
    }
}

@MainActor final class SessionStore {
    enum Phase { case loggedIn }
    struct User { let sid = "A", uid = "A" }
    let phase = Phase.loggedIn
    var user: User? = User()
}
enum CampusReminderStore { static func key(_ value: String) -> String { value } }
@MainActor final class AppEnvironment { let session = SessionStore() }
struct CampusListRow {
    let name: String
    let detail: String?
    static func text(_ name: String, detail: String? = nil, icon: String? = nil) -> Self {
        .init(name: name, detail: detail)
    }
}
struct CampusListSection {
    var title = ""
    let rows: [CampusListRow]
}
class UIViewController {}
struct ScheduledLiveActivitySelection {
    static func exam(_ exam: AcademicExam, term: String) -> Self? { nil }
    func listRow(environment: AppEnvironment, presenter: UIViewController) -> CampusListRow? { nil }
}
@MainActor enum AcademicExamAlarmController {
    // Alarm row
}
@MainActor final class ExamList: UIViewController {
    struct Search { var text: String? }
    let environment = AppEnvironment()
    let term: AcademicTerm? = .init(code: "T", name: "合成学期", current: true)
    var search = Search()
    var exams: [AcademicExam] = []
    var repo: ExamList { self }
    func academicExams(term: String) -> [AcademicExam] { exams }
    // Exam list methods
    func alarmRows(_ records: [AcademicExam], matching query: String = "") -> [CampusListRow] {
        exams = records
        search.text = query
        return makeSections().flatMap(\.rows).filter { $0.name == "考试闹钟" }
    }
}

@main @MainActor enum AlarmTests {
    static func main() async throws {
        var failures = [String]()
        func expect(_ result: Bool, _ label: String) { if !result { failures.append(label) } }
        let day = AcademicQueryPolicy.schoolDay(Date().addingTimeInterval(3 * 86400))
        let rows = [
            ["taskId": "same", "courseDesc": "合成考试", "examDate": day, "startTime": "09:00", "examPlace": "东区"],
            ["taskId": "same", "courseDesc": "合成考试", "examDate": day, "startTime": "14:00", "examPlace": "西区"],
            ["taskId": "same", "courseDesc": "合成考试", "examDate": day, "examPlace": "待定"],
            ["taskId": "other", "courseDesc": "合成考试", "examDate": day, "startTime": "09:00", "examPlace": "南区"],
        ]
        let exams = try AcademicServiceParser.exams(["code": 0, "datas": rows], term: "T")
        let a = exams[0]
        let b = exams[1]
        let unknown = exams[2]
        let other = exams[3]
        let target = AcademicExamAlarmTarget(owner: "A", term: "T", examID: a.id)
        let manager = AlarmManager.shared
        let store = AcademicExamAlarmStore.shared
        let page = ExamList()
        store.activate(owner: "A")
        func refresh(_ records: [AcademicExam]) { store.reconcile(exams: records, term: "T", owner: "A") }
        func create() async throws {
            try await store.schedule(target: target, examStart: a.start!, leadMinutes: 15) { true }
        }
        refresh([a])
        try await create()
        let original = store.alarm(for: target)!
        expect(page.alarmRows([a, b, unknown], matching: "东区").first?.detail != nil, "missing original alarm")
        expect(page.alarmRows([a, b, unknown], matching: "西区").isEmpty, "other sitting exposes alarm")
        expect(page.alarmRows([a, b, unknown], matching: "待定").isEmpty, "unpublished sitting exposes alarm")
        expect(page.alarmRows([a, other], matching: "南区").first?.detail == nil, "same title inherited alarm")
        store.reconcile(exams: [], term: "T", owner: "B")
        store.reconcile(exams: [], term: "another", owner: "A")
        for group in [[a, b], [b, a], [unknown, a], [a, unknown], [a, a]] { refresh(group) }
        expect(manager.cancelled.isEmpty && store.alarm(for: target) == original, "reordering cancelled a present sitting")
        expect(!store.changedExams.contains(target), "reordering advertised a change")
        let restored = AcademicExamAlarmStore(defaults: .standard)
        expect(restored.alarm(for: target) == original, "reopening lost original alarm")
        refresh([b, other])
        expect(manager.cancelled == [original.id] && store.changedExams.contains(target), "reschedule must cancel once")
        expect(store.alarm(for: target) == nil, "reschedule silently created an alarm")
        expect(page.alarmRows([a, b], matching: "东区").isEmpty, "search enables ambiguous creation")
        expect(page.alarmRows([a, a]).count > 0, "identical timestamps incorrectly blocked")
        expect(page.alarmRows([a, b, other], matching: "南区").count == 1, "same name blocked an independent ID")
        refresh([a, b])
        let count = manager.submitted.count
        do {
            try await create()
            failures.append("new alarm accepted for conflicting starts")
        } catch AcademicExamAlarmStore.AlarmIssue.examChanged {}
        expect(manager.submitted.count == count, "conflict reached system scheduling")
        try store.cancel(target)
        refresh([a])
        manager.authorizationState = .notDetermined
        manager.duringAuthorization = { refresh([b, a]) }
        do {
            try await create()
            failures.append("authorization outlived ambiguity")
        } catch AcademicExamAlarmStore.AlarmIssue.examChanged {}
        expect(manager.submitted.count == count, "stale authorization submitted an alarm")
        manager.duringAuthorization = nil
        try store.cancel(target)
        // A conflict may arrive even after AlarmKit accepted a request. Only that request is retired.
        refresh([a])
        manager.duringSchedule = { refresh([a, b]) }
        do {
            try await create()
            failures.append("late conflict left a new alarm")
        } catch AcademicExamAlarmStore.AlarmIssue.examChanged {}
        expect(manager.active.isEmpty && manager.cancelled.last == manager.submitted.last, "late add was not retired")
        manager.duringSchedule = nil
        refresh([unknown, a])
        do {
            try await create()
            failures.append("incomplete duplicate enabled creation")
        } catch AcademicExamAlarmStore.AlarmIssue.examChanged {}
        expect(page.alarmRows([a, unknown], matching: "东区").isEmpty, "missing time hidden by search")
        refresh([a, a])
        store.reconcile(exams: [a, b], term: "another", owner: "A")
        store.reconcile(exams: [a, b], term: "T", owner: "B")
        try await create()
        let current = store.alarm(for: target)!
        expect(manager.active == [current.id] && !store.changedExams.contains(target), "unrelated conflict blocked recovery")
        do {
            try await create()
            failures.append("second alarm accepted")
        } catch AcademicExamAlarmStore.AlarmIssue.alreadyScheduled {}
        refresh([a, b])
        try store.cancel(target)
        expect(manager.active.isEmpty, "matching existing alarm cannot be cancelled")
        do {
            try await create()
            failures.append("cancel reopened ambiguous creation")
        } catch AcademicExamAlarmStore.AlarmIssue.examChanged {}
        refresh([a])
        try await create()
        let retiring = store.alarm(for: target)!
        manager.failCancel = true
        refresh([other])
        expect(store.alarm(for: target)?.needsCancellation == true, "failed cancellation lost retry state")
        expect(manager.active == [retiring.id] && manager.cancelled.last == retiring.id, "wrong alarm retired")
        manager.failCancel = false
        store.refreshSystemState()
        expect(manager.active.isEmpty && store.alarm(for: target) == nil, "failed cancellation did not retry")
        // Matching is by absolute start, even for two clocks in the same displayed minute.
        let seconds = try AcademicServiceParser.exams(
            ["code": 0, "datas": [rows[0].merging(["startTime": "09:00:30"]) { _, new in new }]], term: "T")[0]
        refresh([a])
        try await create()
        let startID = store.alarm(for: target)!.id
        refresh([seconds, a])
        expect(store.alarm(for: target)?.id == startID, "same-minute reordering cancelled original")
        refresh([seconds])
        expect(manager.cancelled.last == startID && manager.active.isEmpty, "seconds-only reschedule was ignored")
        for missing in [[unknown], []] {
            refresh([a])
            try await create()
            let previous = store.alarm(for: target)!.id
            refresh(missing)
            expect(manager.active.isEmpty && manager.cancelled.last == previous, "withdrawn start stayed active")
        }
        refresh([a])
        manager.duringSchedule = { store.activate(owner: "B") }
        do {
            try await create()
            failures.append("new alarm survived account switch")
        } catch AcademicExamAlarmStore.AlarmIssue.examChanged {}
        expect(manager.active.isEmpty && store.alarm(for: target) == nil, "system retained a previous account alarm")
        manager.duringSchedule = nil
        if !failures.isEmpty {
            print("FAIL:", failures)
            exit(1)
        }
        print(
            "Exam alarms: exact sitting, reordering, search, restoration, late changes, cancellation and account switch passed"
        )
    }
}
