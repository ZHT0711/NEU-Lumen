import Foundation

// Models call order, account identity and explicit replies; production academic code is spliced in by the test script.
enum TTCall: Equatable {
    case query(AcademicQueryKey, account: String), exams(term: String, account: String)
    var key: AcademicQueryKey? { if case .query(let key, _) = self { return key }; return nil }
    var exam: String? { if case .exams(let term, _) = self { return term }; return nil }
    var account: String { switch self { case .query(_, let a), .exams(_, let a): return a } }
}
@MainActor final class TTClient {
    var pendingWeeks: [CheckedContinuation<[CourseOccurrence], Error>] = []
    func fetchWeek(anyDayInWeek: Date) async throws -> [CourseOccurrence] {
        try await withCheckedThrowingContinuation { pendingWeeks.append($0) }
    }
    private enum Reply { case query(AcademicQueryPayload), exams([AcademicExam]) }
    private(set) var calls: [TTCall] = []
    private var pending: [Int: CheckedContinuation<Reply, Error>] = [:]
    var suspend: (TTCall) -> Bool = { _ in false }
    var failOnce: Set<AcademicQueryKey> = []
    var payloads: [AcademicQueryKey: AcademicQueryPayload] = [:]
    var termsByAccount: [String: [AcademicTerm]] = [:]
    func fetchAcademicQuery(_ key: AcademicQueryKey, expectedAccount: String) async throws -> AcademicQueryPayload {
        let call = TTCall.query(key, account: expectedAccount), id = calls.count; calls.append(call)
        if failOnce.remove(key) != nil { throw URLError(.timedOut) }
        let reply: Reply
        if suspend(call) { reply = try await withCheckedThrowingContinuation { pending[id] = $0 } }
        else if key == .terms, let terms = termsByAccount[expectedAccount] { reply = .query(.terms(terms)) }
        else if let payload = payloads[key] { reply = .query(payload) }
        else { preconditionFailure("missing controlled response: \(call)") }
        guard case .query(let payload) = reply else { preconditionFailure("unexpected reply") }
        return payload
    }
    func fetchAcademicExams(termCode: String, expectedAccount: String) async throws -> [AcademicExam] {
        let call = TTCall.exams(term: termCode, account: expectedAccount), id = calls.count; calls.append(call)
        guard suspend(call) else { return [] }
        let reply = try await withCheckedThrowingContinuation { pending[id] = $0 }
        guard case .exams(let exams) = reply else { preconditionFailure("unexpected reply") }
        return exams
    }
    func waitForCalls(_ count: Int) async {
        for _ in 0..<10_000 {
            if calls.count >= count { return }
            await Task.yield()
        }
        preconditionFailure("waiting for \(count) calls timed out")
    }
    private func reply(_ index: Int, _ reply: Reply) {
        guard let continuation = pending.removeValue(forKey: index) else { preconditionFailure("call \(index) is not suspended") }
        continuation.resume(returning: reply)
    }
    func replyQuery(_ index: Int, _ payload: AcademicQueryPayload) { reply(index, .query(payload)) }
    func replyExams(_ index: Int) { reply(index, .exams([])) }
}
@MainActor final class SessionStore {
    enum Phase: Equatable { case loggedIn, loggedOut }
    struct User { let sid: String; let uid = "" }
    var phase: Phase = .loggedIn, user: User?, requestEpoch = UUID()
    let client: TTClient
    init(client: TTClient, account: String) { self.client = client; user = User(sid: account) }
    func switchAccount(to sid: String) { user = User(sid: sid); requestEpoch = UUID(); phase = .loggedIn }
    func ensureIdentity() async -> Bool { true }
    func waitForRecovery() async {}
    func silentRelogin(authenticationRequired: Bool = false) async -> Bool { false }
}
// Side effects outside the academic query contract.
struct AcademicExam: Codable, Equatable { let id: String }
struct ExamCalendarBatch { init(current: [AcademicExam], previous: [AcademicExam], now: Date) {} }
struct AcademicExamAlarmStore { static let shared = Self(); func reconcile(exams: [AcademicExam], term: String, owner: String) {} }
enum CampusReminderStore { static func key(_ account: String) -> String { account } }
enum LiveActivityDataPolicy {
    static func portalWeekStart(for day: Date) -> Date { Semester.weekStart(forDay: day) }
    static func accountMatches(current: String?, loaded: String?, authenticated: Bool) -> Bool {
        authenticated && current?.isEmpty == false && current == loaded
    }
}
struct TTHolidays {
    var enabled = true
    var days: [String: HolidayYear.Day] = [:]
    var overrides: [String: SchoolDayOverride] = [:]
    var replacementDates: [String: String] = [:]
}
final class TTExamCalendar { var automaticExams = false; func syncExams(_ batch: ExamCalendarBatch) {}; func examReadFailed() {} }
@MainActor final class PortalRepository {
    let session: SessionStore, semesterSettings: SemesterSettings
    private(set) var user: SessionStore.User?
    private var accountGeneration = UUID(), loadedForSID: String?, loadedForEpoch: UUID?
    private var academicCache: [AcademicQueryKey: AcademicQueryPayload] = [:], academicStates: [AcademicQueryKey: LoadState] = [:]
    private var academicDates: [AcademicQueryKey: Date] = [:], academicWarnings: [AcademicQueryKey: String] = [:]
    private var academicTasks: [AcademicQueryKey: Task<Void, Never>] = [:], academicRequests: [AcademicQueryKey: UUID] = [:]
    private var academicWaiters: [AcademicQueryKey: Set<UUID>] = [:]
    private(set) var academicExamCache: [String: [AcademicExam]] = [:]
    private var academicExamRevision = 0, academicExamStates: [String: LoadState] = [:], academicExamDates: [String: Date] = [:]
    private var academicExamErrors: [String: String] = [:], academicExamRequests: [String: UUID] = [:]
    private var academicExamTasks: [String: Task<Void, Never>] = [:]
    var savedTimetable = CampusScheduleCacheStore.Snapshot()
    var weekReaders: [Date: [UUID: Set<String>]] = [:]
    var weekTasks: [Date: Task<Void, Never>] = [:]
    var weekStates: [Date: LoadState] = [:]
    private var weekCache: [Date: [CourseOccurrence]] = [:], weekContentRevisions: [Date: Int] = [:]
    private var weekRequests: [Date: UUID] = [:], weekUpdatedAt: [Date: Date] = [:]
    private var scheduleCacheWarning: String?, savedTimetableRevision = 0
    var holidays = TTHolidays()
    private let systemCalendar = TTExamCalendar()
    init(session: SessionStore, semesterSettings: SemesterSettings = .shared) { self.session = session; self.semesterSettings = semesterSettings }
    // Academic/identity subset of production ensureLoadedForCurrentUser.
    func ensureLoadedForCurrentUser() async {
        if session.phase == .loggedIn { _ = await session.ensureIdentity() }
        let sid = currentAccountKey ?? "", epoch = session.requestEpoch
        guard loadedForSID != sid || loadedForEpoch != epoch else { return }
        accountGeneration = UUID()
        academicExamCache = [:]; academicExamStates = [:]; academicExamDates = [:]; academicExamErrors = [:]; academicExamRequests = [:]
        for task in academicExamTasks.values { task.cancel() }
        academicExamTasks.removeAll()
        academicExamRevision = 0; savedTimetable = .init()
        weekCache.removeAll(); weekUpdatedAt.removeAll(); weekStates.removeAll()
        for task in academicTasks.values { task.cancel() }
        academicTasks.removeAll(); academicRequests.removeAll(); academicWaiters.removeAll()
        academicCache.removeAll(); academicStates.removeAll(); academicDates.removeAll(); academicWarnings.removeAll()
        semesterSettings.activate(account: sid)
        loadedForSID = sid; loadedForEpoch = epoch
    }
    private func persistTimetable() {}
    func enqueueWidgetSnapshotPublication() {}
    // PRODUCTION_ACADEMIC_CODE
}
@MainActor final class TTEnvironment {
    let suiteName = "NEU-Lumen.TimetableTermsFixture." + UUID().uuidString
    let defaults: UserDefaults, settings: SemesterSettings, client: TTClient, session: SessionStore, repository: PortalRepository
    init(account: String = "tt-student-a") {
        defaults = UserDefaults(suiteName: suiteName)!; settings = SemesterSettings(defaults: defaults); client = TTClient()
        session = SessionStore(client: client, account: account); repository = PortalRepository(session: session, semesterSettings: settings)
    }
    func cleanUp() { defaults.removePersistentDomain(forName: suiteName) }
}
func ttMonday(of week: Int) -> String { PortalDate.isoDay(Semester.monday(of: week)) }
func ttTerm(code: String, week: Int, label: String, current: Bool = false) -> AcademicTerm {
    AcademicTerm(code: code, name: "\(Semester.calendar.component(.year, from: Semester.monday(of: week))) \(label)", current: current) }
func ttCalendar(_ term: AcademicTerm, first: Int, last: Int) -> AcademicCalendarDetails {
    AcademicCalendarDetails(termCode: term.code, startDate: PortalDate.isoDay(Semester.weekStart(of: first)),
                            endDate: PortalDate.isoDay(Semester.weekStart(of: last + 1)), holidays: []) }
@MainActor func ttResolve(_ client: TTClient, _ indices: ClosedRange<Int>, _ payloads: [AcademicQueryKey: AcademicQueryPayload]) {
    for index in indices {
        guard let key = client.calls[index].key, let payload = payloads[key] else { preconditionFailure("unexpected query call \(client.calls[index])") }
        client.replyQuery(index, payload)
    }
}
@MainActor func testRequestOrderLabelsAndPersonalCalibration() async {
    let env = TTEnvironment(); defer { env.cleanUp() }
    let a = "tt-student-a", client = env.client, repository = env.repository
    let today = Semester.displayWeekNumber(containing: Date()), target = today + 10 * 52
    let term = ttTerm(code: "TT-PRIORITY", week: target, label: "教务校历", current: true)
    let calendar = ttCalendar(term, first: target - 4, last: target + 4), monday = ttMonday(of: target)
    let reported = AcademicWeek(day: monday, value: "7"), wrongDay = AcademicWeek(day: ttMonday(of: target + 1), value: "9")
    client.payloads = [.terms: .terms([term]), .calendar(term.code): .calendar(calendar), .week(monday): .week(reported)]
    client.suspend = { _ in true }
    let first = Task { await repository.loadTimetableTerms(week: target, force: false) }
    await client.waitForCalls(1); precondition(client.calls == [.query(.terms, account: a)])
    client.replyQuery(0, .terms([term])); await client.waitForCalls(3)
    precondition(Set(client.calls[1...2].compactMap(\.key)) == [.calendar(term.code), .week(monday)], "学期提交后才并行读取校历与周次")
    precondition(!client.calls.contains { $0.exam != nil }, "考试必须在所需日历与周次之后")
    ttResolve(client, 1...2, client.payloads); await client.waitForCalls(4)
    precondition(client.calls[3] == .exams(term: term.code, account: a))
    client.replyExams(3); await first.value
    precondition(repository.timetableTimeline.period(at: target)?.number(at: target) == 5)
    let reportedLabel = repository.timetableWeekLabel(week: target)
    precondition(reportedLabel.title == "第 7 周" && reportedLabel.subtitle == term.name && !reportedLabel.exam)
    precondition(repository.timetableExamCodes(week: target) == [term.code] && repository.academicState(for: .calendar(term.code)) == .loaded)
    precondition(repository.academicExamsDate(term: term.code) != nil)
    client.suspend = { _ in false }; client.payloads[.week(monday)] = .week(wrongDay)
    let secondStart = client.calls.count; await repository.loadTimetableTerms(week: target, force: true)
    let second = Array(client.calls.dropFirst(secondStart))
    precondition(second.first == .query(.terms, account: a) && second.last == .exams(term: term.code, account: a))
    precondition(Set(second.dropFirst().dropLast().compactMap(\.key)) == [.calendar(term.code), .week(monday)])
    let schoolLabel = repository.timetableWeekLabel(week: target)
    precondition(schoolLabel.title == "校历第 5 周" && schoolLabel.subtitle == term.name && !schoolLabel.exam)
    let personal = SemesterConfiguration(name: "个人校准", firstWeekSunday: PortalDate.isoDay(Semester.weekStart(of: target - 1)), teachingWeeks: 1, examWeeks: 2)
    precondition(env.settings.save(personal)); client.payloads[.week(monday)] = .week(reported)
    let thirdStart = client.calls.count; await repository.loadTimetableTerms(week: target, force: true)
    let third = Array(client.calls.dropFirst(thirdStart))
    precondition(third.compactMap(\.key) == [.terms, .calendar(term.code)] && third.last == .exams(term: term.code, account: a))
    let personalLabel = repository.timetableWeekLabel(week: target)
    precondition(personalLabel.title == "第 2 周" && personalLabel.subtitle == "个人校准" && personalLabel.exam)
    precondition(repository.timetableTimeline.schoolTerms(at: target) == [term.code] && repository.timetableExamCodes(week: target) == [term.code])
    precondition(env.settings.isActive(for: a))
}
@MainActor func testMissingCalendarOnlyCurrentWeekFallback() async {
    let env = TTEnvironment(); defer { env.cleanUp() }
    let a = "tt-student-a", client = env.client, repository = env.repository
    let now = Date(), today = Semester.displayWeekNumber(containing: now)
    let older = ttTerm(code: "TT-MISSING-OLDER", week: today - 8 * 52, label: "缺失校历旧学期")
    let current = ttTerm(code: "TT-MISSING-CURRENT", week: today, label: "缺失校历当前学期", current: true)
    let other = ttTerm(code: "TT-MISSING-OTHER", week: today + 2 * 52, label: "缺失校历其他学期")
    func empty(_ term: AcademicTerm) -> AcademicQueryPayload { .calendar(AcademicCalendarDetails(termCode: term.code, startDate: nil, endDate: nil, holidays: [])) }
    let week = ttMonday(of: today), neighborWeek = ttMonday(of: today - 1)
    client.payloads = [.terms: .terms([older, current, other]), .calendar(older.code): empty(older), .calendar(current.code): empty(current),
                       .calendar(other.code): empty(other), .week(week): .week(AcademicWeek(day: week, value: nil)),
                       .week(neighborWeek): .week(AcademicWeek(day: neighborWeek, value: nil))]
    await repository.loadTimetableTerms(week: today, force: false)
    precondition(client.calls.first == .query(.terms, account: a) && client.calls.last == .exams(term: current.code, account: a), "缺校历仅当前周回退当前学期考试")
    precondition(client.calls.lastIndex { $0.key != nil }! < client.calls.count - 1)
    precondition(repository.timetableTimeline.schoolTerms(at: today).isEmpty && repository.timetableExamCodes(week: today, now: now) == [current.code])
    for week in [today - 1, today + 1, today + 10 * 52] { precondition(repository.timetableExamCodes(week: week, now: now).isEmpty) }
    precondition(repository.academicExamsDate(term: older.code) == nil && repository.academicExamsDate(term: other.code) == nil)
    let neighborStart = client.calls.count; await repository.loadTimetableTerms(week: today - 1, force: false)
    precondition(!client.calls.dropFirst(neighborStart).contains { $0.exam != nil })
    precondition(repository.academicExamsDate(term: older.code) == nil && repository.academicExamsDate(term: other.code) == nil)
}
@MainActor func testHistoricalWeekDoesNotUseCurrentExam() async {
    let env = TTEnvironment(); defer { env.cleanUp() }
    let a = "tt-student-a", client = env.client, repository = env.repository
    let today = Semester.displayWeekNumber(containing: Date()), historyWeek = today - 8 * 52, currentWeek = today + 10 * 52
    let current = ttTerm(code: "TT-HISTORY-CURRENT", week: currentWeek, label: "当前学期", current: true)
    let historical = ttTerm(code: "TT-HISTORY-PAST", week: historyWeek, label: "历史学期")
    let historyCalendar = ttCalendar(historical, first: historyWeek - 2, last: historyWeek + 2)
    let currentCalendar = ttCalendar(current, first: currentWeek - 2, last: currentWeek + 2), historyMonday = ttMonday(of: historyWeek)
    client.payloads = [.terms: .terms([current, historical]), .calendar(current.code): .calendar(currentCalendar),
                       .calendar(historical.code): .calendar(historyCalendar), .week(historyMonday): .week(AcademicWeek(day: historyMonday, value: nil))]
    let start = client.calls.count; await repository.loadTimetableTerms(week: historyWeek, force: false)
    let calls = Array(client.calls.dropFirst(start))
    precondition(calls.first == .query(.terms, account: a) && calls.last == .exams(term: historical.code, account: a), "历史周只读取所属历史学期考试")
    precondition(calls.firstIndex(of: .query(.calendar(historical.code), account: a))! < calls.count - 1)
    precondition(!calls.contains { $0.exam == current.code })
    precondition(repository.timetableExamCodes(week: historyWeek) == [historical.code])
    precondition(repository.academicExamsDate(term: historical.code) != nil && repository.academicExamsDate(term: current.code) == nil)
    let uncovered = historyWeek + 30, uncoveredStart = client.calls.count, uncoveredMonday = ttMonday(of: uncovered)
    client.payloads[.week(uncoveredMonday)] = .week(AcademicWeek(day: uncoveredMonday, value: nil))
    await repository.loadTimetableTerms(week: uncovered, force: false)
    precondition(!client.calls.dropFirst(uncoveredStart).contains { $0.exam != nil } && repository.timetableExamCodes(week: uncovered).isEmpty)
    precondition(repository.academicExamsDate(term: current.code) == nil && repository.academicExamsDate(term: historical.code) != nil)
}
@MainActor func testOverlappingSemesters() async {
    let env = TTEnvironment(); defer { env.cleanUp() }
    let a = "tt-student-a", client = env.client, repository = env.repository
    let today = Semester.displayWeekNumber(containing: Date()), target = today + 10 * 52 + 12
    let first = ttTerm(code: "TT-OVERLAP-A", week: target, label: "并读学期 A", current: true)
    let second = ttTerm(code: "TT-OVERLAP-B", week: target, label: "并读学期 B")
    let firstCalendar = ttCalendar(first, first: target - 3, last: target + 3), secondCalendar = ttCalendar(second, first: target - 1, last: target + 5)
    let monday = ttMonday(of: target), reported = AcademicWeek(day: monday, value: "8")
    client.payloads = [.terms: .terms([first, second]), .calendar(first.code): .calendar(firstCalendar),
                       .calendar(second.code): .calendar(secondCalendar), .week(monday): .week(reported)]
    let start = client.calls.count; await repository.loadTimetableTerms(week: target, force: false)
    let calls = Array(client.calls.dropFirst(start))
    precondition(calls.first == .query(.terms, account: a))
    precondition(calls.suffix(2) == [.exams(term: first.code, account: a), .exams(term: second.code, account: a)])
    precondition(calls.lastIndex { $0.key != nil }! < calls.count - 2)
    precondition(repository.timetableTimeline.schoolTerms(at: target) == [first.code, second.code] && repository.timetableExamCodes(week: target) == [first.code, second.code])
    let label = repository.timetableWeekLabel(week: target); precondition(label.title == "第 8 周" && !label.exam)
    precondition(repository.academicExamsDate(term: first.code) != nil && repository.academicExamsDate(term: second.code) != nil)
}
@MainActor func testPartialCalendarRetry() async {
    let env = TTEnvironment(); defer { env.cleanUp() }
    let client = env.client, repo = env.repository
    let target = Semester.displayWeekNumber(containing: Date()) - 5 * 52
    let regular = ttTerm(code: "regular", week: target, label: "校历")
    let short = ttTerm(code: "short", week: target, label: "短学期")
    let monday = ttMonday(of: target)
    client.payloads = [
        .terms: .terms([regular, short]),
        .calendar(regular.code): .calendar(ttCalendar(regular, first: target - 17, last: target + 3)),
        .calendar(short.code): .calendar(ttCalendar(short, first: target, last: target + 1)),
        .week(monday): .week(AcademicWeek(day: monday, value: nil))
    ]
    client.failOnce = [.calendar(short.code)]
    await repo.loadTimetableTerms(week: target, force: false)
    precondition(repo.timetableExamCodes(week: target) == [regular.code])
    precondition(client.calls.compactMap(\.exam) == [regular.code])
    precondition(repo.timetableExamStatus(week: target)?.contains("校历") == true)
    let boundary = client.calls.count
    await repo.loadTimetableTerms(week: target, force: true)
    let retry = Array(client.calls.dropFirst(boundary))
    precondition(retry.first?.key == .terms)
    precondition(retry.compactMap(\.key).filter { $0 == .calendar(short.code) }.count == 1)
    precondition(retry.compactMap(\.exam) == [regular.code, short.code])
    precondition(retry.lastIndex { $0.key != nil }! < retry.firstIndex { $0.exam != nil }!)
    precondition(repo.timetableExamStatus(week: target) == nil)
    precondition(repo.timetableExamCodes(week: target) == [regular.code, short.code])
    let count = client.calls.count
    await repo.loadTimetableTerms(week: target, force: false)
    precondition(client.calls.count == count, "完整而新鲜的校历不应重复请求")
}

@MainActor func testStaleTermCallbackAfterNewerCommit() async {
    let env = TTEnvironment(); defer { env.cleanUp() }
    let a = "tt-student-a", client = env.client, repository = env.repository
    let today = Semester.displayWeekNumber(containing: Date()), target = today + 10 * 52
    let stale = ttTerm(code: "TT-STALE-OLD", week: target, label: "旧响应"), fresh = ttTerm(code: "TT-STALE-NEW", week: target, label: "新响应", current: true)
    let calendar = ttCalendar(fresh, first: target - 2, last: target + 2), monday = ttMonday(of: target)
    client.payloads = [.calendar(fresh.code): .calendar(calendar), .week(monday): .week(AcademicWeek(day: monday, value: "6"))]
    client.suspend = { _ in true }
    let older = Task { await repository.loadTimetableTerms(week: target, force: false) }
    await client.waitForCalls(1)
    let newer = Task { await repository.loadTimetableTerms(week: target, force: true) }
    await client.waitForCalls(2)
    precondition(client.calls.prefix(2) == [.query(.terms, account: a), .query(.terms, account: a)])
    client.replyQuery(1, .terms([fresh])); await client.waitForCalls(4)
    precondition(Set(client.calls[2...3].compactMap(\.key)) == [.calendar(fresh.code), .week(monday)])
    ttResolve(client, 2...3, client.payloads); await client.waitForCalls(5)
    precondition(client.calls[4] == .exams(term: fresh.code, account: a))
    client.replyExams(4); await newer.value
    precondition(repository.academicTerms == [fresh] && repository.timetableExamCodes(week: target) == [fresh.code] && repository.academicExamsDate(term: fresh.code) != nil)
    let completedCalls = client.calls
    client.replyQuery(0, .terms([stale])); await older.value
    precondition(client.calls == completedCalls, "旧响应迟到后不得触发替代学期请求")
    precondition(repository.academicTerms == [fresh] && repository.timetableExamCodes(week: target) == [fresh.code] && repository.academicExamsDate(term: stale.code) == nil)
    precondition(!client.calls.contains { $0.key == .calendar(stale.code) || $0.exam == stale.code })
    precondition(repository.academicState(for: .terms) == .loaded && repository.academicState(for: .calendar(fresh.code)) == .loaded)
}
@MainActor func testCancellationWhileLoadingTermsOrCalendars() async {
    let env = TTEnvironment(); defer { env.cleanUp() }
    let client = env.client, repository = env.repository
    let today = Semester.displayWeekNumber(containing: Date()), target = today + 10 * 52
    let term = ttTerm(code: "TT-CANCEL", week: target, label: "取消失例", current: true)
    let calendar = ttCalendar(term, first: target - 2, last: target + 2), monday = ttMonday(of: target)
    client.payloads = [.terms: .terms([term]), .calendar(term.code): .calendar(calendar), .week(monday): .week(AcademicWeek(day: monday, value: "3"))]
    client.suspend = { _ in true }
    let termsTask = Task { await repository.loadTimetableTerms(week: target, force: false) }
    await client.waitForCalls(1); termsTask.cancel()
    for _ in 0..<3 { await Task.yield() }
    client.replyQuery(0, .terms([term])); await termsTask.value
    precondition(client.calls.count == 1, "取消后不得启动校历、周次或考试")
    precondition(repository.academicTerms.isEmpty && repository.academicState(for: .terms) == .idle && repository.academicExamsDate(term: term.code) == nil)
    let calendarsTask = Task { await repository.loadTimetableTerms(week: target, force: true) }
    await client.waitForCalls(2); client.replyQuery(1, .terms([term])); await client.waitForCalls(4)
    precondition(Set(client.calls[2...3].compactMap(\.key)) == [.calendar(term.code), .week(monday)])
    calendarsTask.cancel()
    for _ in 0..<3 { await Task.yield() }
    ttResolve(client, 2...3, client.payloads); await calendarsTask.value
    precondition(client.calls.count == 4, "取消后不得启动考试读取")
    precondition(repository.academicExamsDate(term: term.code) == nil)
    precondition(repository.academicPayload(for: .calendar(term.code)) == nil && repository.academicPayload(for: .week(monday)) == nil)
    precondition(repository.academicState(for: .calendar(term.code)) != .loading && repository.academicState(for: .week(monday)) != .loading)
}
@MainActor func testAccountSwitchRejectsLateResponses() async {
    let env = TTEnvironment(); defer { env.cleanUp() }
    let a = "tt-student-a", b = "tt-student-b", client = env.client, repository = env.repository
    let today = Semester.displayWeekNumber(containing: Date()), target = today + 10 * 52
    let termA = ttTerm(code: "TT-SWITCH-A", week: target, label: "A 学期", current: true)
    let termB = ttTerm(code: "TT-SWITCH-B", week: target, label: "B 学期", current: true), monday = ttMonday(of: target)
    client.termsByAccount = [a: [termA], b: [termB]]
    client.payloads = [.calendar(termA.code): .calendar(ttCalendar(termA, first: target - 2, last: target + 2)),
                       .calendar(termB.code): .calendar(ttCalendar(termB, first: target - 2, last: target + 2)),
                       .week(monday): .week(AcademicWeek(day: monday, value: "4"))]
    client.suspend = { _ in true }
    let older = Task { await repository.loadTimetableTerms(week: target, force: false) }
    await client.waitForCalls(1); precondition(client.calls[0] == .query(.terms, account: a))
    env.session.switchAccount(to: b)
    let newer = Task { await repository.loadTimetableTerms(week: target, force: false) }
    await client.waitForCalls(2); precondition(client.calls[1] == .query(.terms, account: b))
    client.replyQuery(1, .terms([termB])); await client.waitForCalls(4)
    precondition(Set(client.calls[2...3].compactMap(\.key)) == [.calendar(termB.code), .week(monday)] && client.calls[2...3].allSatisfy { $0.account == b })
    ttResolve(client, 2...3, client.payloads); await client.waitForCalls(5)
    precondition(client.calls[4] == .exams(term: termB.code, account: b))
    client.replyExams(4); await newer.value
    precondition(repository.academicTerms == [termB] && repository.timetableExamCodes(week: target) == [termB.code])
    precondition(repository.academicExamsDate(term: termB.code) != nil && repository.academicExamsDate(term: termA.code) == nil)
    let completedCalls = client.calls
    client.replyQuery(0, .terms([termA])); await older.value
    precondition(client.calls == completedCalls, "旧账号迟到响应不得启动请求")
    precondition(client.calls.filter { $0.account == a } == [.query(.terms, account: a)])
    precondition(repository.academicTerms == [termB] && repository.timetableExamCodes(week: target) == [termB.code])
    precondition(repository.academicExamsDate(term: termA.code) == nil && repository.academicState(for: .terms) == .loaded)
}
@MainActor func testOfflineNavigationAndSharedWeekCancellation() async throws {
    let env = TTEnvironment()
    defer { env.cleanUp() }
    let repo = env.repository, client = env.client
    await repo.ensureLoadedForCurrentUser()
    typealias Snapshot = CampusScheduleCacheStore.Snapshot
    let legacy = try JSONDecoder().decode(Snapshot.self, from: Data(#"{"weeks":{},"exams":{}}"#.utf8))
    precondition(legacy.calendars == nil)
    let term = ttTerm(code: "old-term", week: -180, label: "测试学期")
    client.payloads[.terms] = .terms([term])
    client.payloads[.calendar(term.code)] = .calendar(ttCalendar(term, first: -180, last: -163))
    await repo.loadAcademicQuery(.terms)
    await repo.loadAcademicQuery(.calendar(term.code))
    let snapshot = try JSONEncoder().encode(repo.savedTimetable)
    let offline = TTEnvironment()
    defer { offline.cleanUp() }
    await offline.repository.ensureLoadedForCurrentUser()
    offline.repository.savedTimetable = try JSONDecoder().decode(Snapshot.self, from: snapshot)
    precondition(offline.repository.timetableTimeline.period(at: -180)?.name == term.name)
    precondition(offline.repository.timetableExamCodes(week: -180).isEmpty)
    offline.client.payloads[.terms] = .terms([])
    await offline.repository.loadAcademicQuery(.terms)
    precondition(offline.repository.timetableTimeline.period(at: -180) == nil)

    let sunday = Semester.weekStart(of: -180)
    let batch = Task { await repo.loadWeek(containing: sunday, keeping: [PortalDate.isoDay(sunday)]) }
    let page = Task { await repo.loadWeek(containing: sunday) }
    while repo.weekReaders[sunday]?.count != 2 || client.pendingWeeks.isEmpty { await Task.yield() }
    batch.cancel()
    while repo.weekReaders[sunday]?.count == 2 { await Task.yield() }
    precondition(repo.weekTasks[sunday]?.isCancelled == false && client.pendingWeeks.count == 1)
    client.pendingWeeks.removeFirst().resume(returning: [])
    await batch.value
    await page.value
    precondition(repo.weekStates[sunday] == .loaded && repo.weekReaders[sunday] == nil)
    precondition(repo.savedTimetable.weeks[PortalDate.isoDay(sunday)] != nil)

    let other = Semester.weekStart(of: -179)
    let sole = Task { await repo.loadWeek(containing: other) }
    while client.pendingWeeks.isEmpty { await Task.yield() }
    sole.cancel()
    while repo.weekTasks[other]?.isCancelled == false { await Task.yield() }
    client.pendingWeeks.removeFirst().resume(returning: [])
    await sole.value
    precondition(repo.weekStates[other] == .idle && repo.weekReaders[other] == nil)
    precondition(repo.savedTimetable.weeks[PortalDate.isoDay(other)] == nil)
}

@MainActor func testSearchUsesReadWeeksAndCurrentAccount() async {
    let env = TTEnvironment()
    defer { env.cleanUp() }
    let repo = env.repository, client = env.client
    let monday = Semester.monday(of: 1), sunday = Semester.weekStart(of: 2)
    let owner: RepositoryRequestContext
    precondition(repo.timetableSearchInput == nil)
    await repo.ensureLoadedForCurrentUser()
    owner = repo.academicRequestContext!
    func read(_ date: Date, _ name: String) async {
        let load = Task { await repo.loadWeek(containing: date) }
        while client.pendingWeeks.isEmpty { await Task.yield() }
        let slot = CourseSlot(weekday: PlannerEvent.mondayBasedWeekday(date), startMinutes: 510,
                              endMinutes: 555, name: name, room: "A101")
        client.pendingWeeks.removeFirst().resume(returning: [.init(date: date, slot: slot)])
        await load.value
    }
    await read(monday, "高等数学")
    repo.holidays.replacementDates = [PortalDate.isoDay(sunday): PortalDate.isoDay(monday)]
    repo.holidays.overrides = [PortalDate.isoDay(monday): .rest]
    let partial = repo.timetableSearchInput!
    precondition(partial.weekCount == 1 && partial.search(today: monday).matches("").isEmpty,
                 "未读的目标周不能被调课参照日伪造为已读")
    await read(sunday, "被替换的英语课")
    let input = repo.timetableSearchInput!
    let matches = input.search(today: monday).matches("")
    precondition(input.weekCount == 2 && matches.count == 1 && matches[0].occurrence.date == sunday)
    precondition(matches[0].occurrence.slot.name == "高等数学" && matches[0].term == SemesterConfiguration.bundled.name)
    precondition(client.calls.isEmpty && client.pendingWeeks.isEmpty, "搜索不能额外请求教务")
    env.session.switchAccount(to: "other")
    precondition(repo.timetableSearchInput == nil && repo.academicRequestContext != owner)
    await repo.ensureLoadedForCurrentUser()
    precondition(repo.timetableSearchInput?.weekCount == 0)
}

@main @MainActor struct TimetableTermsIntegrationTests {
    static func main() async {
        await testRequestOrderLabelsAndPersonalCalibration(); await testMissingCalendarOnlyCurrentWeekFallback()
        await testHistoricalWeekDoesNotUseCurrentExam(); await testOverlappingSemesters()
        await testPartialCalendarRetry()
        await testStaleTermCallbackAfterNewerCommit(); await testCancellationWhileLoadingTermsOrCalendars()
        await testAccountSwitchRejectsLateResponses()
        try! await testOfflineNavigationAndSharedWeekCancellation()
        await testSearchUsesReadWeeksAndCurrentAccount()
        print("PASS: timetable terms integration, offline snapshot migration and shared week cancellation")
    }
}
