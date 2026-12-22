extension RefreshTests {
    static func checkLifecycle() async {
        let scheduler = CampusBackgroundRefresh.shared, os = BGTaskScheduler.shared
        let context = Context(), store = context.reminders, repo = context.repository
        scheduler.configure(environment: context)
        KeychainWebSessionStore.owner = .init(sid: "A")
        KeychainWebSessionStore.sources = [.cg]
        PortalBrowser.cg = .init(assignments: [row("retry")], warnings: [])

        // Delivery consumes the previous request. Notification settings can arrive after expiry.
        events.removeAll()
        os.requests = []
        let activation = Callback(), first = BGAppRefreshTask()
        store.activation = activation
        os.deliver?(first)
        await until { activation.waiting != nil }
        await until { !os.requests.isEmpty }
        check(os.requests.count == 1, "renew the OS request before notification activation returns")
        first.expirationHandler?()
        store.activation = nil
        await Task.yield()
        check(await scheduler.run(manual: true), "expiry during activation must release the refresh slot before the callback")
        activation.resume()
        for _ in 0..<8 { await Task.yield() }
        check(events.filter { $0.hasPrefix("finish-") } == ["finish-false"] && events.filter { $0 == "cache-A" }.count == 1,
              "expired activation must not resume the old read or complete twice")

        events.removeAll()
        os.requests = []
        let immediate = BGAppRefreshTask()
        os.deliver?(immediate)
        immediate.expirationHandler?() // before the main actor has started the operation
        await until { !os.requests.isEmpty }
        check(events.filter { $0.hasPrefix("finish-") } == ["finish-false"] && !events.contains("read-cg-A") && os.requests.count == 1,
              "immediate expiration should renew an active account without starting the expired read")

        events.removeAll()
        store.authorized = true
        store.preferences.enabled = true
        let publication = Callback(), last = BGAppRefreshTask()
        publication.skip = 2 // portal update, assignment update, then the final reconciliation
        store.publication = publication
        os.requests = []
        os.deliver?(last)
        await until { publication.waiting != nil }
        last.expirationHandler?()
        store.publication = nil
        await until { !store.syncing }
        check(!store.syncing, "expiry during final reminder reconciliation releases the spinner")
        check(await scheduler.run(manual: true), "a suspended final notification callback must not block manual retry")
        publication.resume()
        for _ in 0..<8 { await Task.yield() }
        check(events.filter { $0.hasPrefix("finish-") } == ["finish-false"], "late reconciliation completes only once")

        events.removeAll()
        PortalBrowser.pauseNext = true
        let mixed = Task { await scheduler.run() }
        await until { PortalBrowser.paused != nil && events.contains("publish-A") }
        store.preferences.backgroundLearning = false
        scheduler.schedule()
        await until { events.contains("close") }
        await until { !store.syncing }
        check(!store.syncing, "finished reminders and a cancelled reader must not block the next sync")
        PortalBrowser.paused?.resume()
        PortalBrowser.paused = nil
        _ = await mixed.value
        events.removeAll()
        store.preferences.backgroundLearning = true
        PortalBrowser.pauseNext = true
        let toggled = Task { await scheduler.run() }
        await until { PortalBrowser.paused != nil && events.contains("publish-A") }
        store.preferences.backgroundLearning = false
        scheduler.schedule()
        store.preferences.backgroundLearning = true
        scheduler.schedule()
        await until { events.contains("close") && !store.syncing }
        check(store.message?.contains("请检查登录") != true, "a quick off/on must not turn an opt-out into a login failure")
        PortalBrowser.paused?.resume()
        PortalBrowser.paused = nil
        _ = await toggled.value
        store.preferences.enabled = false
        store.authorized = false

        events.removeAll()
        repo.resetForNewAccount()
        store.lastBackgroundAttempt = .distantPast
        PortalBrowser.pauseNext = true
        let old = Task { await scheduler.run(foreground: true) }
        await until { PortalBrowser.paused != nil }
        context.session.requestEpoch = UUID()
        scheduler.cancelObsoleteWork()
        repo.resetForNewAccount()
        check(await scheduler.run(foreground: true), "a cancelled attempt in the previous login must not cool down the new login")
        PortalBrowser.paused?.resume()
        PortalBrowser.paused = nil
        check(await old.value == false && events.filter { $0 == "cache-A" }.count == 1, "only the new epoch can publish")

        events.removeAll()
        repo.resetForNewAccount()
        store.lastBackgroundAttempt = .distantPast
        let recovery = Callback()
        context.session.startupValidationTask = Task { await recovery.suspend() }
        await until { recovery.waiting != nil }
        let recovering = Task { await scheduler.run(foreground: true) }
        for _ in 0..<32 { await Task.yield() }
        check(!events.contains("read-cg-A") && store.lastBackgroundAttempt == .distantPast,
              "wait for the existing login validation before reading the saved session or starting cooldown")
        recovery.resume()
        check(await recovering.value, "catch up after validation")
        context.session.startupValidationTask = nil

        events.removeAll()
        repo.resetForNewAccount()
        PortalBrowser.pauseNext = true
        let background = BGAppRefreshTask()
        os.requests = []
        os.deliver?(background)
        await until { PortalBrowser.paused != nil }
        let foreground = Task { await scheduler.run(foreground: true) }
        for _ in 0..<8 { await Task.yield() }
        check(events.filter { $0 == "read-cg-A" }.count == 1, "do not overlap two readers while a background request is live")
        background.expirationHandler?()
        await until { !store.syncing && repo.cgState != .loading || events.contains("cache-A") }
        check(await foreground.value && events.filter { $0 == "cache-A" }.count == 1,
              "if the background lease expires after activation, the still-active foreground retries stale work")
        PortalBrowser.paused?.resume()
        PortalBrowser.paused = nil
        for _ in 0..<8 { await Task.yield() }
        check(events.filter { $0.hasPrefix("finish-") } == ["finish-false"] && events.filter { $0 == "cache-A" }.count == 1,
              "the late background callback cannot publish over the retry")

        events.removeAll()
        repo.resetForNewAccount()
        store.lastBackgroundAttempt = .distantPast
        PortalBrowser.pauseNext = true
        let interrupted = Task { await scheduler.run(foreground: true) }
        await until { PortalBrowser.paused != nil }
        interrupted.cancel()
        await until { !store.syncing && repo.cgState != .loading }
        check(await scheduler.run(foreground: true), "returning from an interruption retries the cancelled catch-up")
        PortalBrowser.paused?.resume()
        PortalBrowser.paused = nil
        _ = await interrupted.value
        check(await scheduler.run(foreground: true) == false && events.filter { $0 == "cache-A" }.count == 1,
              "the interrupted run may neither write nor disable cooldown for subsequent attempts")

        events.removeAll()
        repo.resetForNewAccount()
        store.lastBackgroundAttempt = .distantPast
        PortalBrowser.cg = .init(assignments: [], warnings: ["offline"])
        PortalBrowser.pauseNext = true
        let losingNetwork = Task { await scheduler.run(foreground: true) }
        await until { PortalBrowser.paused != nil }
        context.session.networkAvailable = false
        PortalBrowser.paused?.resume()
        PortalBrowser.paused = nil
        check(await losingNetwork.value == false, "an interrupted platform did not produce fresh data")
        context.session.networkAvailable = true
        context.session.networkRevision += 1
        PortalBrowser.cg = .init(assignments: [row("reconnected")], warnings: [])
        check(await scheduler.run(foreground: true) && repo.cgReport?.assignments.first?.id == "reconnected",
              "the reconnect event must retry stale saved-session data even within the previous cooldown")

        events.removeAll()
        repo.resetForNewAccount()
        PortalBrowser.cg = .init(assignments: [], warnings: ["needs sign-in"])
        check(await scheduler.run(manual: true) == false, "failed manual read before re-login")
        check(await scheduler.run(foreground: true) == false && events.filter { $0 == "read-cg-A" }.count == 1,
              "a failed request still cools down within the same login and network")
        context.session.requestEpoch = UUID()
        repo.resetForNewAccount()
        PortalBrowser.cg = .init(assignments: [row("re-authenticated")], warnings: [])
        check(await scheduler.run(foreground: true) && repo.cgReport?.assignments.first?.id == "re-authenticated",
              "failure in a previous login must not block a retry after the same account signs in")

        events.removeAll()
        repo.resetForNewAccount()
        store.lastBackgroundAttempt = .distantFuture
        check(await scheduler.run(foreground: true), "a future attempt after a clock correction must not permanently block catch-up")

        events.removeAll()
        repo.resetForNewAccount()
        let login = Callback(), waitingLease = BGAppRefreshTask()
        context.session.recoveryTask = Task { await login.suspend(); return true }
        await until { login.waiting != nil }
        os.requests = []
        os.deliver?(waitingLease)
        await until { !os.requests.isEmpty }
        check(!events.contains("read-cg-A"), "schedule during recovery but wait to read")
        let expire = waitingLease.expirationHandler
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 { group.addTask { expire?() } }
        }
        for _ in 0..<8 { await Task.yield() }
        check(context.session.recoveryTask?.isCancelled == false, "expiration must not cancel shared session recovery")
        context.session.requestEpoch = UUID()
        context.session.recoveryTask = nil
        scheduler.cancelObsoleteWork()
        check(await scheduler.run(manual: true), "a new login can refresh while the previous recovery is suspended")
        login.resume()
        for _ in 0..<8 { await Task.yield() }
        check(events.filter { $0.hasPrefix("finish-") } == ["finish-false"] && events.filter { $0 == "cache-A" }.count == 1,
              "repeated expiry and late recovery must not finish twice or publish stale data")
    }
}
