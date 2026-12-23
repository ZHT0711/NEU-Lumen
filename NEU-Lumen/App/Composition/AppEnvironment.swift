import Foundation
import Observation

@MainActor
@Observable
final class AppEnvironment {
    let session: SessionStore
    let repository: PortalRepository
    let dynamicIslandStore: DynamicIslandStore
    let liveActivityManager = DynamicIslandActivityManager()
    let reminders = CampusReminderStore.shared
    let backgroundRefresh = CampusBackgroundRefresh.shared
    var pendingActivityURL: URL?
    var pendingLearningSection: String?
    var pendingLearningPlatform: LearningPlatform?
    var pendingAssignment: (target: AssignmentTarget, epoch: UUID)?

    init() {
        let store = SessionStore()
        self.session = store
        self.repository = PortalRepository(session: store, semesterSettings: .shared)
        self.dynamicIslandStore = DynamicIslandStore()
        store.onAccountWillLogout = { [weak manager = self.liveActivityManager] in
            manager?.synchronize(.init(enabled: false, accountID: nil, campus: "", state: nil,
                                       isForeground: false, refreshDate: Date()))
            if #available(iOS 26.0, *) { AcademicExamAlarmStore.shared.activate(owner: nil) }
        }
        backgroundRefresh.configure(environment: self)
    }

    func liveActivityRequest(foreground: Bool, now: Date = Date()) -> DynamicIslandActivityManager.Request {
        let store = dynamicIslandStore
        let state = session.phase == .loggedIn && store.enabled ? repository.liveActivityState(store: store, now: now) : nil
        let scheduledValidation: DynamicIslandActivityManager.ScheduledValidation?
        if let event = liveActivityManager.scheduledCountdown?.event,
           let isCurrent = repository.scheduledLiveActivityIsCurrent(event) {
            scheduledValidation = .init(event: event, isCurrent: isCurrent)
        } else {
            scheduledValidation = nil
        }
        return .init(enabled: store.enabled, accountID: liveActivityAccount, campus: repository.campus.title,
            state: state, isForeground: foreground, refreshDate: now,
            contentReady: !store.enabled || state != nil || repository.liveActivityDataIsReady(for: store.kind, now: now),
            canRetainPrevious: store.kind != .electricBalance || !repository.hasCurrentLiveActivityAccount,
            contentKind: store.kind.rawValue, scheduledValidation: scheduledValidation)
    }

    var liveActivityAccount: String? {
        guard session.phase == .loggedIn, let user = session.user else { return nil }
        let account = user.sid.isEmpty ? user.uid : user.sid
        return account.isEmpty ? nil : account
    }
}

extension AppEnvironment: CampusBackgroundContext {}
