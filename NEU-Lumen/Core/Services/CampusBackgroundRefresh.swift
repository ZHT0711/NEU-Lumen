import ActivityKit
import Foundation
import BackgroundTasks
import UIKit

/// Registration happens at application launch, before iOS can deliver a refresh task.
final class CampusApplicationDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        _ = BGTaskScheduler.shared.register(forTaskWithIdentifier: CampusBackgroundRefresh.identifier, using: nil) { task in
            guard let refresh = task as? BGAppRefreshTask else { task.setTaskCompleted(success: false); return }
            let lease = CampusRefreshLease(refresh)
            let operation = Task { @MainActor in
                let success = await CampusBackgroundRefresh.shared.run()
                lease.finish(success && !Task.isCancelled)
            }
            refresh.expirationHandler = { operation.cancel(); lease.finish(false) }
        }
        return true
    }
}

/// Expiration and completion may arrive on different queues; complete the OS lease once.
private final class CampusRefreshLease: @unchecked Sendable {
    private let task: BGAppRefreshTask
    private let lock = NSLock()
    private var finished = false
    init(_ task: BGAppRefreshTask) { self.task = task }
    func finish(_ success: Bool) {
        lock.lock()
        let shouldFinish = !finished
        finished = true
        lock.unlock()
        if shouldFinish { task.setTaskCompleted(success: success) }
    }
}

/// The background scheduler borrows the live graph; it must not own the application or create another session.
@MainActor
protocol CampusBackgroundContext: AnyObject {
    var reminders: CampusReminderStore { get }
    var session: SessionStore { get }
    var repository: PortalRepository { get }
    var dynamicIslandStore: DynamicIslandStore { get }
    var liveActivityManager: DynamicIslandActivityManager { get }
    var liveActivityAccount: String? { get }
    func liveActivityRequest(foreground: Bool, now: Date) -> DynamicIslandActivityManager.Request
}

@MainActor
final class CampusBackgroundRefresh {
    static let shared = CampusBackgroundRefresh()
    static let identifier = "edu.neu.lumen.refresh"
    private weak var environment: (any CampusBackgroundContext)?
    private var running = false
    private var scheduleTask: Task<Void, Never>?

    func configure(environment: any CampusBackgroundContext) {
        self.environment = environment
    }

    func schedule() {
        scheduleTask?.cancel()
        scheduleTask = Task {
            let requests = await BGTaskScheduler.shared.pendingTaskRequests()
            guard !Task.isCancelled else { return }
            submitRefresh(pending: requests.first { $0.identifier == Self.identifier })
        }
    }

    private func submitRefresh(pending: BGTaskRequest?) {
        guard environment?.session.phase != .booting else { return }
        guard let environment, let account = environment.liveActivityAccount,
              let user = environment.session.user else {
            if pending != nil { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.identifier) }
            return
        }
        let store = environment.reminders
        let activity = refreshableActivity(environment, account: account)
        let reminderBackground = store.accountKey == CampusReminderStore.key(account) && store.preferences.background
        let remindersEnabled = reminderBackground && store.preferences.enabled && store.authorized
        let learningEnabled = reminderBackground && store.preferences.backgroundLearning
            && !learningSessions(account: account, user: user, manual: false).isEmpty
        guard activity != nil || remindersEnabled || learningEnabled else {
            if pending != nil { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.identifier) }
            return
        }
        let now = Date()
        let normal = now.addingTimeInterval(15 * 60)
        let staleDate = activity?.content.staleDate
        let deadline = staleDate.flatMap { $0 > now ? $0 : nil } ?? normal
        let earliest = min(normal, deadline)
        if let pending, (pending.earliestBeginDate ?? .distantPast) <= earliest { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.identifier)
        request.earliestBeginDate = earliest
        do { try BGTaskScheduler.shared.submit(request) }
        catch {
            if reminderBackground {
                store.recordBackground(started: false, message: "后台刷新暂未安排：" + error.localizedDescription)
            }
        }
    }

    private func refreshableActivity(_ environment: any CampusBackgroundContext, account: String) -> Activity<NEULumenActivityAttributes>? {
        let settings = environment.dynamicIslandStore
        guard settings.enabled, settings.backgroundRefresh, ActivityAuthorizationInfo().areActivitiesEnabled else { return nil }
        return environment.liveActivityManager.refreshableActivity(for: account)
    }

    func run(manual: Bool = false, foreground: Bool = false) async -> Bool {
        guard !running, let environment else { return false }
        let session = environment.session
        let repository = environment.repository
        running = true
        defer { running = false; schedule() }
        if session.phase == .booting { await session.restoreSession(validatePortal: manual) }
        guard let account = environment.liveActivityAccount, let user = session.user, !Task.isCancelled else { return false }
        let epoch = session.requestEpoch
        let retainedCookies = session.client.browserCookies().filter { cookie in
            !LearningPlatform.allCases.contains { $0.ownsCookie(cookie) }
        }
        defer {
            if session.phase == .loggedIn, session.requestEpoch == epoch {
                session.client.retainMissingCookies(retainedCookies)
                session.persistWebSession()
            }
        }
        let store = environment.reminders
        await store.activate(account: account)
        guard session.requestEpoch == epoch, !Task.isCancelled else { return false }
        let preferences = store.preferences
        let reminderBackground = store.accountKey == CampusReminderStore.key(account) && (preferences.background || manual)
        let remindersEnabled = !foreground && reminderBackground && preferences.enabled && store.authorized
        let activitySettings = environment.dynamicIslandStore
        let activityKind = activitySettings.kind
        let activityEnabled = !manual && !foreground && refreshableActivity(environment, account: account) != nil
        let refreshActivityAssignments = activityEnabled && activityKind == .assignments
        if foreground && (!reminderBackground || !preferences.backgroundLearning ||
            Date().timeIntervalSince(store.lastBackgroundAttempt ?? .distantPast) < 5 * 60) { return false }
        await repository.ensureLoadedForCurrentUser()
        guard session.requestEpoch == epoch, environment.liveActivityAccount == account, !Task.isCancelled else { return false }
        var lastReads = repository.assignmentUpdatedAt
        lastReads[.cg] = repository.cgUpdatedAt
        let sessions: Set<LearningPlatform> = reminderBackground && preferences.backgroundLearning
            ? learningSessions(account: account, user: user, manual: manual) : []
        let plan = LearningRefreshPlan(preferences: preferences, sessions: sessions, manual: manual,
                                       foreground: foreground, updated: lastReads)
        let syncsReminders = remindersEnabled || !plan.platforms.isEmpty
        guard syncsReminders || activityEnabled else {
            if manual {
                store.recordBackground(started: false, message: "暂无可同步来源，请先登录学习平台或开启提醒。")
            }
            return false
        }
        if syncsReminders {
            store.setSyncing(true)
            store.recordBackground(started: true, manual: manual, foreground: foreground)
        }
        defer { if syncsReminders, store.accountKey == CampusReminderStore.key(account) { store.setSyncing(false) } }
        let started = Date()
        session.restoreLearningSession()
        let publishActivity: @MainActor () async -> Bool = {
            guard activityEnabled, !Task.isCancelled, session.requestEpoch == epoch,
                  environment.liveActivityAccount == account, UIApplication.shared.applicationState != .active,
                  activitySettings.kind == activityKind,
                  self.refreshableActivity(environment, account: account) != nil else { return false }
            let request = environment.liveActivityRequest(foreground: false, now: Date())
            await environment.liveActivityManager.synchronizeInBackground(request)
            return request.state?.isExpired(at: Date()) == false
        }
        // Publish outside the view lifecycle, while iOS still grants background time.
        // Each platform publishes independently, even if a different reader times out.
        var activityUpdated = false
        // Publish each completed source while the OS lease is still available.
        // A slow/expired learning reader must not gate already-fetched portal data.
        let applyAvailable: @MainActor () async -> Void = {
            guard remindersEnabled, !Task.isCancelled, session.phase == .loggedIn, session.requestEpoch == epoch,
                  store.accountKey == CampusReminderStore.key(account) else { return }
            await store.apply(repository.reminderSnapshot(preferences: store.preferences))
        }
        var jobs: [Task<Void, Never>] = []
        if activityEnabled && !(refreshActivityAssignments && !plan.platforms.isEmpty) {
            jobs.append(Task { @MainActor in
                await repository.prepareLiveActivityData(for: activitySettings)
                activityUpdated = await publishActivity() || activityUpdated
            })
        }
        if remindersEnabled {
            jobs.append(Task { @MainActor in
                await repository.prepareReminderData(preferences: preferences, background: true, onUpdate: applyAvailable)
            })
        }
        for platform in plan.platforms {
            jobs.append(Task { @MainActor in
                guard session.requestEpoch == epoch, !Task.isCancelled, store.preferences.backgroundLearning,
                      manual || store.preferences.background else { return }
                await repository.loadAssignments(platform, force: true, background: true)
                if refreshActivityAssignments {
                    activityUpdated = await publishActivity() || activityUpdated
                }
                await applyAvailable()
            })
        }
        if remindersEnabled, preferences.backgroundMail, preferences.allows(.mail) {
            jobs.append(Task { @MainActor in
                let reader = NativeMailStore()
                _ = await reader.readInBackground(session: session, apps: repository.apps)
            })
        }
        let requests = jobs
        await withTaskCancellationHandler {
            for task in requests { await task.value }
        } onCancel: { requests.forEach { $0.cancel() } }
        guard !Task.isCancelled, session.phase == .loggedIn, session.requestEpoch == epoch else { return false }
        guard syncsReminders, store.accountKey == CampusReminderStore.key(account) else { return activityUpdated }
        await applyAvailable()
        guard !Task.isCancelled, session.requestEpoch == epoch, store.accountKey == CampusReminderStore.key(account) else { return false }
        let reminderUpdates = [repository.gradesUpdatedAt, repository.cardUpdatedAt, repository.netUpdatedAt,
            repository.electricUpdatedAt, repository.todosUpdatedAt, repository.newsUpdatedAt,
            repository.latestAcademicExamUpdate, repository.latestReminderWeekUpdate, store.lastMailRefreshAt]
        let freshLearning = Set(plan.platforms.filter { platform in
            let date = platform == .cg ? repository.cgUpdatedAt : repository.assignmentUpdatedAt[platform]
            return date.map { $0 >= started } ?? false
        })
        let fresh = !freshLearning.isEmpty || (remindersEnabled && reminderUpdates.contains { $0.map { $0 >= started } == true })
        var message = plan.summary(fresh: freshLearning)
        if remindersEnabled {
            message += fresh
                ? (manual ? "手动同步完成，已更新可用提醒。" : "后台读取完成，已更新可用提醒；需重新认证的来源保留上次记录。")
                : "本次未取得新数据，保留已有提醒；可打开应用查看连接与认证状态。"
        }
        store.recordBackground(started: false, success: fresh,
            message: message)
        return fresh || activityUpdated
    }

    private func learningSessions(account: String, user: PortalUser, manual: Bool) -> Set<LearningPlatform> {
        guard let saved = KeychainWebSessionStore(account: "learning." + account).load(),
              saved.user.isSameAccount(as: user) else { return [] }
        let cookies = saved.restoredCookies().filter { !$0.value.isEmpty && ($0.expiresDate ?? .distantFuture) > Date() }
        var result = Set<LearningPlatform>()
        if manual ? cookies.contains(where: LearningPlatform.mooc.ownsCookie) : canRefreshMOOC(cookies, account: account) {
            result.insert(.mooc)
        }
        if cookies.contains(where: { LearningPlatform.chaoxing.ownsCookie($0) && ["_uid", "UID"].contains($0.name) }) {
            result.insert(.chaoxing)
        }
        // A general WebVPN ticket alone does not establish a CG session.
        let cg = cookies.filter(LearningPlatform.cg.ownsCookie)
        if cg.contains(where: { $0.domain.lowercased().hasSuffix("neucsecg.neu.edu.cn") }) ||
            (!cg.isEmpty && AssignmentCacheStore(account: account).load()?.cg != nil) {
            result.insert(.cg)
        }
        return result
    }

    private func canRefreshMOOC(_ cookies: [HTTPCookie], account: String) -> Bool {
        if LearningWebReader.hasMOOCSessionCookie(in: cookies) { return true }
        // Preserve a previously verified account if the site changes its sign-in cookie names.
        let hasOtherCookies = cookies.contains { LearningPlatform.mooc.ownsCookie($0)
            && !["NTESSTUDYSI", "EDUWEBDEVICE"].contains($0.name.uppercased()) }
        return hasOtherCookies && AssignmentCacheStore(account: account).load()?.reports[.mooc]?.accountKey.isEmpty == false
    }
}
