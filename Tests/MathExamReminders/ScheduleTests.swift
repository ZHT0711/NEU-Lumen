import Foundation

// In-memory boundaries for the production store. No system defaults, permissions or network.
private final class UserDefaults {
    var values: [String: Data] = [:]
    func set(_ value: Data, forKey key: String) { values[key] = value }
    func data(forKey key: String) -> Data? { values[key] }
}
private enum UNAuthorizationStatus { case notDetermined, authorized, provisional, ephemeral }
private struct UNCalendarNotificationTrigger {
    let dateMatching: DateComponents
    let repeats: Bool
    func nextTriggerDate() -> Date? { CampusReminderPolicy.calendar.date(from: dateMatching) }
}
private final class UNMutableNotificationContent {
    enum Sound { case `default` }
    var title = "", body = "", categoryIdentifier = "", threadIdentifier = ""
    var userInfo: [String: Any] = [:]
    var sound: Sound?
}
private struct UNNotificationRequest {
    let identifier: String
    let content: UNMutableNotificationContent
    let trigger: Any?
}
@MainActor private final class UNUserNotificationCenter {
    struct Delivered { let request: UNNotificationRequest }
    struct Settings { let authorizationStatus: UNAuthorizationStatus = .authorized }
    var pending: [String: UNNotificationRequest] = [:]
    var actions: [String] = []
    var beforeAdd: (() async -> Void)?
    func notificationSettings() async -> Settings { Settings() }
    func deliveredNotifications() async -> [Delivered] { [] }
    func removeDeliveredNotifications(withIdentifiers ids: [String]) {}
    func pendingNotificationRequests() async -> [UNNotificationRequest] { Array(pending.values) }
    func removePendingNotificationRequests(withIdentifiers ids: [String]) {
        for id in ids where pending.removeValue(forKey: id) != nil { actions.append("remove") }
    }
    func add(_ request: UNNotificationRequest) async throws {
        await beforeAdd?()
        pending[request.identifier] = request
        actions.append("add")
    }
}
@MainActor private final class CampusReminderStore {
    // Store fields
    init(center: UNUserNotificationCenter, defaults: UserDefaults) {
        self.center = center
        self.defaults = defaults
    }
    static func key(_ value: String) -> String { value }
    // Store methods
}

@main private enum ScheduleTests {
    @MainActor static func main() async {
        let center = UNUserNotificationCenter(), defaults = UserDefaults()
        let store = CampusReminderStore(center: center, defaults: defaults)
        await store.activate(account: "A")
        store.preferences.enabled = true
        let minute = CampusReminderPolicy.calendar.dateInterval(of: .minute, for: Date())!.start
        let source = MathExamReminderSource(kind: .booked, date: minute.addingTimeInterval(7200))
        var exam = CampusPersonalReminder(id: "math.test", title: "线代", date: minute.addingTimeInterval(900),
                                          destination: MathExamPortal.destination, mathExam: source)
        store.add(exam)
        await store.refreshPersonalSchedule()
        let original = store.upcoming
        precondition(original == [exam.candidate] && center.actions == ["add"])
        let next = CampusReminderStore(center: center, defaults: defaults)
        await next.activate(account: "A")
        precondition(next.personal == [exam])
        await next.refreshPersonalSchedule()
        precondition(center.actions == ["add"], "Reopening should not resubmit an existing system request")
        exam.date = minute.addingTimeInterval(1800)
        next.add(exam)
        await next.apply(.init(planned: original))
        precondition(next.upcoming == [exam.candidate], "An old snapshot must not replace a changed personal date")
        precondition(center.pending.count == 1)
        let updated = next.upcoming
        next.removePersonal(exam.id)
        precondition(next.upcoming.isEmpty && center.pending.isEmpty, "Deletion must cancel immediately")
        await next.apply(.init(planned: updated))
        precondition(next.upcoming.isEmpty && center.pending.isEmpty, "A stale snapshot must not resurrect a deleted record")
        let reopened = CampusReminderStore(center: center, defaults: defaults)
        await reopened.activate(account: "A")
        precondition(reopened.personal.isEmpty && reopened.upcoming.isEmpty)

        reopened.add(exam)
        center.actions = []
        center.beforeAdd = { reopened.removePersonal(exam.id) }
        await reopened.refreshPersonalSchedule()
        center.beforeAdd = nil
        precondition(center.actions == ["add", "remove"] && center.pending.isEmpty && reopened.upcoming.isEmpty,
                     "An in-flight notification must not reappear after deletion")

        // Seed a delivered occurrence using the original schema and a simulated past clock.
        var legacy = CampusPersonalReminder(id: "math.legacy", title: "旧提醒", date: minute.addingTimeInterval(-60),
                                            destination: MathExamPortal.destination)
        reopened.add(legacy)
        await reopened.apply(.init(), now: minute.addingTimeInterval(-120))
        reopened.markAllRead()
        center.pending.removeAll()
        center.actions = []
        let afterFire = CampusReminderStore(center: center, defaults: defaults)
        await afterFire.activate(account: "A")
        precondition(afterFire.personal == [legacy] && afterFire.upcoming.isEmpty)
        await afterFire.refreshPersonalSchedule()
        precondition(center.actions.isEmpty, "Do not re-publish unchanged legacy dates")
        legacy.date = minute.addingTimeInterval(900)
        afterFire.add(legacy)
        await afterFire.refreshPersonalSchedule()
        await afterFire.refreshPersonalSchedule()
        precondition(center.actions == ["add"] && afterFire.upcoming == [legacy.candidate])
        precondition(afterFire.history.first { $0.id == legacy.candidate.id }?.read == false)
        afterFire.handle(account: "A", record: legacy.candidate.id, destination: legacy.destination, action: "SNOOZE_10")
        precondition(afterFire.personal == [legacy] && afterFire.history.first { $0.id == legacy.candidate.id }?.read == false,
                     "An old notification action must not mark its future replacement as read")
        afterFire.removePersonal(legacy.id)

        var expired = exam
        expired.date = source.reminderDeadline
        afterFire.add(expired)
        await afterFire.refreshPersonalSchedule()
        precondition(afterFire.upcoming.isEmpty && center.pending.isEmpty, "Never schedule at or past the original deadline")
        afterFire.removePersonal(exam.id)

        // Complete an older OS add after a concurrent time change and fresh schedule.
        afterFire.add(exam)
        let previousTime = exam.date
        center.beforeAdd = {
            center.beforeAdd = nil
            exam.date = previousTime.addingTimeInterval(900)
            afterFire.add(exam)
            await afterFire.refreshPersonalSchedule()
        }
        await afterFire.refreshPersonalSchedule()
        let trigger = center.pending.values.first?.trigger as? UNCalendarNotificationTrigger
        precondition(center.pending.count == 1 && trigger?.nextTriggerDate() == exam.date,
                     "A late add must not overwrite a more recent reschedule")
        let older = exam.date
        exam.date = older.addingTimeInterval(600)
        afterFire.add(exam)
        center.beforeAdd = {
            center.beforeAdd = nil
            exam.date = older.addingTimeInterval(1200)
            afterFire.add(exam)
            await afterFire.refreshPersonalSchedule()
            withUnsafeCurrentTask { $0?.cancel() }
        }
        await Task { await afterFire.refreshPersonalSchedule() }.value
        let afterCancellation = center.pending.values.first?.trigger as? UNCalendarNotificationTrigger
        precondition(center.pending.count == 1 && afterCancellation?.nextTriggerDate() == exam.date,
                     "Cancellation cannot leave an obsolete time in the system queue")
        afterFire.removePersonal(exam.id)

        // The system notification action must respect the same original school cutoff as editing.
        let near = MathExamReminderSource(kind: .booked, date: minute.addingTimeInterval(300))
        let nearExam = CampusPersonalReminder(id: "math.near", title: "即将开考", date: minute.addingTimeInterval(-60),
                                              destination: MathExamPortal.destination, mathExam: near)
        afterFire.add(nearExam)
        await afterFire.apply(.init(), now: minute.addingTimeInterval(-120))
        afterFire.handle(account: "A", record: nearExam.candidate.id, destination: nearExam.destination, action: "SNOOZE_10")
        precondition(afterFire.personal == [nearExam], "Snooze should not create a reminder past the exam")
        let later = CampusPersonalReminder(id: "math.later", title: "另一场", date: minute.addingTimeInterval(-60),
                                           destination: MathExamPortal.destination, mathExam: source)
        afterFire.add(later)
        await afterFire.apply(.init(), now: minute.addingTimeInterval(-120))
        afterFire.handle(account: "A", record: later.candidate.id, destination: later.destination, action: "SNOOZE_10")
        precondition(afterFire.personal.count == 3 && afterFire.personal.last?.mathExam == source)
        afterFire.removePersonal(later.id)
        afterFire.handle(account: "A", record: later.candidate.id, destination: later.destination, action: "SNOOZE_10")
        precondition(afterFire.personal.count == 2, "A deleted record should not reappear from a late notification action")
        print("Math store: reopen, fired/expired reminders, single reschedule, stale snapshots and in-flight changes passed")
    }
}
