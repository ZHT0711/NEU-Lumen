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
        let moocEnabled = reminderBackground && store.preferences.backgroundLearning
            && canRefreshMOOC(savedLearningCookies(account: account, user: user), account: account)
        guard activity != nil || remindersEnabled || moocEnabled else {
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

    func run(manual: Bool = false) async -> Bool {
        guard !running, let environment else { return false }
        let session = environment.session
        let repository = environment.repository
        running = true
        defer { running = false; schedule() }
        if session.phase == .booting { await session.restoreSession(validatePortal: manual) }
        guard let account = environment.liveActivityAccount, let user = session.user, !Task.isCancelled else { return false }
        let epoch = session.requestEpoch
        let retainedCookies = session.client.browserCookies().filter { !LearningPlatform.mooc.ownsCookie($0) }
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
        let remindersEnabled = reminderBackground && preferences.enabled && store.authorized
        let activitySettings = environment.dynamicIslandStore
        let activityKind = activitySettings.kind
        let activityEnabled = !manual && refreshableActivity(environment, account: account) != nil
        let refreshActivityAssignments = activityEnabled && activityKind == .assignments
        let learningEnabled = reminderBackground && preferences.backgroundLearning
        let learningCookies = learningEnabled || refreshActivityAssignments ? savedLearningCookies(account: account, user: user) : []
        let moocEligible = manual ? learningCookies.contains(where: LearningPlatform.mooc.ownsCookie)
            : canRefreshMOOC(learningCookies, account: account)
        let moocEnabled = learningEnabled && moocEligible
        guard remindersEnabled || moocEnabled || activityEnabled else { return false }
        let syncsReminders = remindersEnabled || moocEnabled
        if syncsReminders {
            store.setSyncing(true)
            store.recordBackground(started: true, manual: manual)
        }
        defer { if syncsReminders { store.setSyncing(false) } }
        let started = Date()
        await repository.ensureLoadedForCurrentUser()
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
        // Learning uses its existing native MOOC reader and saved session.
        var activityUpdated = false
        // Publish each completed source while the OS lease is still available.
        // A slow/expired learning reader must not gate already-fetched portal data.
        let applyAvailable: @MainActor () async -> Void = {
            guard remindersEnabled, !Task.isCancelled, session.phase == .loggedIn, session.requestEpoch == epoch,
                  store.accountKey == CampusReminderStore.key(account) else { return }
            await store.apply(repository.reminderSnapshot(preferences: store.preferences))
        }
        var jobs: [Task<Void, Never>] = []
        if activityEnabled && !(refreshActivityAssignments && moocEligible) {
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
        for platform in LearningPlatform.allCases where learningCookies.contains(where: platform.ownsCookie) {
            let eligible = platform == .mooc ? (moocEnabled || (refreshActivityAssignments && moocEligible))
                : (learningEnabled && remindersEnabled && preferences.allows(.assignment))
            guard eligible else { continue }
            jobs.append(Task { @MainActor in
                await repository.loadAssignments(platform, force: true, background: !manual)
                if platform == .mooc && refreshActivityAssignments {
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
        guard !Task.isCancelled else { return false }
        let reminderUpdates = [repository.gradesUpdatedAt, repository.cardUpdatedAt, repository.netUpdatedAt,
            repository.electricUpdatedAt, repository.todosUpdatedAt, repository.newsUpdatedAt,
            repository.cgUpdatedAt, repository.latestAcademicExamUpdate, repository.latestReminderWeekUpdate, store.lastMailRefreshAt] + Array(repository.assignmentUpdatedAt.values).map(Optional.some)
        let updated = remindersEnabled ? reminderUpdates : [repository.assignmentUpdatedAt[.mooc]]
        let fresh = updated.contains { $0.map { $0 >= started } == true }
        let message: String
        if remindersEnabled {
            message = fresh
                ? (manual ? "手动同步完成，已更新可用提醒。" : "后台读取完成，已更新可用提醒；需重新认证的来源保留上次记录。")
                : "本次未取得新数据，保留已有提醒；可打开应用查看连接与认证状态。"
        } else {
            message = fresh ? "已同步慕课作业。" : "本次未取得新的慕课作业，已保留上次同步结果。"
        }
        store.recordBackground(started: false, success: fresh,
            message: message)
        return fresh || activityUpdated
    }

    private func savedLearningCookies(account: String, user: PortalUser) -> [HTTPCookie] {
        guard let saved = KeychainWebSessionStore(account: "learning." + account).load(),
              saved.user.isSameAccount(as: user) else { return [] }
        return saved.restoredCookies()
    }

    private func canRefreshMOOC(_ cookies: [HTTPCookie], account: String) -> Bool {
        if LearningWebReader.hasMOOCSessionCookie(in: cookies) { return true }
        // Preserve a previously verified account if the site changes its sign-in cookie names.
        let hasOtherCookies = cookies.contains { LearningPlatform.mooc.ownsCookie($0)
            && !["NTESSTUDYSI", "EDUWEBDEVICE"].contains($0.name.uppercased()) }
        return hasOtherCookies && AssignmentCacheStore(account: account).load()?.reports[.mooc]?.accountKey.isEmpty == false
    }
}
