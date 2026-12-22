import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Only synthetic sessions. No Apple frameworks, Keychain, web views or network calls.
// The system may expire a task off the main actor. Keep synchronous event order.
private final class EventLog: Sequence, @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []
    func append(_ event: String) { lock.withLock { entries.append(event) } }
    func removeAll() { lock.withLock { entries.removeAll() } }
    func makeIterator() -> IndexingIterator<[String]> { lock.withLock { entries.makeIterator() } }
}
private let events = EventLog()
@MainActor private var failures: [String] = []
@MainActor private func check(_ valid: Bool, _ message: String) {
    if !valid { failures.append(message + " | " + events.joined(separator: " → ")) }
}

// Model an outstanding system callback that doesn't resume just because its caller is cancelled.
@MainActor final class Callback {
    var skip = 0
    private(set) var waiting: CheckedContinuation<Void, Never>?
    func suspend() async {
        if skip > 0 { skip -= 1; return }
        guard waiting == nil else { return }
        await withCheckedContinuation { waiting = $0 }
    }
    func resume() { waiting?.resume(); waiting = nil }
}

@MainActor protocol UIApplicationDelegate {}
@MainActor final class UIApplication {
    typealias LaunchOptionsKey = String
    enum State { case active, background }
    static let shared = UIApplication()
    let applicationState = State.background
}
class BGTaskRequest {
    let identifier: String
    var earliestBeginDate: Date?
    init(identifier: String) { self.identifier = identifier }
}
final class BGAppRefreshTaskRequest: BGTaskRequest {}
class BGTask {
    var expirationHandler: (@Sendable () -> Void)?
    func setTaskCompleted(success: Bool) { events.append("finish-\(success)") }
}
final class BGAppRefreshTask: BGTask {}
@MainActor final class BGTaskScheduler {
    static let shared = BGTaskScheduler()
    var deliver: (@Sendable (BGTask) -> Void)?
    var requests = [BGTaskRequest]()
    func register(forTaskWithIdentifier: String, using: DispatchQueue?, handler: @escaping @Sendable (BGTask) -> Void) -> Bool {
        deliver = handler
        return true
    }
    func pendingTaskRequests() async -> [BGTaskRequest] { requests }
    func cancel(taskRequestWithIdentifier: String) { events.append("unschedule"); requests = [] }
    func submit(_ request: BGTaskRequest) throws { events.append("submit"); requests = [request] }
}
struct NEULumenActivityAttributes {}
struct Activity<T> {
    var content: (staleDate: Date?, other: Bool) { (nil, false) }
}
struct ActivityAuthorizationInfo { let areActivitiesEnabled = false }
struct DynamicIslandStore {
    enum Kind { case assignments }
    let enabled = false, backgroundRefresh = false, kind = Kind.assignments
}
struct DynamicIslandActivityManager {
    struct Request {
        var state: Request? { nil }
        func isExpired(at: Date) -> Bool { false }
    }
    func refreshableActivity(for: String) -> Activity<NEULumenActivityAttributes>? { nil }
    func synchronizeInBackground(_ request: Request) async {}
}
struct NativeMailStore { func readInBackground(session: SessionStore, apps: [String]) async -> Bool { false } }
struct PortalUser {
    let sid: String
    var uid: String { sid }
    func isSameAccount(as other: PortalUser) -> Bool { sid == other.sid }
}
@MainActor struct KeychainWebSessionStore {
    let account: String
    static var owner = PortalUser(sid: "A")
    static var sources: [LearningPlatform] = [.cg]
    var user: PortalUser { Self.owner }
    func load() -> Self? { self }
    func restoredCookies() -> [HTTPCookie] {
        Self.sources.map { platform in
            HTTPCookie(properties: [.name: platform == .chaoxing ? "UID" : "fixture", .value: "test",
                                    .domain: platform.entryURL.host!, .path: "/"])!
        }
    }
}
struct AssignmentCacheStore {
    let account: String
    var cg: CGAssignmentReport? { nil }
    var reports: [LearningPlatform: LearningAssignmentReport] { [:] }
    func load() -> Self? { nil }
}
@MainActor final class SessionStore {
    enum Phase { case booting, loggedIn, loggedOut }
    var phase = Phase.loggedIn, requestEpoch = UUID(), user: PortalUser? = .init(sid: "A")
    var networkAvailable = true
    var networkRevision = 0
    var startupValidationTask: Task<Void, Never>?
    var recoveryTask: Task<Bool, Never>?
    // Session recovery wait
    var client: SessionStore { self }
    var sessionGeneration: UUID { requestEpoch }
    let browserUserAgent = "fixture"
    func browserCookies() -> [HTTPCookie] { [] }
    func retainMissingCookies(_ cookies: [HTTPCookie]) {}
    func restoreSession(validatePortal: Bool) async { events.append("restore"); phase = .loggedIn }
    func restoreLearningSession() {}
    func persistWebSession() {}
    func moocCookies(includeBrowser: Bool) async throws -> [HTTPCookie] { [] }
    func acceptMOOCCookies(_ cookies: [HTTPCookie], replacing: [HTTPCookie]) throws {}
}
@MainActor final class CampusReminderStore {
    var preferences = CampusReminderPreferences(), authorized = false, syncing = false
    var accountKey = "", lastBackgroundAttempt: Date?, lastMailRefreshAt: Date?, message: String?
    var activation, publication: Callback?
    static func key(_ account: String) -> String { account }
    func activate(account: String) async {
        if accountKey != account { accountKey = account; syncing = false; lastBackgroundAttempt = nil; message = nil }
        await activation?.suspend()
    }
    func setSyncing(_ value: Bool) { syncing = value }
    func recordBackground(started: Bool, success: Bool = false, message: String? = nil, manual: Bool = false, foreground: Bool = false) {
        if started { lastBackgroundAttempt = Date(); events.append("start-" + accountKey) }
        self.message = message
        if success { events.append("success-" + accountKey) }
    }
    func apply(_ snapshot: CampusReminderSnapshot) async {
        await publication?.suspend()
        if !Task.isCancelled { events.append("publish-" + accountKey) }
    }
}
@MainActor final class LearningWebReader {
    static func hasMOOCSessionCookie(in cookies: [HTTPCookie]) -> Bool { cookies.contains(where: LearningPlatform.mooc.ownsCookie) }
    let moocCookies = [HTTPCookie]()
    func readMOOC(cookies: [HTTPCookie], userAgent: String?, previous: LearningAssignmentReport?) async throws -> LearningAssignmentReport {
        events.append("read-mooc")
        return .init(courses: [], assignments: [], warnings: [], refreshedCourseKeys: [])
    }
}
@MainActor final class PortalBrowser {
    var learningScopeIsCurrent: (() -> Bool)?
    var webRead: Callback?
    static var paused: CheckedContinuation<Void, Never>?
    static var pauseNext = false
    static var cg = CGAssignmentReport(assignments: [], warnings: [])
    static var chaoxing = LearningAssignmentReport(courses: [], assignments: [], warnings: [], refreshedCourseKeys: [])
    var webView: PortalBrowser { self }
    func stopLoading() {}
    func close() { events.append("close") }
    func start(_ url: URL, client: SessionStore, session: SessionStore) async { events.append("interactive") }
    func startSavedLearning(_ platform: LearningPlatform, session: SessionStore) async throws {
        events.append("read-" + platform.rawValue + "-" + session.user!.sid)
        if Self.pauseNext {
            Self.pauseNext = false
            await withCheckedContinuation { Self.paused = $0 }
        }
    }
    func syncCGAssignments() async throws -> CGAssignmentReport {
        await webRead?.suspend()
        return Self.cg
    }
    func syncAssignments(_ platform: LearningPlatform, previous: LearningAssignmentReport?) async throws -> LearningAssignmentReport {
        await webRead?.suspend()
        return Self.chaoxing
    }
}
@MainActor final class PortalRepository {
    let session = SessionStore(), apps = [String](), cgEntryURL = LearningPlatform.cg.entryURL
    var gradesUpdatedAt, cardUpdatedAt, netUpdatedAt, electricUpdatedAt, todosUpdatedAt, newsUpdatedAt: Date?
    var latestAcademicExamUpdate, latestReminderWeekUpdate: Date?
    private var accountGeneration = UUID()
    private var loadedForSID: String?
    private var loadedForEpoch: UUID?
    // Repository account checks
    init() { resetForNewAccount() }
    func withRecovery<T>(_ operation: () async throws -> T) async throws -> T { try await operation() }
    func ensureLoadedForCurrentUser() async {
        if loadedForSID != currentAccountKey || loadedForEpoch != session.requestEpoch { resetForNewAccount() }
    }
    func prepareLiveActivityData(for store: DynamicIslandStore) async {}
    func prepareReminderData(preferences: CampusReminderPreferences, background: Bool, onUpdate: @MainActor () async -> Void) async { await onUpdate() }
    func reminderSnapshot(preferences: CampusReminderPreferences) -> CampusReminderSnapshot { .init() }
    func saveAssignmentCache() { events.append("cache-" + session.user!.sid) }
    func recoverAssignments() async {
        // Recovery decisions
        for task in work { await task.value }
    }
    func resetForNewAccount() {
        accountGeneration = UUID()
        loadedForSID = currentAccountKey
        loadedForEpoch = session.requestEpoch
        // Assignment reset
    }
    // Assignment fields
    // Assignment methods
}
@MainActor final class Context: CampusBackgroundContext {
    let reminders = CampusReminderStore(), repository = PortalRepository()
    let dynamicIslandStore = DynamicIslandStore(), liveActivityManager = DynamicIslandActivityManager()
    var session: SessionStore { repository.session }
    var liveActivityAccount: String? { session.phase == .loggedIn ? session.user?.sid : nil }
    func liveActivityRequest(foreground: Bool, now: Date) -> DynamicIslandActivityManager.Request { .init() }
}

@main @MainActor struct RefreshTests {
    static func until(_ condition: () -> Bool) async {
        for _ in 0..<10000 {
            if condition() { return }
            await Task.yield()
        }
        check(false, "event missing")
    }
    static func row(_ id: String, loaded: Bool = true, completed: Bool = false, deadline: String = "") -> CGAssignment {
        let problem = CGProblem(id: id, title: id, url: nil, statusText: completed ? "完全正确" : "未提交")
        return .init(id: id, title: id, url: nil, deadlineText: deadline, late: false, history: false,
                     loaded: loaded, problems: loaded ? [problem] : [])
    }
    static func checkCachedDetails() async {
        let repo = PortalRepository()
        let previous = row("same", deadline: "2027-05-01 18:00")
        let saved = CGAssignmentReport(assignments: [previous], warnings: [])
        let mixed = CGAssignmentReport(assignments: [row("same", loaded: false), row("other")], warnings: ["unread"])
        for background in [true, false] {
            repo.applyCGReport(saved)
            PortalBrowser.cg = mixed
            check(await repo.loadCGAssignments(force: true, background: background), "new verified rows should be saved")
            let cached = repo.cgReport?.assignments.first
            check(cached?.deadline == previous.deadline && cached?.problems == previous.problems && cached?.retained == true,
                  "missing details should keep the last verified deadline and questions, background=\(background)")
        }
        repo.applyCGReport(saved)
        repo.applyCGReport(mixed)
        check(repo.cgReport?.assignments.first?.deadline == previous.deadline && repo.cgReport?.assignments.first?.retained == true,
              "browser sync and automatic refresh must use the same cache rules")
        repo.resetForNewAccount()
        repo.applyCGReport(mixed)
        check(repo.cgReport?.assignments == mixed.assignments, "account change must discard previously retained rows")
        repo.applyCGReport(saved)
        repo.applyCGReport(.init(assignments: [row("other")], warnings: []))
        check(repo.cgReport?.assignments == [row("other")], "a row missing from the new sidebar cannot be resurrected")
        let one = row("one", completed: true).problems[0], two = row("two").problems[0]
        func report(_ questions: [CGProblem], total: Int?, deadline: String = "") -> CGAssignmentReport {
            let assignment = CGAssignment(id: "experiment", title: "实验", url: nil, deadlineText: deadline,
                late: false, history: false, loaded: total.map { $0 == questions.count } ?? !questions.isEmpty,
                problems: questions, expectedProblemCount: total)
            return .init(assignments: [assignment], warnings: [])
        }
        repo.applyCGReport(report([one, two], total: 2, deadline: previous.deadlineText))
        let verifiedAt = repo.cgUpdatedAt
        let historical = CGAssignment(id: "archived", title: "旧题", url: nil, deadlineText: "",
                                      late: false, history: true, loaded: true, problems: [one])
        let onlyHistory = CGAssignmentReport(assignments: [historical], warnings: [])
        check(!repo.applyCGReport(onlyHistory), "history alone cannot replace current coursework")
        let menuOnly = CGAssignmentReport(assignments: [row("unknown", loaded: false), historical], warnings: [])
        check(!repo.applyCGReport(menuOnly) && repo.cgReport?.assignments.first?.problems == [one, two],
              "a current menu link next to a successful archive must not replace the report")
        let archived = LiveActivityAssignments(cg: onlyHistory, reports: [:])
        check(archived.pendingText == nil && archived.hasUnreadData, "history alone cannot certify a completed term")
        for background in [false, true] {
            PortalBrowser.cg = onlyHistory
            check(await repo.loadCGAssignments(force: true, background: background) == false &&
                  repo.cgReport?.assignments.first?.problems == [one, two], "history-only results must preserve current work")
            PortalBrowser.cg = report([], total: 3, deadline: "2027-04-28 17:00")
            check(await repo.loadCGAssignments(force: true, background: background) &&
                  repo.cgReport?.assignments.first?.problemCount == 3 && repo.cgUpdatedAt == verifiedAt,
                  "accept a published count and deadline without marking answers freshly verified")
        }
        repo.applyCGReport(report([one, two], total: 2, deadline: previous.deadlineText))
        let resumedAt = repo.cgUpdatedAt
        for background in [false, true] {
            PortalBrowser.cg = report([one], total: nil)
            check(await repo.loadCGAssignments(force: true, background: background), "truncated page can be inspected")
            let source = repo.assignmentOverview(at: Date()).source
            check(source.confirmedIDs.isEmpty && source.pendingText == "1+" && source.pending.first?.retained == true,
                  "omitting a pending question cannot confirm submission or drop the reminder")
            check(repo.cgUpdatedAt == resumedAt && repo.cgReport?.assignments.first?.problems == [one, two],
                  "a shortened page without a new total cannot replace the verified read")
        }
        for _ in 0..<2 {
            repo.applyCGReport(report([], total: 3))
            let cache = repo.cgReport?.assignments.first
            check(cache?.problems == [one, two] && cache?.deadline == previous.deadline && cache?.problemCount == 3,
                  "consecutive incomplete reads must preserve the last known questions, deadline and new total")
            check(repo.assignmentOverview(at: Date()).source.confirmedIDs.isEmpty, "new totals cannot confirm old answers")
        }
        repo.applyCGReport(report([one], total: 1))
        check(repo.assignmentOverview(at: Date()).source.confirmedIDs == ["cg.experiment"] &&
              repo.cgReport?.assignments.first?.retained != true, "a new explicit total must permit a legitimate reduction")
        let moved = "2027-04-28 17:00"
        let changed = CGProblem(id: one.id, title: "新题", url: nil, statusText: "未提交")
        let other = row("two", completed: true).problems[0]
        for replacement in [changed, row("one").problems[0]] {
            repo.applyCGReport(report([one, other], total: 2, deadline: previous.deadlineText))
            repo.applyCGReport(report([replacement], total: nil, deadline: moved))
            let summary = repo.assignmentOverview(at: Date()).source
            check(repo.cgReport?.assignments.first?.problems == [replacement] && summary.confirmedIDs.isEmpty &&
                  summary.pendingText == "1+", "reused question numbers and changed answers must not restore an old success")
        }
        for questions in [[], [one]] {
            repo.applyCGReport(report([one, two], total: 2, deadline: previous.deadlineText))
            repo.applyCGReport(report(questions, total: 3, deadline: moved))
            for _ in 0..<2 {
                let source = repo.assignmentOverview(at: Date()).source
                check(source.confirmedIDs.isEmpty && source.pending.first?.deadline == row("moved", deadline: moved).deadline,
                      "a partial read must replan previously pending work against the updated deadline")
                let bytes = try! JSONEncoder().encode(repo.cgReport!)
                repo.resetForNewAccount()
                repo.applyCGReport(try! JSONDecoder().decode(CGAssignmentReport.self, from: bytes))
                repo.applyCGReport(report([], total: nil))
            }
            repo.applyCGReport(report([one, other], total: nil))
            let partial = repo.assignmentOverview(at: Date()).source
            check(repo.cgReport?.assignments.first?.problemCount == 3 && partial.confirmedIDs.isEmpty &&
                  partial.pending.first?.deadline == row("moved", deadline: moved).deadline,
                  "a missing details page cannot erase the published total or the last known deadline")
            repo.applyCGReport(report([one, other], total: 2))
            check(repo.assignmentOverview(at: Date()).source.pendingText == "0", "a verified new total closes the task")
        }
        events.removeAll()
    }
    static func main() async {
        await checkLearningWebSync()
        await checkCachedDetails()
        let scheduler = CampusBackgroundRefresh.shared, os = BGTaskScheduler.shared
        let context = Context(), store = context.reminders, repo = context.repository
        scheduler.configure(environment: context)
        context.session.phase = .booting
        PortalBrowser.cg = .init(assignments: [row("a"), row("b")], warnings: [])
        _ = CampusApplicationDelegate().application(.shared)
        let lease = BGAppRefreshTask()
        os.deliver?(lease)
        await until { events.contains("finish-true") }
        await until { events.contains("submit") }
        check(events.filter { ["restore", "submit", "read-cg-A", "cache-A", "finish-true"].contains($0) }
              == ["restore", "submit", "read-cg-A", "cache-A", "finish-true"], "reschedule before reading and releasing the OS task")
        check(!events.contains("publish-A") && !store.syncing, "notification denial permits reading only")
        lease.expirationHandler?()
        check(events.filter { $0.hasPrefix("finish-") }.count == 1, "complete once")
        events.removeAll()

        PortalBrowser.cg = .init(assignments: [row("a", completed: true), row("b", loaded: false)], warnings: ["b failed"])
        check(await scheduler.run(manual: true), "partial success")
        check(repo.cgReport?.assignments.first == row("a", completed: true) && repo.cgReport?.assignments.last?.problems == row("b").problems
              && repo.cgReport?.warnings.isEmpty == false,
              "partial CG read must preserve unread work and update confirmed rows")
        let source = repo.assignmentOverview(at: Date()).source
        check(source.confirmedIDs == ["cg.a"] && source.partialPlatforms == [.cg]
              && source.pending.map(\.id) == ["cg.b"] && source.pending.allSatisfy(\.retained),
              "an old row is not a new confirmation or a newly read task")
        if let saved = repo.cgReport {
            let bytes = try! JSONEncoder().encode(saved)
            repo.applyCGReport(try! JSONDecoder().decode(CGAssignmentReport.self, from: bytes))
        }
        check(await scheduler.run(manual: true), "second partial read")
        let repeated = repo.assignmentOverview(at: Date()).source
        check(repeated.confirmedIDs == ["cg.a"] && repeated.pending.map(\.id) == ["cg.b"]
              && repeated.pending.allSatisfy(\.retained) && repo.cgReport?.assignments.last?.problems == row("b").problems,
              "two partial reads across a cache reload must preserve b without confirming it")
        let now = Date()
        var preferences = CampusReminderPreferences()
        preferences.enabled = true
        let oldAlerts = ["cg.a", "cg.b"].map {
            CampusReminderPolicy.timed(id: $0, kind: .assignment, title: $0, body: "", event: now.addingTimeInterval(3600),
                                       lead: 10, destination: "learning")
        }
        let reconciled = CampusReminderPolicy.reconciled([], previous: oldAlerts, readySources: [],
            confirmedAssignments: source.confirmedIDs, history: [], preferences: preferences, now: now)
        check(reconciled == [oldAlerts[1]], "cancel the confirmed submission but keep the unread assignment's reminder")
        check(store.message?.contains("部分") == true, "the summary must disclose incomplete CG coverage")
        let timestamp = repo.cgUpdatedAt
        PortalBrowser.cg = .init(assignments: [row("b", loaded: false)], warnings: ["b failed"])
        check(await scheduler.run(manual: true) == false && repo.cgUpdatedAt == timestamp, "total CG failure keeps cache")
        await repo.recoverAssignments()
        check(!events.contains("interactive"), "network recovery must not open an interactive reader after a saved-session failure")

        var legacy = row("legacy")
        legacy.expectedProblemCount = 2
        let zero = CGAssignment(id: "zero", title: "zero", url: nil, deadlineText: "", late: false, history: false,
                                loaded: true, problems: [], expectedProblemCount: 0)
        let newQuestion = CGAssignment(id: "a", title: "a", url: nil, deadlineText: "", late: false, history: false,
            loaded: false, problems: row("new question").problems, expectedProblemCount: 2)
        repo.applyCGReport(.init(assignments: [legacy, row("a"), row("zero")], warnings: []))
        PortalBrowser.cg = .init(assignments: [row("legacy", loaded: false), newQuestion, zero, row("confirmed")], warnings: [])
        check(await scheduler.run(manual: true) && repo.cgReport?.assignments == PortalBrowser.cg.assignments,
              "incomplete legacy rows must not replace a missing page, new questions or an explicit zero")
        let confirmedAt = repo.cgUpdatedAt
        PortalBrowser.cg = .init(assignments: [zero], warnings: [])
        check(await scheduler.run(manual: true) == false && repo.cgUpdatedAt == confirmedAt && repo.cgReport?.assignments == [zero],
              "zero published questions do not establish new assignment progress")
        check(store.message?.contains("请检查登录") == false && store.message?.contains("0 题") == true,
              "an explicit zero is not a sign-in failure")
        PortalBrowser.cg = .init(assignments: [newQuestion], warnings: ["partial"])
        check(await scheduler.run(manual: true) == false && repo.cgUpdatedAt == confirmedAt && repo.cgReport?.assignments == [newQuestion]
              && repo.assignmentOverview(at: Date()).source.confirmedIDs.isEmpty,
              "even an entirely partial read must keep newly discovered questions without confirming them")
        check(store.message?.contains("请检查登录") == false && store.message?.contains("未读全") == true,
              "partial progress must be reported accurately")

        KeychainWebSessionStore.sources = [.chaoxing]
        let course = LearningCourse(id: "1", termID: "1", title: "test", url: LearningPlatform.chaoxing.entryURL, deadline: Date())
        PortalBrowser.chaoxing = .init(courses: [course], assignments: [], warnings: ["no homework"], refreshedCourseKeys: [])
        check(await scheduler.run(manual: true) == false && repo.assignmentUpdatedAt[.chaoxing] == nil,
              "a course end date alone does not refresh assignments")
        KeychainWebSessionStore.sources = [.mooc, .chaoxing]
        check(await scheduler.run(foreground: true) == false, "foreground cooldown")
        store.lastBackgroundAttempt = .distantPast
        context.session.networkAvailable = false
        check(await scheduler.run(foreground: true) == false && store.lastBackgroundAttempt == .distantPast,
              "offline foreground must not suppress a later reconnect")
        context.session.networkAvailable = true
        check(await scheduler.run(foreground: true), "independent successful platform")
        check(events.contains("read-mooc") && !events.contains("publish-A"), "learning without notifications")
        store.preferences.backgroundLearning = false
        check(await scheduler.run(manual: true) == false, "explicit learning opt-out")
        await until { os.requests.isEmpty }
        store.preferences.backgroundLearning = true
        KeychainWebSessionStore.owner = .init(sid: "B")
        check(await scheduler.run(manual: true) == false, "reject another owner's session")

        events.removeAll()
        KeychainWebSessionStore.owner = .init(sid: "A")
        KeychainWebSessionStore.sources = [.cg, .mooc]
        PortalBrowser.pauseNext = true
        PortalBrowser.cg = .init(assignments: [row("new")], warnings: [])
        let beforeExpiration = repo.cgUpdatedAt
        let expiring = BGAppRefreshTask()
        os.deliver?(expiring)
        await until { PortalBrowser.paused != nil && events.contains("cache-A") }
        check(events.contains("success-A"), "completed platform recorded before slow reader expires")
        expiring.expirationHandler?()
        await until { events.contains("close") }
        await until { !store.syncing && repo.cgState != .loading }
        check(!store.syncing && repo.cgState == .loaded, "release the busy state even when WebKit has not resumed")
        PortalBrowser.paused?.resume()
        PortalBrowser.paused = nil
        await Task.yield()
        check(events.filter { $0.hasPrefix("finish-") } == ["finish-false"] && repo.cgUpdatedAt == beforeExpiration,
              "no late write after expiration")

        events.removeAll()
        KeychainWebSessionStore.sources = [.cg]
        store.preferences.enabled = true
        store.authorized = true
        PortalBrowser.pauseNext = true
        let noNotifications = Task { await scheduler.run() }
        await until { PortalBrowser.paused != nil && events.contains("publish-A") }
        store.preferences.enabled = false
        store.authorized = false
        scheduler.schedule()
        events.removeAll()
        PortalBrowser.paused?.resume()
        PortalBrowser.paused = nil
        check(await noNotifications.value && events.contains("cache-A") && !events.contains("publish-A"),
              "disabling notifications must not cancel the assignment reader or publish a new alert")

        events.removeAll()
        PortalBrowser.pauseNext = true
        let disabled = Task { await scheduler.run() }
        await until { PortalBrowser.paused != nil }
        store.preferences.backgroundLearning = false
        scheduler.schedule()
        await until { events.contains("close") && os.requests.isEmpty }
        check(!store.syncing, "a stopped learning-only run must not hold the spinner while WebKit is suspended")
        PortalBrowser.paused?.resume()
        PortalBrowser.paused = nil
        check(await disabled.value == false && !events.contains("cache-A") && !store.syncing,
              "explicit opt-out cancels an in-flight saved-session read")
        check(store.message?.contains("请检查登录") != true, "opting out must not be reported as an authentication failure")
        store.preferences.backgroundLearning = true

        events.removeAll()
        PortalBrowser.pauseNext = true
        let superseded = Task { await scheduler.run(manual: true) }
        await until { PortalBrowser.paused != nil }
        repo.applyCGReport(.init(assignments: [row("interactive")], warnings: []))
        PortalBrowser.paused?.resume()
        PortalBrowser.paused = nil
        check(await superseded.value == false && repo.cgReport?.assignments.first?.id == "interactive" && !events.contains("success-A"),
              "do not claim another reader's success or overwrite a newer report")

        events.removeAll()
        PortalBrowser.pauseNext = true
        let previousEpoch = Task { await scheduler.run(manual: true) }
        await until { PortalBrowser.paused != nil }
        context.session.requestEpoch = UUID()
        repo.resetForNewAccount()
        scheduler.cancelObsoleteWork()
        check(!store.syncing, "release the old run before notification activation or a delayed reader returns")
        PortalBrowser.paused?.resume()
        PortalBrowser.paused = nil
        check(await previousEpoch.value == false && !store.syncing && !events.contains("cache-A"),
              "same account, new epoch must release the previous busy state")

        events.removeAll()
        PortalBrowser.pauseNext = true
        let oldRun = Task { await scheduler.run(manual: true) }
        await until { PortalBrowser.paused != nil }
        context.session.requestEpoch = UUID()
        context.session.user = .init(sid: "B")
        KeychainWebSessionStore.owner = .init(sid: "B")
        repo.resetForNewAccount()
        await store.activate(account: "B")
        let newResult = await scheduler.run(manual: true)
        PortalBrowser.paused?.resume()
        PortalBrowser.paused = nil
        let oldResult = await oldRun.value
        check(!oldResult && newResult && !store.syncing && events.filter { $0 == "cache-B" }.count == 1,
              "A's delayed reader must not block or write B's refresh")

        events.removeAll()
        store.preferences.background = false
        scheduler.schedule()
        await until { os.requests.isEmpty }
        check(await scheduler.run() == false && !events.contains("read-cg-B"), "background master switch")
        check(await scheduler.run(manual: true) && events.contains("read-cg-B"), "manual read with background off")
        store.preferences.background = true
        scheduler.schedule()
        await until { !os.requests.isEmpty }
        context.session.phase = .loggedOut
        scheduler.schedule()
        await until { os.requests.isEmpty }
        check(events.suffix(2) == ["submit", "unschedule"], "logout withdraws the next background request")
        await checkLifecycle()
        if !failures.isEmpty { failures.forEach { print("FAIL", $0) }; exit(1) }
        print("Refresh events passed: cold launch, scheduling, partial reads, cancellation, session switching and opt-outs")
    }
}
