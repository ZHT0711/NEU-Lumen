import Foundation

// The Python runner appends the actual ShuttleReminderDraft from the SwiftUI page.
@MainActor
private final class CampusReminderStore {
    enum ScheduleMode { case accepted, unconfirmed }

    var preferences = CampusReminderPreferences()
    var authorized = false
    var grant = true
    var scheduleMode: ScheduleMode = .accepted
    var accountKey = "account-a"
    var actions: [String] = []
    var personal: [CampusPersonalReminder] = []
    var upcoming: [CampusReminderCandidate] = []
    var history: [CampusReminderCandidate] = []
    var now: Date
    var afterAuthorization: (() -> Void)?
    var afterSchedule: (() -> Void)?

    init(now: Date) { self.now = now }

    func setEnabled(_ enabled: Bool) async {
        actions.append("authorize")
        authorized = grant
        preferences.enabled = enabled && grant
        afterAuthorization?()
    }

    func add(_ reminder: CampusPersonalReminder) {
        precondition(authorized && preferences.allows(.custom))
        actions.append("add")
        if let index = personal.firstIndex(where: { $0.id == reminder.id }) {
            personal[index] = reminder
        } else {
            personal.append(reminder)
        }
    }

    func refreshPersonalSchedule() async {
        actions.append("plan")
        let selected = CampusReminderPolicy.reconciled(
            personal.map(\.candidate), previous: upcoming, readySources: ["personal"],
            history: history, preferences: preferences, now: now
        )
        upcoming = selected
        if scheduleMode == .accepted {
            for item in selected {
                if let index = history.firstIndex(where: { $0.id == item.id }) {
                    history[index] = item
                } else {
                    history.append(item)
                }
            }
            actions.append("accepted")
        } else {
            actions.append("unconfirmed")
        }
        afterSchedule?()
    }

    func check(_ draft: ShuttleReminderDraft, lead: Int, permitEnable: Bool,
               expected: [String], detail: String = "",
               isCurrent: @escaping () -> Bool = { true }) async {
        actions = []
        let result = await draft.save(lead: lead, store: self, permitEnable: permitEnable,
                                      isCurrent: isCurrent, now: { self.now })
        switch result {
        case .cancelled:
            actions.append("cancelled")
        case .invalid(let message):
            actions.append("invalid")
            precondition(message.contains(detail), "Expected error containing \(detail), got \(message)")
        case .saved:
            actions.append("saved")
        }
        precondition(actions == expected, "Expected \(expected), saw \(actions)")
    }
}

private func beijing(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    return calendar.date(from: DateComponents(year: year, month: month, day: day,
                                               hour: hour, minute: minute, second: 0))!
}

@main
private enum ReminderTests {
    @MainActor static func main() async {
        let departure = beijing(2026, 4, 10, 17, 30)
        let base = beijing(2026, 4, 10, 16, 0)
        let fireAt = departure.addingTimeInterval(-15 * 60)
        let id = "shuttle.hunnan.20260410.1730"
        let draft = ShuttleReminderDraft(origin: .hunnan, departure: departure, original: nil)
        precondition(draft.id == id)

        // First save without consent must not request notification authorization.
        let unconsented = CampusReminderStore(now: base)
        await unconsented.check(draft, lead: 15, permitEnable: false,
                                expected: ["invalid"], detail: "确认开启")
        precondition(!unconsented.authorized && !unconsented.preferences.enabled)
        precondition(unconsented.personal.isEmpty && unconsented.upcoming.isEmpty)

        // Even when notifications are enabled, a disabled custom category still needs consent.
        let customOff = CampusReminderStore(now: base)
        customOff.authorized = true
        customOff.preferences.enabled = true
        customOff.preferences.set(.custom, enabled: false)
        await customOff.check(draft, lead: 15, permitEnable: false,
                              expected: ["invalid"], detail: "确认开启")
        precondition(!customOff.preferences.allows(.custom) && customOff.personal.isEmpty)

        // Consent with system authorization writes and confirms the schedule.
        let accepted = CampusReminderStore(now: base)
        await accepted.check(draft, lead: 15, permitEnable: true,
                             expected: ["authorize", "add", "plan", "accepted", "saved"])
        precondition(accepted.authorized && accepted.preferences.enabled && accepted.preferences.allows(.custom))
        precondition(accepted.personal.count == 1)
        let saved = accepted.personal[0]
        precondition(saved.id == id && saved.date == fireAt)
        precondition(saved.hasConfirmedSchedule(upcoming: accepted.upcoming, history: accepted.history))

        // Consent rejected by the system must not write a reminder.
        let denied = CampusReminderStore(now: base)
        denied.grant = false
        await denied.check(draft, lead: 15, permitEnable: true,
                           expected: ["authorize", "invalid"], detail: "系统设置")
        precondition(!denied.authorized && !denied.preferences.enabled)
        precondition(denied.personal.isEmpty && denied.upcoming.isEmpty && denied.history.isEmpty)

        // Expired fire time before authorization, after authorization, and after departure.
        let expired = CampusReminderStore(now: fireAt)
        await expired.check(draft, lead: 15, permitEnable: true,
                            expected: ["invalid"], detail: "提醒时间已过")
        precondition(expired.personal.isEmpty)

        let elapsed = CampusReminderStore(now: base)
        elapsed.afterAuthorization = { [weak elapsed] in elapsed?.now = fireAt }
        await elapsed.check(draft, lead: 15, permitEnable: true,
                            expected: ["authorize", "invalid"], detail: "提醒时间已过")
        precondition(elapsed.personal.isEmpty && elapsed.upcoming.isEmpty)

        let departed = CampusReminderStore(now: departure.addingTimeInterval(1))
        departed.authorized = true
        departed.preferences.enabled = true
        await departed.check(draft, lead: 5, permitEnable: false,
                             expected: ["invalid"], detail: "提醒时间已过")
        precondition(departed.personal.isEmpty)

        // Account switch while authorization is suspended cancels the late continuation.
        let switched = CampusReminderStore(now: base)
        switched.afterAuthorization = { [weak switched] in switched?.accountKey = "account-b" }
        await switched.check(draft, lead: 15, permitEnable: true,
                             expected: ["authorize", "cancelled"],
                             isCurrent: { switched.accountKey == "account-a" })
        precondition(switched.personal.isEmpty && switched.upcoming.isEmpty)

        let signedOut = CampusReminderStore(now: base)
        signedOut.accountKey = ""
        await signedOut.check(draft, lead: 15, permitEnable: true, expected: ["cancelled"])
        precondition(signedOut.personal.isEmpty)

        // Updating the same ID replaces one record and refreshes confirmed history.
        let editing = CampusReminderStore(now: base)
        await editing.check(draft, lead: 15, permitEnable: true,
                            expected: ["authorize", "add", "plan", "accepted", "saved"])
        let original = editing.personal[0]
        let updatedDraft = ShuttleReminderDraft(origin: .hunnan, departure: departure, original: original)
        let staleDraft = ShuttleReminderDraft(origin: .hunnan, departure: departure, original: original)
        await editing.check(updatedDraft, lead: 30, permitEnable: false,
                            expected: ["add", "plan", "accepted", "saved"])
        precondition(editing.personal.count == 1)
        let updated = editing.personal[0]
        precondition(updated.id == id && updated.date == departure.addingTimeInterval(-30 * 60))
        precondition(updated != original)
        precondition(updated.hasConfirmedSchedule(upcoming: editing.upcoming, history: editing.history))
        await editing.check(staleDraft, lead: 10, permitEnable: false,
                            expected: ["invalid"], detail: "已有变更")
        precondition(editing.personal == [updated] && editing.upcoming.first?.fireAt == updated.date)

        // The 17:00 notification fired while its editor was open. Deleting it
        // and explicitly selecting 17:15 for the same trip is a new request.
        editing.now = updated.date.addingTimeInterval(60)
        editing.personal.removeAll()
        editing.upcoming.removeAll()
        precondition(editing.history.first?.fireAt == updated.date)
        await editing.check(draft, lead: 15, permitEnable: false,
                            expected: ["add", "plan", "accepted", "saved"])
        precondition(editing.upcoming.count == 1 && editing.upcoming.first?.fireAt == fireAt)
        precondition(editing.personal[0].hasConfirmedSchedule(upcoming: editing.upcoming, history: editing.history))
        editing.now = fireAt
        await editing.refreshPersonalSchedule()
        precondition(editing.upcoming.isEmpty, "An unchanged trip never fires twice")

        // Another writer during scheduling makes the late copy fail instead of overwriting it.
        let racing = CampusReminderStore(now: base)
        racing.afterSchedule = { [weak racing] in
            guard let racing, !racing.personal.isEmpty else { return }
            racing.personal[0].date = racing.personal[0].date.addingTimeInterval(60)
        }
        await racing.check(draft, lead: 15, permitEnable: true,
                           expected: ["authorize", "add", "plan", "accepted", "invalid"], detail: "已有变更")
        precondition(racing.personal.count == 1)

        // A persisted personal record is saved even before iOS confirms the schedule.
        let unconfirmed = CampusReminderStore(now: base)
        unconfirmed.scheduleMode = .unconfirmed
        await unconfirmed.check(draft, lead: 15, permitEnable: true,
                                expected: ["authorize", "add", "plan", "unconfirmed", "saved"])
        let written = unconfirmed.personal[0]
        precondition(unconfirmed.upcoming.map(\.id) == [written.candidate.id] && unconfirmed.history.isEmpty)
        precondition(!written.hasConfirmedSchedule(upcoming: unconfirmed.upcoming, history: unconfirmed.history))
        unconfirmed.scheduleMode = .accepted
        await unconfirmed.refreshPersonalSchedule()
        precondition(written.hasConfirmedSchedule(upcoming: unconfirmed.upcoming, history: unconfirmed.history))
        unconfirmed.history[0].cancelled = true
        precondition(!written.hasConfirmedSchedule(upcoming: unconfirmed.upcoming, history: unconfirmed.history))
        unconfirmed.history[0].cancelled = false
        unconfirmed.history[0].body = "旧内容"
        precondition(!written.hasConfirmedSchedule(upcoming: unconfirmed.upcoming, history: unconfirmed.history))

        print("Campus shuttle reminder consent, authorization, expiry, account/copy races, updates, scheduling confirmation and history checks passed")
    }
}
