// Compiled in the same fixture as ScheduleTests and the production store methods.
private extension ScheduleTests {
    @MainActor static func checkAuthorization(_ exam: CampusPersonalReminder) async {
        await checkOverlappingReads(exam)
        await checkRevocation(exam)
        await checkEnableOrder(exam)
        let center = UNUserNotificationCenter()
        let store = CampusReminderStore(center: center, defaults: UserDefaults())
        center.status = .denied
        await store.activate(account: "A")
        await store.setEnabled(true)
        precondition(!store.preferences.enabled && store.message != nil)
        center.status = .authorized
        await store.refreshAuthorization()
        precondition(store.authorized && !store.preferences.enabled && store.message == nil,
                     "Returning from Settings must clear the old denial without silently enabling reminders")
    }

    @MainActor static func checkOverlappingReads(_ exam: CampusPersonalReminder) async {
        enum Order: CaseIterable { case applyFirst, viewFirst, cancelView, changedDuringRead }
        for allowed in [false, true] {
            for order in Order.allCases {
                let center = UNUserNotificationCenter()
                let store = CampusReminderStore(center: center, defaults: UserDefaults())
                center.status = allowed ? .denied : .authorized
                await store.activate(account: "A")
                store.preferences.enabled = true
                store.add(exam)
                if order != .changedDuringRead { center.status = allowed ? .authorized : .denied }
                var later: Task<Void, Never>?
                var paused: CheckedContinuation<Void, Never>?
                center.afterSettings = {
                    center.status = allowed ? .authorized : .denied
                    if order == .viewFirst {
                        await store.refreshAuthorization()
                        return
                    }
                    center.afterSettings = { await withCheckedContinuation { paused = $0 } }
                    later = Task { @MainActor in await store.refreshAuthorization() }
                    while paused == nil { await Task.yield() }
                    if order == .cancelView { later?.cancel() }
                }
                await store.refreshPersonalSchedule()
                // A pending or cancelled view read cannot make apply use yesterday's permission.
                let authorizedAtApply = store.authorized
                paused?.resume()
                await later?.value
                precondition(authorizedAtApply == allowed && store.authorized == allowed,
                             "Permission must be current when apply makes its decision: \(order)")
                let expected = allowed ? [exam.candidate] : []
                precondition(center.actions == (allowed ? ["add"] : []) && center.pending.count == expected.count)
                precondition(store.upcoming == expected && store.history == expected && store.message == nil)
            }
        }
    }

    @MainActor static func checkRevocation(_ exam: CampusPersonalReminder) async {
        enum Phase: CaseIterable { case read, beforeAdd, afterAdd, scheduled }
        for phase in Phase.allCases {
            let center = UNUserNotificationCenter(), defaults = UserDefaults()
            let store = CampusReminderStore(center: center, defaults: defaults)
            await store.activate(account: "A")
            store.preferences.enabled = true
            store.add(exam)
            let unrelated = ["neu.reminder.B.other", "unrelated.notification"]
            for id in unrelated {
                center.pending[id] = .init(identifier: id, content: UNMutableNotificationContent(), trigger: nil)
            }
            let revoke: @MainActor () async -> Void = {
                center.afterRead = nil
                center.status = .denied
                await store.refreshAuthorization()
            }
            switch phase {
            case .read: center.afterRead = { await revoke() }
            case .beforeAdd: center.beforeAdd = { await revoke() }
            case .afterAdd: center.afterAdd = { await revoke() }
            case .scheduled: break
            }
            await store.refreshPersonalSchedule()
            if phase == .scheduled { await revoke() }
            precondition(!store.authorized && store.preferences.enabled && store.personal == [exam])
            precondition(Set(center.pending.keys) == Set(unrelated), "Revocation must only clear the active account")
            precondition(center.actions == (phase == .read ? [] : ["add", "remove"]),
                         "No new write may start after denial, and a late write must be removed")
            precondition(store.upcoming.isEmpty && store.history.allSatisfy(\.cancelled) && store.message == nil)
            center.beforeAdd = nil
            center.afterAdd = nil
            center.status = .authorized
            let reopened = CampusReminderStore(center: center, defaults: defaults)
            await reopened.activate(account: "A")
            precondition(reopened.upcoming.isEmpty && reopened.history.allSatisfy(\.cancelled) && reopened.personal == [exam])
            await reopened.refreshPersonalSchedule()
            precondition(reopened.upcoming == [exam.candidate] && reopened.history == [exam.candidate])
        }
    }

    @MainActor static func checkEnableOrder(_ exam: CampusPersonalReminder) async {
        enum Change: CaseIterable { case disable, revoke, reenable, switchBack, cancel, promptError }
        for change in Change.allCases {
            for duringPrompt in [true, false] where change != .promptError || duringPrompt {
                let center = UNUserNotificationCenter()
                let store = CampusReminderStore(center: center, defaults: UserDefaults())
                await store.activate(account: "A")
                store.add(exam)
                let interrupt: @MainActor () async -> Void = {
                    if change == .cancel { withUnsafeCurrentTask { $0?.cancel() }; return }
                    if change == .switchBack {
                        await store.activate(account: "B")
                        await store.activate(account: "A")
                    }
                    if change == .revoke { center.status = .denied; await store.refreshAuthorization() }
                    await store.setEnabled(false)
                    if change == .reenable { await store.setEnabled(true) }
                }
                if duringPrompt {
                    center.duringPrompt = {
                        await interrupt()
                        if change == .promptError { throw URLError(.timedOut) }
                    }
                } else { center.afterSettings = { await interrupt() } }
                await Task { @MainActor in await store.setEnabled(true) }.value
                await store.refreshPersonalSchedule()
                let enabled = change == .reenable
                precondition(store.preferences.enabled == enabled && store.message == nil,
                             "An obsolete enable must not overwrite the last toggle or publish an error")
                precondition(center.pending.count == (enabled ? 1 : 0) && store.personal == [exam])
            }
        }
    }
}
