import Foundation
import Observation
import WidgetKit

/// 业务仓储：视图只读这里。网络集中在 PortalClient，状态集中在这里。
/// 性能策略：
/// - 周课表按教学周缓存（weekCache），同周切换不重复打教务；
/// - 首页各接口并行拉取（async let），单接口失败不阻塞其它区块；
/// - 成绩整表缓存，仅手动/下拉强制刷新；
/// - 会话过期自动静默重登并重试一次。
// Declare checked Sendable here; composition binds protocols which inherit it in separate files.
@MainActor
@Observable
final class PortalRepository: Sendable {
    let planner = PlannerEventStore()
    let favorites = ServiceFavorites()
    let holidays = HolidayStore()
    let semesterSettings: SemesterSettings
    let systemCalendar = SystemCalendarBridge()
    let intelligence = CampusIntelligenceStore()
    private(set) var intelligenceAssignments: [IntelligenceAssignmentFact] = []
    @ObservationIgnored private var intelligenceAssignmentStamp: [Date?]?
    @ObservationIgnored private var intelligenceAssignmentSource: [IntelligenceAssignmentFact] = []
    @ObservationIgnored private var intelligenceAssignmentPartial = false
    @ObservationIgnored private var intelligenceNewsSource: [NewsItem] = []
    @ObservationIgnored private var intelligenceNewsFacts: [IntelligenceNewsFact] = []
    @ObservationIgnored private var intelligenceNewsReadAt: Date?
    let cardWebBridge = CardWebBridge()
    private var cardUsesWebKit = false
    private var cardBalanceRevision = UUID()
    private(set) var newsThumbnails: [String: Data] = [:]
    private var loadingNewsThumbnails: Set<String> = []
    private(set) var newsRevision = 0

    private let session: SessionStore

    private(set) var user: PortalUser?
    private(set) var dataCards: [DataCard] = []
    private(set) var apps: [PortalApp] = [] {
        didSet { serviceCategories = ServiceCatalog(apps: apps).categories }
    }
    private(set) var serviceCategories: [ServiceCategory] = []
    private(set) var news: [NewsItem] = []
    private(set) var todos: [TodoItem] = []
    private(set) var hotSearch: [String] = []
    private(set) var homeState: LoadState = .idle
    private(set) var usedOfflineFallback = false
    private(set) var todosUpdatedAt: Date?
    private(set) var newsUpdatedAt: Date?

    private var weekCache: [Date: [CourseOccurrence]] = [:]
    private var weekContentRevisions: [Date: Int] = [:]
    @ObservationIgnored private let scheduleSnapshots = ScheduleWeekCache()
    @ObservationIgnored private var savedTimetable = CampusScheduleCacheStore.Snapshot()
    private var savedTimetableRevision = 0
    private(set) var scheduleCacheWarning: String?
    private var weekUpdatedAt: [Date: Date] = [:]
    private(set) var weekStates: [Date: LoadState] = [:]
    private var weekTasks: [Date: Task<Void, Never>] = [:]
    private var weekRequests: [Date: UUID] = [:]
    @ObservationIgnored private var weekReaders: [Date: [UUID: Set<String>]] = [:]
    // Compatibility for fixture callers; views use displayWeekState(starting:).
    private(set) var weekState: LoadState = .idle
    @ObservationIgnored private var homeTask: Task<Void, Never>?
    private var homeRequestID = UUID()
    private var homeUpdatedAt: Date?
    @ObservationIgnored private var hotSearchTask: Task<Void, Never>?
    private var hotSearchReadAt: Date?

    private var gradesCache: [GradeSemester]?
    private(set) var gradesUpdatedAt: Date?
    private var gradeRequestID = 0
    private(set) var gradesState: LoadState = .idle
    private(set) var gradesWarning: String?

    // 教务查询只在当前账号 / epoch 的内存中缓存，不落盘、不回退演示值。
    private var academicCache: [AcademicQueryKey: AcademicQueryPayload] = [:]
    private var academicStates: [AcademicQueryKey: LoadState] = [:]
    private var academicDates: [AcademicQueryKey: Date] = [:]
    private var academicWarnings: [AcademicQueryKey: String] = [:]
    private var academicTasks: [AcademicQueryKey: Task<Void, Never>] = [:]
    private var academicRequests: [AcademicQueryKey: UUID] = [:]
    private var academicWaiters: [AcademicQueryKey: Set<UUID>] = [:]
    private var academicPageCache: AcademicPageSnapshot?
    private var academicPlanPages: [String: AcademicPageSnapshot] = [:]
    private(set) var academicServices: [AcademicServiceItem] = []
    private(set) var academicServicesState: LoadState = .idle
    private(set) var academicServicesError: String?
    private var academicServicesRequest = UUID()
    private var academicExamCache: [String: [AcademicExam]] = [:]
    private var academicExamRevision = 0
    private var academicExamStates: [String: LoadState] = [:]
    private var academicExamDates: [String: Date] = [:]
    private var academicExamErrors: [String: String] = [:]
    private var academicExamRequests: [String: UUID] = [:]
    @ObservationIgnored private var examCalendarRequest = UUID()
    private var academicExamTasks: [String: Task<Void, Never>] = [:]

    private(set) var cgReport: CGAssignmentReport?
    private(set) var cgState: LoadState = .idle
    private(set) var cgUpdatedAt: Date?
    private var cgReportChangedAt: Date?
    private var cgRequestID = UUID()
    private var cgBrowser: PortalBrowser?
    private(set) var assignmentReports: [LearningPlatform: LearningAssignmentReport] = [:]
    private(set) var assignmentSections: [LearningPlatform: [LearningAssignmentSection]] = [:]
    private(set) var assignmentCacheWarning: String?
    private(set) var assignmentStates: [LearningPlatform: LoadState] = [:]
    private(set) var assignmentUpdatedAt: [LearningPlatform: Date] = [:]
    private var assignmentRequests: [LearningPlatform: UUID] = [:]
    private var assignmentBrowsers: [LearningPlatform: PortalBrowser] = [:]
    private var moocTask: Task<LearningAssignmentReport, Error>?
    // Only an interactive read may be retried through the interactive login flow.
    private var savedSessionReads: Set<LearningPlatform> = []
    private(set) var campusOverride: Campus?
    var suggestedCampus: Campus? { Campus.inferred(from: session.user?.department ?? "") }
    var campus: Campus { campusOverride ?? suggestedCampus ?? .nanhu }

    func setCampusOverride(_ value: Campus?) {
        campusOverride = value
        if let account = loadedForSID, !account.isEmpty {
            UserDefaults.standard.set(value?.rawValue, forKey: "lumen.campus." + account)
        }
    }

    // MARK: 一卡通 / 网费 / 电费

    private(set) var cardBalance: CardBalance?
    private(set) var cardState: LoadState = .idle
    private(set) var cardWarning: String?
    private(set) var cardUpdatedAt: Date?
    private(set) var billsYear: Int = Calendar.current.component(.year, from: Date())
    private(set) var billsMonth: Int = Calendar.current.component(.month, from: Date())
    private(set) var cardBills: [CardBill] = []
    private(set) var billTruncated = false
    private(set) var billsState: LoadState = .idle
    private(set) var billsWarning: String?
    private(set) var billsUpdatedAt: Date?
    private var billsCache: [String: [CardBill]] = [:]
    private var billsDates: [String: Date] = [:]
    private var truncatedCache: [String: Bool] = [:]
    private var billsRequestID = UUID()
    private(set) var netInfo: NetUsageInfo?
    private(set) var netState: LoadState = .idle
    private(set) var netUpdatedAt: Date?
    private(set) var electricInfo: ElectricInfo?
    private(set) var electricState: LoadState = .idle
    private(set) var electricUpdatedAt: Date?
    private(set) var netWarning: String?
    private(set) var electricWarning: String?
    private var cardTask: Task<Void, Never>?
    private var netTask: Task<Void, Never>?
    private var electricTask: Task<Void, Never>?
    private var cardRequestID = UUID()
    private var netRequestID = UUID()
    private var electricRequestID = UUID()
    private var walletAccessTask: Task<Void, Never>?
    private var walletAccessID = UUID()
    private var electricRoom = ""
    private(set) var electricRoomHistory: [String] = []
    private struct ElectricSnapshot {
        let info: ElectricInfo
        let updatedAt: Date
    }
    private var electricCache: [ElectricRoomKey: ElectricSnapshot] = [:]

    private static let monthFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM"
        return f
    }()

    /// 房间码只属于已确认账号；不迁移无法确认归属的旧设备共享值。
    var electricRoomCode: String {
        get { electricRoom }
        set {
            guard let context = requestContext else { return }
            let room = ElectricRoomKey.normalize(newValue)
            guard room.isEmpty || ElectricRoomKey.isValid(room) else { return }
            guard room != electricRoom else { return }
            electricTask?.cancel()
            electricTask = nil
            electricRequestID = UUID()
            electricRoom = room
            UserDefaults.standard.set(room, forKey: "lumen.electric.room." + context.account)
            let cached = electricCache[ElectricRoomKey(account: context.account, room: room)]
            electricInfo = cached?.info
            electricUpdatedAt = cached?.updatedAt
            electricWarning = nil
            electricState = cached == nil ? .idle : .loaded
        }
    }

    private var monthKey: String { Self.monthFormatter.string(from: Calendar.current.date(from: DateComponents(year: billsYear, month: billsMonth))!) }

    private var accountGeneration = UUID()
    private var loadedForSID: String?
    private var loadedForEpoch: UUID?
    private static let widgetPreferenceKey = "lumen.widgets.sharing-account"
    private var widgetSharingOwner = UserDefaults.standard.string(forKey: PortalRepository.widgetPreferenceKey)
    @ObservationIgnored private var widgetPublishTask: Task<Void, Never>?
    private(set) var widgetSharingError: String?

    private var widgetAccount: String? {
        guard session.phase == .loggedIn, let account = currentAccountKey else { return nil }
        return CampusReminderStore.key(account)
    }

    var widgetSharingEnabled: Bool {
        guard let widgetSharingOwner, let widgetAccount else { return false }
        return widgetSharingOwner == widgetAccount
    }
    private var requestContext: RepositoryRequestContext? {
        guard hasCurrentLiveActivityAccount, let account = loadedForSID,
              loadedForEpoch == session.requestEpoch else { return nil }
        return RepositoryRequestContext(account: account, epoch: session.requestEpoch, generation: accountGeneration)
    }
    private func isCurrent(_ context: RepositoryRequestContext) -> Bool {
        session.phase == .loggedIn && loadedForSID == context.account && loadedForEpoch == context.epoch
            && context.matches(account: currentAccountKey, epoch: session.requestEpoch, generation: accountGeneration)
    }
    /// Bind a presented editor to the account and session that opened it, not the one active at Save.
    func plannerEventWriter() -> ((PlannerEvent) -> PlannerEventStore.SaveResult)? {
        plannerWriter(replacing: nil)
    }

    /// Consult only the existing session's snapshot. Editing a date never triggers a new sync.
    func plannerConflictCheck() -> (PlannerEvent) -> [String] {
        let context = requestContext
        return { [weak self] event in
            guard let self, let context, self.isCurrent(context), let date = PortalDate.day(event.dateIso) else { return [] }
            let sunday = Semester.weekStart(of: Semester.displayWeekNumber(containing: date))
            return PlannerConflict.matches(event, courses: self.displayWeekOccurrences(starting: sunday),
                                           system: self.systemCalendar.agenda)
        }
    }

    func plannerWriter(replacing original: PlannerEvent?) -> ((PlannerEvent) -> PlannerEventStore.SaveResult)? {
        guard let context = requestContext else { return nil }
        return { [weak self] event in
            guard let self, self.isCurrent(context) else { return .sessionChanged }
            guard self.planner.isActive(for: context.account) else { return .storageUnavailable }
            if let original { return self.planner.replace(original, with: event) }
            return self.planner.add(event) ? .saved : .storageUnavailable
        }
    }

    private var currentAccountKey: String? {
        guard let user = session.user else { return nil }
        let key = user.sid.isEmpty ? user.uid : user.sid
        return key.isEmpty ? nil : key
    }
    var hasCurrentLiveActivityAccount: Bool {
        loadedForEpoch == session.requestEpoch
            && LiveActivityDataPolicy.accountMatches(current: currentAccountKey, loaded: loadedForSID,
                                                      authenticated: session.phase == .loggedIn)
    }
    private var appsLoaded = false
    private var appsLoading = false
    private var appsTask: Task<Bool, Never>?
    private var appsRequestID = UUID()
    private var appsUpdatedAt: Date?

    init(session: SessionStore, semesterSettings: SemesterSettings = .shared) {
        self.session = session
        self.semesterSettings = semesterSettings
        session.onSessionScopeInvalidated = { [weak self] in
            self?.planner.activate(account: nil)
            self?.moocTask?.cancel()
            self?.cgBrowser?.close()
            self?.assignmentBrowsers.values.forEach { $0.close() }
            self?.withdrawWidgetSnapshot()
        }
    }

    var ecodeEntryURL: URL { ServiceCatalog(apps: apps).ecodeURL }

    private var intelligenceAssignmentDates: [Date?] {
        [cgReportChangedAt ?? cgUpdatedAt, assignmentUpdatedAt[.mooc], assignmentUpdatedAt[.chaoxing]]
    }
    func intelligenceRefreshKey(now: Date, foreground: Bool) -> CampusIntelligenceRefreshKey {
        .init(epoch: session.requestEpoch, loadedEpoch: loadedForEpoch,
              stamps: intelligenceAssignmentDates + [newsUpdatedAt], preferences: intelligence.preferences,
              available: intelligence.available, foreground: foreground, minute: Int(now.timeIntervalSince1970 / 60))
    }
    func intelligenceDigest(for feature: CampusIntelligenceFeature) -> CampusIntelligenceStore.Digest? {
        guard hasCurrentLiveActivityAccount else { return nil }
        return intelligence.digest(for: feature)
    }
    func refreshIntelligenceSummaries(now: Date) async {
        guard intelligence.available, intelligence.preferences.enabled else { return }
        await ensureLoadedForCurrentUser()
        guard let context = requestContext, !Task.isCancelled else { return }
        if intelligence.canUse(.assignments) {
            if intelligenceAssignmentStamp != intelligenceAssignmentDates {
                let source = LiveActivityAssignments(cg: cgReport, reports: assignmentReports)
                intelligenceAssignmentSource = source.pending.compactMap { item in
                    item.deadline.map { IntelligenceAssignmentFact(id: item.id, title: item.title, platform: item.platform, deadline: $0) }
                }
                intelligenceAssignmentPartial = source.hasUnreadData || source.loadedPlatformCount < LearningPlatform.allCases.count
                intelligenceAssignmentStamp = intelligenceAssignmentDates
            }
            let due = CampusIntelligenceInput.dueSoon(intelligenceAssignmentSource, now: now)
            if intelligenceAssignments != due { intelligenceAssignments = due }
            intelligence.request(.assignments(due, partial: intelligenceAssignmentPartial, now: now), for: .assignments)
        } else { intelligence.clear(.assignments); intelligenceAssignments = [] }
        guard intelligence.canUse(.news), newsUpdatedAt != nil, !news.isEmpty else { intelligence.clear(.news); return }
        var seenNews = Set<String>()
        let recent = news.enumerated().sorted {
            $0.element.date == $1.element.date ? $0.offset < $1.offset : $0.element.date > $1.element.date
        }.map(\.element).filter { seenNews.insert($0.id).inserted }.prefix(5).map { $0 }
        if recent != intelligenceNewsSource || intelligenceNewsReadAt.map({ now.timeIntervalSince($0) >= 900 }) != false {
            var facts: [IntelligenceNewsFact] = []
            for (index, item) in recent.enumerated() {
                let text = index < 3 ? await session.client.fetchNewsSummaryText(item) : ""
                guard isCurrent(context), !Task.isCancelled, intelligence.canUse(.news) else { return }
                facts.append(IntelligenceNewsFact(title: item.title, date: item.date, text: text))
            }
            intelligenceNewsSource = recent; intelligenceNewsFacts = facts; intelligenceNewsReadAt = now
        }
        guard isCurrent(context), !Task.isCancelled else { return }
        intelligence.request(.news(intelligenceNewsFacts), for: .news)
    }

    // MARK: - 会话恢复

    /// 登录用户变化时清空缓存，避免串号。
    func ensureLoadedForCurrentUser() async {
        if session.phase == .loggedIn { _ = await session.ensureIdentity() }
        // Identity loading may suspend: capture the account only after it returns.
        let sid = currentAccountKey ?? ""
        let epoch = session.requestEpoch
        planner.activate(account: session.phase == .loggedIn ? sid : nil)
        guard loadedForSID != sid || loadedForEpoch != epoch else { return }
        accountGeneration = UUID()
        intelligence.reset()
        intelligenceAssignments = []; intelligenceAssignmentStamp = nil; intelligenceAssignmentSource = []
        intelligenceNewsSource = []; intelligenceNewsFacts = []; intelligenceNewsReadAt = nil
        homeTask?.cancel(); homeTask = nil
        homeRequestID = UUID(); homeUpdatedAt = nil
        hotSearchTask?.cancel(); hotSearchTask = nil
        hotSearchReadAt = nil
        appsTask?.cancel()
        appsTask = nil
        appsRequestID = UUID()
        appsLoading = false
        appsUpdatedAt = nil
        cardTask?.cancel(); cardTask = nil
        netTask?.cancel(); netTask = nil
        electricTask?.cancel(); electricTask = nil
        walletAccessTask?.cancel(); walletAccessTask = nil
        cardRequestID = UUID(); netRequestID = UUID(); electricRequestID = UUID()
        walletAccessID = UUID()
        cardBalanceRevision = UUID()
        electricRoom = sid.isEmpty ? "" : ElectricRoomKey.normalize(UserDefaults.standard.string(forKey: "lumen.electric.room." + sid) ?? "")
        electricRoomHistory = sid.isEmpty ? [] : ElectricRoomKey.recentRooms(selecting: "", in: UserDefaults.standard.stringArray(forKey: "lumen.electric.history." + sid) ?? [])
        electricCache.removeAll()
        netWarning = nil
        electricWarning = nil
        campusOverride = UserDefaults.standard.string(forKey: "lumen.campus." + sid).flatMap(Campus.init(rawValue:))
        cardWebBridge.reset()
        cardUsesWebKit = false
        newsThumbnails = [:]
        loadingNewsThumbnails = []
        dataCards = []
        apps = ServiceCatalog.merging([DemoData.apps, cachedApps(account: sid)])
        appsLoaded = false
        news = []
        todos = []
        todosUpdatedAt = nil; newsUpdatedAt = nil
        academicServices = []; academicServicesState = .idle; academicServicesError = nil; academicServicesRequest = UUID()
        academicExamCache = [:]; academicExamStates = [:]; academicExamDates = [:]; academicExamErrors = [:]; academicExamRequests = [:]
        for task in academicExamTasks.values { task.cancel() }
        academicExamTasks.removeAll()
        academicExamRevision = 0
        savedTimetable = .init()
        scheduleCacheWarning = nil
        hotSearch = []
        weekCache.removeAll()
        weekContentRevisions.removeAll()
        scheduleSnapshots.removeAll()
        weekUpdatedAt.removeAll()
        for task in weekTasks.values { task.cancel() }
        weekTasks.removeAll()
        weekRequests.removeAll()
        weekReaders.removeAll()
        weekStates.removeAll()
        gradesCache = nil
        gradesUpdatedAt = nil
        gradeRequestID += 1
        gradesWarning = nil
        for task in academicTasks.values { task.cancel() }
        academicTasks.removeAll()
        academicRequests.removeAll()
        academicWaiters.removeAll()
        academicCache.removeAll()
        academicStates.removeAll()
        academicDates.removeAll()
        academicWarnings.removeAll()
        academicPageCache = nil
        academicPlanPages = [:]
        cgRequestID = UUID()
        cgBrowser?.webView.stopLoading()
        cgBrowser = nil
        cgReport = nil
        cgState = .idle
        cgUpdatedAt = nil
        cgReportChangedAt = nil
        assignmentRequests = [:]
        savedSessionReads = []
        moocTask?.cancel()
        moocTask = nil
        for browser in assignmentBrowsers.values { browser.webView.stopLoading() }
        assignmentBrowsers = [:]
        assignmentReports = [:]
        assignmentSections = [:]
        assignmentCacheWarning = nil
        assignmentStates = [:]
        assignmentUpdatedAt = [:]
        cardBalance = nil
        cardWarning = nil
        cardUpdatedAt = nil
        cardBills = []
        billsCache.removeAll()
        billsDates.removeAll()
        billsWarning = nil
        billsUpdatedAt = nil
        truncatedCache.removeAll()
        netInfo = nil
        netUpdatedAt = nil
        electricInfo = nil
        electricUpdatedAt = nil
        cardState = .idle
        billsState = .idle
        netState = .idle
        electricState = .idle
        homeState = .idle
        weekState = .idle
        gradesState = .idle
        usedOfflineFallback = false
        user = session.user
        favorites.activate(account: sid, apps: apps)
        holidays.activate(account: sid)
        systemCalendar.activate(account: sid)
        semesterSettings.activate(account: sid)
        loadedForSID = sid
        loadedForEpoch = epoch
        if !sid.isEmpty, let saved = CampusScheduleCacheStore(account: sid).load() {
            savedTimetable = saved
            for (day, week) in saved.weeks {
                guard let date = PortalDate.day(day) else { continue }
                weekCache[date] = week.occurrences
                weekUpdatedAt[date] = week.updatedAt
                weekStates[date] = .loaded
            }
            for (term, exams) in saved.exams {
                academicExamCache[term] = exams.entries
                academicExamDates[term] = exams.updatedAt
                academicExamStates[term] = .loaded
            }
        }
        if !sid.isEmpty, let cached = AssignmentCacheStore(account: sid).load() {
            cgReport = cached.cg
            cgUpdatedAt = cached.cgUpdatedAt
            if cached.cg != nil { cgState = .loaded }
            assignmentReports = cached.reports
            assignmentUpdatedAt = cached.updatedAt
            for (platform, report) in cached.reports {
                assignmentSections[platform] = report.sections(for: platform)
                assignmentStates[platform] = .loaded
            }
        }
        enqueueWidgetSnapshotPublication()
    }

    /// 会话过期 → 静默重登 → 重试一次。
    private func withRecovery<T>(retryInterruptedRequest: Bool = true, _ operation: () async throws -> T) async throws -> T {
        let generation = accountGeneration
        let epoch = session.requestEpoch
        let account = currentAccountKey
        func checkRequest() throws {
            try Task.checkCancellation()
            // A pending identity may bind once inside the same session epoch.
            // Confirmed identities may never change, including A → B → A.
            guard generation == accountGeneration, epoch == session.requestEpoch,
                  account == nil || account == currentAccountKey else {
                throw CancellationError()
            }
        }
        await session.waitForRecovery()
        do {
            try checkRequest()
            let value = try await operation()
            try checkRequest()
            return value
        } catch {
            try checkRequest()
            if NetworkError.isCancellation(error) {
                guard retryInterruptedRequest else { throw error }
                await session.waitForRecovery()
                try checkRequest()
                let value = try await operation()
                try checkRequest()
                return value
            }
            let authenticationRequired = (error as? PortalAPIError)?.requiresAuthentication == true
                || (error as? NetworkError)?.isSessionExpired == true
            if authenticationRequired {
                guard await session.silentRelogin(authenticationRequired: true) else { throw error }
                try checkRequest()
                user = session.user
                let value = try await operation()
                try checkRequest()
                return value
            }
            throw error
        }
    }

    /// 单接口拉取，失败返回 nil（由调用方决定是否回退演示数据）。
    private func run<T>(_ operation: () async throws -> T) async -> T? {
        do {
            return try await withRecovery(operation)
        } catch {
            return nil
        }
    }

    // MARK: - 首页

    /// Retry resources that failed or were still loading on the previous path.
    /// Successful account-owned values remain visible while replacement reads run.
    func recoverAfterNetworkChange() async {
        await ensureLoadedForCurrentUser()
        guard let context = requestContext, session.networkAvailable, !Task.isCancelled else { return }
        func interrupted(_ state: LoadState) -> Bool {
            if case .failed = state { return true }
            return state == .loading
        }
        var work: [Task<Void, Never>] = []
        if interrupted(homeState) {
            homeRequestID = UUID(); homeTask?.cancel(); homeTask = nil
            work.append(Task { await self.refreshHome(force: true) })
        }
        if !appsLoaded || appsLoading {
            appsRequestID = UUID(); appsTask?.cancel(); appsTask = nil; appsLoading = false
            work.append(Task { _ = await self.loadAppsIfNeeded(force: true) })
        }
        if interrupted(cardState) || cardWarning != nil { work.append(Task { await self.loadCardBalance(force: true) }) }
        if interrupted(netState) || netWarning != nil { work.append(Task { await self.loadNetInfo(force: true) }) }
        if interrupted(electricState) || electricWarning != nil { work.append(Task { await self.loadElectric(force: true) }) }
        if interrupted(billsState) {
            let year = billsYear, month = billsMonth
            work.append(Task { await self.loadBills(year: year, month: month, force: true) })
        }
        walletAccessID = UUID(); walletAccessTask?.cancel(); walletAccessTask = nil
        for (week, state) in weekStates where interrupted(state) {
            weekRequests[week] = UUID()
            weekReaders[week] = nil
            weekTasks.removeValue(forKey: week)?.cancel()
            work.append(Task { await self.loadWeek(containing: week, force: true) })
        }
        if interrupted(gradesState) || gradesWarning != nil {
            gradeRequestID += 1; gradesState = gradesCache == nil ? .idle : .loaded
            work.append(Task { await self.loadGrades(force: true) })
        }
        for (key, state) in academicStates where interrupted(state) || academicWarnings[key] != nil {
            work.append(Task { await self.loadAcademicQuery(key, force: true) })
        }
        if interrupted(cgState), !savedSessionReads.contains(.cg) {
            cgRequestID = UUID(); cgBrowser?.close(); cgBrowser = nil; cgState = .idle
            work.append(Task { await self.loadCGAssignments(force: true) })
        }
        for (platform, state) in assignmentStates where interrupted(state) && !savedSessionReads.contains(platform) {
            assignmentRequests[platform] = UUID(); assignmentBrowsers[platform]?.close(); assignmentBrowsers[platform] = nil
            if platform == .mooc { moocTask?.cancel(); moocTask = nil }
            assignmentStates[platform] = .idle
            work.append(Task { await self.loadAssignments(platform, force: true) })
        }
        let tasks = work
        await withTaskCancellationHandler {
            for task in tasks { await task.value }
        } onCancel: { for task in tasks { task.cancel() } }
        guard isCurrent(context), !Task.isCancelled else { return }
        session.persistWebSession()
    }

    func refreshHome(force: Bool = false) async {
        await ensureLoadedForCurrentUser()
        guard let context = requestContext, !Task.isCancelled else { return }
        if let homeTask { await homeTask.value; return }
        if !force, DataFreshness.isFresh(homeUpdatedAt, for: DataFreshness.home) { return }
        let request = UUID()
        homeRequestID = request
        let previousState = homeState == .loading ? LoadState.idle : homeState
        homeState = .loading
        let task = Task { @MainActor in
            defer {
                if self.isCurrent(context), self.homeRequestID == request { self.homeTask = nil }
            }
            let anySuccess = await self.readHomeSections(context: context, request: request, force: force)
            guard self.isCurrent(context), self.homeRequestID == request else { return }
            guard !Task.isCancelled else { self.homeState = previousState; return }
            if anySuccess { self.homeUpdatedAt = Date() }
            self.user = self.session.user
            self.usedOfflineFallback = !anySuccess
            self.homeState = anySuccess ? .loaded : .failed("门户接口不可用，正在展示离线演示数据")
        }
        homeTask = task
        await task.value
    }

    private enum HomeSection: Sendable {
        case cards([DataCard]?), apps(Bool), news([NewsItem]?), todos([TodoItem]?)
    }

    private func readHomeSections(context: RepositoryRequestContext, request: UUID, force: Bool) async -> Bool {
        await withTaskGroup(of: HomeSection.self) { group in
            group.addTask { @MainActor in .cards(await self.run { try await self.session.client.fetchDataCards() }) }
            group.addTask { @MainActor in .apps(await self.loadAppsIfNeeded(force: force)) }
            group.addTask { @MainActor in .news(await self.run { try await self.session.client.fetchNews() }) }
            group.addTask { @MainActor in .todos(await self.run { try await self.session.client.fetchTodos() }) }

            var anySuccess = false
            for await section in group {
                guard isCurrent(context), homeRequestID == request, !Task.isCancelled else {
                    group.cancelAll()
                    return false
                }
                switch section {
                case .cards(let value?):
                    if dataCards != value { dataCards = value }
                    anySuccess = true
                case .apps(let loaded):
                    anySuccess = anySuccess || loaded
                case .news(let value?):
                    if news != value { news = value }
                    newsUpdatedAt = Date()
                    let visibleIDs = Set(value.prefix(3).map(\.id))
                    newsThumbnails = newsThumbnails.filter { visibleIDs.contains($0.key) && !$0.value.isEmpty }
                    newsRevision &+= 1
                    anySuccess = true
                case .news(nil):
                    if news.isEmpty { news = DemoData.news }
                case .todos(let value?):
                    if todos != value { todos = value }
                    todosUpdatedAt = Date()
                    anySuccess = true
                case .cards(nil), .todos(nil):
                    break
                }
            }
            return anySuccess
        }
    }

    func dataCardURL(_ card: DataCard) -> URL {
        if card.name.contains("电费") || card.name.contains("电量") { return CampusPaymentEntry.electricity }
        if card.name.contains("校园卡") || card.name.contains("一卡通") { return CampusPaymentEntry.cardRecharge }
        if let url = PortalLink.resolve(card.destination) { return url }
        if card.name.contains("卡") && (card.name.contains("余额") || card.name.contains("补助")) { return CampusPaymentEntry.cardRecharge }
        let terms: [String]
        if card.name.contains("图书") || card.name.contains("借阅") { terms = ["图书馆"] }
        else if card.name.contains("网费") || card.name.contains("流量") { terms = ["网络计费", "网费"] }
        else if card.name.contains("成绩") || card.name.contains("学分") || card.name.contains("绩点") { terms = ["教务系统（新）", "教务系统"] }
        else { terms = [card.name] }
        if let app = apps.first(where: { app in terms.contains { app.name.contains($0) } }), let url = PortalLink.resolve(app.entryUrl()) { return url }
        return URL(string: PortalClient.portalBase)!
    }

    func loadNewsThumbnail(_ item: NewsItem) async {
        guard newsThumbnails[item.id] == nil, !loadingNewsThumbnails.contains(item.id) else { return }
        let generation = accountGeneration
        loadingNewsThumbnails.insert(item.id)
        defer { if generation == accountGeneration { loadingNewsThumbnails.remove(item.id) } }
        let data = await session.client.fetchNewsThumbnail(item)
        guard generation == accountGeneration, !Task.isCancelled else { return }
        newsThumbnails[item.id] = data ?? Data()
    }

    func applyCardBalance(_ balance: CardBalance) {
        guard requestContext != nil else { return }
        cardTask?.cancel()
        cardTask = nil
        cardRequestID = UUID()
        cardBalanceRevision = UUID()
        cardUsesWebKit = true
        cardBalance = balance
        cardState = .loaded
        cardWarning = nil
        cardUpdatedAt = Date()
        session.persistWebSession()
    }

    private func cardBalanceWithWebRecovery() async throws -> CardBalance {
        guard let context = requestContext else { throw CancellationError() }
        if cardUsesWebKit { return try await cardWebBridge.balance(client: session.client) }
        do { return try await session.client.fetchCardBalance() }
        catch {
            if NetworkError.isCancellation(error) || Task.isCancelled || !isCurrent(context) { throw CancellationError() }
            let balance = try await cardWebBridge.balance(client: session.client)
            try Task.checkCancellation()
            guard isCurrent(context) else { throw CancellationError() }
            cardUsesWebKit = true
            return balance
        }
    }

    /// 首页和服务页共享同一目录任务；单个等待者取消不取消其它页面的读取。
    @discardableResult
    func loadAppsIfNeeded(force: Bool = false) async -> Bool {
        await ensureLoadedForCurrentUser()
        guard let context = requestContext, !Task.isCancelled else { return false }
        if let task = appsTask { return await task.value }
        if !force, appsLoaded, DataFreshness.isFresh(appsUpdatedAt, for: DataFreshness.apps) { return true }
        let request = UUID()
        appsRequestID = request
        appsLoading = true
        let task = Task { @MainActor in
            defer {
                if self.isCurrent(context), request == self.appsRequestID {
                    self.appsLoading = false
                    self.appsTask = nil
                }
            }
            let value = await self.run { try await self.session.client.fetchApps() }
            guard self.isCurrent(context), request == self.appsRequestID, !Task.isCancelled else { return false }
            guard let value else { return false }
            let merged = ServiceCatalog.merging([self.apps, value])
            if self.apps != merged {
                self.apps = merged
                self.saveAppsCache(account: context.account)
            }
            self.appsLoaded = true
            self.appsUpdatedAt = Date()
            return true
        }
        appsTask = task
        return await task.value
    }

    /// Explicit ownership prevents a late result from saving under the new user.
    private func cachedApps(account: String) -> [PortalApp] {
        guard !account.isEmpty, let data = UserDefaults.standard.data(forKey: "lumen.apps." + account) else { return [] }
        return (try? JSONDecoder().decode([PortalApp].self, from: data)) ?? []
    }

    private func saveAppsCache(account: String) {
        guard !account.isEmpty, let data = try? JSONEncoder().encode(apps) else { return }
        UserDefaults.standard.set(data, forKey: "lumen.apps." + account)
    }

    func loadHotSearchIfNeeded(force: Bool = false) async {
        await ensureLoadedForCurrentUser()
        guard let context = requestContext, !Task.isCancelled else { return }
        if let hotSearchTask { await hotSearchTask.value; return }
        if !force, DataFreshness.isFresh(hotSearchReadAt, for: DataFreshness.home) { return }
        let task = Task { @MainActor in
            defer { if self.isCurrent(context) { self.hotSearchTask = nil } }
            let value = await self.run { try await self.session.client.fetchHotSearch() }
            guard self.isCurrent(context), !Task.isCancelled else { return }
            self.hotSearchReadAt = Date()
            if let value { self.hotSearch = value }
            else if self.hotSearch.isEmpty { self.hotSearch = DemoData.hotSearch }
        }
        hotSearchTask = task
        await task.value
    }

    // MARK: - 课表

    /// 拉取某天所在教学周；命中缓存直接返回，不重复请求教务。
    /// 同一周已有在途加载时等待其完成，避免快速翻周时请求被吞掉。
    func loadWeek(containing date: Date, force: Bool = false, keeping protected: Set<String> = []) async {
        let epoch = session.requestEpoch
        await ensureLoadedForCurrentUser()
        guard let context = requestContext, context.epoch == epoch, !Task.isCancelled else { return }
        let weekStart = LiveActivityDataPolicy.portalWeekStart(for: date)
        if let task = weekTasks[weekStart], !task.isCancelled, let request = weekRequests[weekStart] {
            await waitForWeek(task, week: weekStart, request: request, keeping: protected)
            return
        }
        if !force, weekCache[weekStart] != nil { return }
        let request = UUID()
        weekRequests[weekStart] = request
        weekReaders[weekStart] = [:]
        let previousState = weekStates[weekStart] ?? .idle
        weekStates[weekStart] = .loading
        let task = Task { @MainActor in
            defer {
                if self.isCurrent(context), self.weekRequests[weekStart] == request {
                    self.weekTasks[weekStart] = nil
                    self.weekReaders[weekStart] = nil
                }
            }
            do {
                let list = try await self.withRecovery { try await self.session.client.fetchWeek(anyDayInWeek: date) }
                try Task.checkCancellation()
                guard self.isCurrent(context), self.weekRequests[weekStart] == request else { return }
                if self.weekCache[weekStart] != list {
                    self.weekCache[weekStart] = list
                    self.weekContentRevisions[weekStart, default: 0] &+= 1
                }
                self.weekUpdatedAt[weekStart] = Date()
                self.weekStates[weekStart] = .loaded
                self.saveTimetableWeek(weekStart, occurrences: list)
                self.enqueueWidgetSnapshotPublication()
            } catch {
                guard self.isCurrent(context), self.weekRequests[weekStart] == request else { return }
                if NetworkError.isCancellation(error) || Task.isCancelled {
                    self.weekStates[weekStart] = previousState == .loading ? .idle : previousState
                } else {
                    // Keep cached events but never disguise a failed refresh as success.
                    self.weekStates[weekStart] = .failed(NetworkError.from(error).message)
                }
            }
        }
        weekTasks[weekStart] = task
        await waitForWeek(task, week: weekStart, request: request, keeping: protected)
    }

    /// The overview, home page and timetable may all be waiting on one request.
    /// Stop the underlying read only after its final consumer has cancelled.
    private func waitForWeek(_ task: Task<Void, Never>, week: Date, request: UUID, keeping keys: Set<String>) async {
        let reader = UUID()
        weekReaders[week, default: [:]][reader] = keys
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { @MainActor in
                guard self.weekRequests[week] == request else { return }
                self.weekReaders[week]?[reader] = nil
                if self.weekReaders[week]?.isEmpty == true { task.cancel() }
            }
        }
    }

    /// 某教学周（周日开始）的门户事件；无缓存返回 nil。
    func portalOccurrences(weekStarting weekStart: Date) -> [CourseOccurrence]? {
        weekCache[weekStart].map { holidays.apply($0) }
    }

    func loadDisplayWeek(starting sunday: Date, force: Bool = false) async {
        let first = Calendar.current.date(byAdding: .day, value: 1, to: sunday)!
        let end = Calendar.current.date(byAdding: .day, value: 8, to: sunday)!
        guard await loadSchedule(from: first, to: end, force: force, refreshSince: Date().addingTimeInterval(-1800)) else { return }
        weekState = displayWeekState(starting: sunday)
    }

    func loadTimetable(starting sunday: Date, force: Bool = false) async {
        async let exams: Void = loadTimetableTerms(week: Semester.weekNumberOf(sunday), force: force)
        await loadDisplayWeek(starting: sunday, force: force)
        await exams
    }

    func loadTodaySchedule(now: Date = Date(), force: Bool = false) async {
        let range = activityRange(now: now, dayOnly: true)
        let first = Calendar.current.date(byAdding: .day, value: -1, to: range.first)!
        async let exams: Void = loadScheduleExams(force: force)
        _ = await loadSchedule(from: first, to: range.end, force: force, refreshSince: now.addingTimeInterval(-1800))
        await exams
    }

    private func saveTimetableWeek(_ week: Date, occurrences: [CourseOccurrence]) {
        guard let date = weekUpdatedAt[week] else { return }
        savedTimetable.weeks[PortalDate.isoDay(week)] = .init(updatedAt: date, occurrences: occurrences)
        let protected = Set(weekReaders.values.flatMap { $0.values.flatMap { $0 } })
        let oldest = TimetableCoverage.evictions(in: savedTimetable.weeks.mapValues(\.updatedAt), keeping: protected)
        for key in oldest { savedTimetable.weeks.removeValue(forKey: key) }
        persistTimetable()
    }

    func timetableCoverage(for weeks: ClosedRange<Int>) -> TimetableCoverage? {
        _ = savedTimetableRevision
        guard requestContext != nil, scheduleCacheWarning == nil else { return nil }
        return TimetableCoverage(weeks: weeks, replacements: holidays.replacementDates,
                                 saved: savedTimetable.weeks.mapValues(\.updatedAt))
    }

    var timetableSearchInput: TimetableSearchInput? {
        guard requestContext != nil else { return nil }
        return TimetableSearchInput(weeks: weekCache, timeline: timetableTimeline,
            replacements: holidays.replacementDates, holidaysEnabled: holidays.enabled,
            holidays: holidays.days, overrides: holidays.overrides)
    }

    var savedTimetableCalendars: [ScheduleTimeline.SavedCalendar] {
        guard requestContext != nil, let saved = savedTimetable.calendars else { return [] }
        return saved.keys.sorted().compactMap { code in
            academicPayload(for: .calendar(code)) == nil ? saved[code] : nil
        }
    }

    /// Persist only validated navigation dates, never a cached authorization list.
    private func updateTimetableCalendars(_ payload: AcademicQueryPayload) {
        var saved = savedTimetable.calendars ?? [:]
        switch payload {
        case .terms(let terms):
            let authorized = Set(terms.map(\.code))
            saved = saved.filter { authorized.contains($0.key) }
        case .calendar(let calendar):
            let code = calendar.termCode
            guard let term = academicTerms.first(where: { $0.code == code }) else { return }
            if let start = calendar.startDate, let end = calendar.endDate,
               ScheduleTimeline.Period(term: term, calendar: calendar) != nil {
                saved[code] = .init(name: term.name, startDate: start, endDate: end)
            } else {
                saved[code] = nil
            }
        default: return
        }
        guard saved != (savedTimetable.calendars ?? [:]) else { return }
        savedTimetable.calendars = saved
        persistTimetable()
    }

    private func persistTimetable() {
        guard let context = requestContext else { return }
        do {
            try CampusScheduleCacheStore(account: context.account).save(savedTimetable)
            savedTimetableRevision &+= 1
            scheduleCacheWarning = nil
        } catch {
            scheduleCacheWarning = "本次课表未能保存到本机，离线时会显示上次保存的安排。"
        }
    }

    private func loadSchedule(from first: Date, to end: Date, force: Bool, refreshSince: Date? = nil) async -> Bool {
        await ensureLoadedForCurrentUser()
        guard let context = requestContext, !Task.isCancelled else { return false }
        let weeks = requiredPortalWeeks(from: first, to: end)
        await withTaskGroup(of: Void.self) { group in
            for week in weeks {
                let shouldRefresh = force || refreshSince.map { (weekUpdatedAt[week] ?? .distantPast) < $0 } == true
                group.addTask { await self.loadWeek(containing: week, force: shouldRefresh) }
            }
        }
        let last = Calendar.current.date(byAdding: .day, value: -1, to: end)!
        for year in Set([first, last].map { Calendar.current.component(.year, from: $0) }) {
            guard isCurrent(context), !Task.isCancelled else { return false }
            await holidays.refresh(year: year)
        }
        enqueueWidgetSnapshotPublication()
        return isCurrent(context) && !Task.isCancelled
    }

    private func requiredPortalWeeks(from first: Date, to end: Date) -> Set<Date> {
        ScheduleWeekSnapshot.portalWeeks(from: first, to: end, replacements: holidays.replacementDates)
    }

    private func states(for weeks: Set<Date>) -> [LoadState] {
        weeks.sorted().map { weekStates[$0] ?? (weekCache[$0] == nil ? .idle : .loaded) }
    }

    func displayWeekState(starting sunday: Date) -> LoadState {
        let first = Calendar.current.date(byAdding: .day, value: 1, to: sunday)!
        let end = Calendar.current.date(byAdding: .day, value: 8, to: sunday)!
        return ScheduleReadStatus.loadState(states(for: requiredPortalWeeks(from: first, to: end)))
    }

    func todaySchedule(now: Date = Date()) -> (timeline: [CourseOccurrence], status: ScheduleReadStatus) {
        guard hasCurrentLiveActivityAccount else { return ([], .unread) }
        let range = activityRange(now: now, dayOnly: true)
        let first = Calendar.current.date(byAdding: .day, value: -1, to: range.first)!
        let weeks = requiredPortalWeeks(from: first, to: range.end)
        let snapshot = activitySchedule(now: now, dayOnly: true)
        let status = ScheduleReadStatus.summarize(states(for: weeks),
            hasData: weeks.contains { weekCache[$0] != nil } || !snapshot.items.isEmpty)
        return (snapshot.items.map(\.occurrence), status)
    }

    func displayWeekOccurrences(starting sunday: Date) -> [CourseOccurrence] {
        displayWeekSnapshot(starting: sunday).occurrences
    }

    func displayWeekSnapshot(starting sunday: Date) -> ScheduleWeekSnapshot {
        let calendar = Calendar.current
        guard hasCurrentLiveActivityAccount else {
            return ScheduleWeekSnapshot(sunday: sunday, occurrences: [], calendar: calendar)
        }
        let first = calendar.date(byAdding: .day, value: 1, to: sunday)!
        let end = calendar.date(byAdding: .day, value: 8, to: sunday)!
        let revisions = requiredPortalWeeks(from: first, to: end).sorted().map {
            ScheduleWeekCache.WeekRevision(sunday: $0, revision: weekContentRevisions[$0] ?? 0)
        }
        let key = ScheduleWeekCache.Key(sunday: sunday, courses: revisions,
            holidays: holidays.revision, planner: planner.revision, exams: academicExamRevision,
            calendar: String(describing: calendar.identifier), timeZone: calendar.timeZone.identifier)
        return scheduleSnapshots.value(for: key) { buildDisplayWeek(starting: sunday) }
    }

    private func buildDisplayWeek(starting sunday: Date) -> ScheduleWeekSnapshot {
        let cal = Calendar.current
        let first = cal.date(byAdding: .day, value: 1, to: sunday)!
        let end = cal.date(byAdding: .day, value: 8, to: sunday)!
        let portal = timetableOccurrences(from: first, to: end, includeExamsWithoutEnd: true)
        let custom = localOccurrences(from: first, to: end)
        let occurrences = (portal + custom).filter { $0.date >= first && $0.date < end }.mergeConsecutive()
        return ScheduleWeekSnapshot(sunday: sunday, occurrences: occurrences, calendar: cal)
    }

    func displayWeekIsLoaded(starting sunday: Date) -> Bool {
        let next = Calendar.current.date(byAdding: .day, value: 7, to: sunday)!
        let first = Calendar.current.date(byAdding: .day, value: 1, to: sunday)!
        let end = Calendar.current.date(byAdding: .day, value: 8, to: sunday)!
        let replacementsLoaded = holidays.replacementDates.allSatisfy { target, source in
            guard let date = PortalDate.day(target), date >= first && date < end,
                  let sourceDate = PortalDate.day(source) else { return true }
            return weekCache[LiveActivityDataPolicy.portalWeekStart(for: sourceDate)] != nil
        }
        return weekCache[sunday] != nil && weekCache[next] != nil && replacementsLoaded
    }

    private func effectivePortalOccurrences(from first: Date, to end: Date) -> [CourseOccurrence] {
        let relevant = requiredPortalWeeks(from: first, to: end).flatMap { weekCache[$0] ?? [] }
        return holidays.apply(HolidayRules.project(relevant, from: first, to: end,
            replacements: holidays.replacementDates))
    }

    private func timetableOccurrences(from first: Date, to end: Date, includeExamsWithoutEnd: Bool = false) -> [CourseOccurrence] {
        let portal = effectivePortalOccurrences(from: first, to: end)
        let exams = academicExamCache.values.flatMap { $0 }.compactMap(\.timetableOccurrence).filter {
            $0.date >= first && $0.date < end && (includeExamsWithoutEnd || !$0.slot.hasUnpublishedExamEnd)
        }
        func examKey(_ item: CourseOccurrence) -> String {
            let name = item.slot.name.replacingOccurrences(of: "考试", with: "")
                .unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.punctuationCharacters.contains($0) }
                .map(String.init).joined()
            return "\(PortalDate.isoDay(item.date))|\(item.slot.startMinutes)|\(name)"
        }
        let official = Set(exams.map(examKey))
        return portal.filter { $0.slot.kind != "exam" || !official.contains(examKey($0)) } + exams
    }

    func scheduleExam(for occurrence: CourseOccurrence) -> (exam: AcademicExam, term: String)? {
        guard hasCurrentLiveActivityAccount, let id = occurrence.slot.examID else { return nil }
        var match: (exam: AcademicExam, term: String)?
        for (term, exams) in academicExamCache {
            for exam in exams where exam.id == id && exam.timetableOccurrence == occurrence {
                // A repeated task ID alone cannot identify a sitting or its seat.
                if let match, match.term != term || match.exam != exam { return nil }
                match = (exam, term)
            }
        }
        return match
    }

    func untimedScheduleExams(starting sunday: Date) -> [AcademicExam] {
        guard hasCurrentLiveActivityAccount else { return [] }
        let calendar = Calendar.current
        let first = calendar.date(byAdding: .day, value: 1, to: sunday)!
        let end = calendar.date(byAdding: .day, value: 8, to: sunday)!
        let visibleTerms = Set(timetableExamCodes(week: Semester.weekNumberOf(sunday)))
        return academicExamCache.flatMap { term, exams in
            exams.filter { exam in
                guard exam.start == nil else { return false }
                guard let date = PortalDate.day(String(exam.dateText.prefix(10))) else { return visibleTerms.contains(term) }
                return (first..<end).contains(date)
            }
        }.sorted { ($0.dateText, $0.id) < ($1.dateText, $1.id) }
    }

    /// 不再只看今天：从当前时刻选未来七个自然日内最早未结束的事项。
    /// 本机手动课程/日程不需要门户周缓存；正在进行的事项优先。
    func nextCourse(now: Date = Date()) -> CourseOccurrence? {
        guard hasCurrentLiveActivityAccount else { return nil }
        return activitySchedule(now: now).next?.occurrence
    }

    private func activityRange(now: Date, dayOnly: Bool) -> (first: Date, end: Date) {
        let cal = Calendar.current
        let first = cal.startOfDay(for: now)
        return (first, cal.date(byAdding: .day, value: dayOnly ? 1 : 7, to: first)!)
    }

    private func localOccurrences(from first: Date, to end: Date) -> [CourseOccurrence] {
        planner.events.compactMap { event in
            guard let date = PortalDate.day(event.dateIso), date >= first && date < end else { return nil }
            return CourseOccurrence(date: date, slot: event.toSlot(on: date))
        }
    }

    private func portalRangeIsLoaded(from first: Date, to end: Date) -> Bool {
        let cal = Calendar.current
        var day = cal.startOfDay(for: first)
        while day < end {
            guard weekCache[LiveActivityDataPolicy.portalWeekStart(for: day)] != nil else { return false }
            if let source = holidays.replacementDates[PortalDate.isoDay(day)], let sourceDate = PortalDate.day(source),
               weekCache[LiveActivityDataPolicy.portalWeekStart(for: sourceDate)] == nil { return false }
            day = cal.date(byAdding: .day, value: 1, to: day)!
        }
        return true
    }

    private func activityScheduleSourceRange(now: Date, dayOnly: Bool) -> (first: Date, end: Date) {
        let range = activityRange(now: now, dayOnly: dayOnly)
        // Yesterday is needed only to retain an overnight event intersecting today.
        return (Calendar.current.date(byAdding: .day, value: -1, to: range.first)!, range.end)
    }

    private func activityScheduleReadAt(now: Date, dayOnly: Bool = false) -> Date? {
        let range = activityScheduleSourceRange(now: now, dayOnly: dayOnly)
        return requiredPortalWeeks(from: range.first, to: range.end).compactMap { weekUpdatedAt[$0] }.min()
    }

    private func activitySchedule(now: Date, dayOnly: Bool = false, localOnly: Bool = false) -> LiveActivitySchedule {
        let range = activityRange(now: now, dayOnly: dayOnly)
        let source = activityScheduleSourceRange(now: now, dayOnly: dayOnly)
        let portal = localOnly ? [] : timetableOccurrences(from: source.first, to: source.end)
        return LiveActivitySchedule.snapshot(portal + localOccurrences(from: source.first, to: source.end),
            from: range.first, to: range.end, at: now,
            portalLoaded: localOnly || portalRangeIsLoaded(from: source.first, to: source.end))
    }

    // MARK: - 定时实时活动

    /// Only successful, current-account reads can invalidate a reservation.
    func scheduledLiveActivityIsCurrent(_ event: ScheduledLiveActivityPlan.Event) -> Bool? {
        guard hasCurrentLiveActivityAccount else { return nil }
        switch event.source {
        case let .course(day):
            guard let first = PortalDate.day(day),
                  let end = Calendar.current.date(byAdding: .day, value: 1, to: first),
                  portalRangeIsLoaded(from: first, to: end) else { return nil }
            return effectivePortalOccurrences(from: first, to: end).mergeConsecutive().contains {
                ScheduledLiveActivitySelection.course($0)?.event == event
            }
        case let .exam(term):
            guard academicExamsDate(term: term) != nil else { return nil }
            return academicExams(term: term).contains { ScheduledLiveActivitySelection.exam($0, term: term)?.event == event }
        }
    }

    func loadScheduledLiveActivitySource(_ event: ScheduledLiveActivityPlan.Event) async {
        switch event.source {
        case let .course(day):
            guard let first = PortalDate.day(day),
                  let end = Calendar.current.date(byAdding: .day, value: 1, to: first) else { return }
            _ = await loadSchedule(from: first, to: end, force: false, refreshSince: Date().addingTimeInterval(-300))
        case let .exam(term):
            await loadAcademicExams(term: term)
        }
    }

    // MARK: - 小组件摘要

    func setWidgetSharingEnabled(_ enabled: Bool) {
        if enabled {
            guard CampusWidgetSnapshot.isSharingAvailable, let widgetAccount else { return }
            withdrawWidgetSnapshot()
            guard widgetSharingError == nil else { return }
            widgetSharingOwner = widgetAccount
        } else {
            widgetSharingOwner = nil
            withdrawWidgetSnapshot()
        }
        UserDefaults.standard.set(widgetSharingOwner, forKey: Self.widgetPreferenceKey)
    }

    func refreshWidgetSnapshot(foreground: Bool) async {
        guard session.phase != .booting else { return }
        guard widgetSharingEnabled else { withdrawWidgetSnapshot(); return }
        guard foreground, CampusWidgetSnapshot.isSharingAvailable else { return }
        await ensureLoadedForCurrentUser()
        guard hasCurrentLiveActivityAccount, widgetSharingEnabled, !Task.isCancelled else { return }
        enqueueWidgetSnapshotPublication()
        let now = Date()
        let (first, end) = widgetScheduleRange(at: now)
        // Reuse and coalesce the timetable's normal reads; only opted-in widgets
        // can refresh the horizon while the app is in the foreground.
        _ = await loadSchedule(from: first, to: end, force: false, refreshSince: now.addingTimeInterval(-24 * 3600))
    }

    private func withdrawWidgetSnapshot() {
        widgetPublishTask?.cancel()
        widgetPublishTask = nil
        updateWidgetSnapshot(nil)
    }

    func enqueueWidgetSnapshotPublication() {
        guard widgetPublishTask == nil, widgetSharingEnabled, CampusWidgetSnapshot.isSharingAvailable else { return }
        widgetPublishTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled, let self else { return }
            self.widgetPublishTask = nil
            self.publishWidgetSnapshot()
        }
    }

    private func publishWidgetSnapshot() {
        guard widgetSharingEnabled, let snapshot = campusWidgetSnapshot() else { return }
        // The same opted-in account can keep a still-valid timetable if the
        // in-memory schedule has not yet loaded after a cold launch.
        let previous = CampusWidgetSnapshot.load()?.schedule
        let schedule = snapshot.schedule ?? previous.flatMap { $0.expiresAt > snapshot.capturedAt ? $0 : nil }
        updateWidgetSnapshot(.init(capturedAt: snapshot.capturedAt, schedule: schedule, assignments: snapshot.assignments))
    }

    func campusWidgetSnapshot(now: Date = Date()) -> CampusWidgetSnapshot? {
        guard requestContext != nil else { return nil }
        return .init(capturedAt: now, schedule: widgetSchedule(at: now), assignments: widgetAssignments(at: now))
    }

    private func updateWidgetSnapshot(_ snapshot: CampusWidgetSnapshot?) {
        do {
            let changed = try CampusWidgetSnapshot.replace(snapshot)
            widgetSharingError = nil
            if changed {
                for kind in ["NEULumenNextCourseWidget", "NEULumenTodayScheduleWidget", "NEULumenAssignmentsWidget"] {
                    WidgetCenter.shared.reloadTimelines(ofKind: kind)
                }
            }
        } catch {
            widgetSharingError = snapshot == nil ? "清除小组件摘要失败，请重新打开应用。" : "小组件摘要暂时无法保存。"
        }
    }

    private func widgetScheduleRange(at now: Date) -> (first: Date, end: Date) {
        // Portal cache keys use civil dates in Calendar.current; widget times
        // are interpreted in the university's time zone even while travelling.
        let day = PortalDate.day(AcademicQueryPolicy.schoolDay(now)) ?? Calendar.current.startOfDay(for: now)
        return (Calendar.current.date(byAdding: .day, value: -1, to: day)!,
                Calendar.current.date(byAdding: .day, value: 7, to: day)!)
    }

    private func widgetSchedule(at now: Date) -> CampusWidgetSnapshot.Schedule? {
        let (first, end) = widgetScheduleRange(at: now)
        let school = CampusWidgetSnapshot.schoolCalendar
        let today = school.startOfDay(for: now)
        let calendar = Calendar.current
        var loadedDays = Set<Date>()
        var expiries: [Date] = []
        for offset in 0..<8 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: first),
                  let nextDay = calendar.date(byAdding: .day, value: 1, to: day) else { continue }
            let weeks = requiredPortalWeeks(from: day, to: nextDay)
            let stamps = weeks.compactMap { weekUpdatedAt[$0] }
            guard stamps.count == weeks.count, let oldest = stamps.min(),
                  DataFreshness.isFresh(oldest, for: CampusWidgetSnapshot.freshness, now: now) else { continue }
            loadedDays.insert(day)
            expiries.append(oldest.addingTimeInterval(CampusWidgetSnapshot.freshness))
        }
        guard let expiry = expiries.min() else { return nil }
        let occurrences = effectivePortalOccurrences(from: first, to: end)
            .filter { loadedDays.contains(calendar.startOfDay(for: $0.date)) }.mergeConsecutive()
        let courses = occurrences.enumerated().compactMap { index, occurrence -> CampusWidgetSnapshot.Course? in
            let slot = occurrence.slot
            guard let day = CampusReminderPolicy.clock(day: occurrence.date, minutes: 0),
                  let interval = LiveActivitySchedule.interval(for: .init(date: day, slot: slot), calendar: school),
                  interval.end > today else { return nil }
            return .init(id: "course-\(index)", title: String(slot.name.prefix(96)), room: String(slot.room.prefix(64)),
                         start: interval.start, end: interval.end)
        }
        let days = loadedDays.compactMap { CampusReminderPolicy.clock(day: $0, minutes: 0) }.sorted()
        return .init(courses: Array(courses.prefix(96)), loadedDays: days, expiresAt: expiry)
    }

    private func widgetAssignments(at now: Date) -> CampusWidgetSnapshot.Assignments? {
        func fresh(_ date: Date?) -> Bool { DataFreshness.isFresh(date, for: CampusWidgetSnapshot.freshness, now: now) }
        let cg = fresh(cgUpdatedAt) ? cgReport : nil
        let reports = assignmentReports.filter { fresh(assignmentUpdatedAt[$0.key]) }
        let source = LiveActivityAssignments(cg: cg, reports: reports)
        let dates = [cg == nil ? nil : cgUpdatedAt] + reports.keys.map { assignmentUpdatedAt[$0] }
        guard source.hasLoadedData, let oldest = dates.compactMap({ $0 }).min() else { return nil }
        let pending = source.pending.sorted {
            if ($0.deadline == nil) != ($1.deadline == nil) { return $0.deadline != nil }
            let first = $0.deadline ?? .distantPast
            let second = $1.deadline ?? .distantPast
            if (first > now) != (second > now) { return first > now }
            return first == second ? $0.id < $1.id : first < second
        }
        let items = pending.prefix(12).enumerated().map { index, item in
            CampusWidgetSnapshot.Assignment(id: "assignment-\(index)", title: String(item.title.prefix(96)),
                platform: item.platform, deadline: item.deadline)
        }
        return .init(pendingCount: pending.count,
                     isPartial: source.hasUnreadData || source.loadedPlatformCount < LearningPlatform.allCases.count,
                     items: items, expiresAt: oldest.addingTimeInterval(CampusWidgetSnapshot.freshness))
    }

    /// 全局协调器只在登录/前台/类别切换/跨日准备所选来源；分钟 tick 只渲染缓存。
    /// 自定义变量和作业只读当前账号现有缓存，不暗中登录三方平台。
    func prepareLiveActivityData(for store: DynamicIslandStore, force: Bool = false) async {
        await ensureLoadedForCurrentUser()
        guard hasCurrentLiveActivityAccount, store.enabled, !Task.isCancelled else { return }
        let now = Date()
        switch store.kind {
        case .nextCourse, .dayOverview:
            let range = activityScheduleSourceRange(now: now, dayOnly: store.kind == .dayOverview)
            let refreshSince = now.addingTimeInterval(-LiveActivityContentState.accountFreshness)
            async let exams: Void = loadScheduleExams(force: force)
            _ = await loadSchedule(from: range.first, to: range.end, force: force, refreshSince: refreshSince)
            await exams
        case .cardBalance:
            if force || !DataFreshness.isFresh(cardUpdatedAt, for: LiveActivityContentState.accountFreshness / 2, now: now) {
                await loadCardBalance(force: force)
            }
        case .netBalance:
            if force || !DataFreshness.isFresh(netUpdatedAt, for: LiveActivityContentState.accountFreshness / 2, now: now) {
                await loadNetInfo(force: force)
            }
        case .electricBalance:
            if force || !DataFreshness.isFresh(electricUpdatedAt, for: LiveActivityContentState.accountFreshness / 2, now: now) {
                await loadElectric(force: force)
            }
        case .academicOverview:
            if force || !DataFreshness.isFresh(gradesUpdatedAt, for: LiveActivityContentState.gradesFreshness / 2, now: now) {
                await loadGrades(force: true)
            }
        case .assignments:
            if force, let cookies = try? await session.moocCookies(includeBrowser: true),
               cookies.contains(where: LearningPlatform.mooc.ownsCookie) {
                await loadAssignments(.mooc, force: true)
            }
        case .planner, .custom:
            // Both use the current account's local data after hydration.
            break
        }
    }

    // MARK: - 成绩

    var cgEntryURL: URL {
        let entry = apps.first { $0.name.contains("CG实验") }?.entryUrl() ?? "http://neucsecg.neu.edu.cn"
        if let url = URL(string: entry), (WebVPN.unwrap(url) ?? url).host == "neucsecg.neu.edu.cn" { return url }
        return URL(string: "http://neucsecg.neu.edu.cn")!
    }

    @discardableResult
    func loadCGAssignments(force: Bool = false, background: Bool = false) async -> Bool {
        let epoch = session.requestEpoch
        await ensureLoadedForCurrentUser()
        guard session.requestEpoch == epoch, let context = requestContext, !Task.isCancelled else { return false }
        if cgState == .loading || (!force && cgReport != nil) { return false }
        if background { savedSessionReads.insert(.cg) } else { savedSessionReads.remove(.cg) }
        cgState = .loading
        let request = UUID()
        cgRequestID = request
        do {
            func read() async throws -> CGAssignmentReport {
                guard isCurrent(context), request == cgRequestID, !Task.isCancelled else { throw CancellationError() }
                let browser = PortalBrowser()
                self.cgBrowser = browser
                browser.learningScopeIsCurrent = learningSyncValidator()
                if background {
                    defer { browser.close() }
                    return try await withTaskCancellationHandler {
                        try await browser.startSavedLearning(.cg, session: session)
                        try Task.checkCancellation()
                        return try await browser.syncCGAssignments()
                    } onCancel: {
                        Task { @MainActor [weak self] in self?.cancelSavedRead(.cg, request: request) }
                    }
                }
                await browser.start(self.cgEntryURL, client: self.session.client, session: self.session)
                return try await browser.syncCGAssignments()
            }
            let report: CGAssignmentReport
            if background { report = try await read() }
            else { report = try await withRecovery(read) }
            guard isCurrent(context), request == cgRequestID, !Task.isCancelled else { throw CancellationError() }
            guard report.hasCurrentRead else { throw NetworkError(message: CGAssignmentReport.missingCurrentMessage) }
            return applyCGReport(report)
        } catch {
            guard isCurrent(context), request == cgRequestID else { return false }
            cgState = Task.isCancelled || NetworkError.isCancellation(error)
                ? (cgReport == nil ? .idle : .loaded) : .failed(NetworkError.from(error).message)
            cgBrowser = nil
            return false
        }
    }

    private func retainingUnreadAssignments(in report: CGAssignmentReport) -> CGAssignmentReport {
        guard let previous = cgReport else { return report }
        let saved = Dictionary(previous.assignments.filter { !$0.history }.map { ($0.id, $0) },
                               uniquingKeysWith: { first, _ in first })
        var warnings = report.warnings
        let rows = report.assignments.map { item -> CGAssignment in
            guard let old = saved[item.id] else { return item }
            let merged = item.preservingCoverage(from: old)
            if merged.retained == true {
                warnings.append("\(item.title) 未读全，已保留上次结果。")
            } else if merged.expectedProblemCount != item.expectedProblemCount {
                warnings.append("\(item.title) 题数少于上次同步，请在网页核对。")
            }
            return merged
        }
        return .init(assignments: rows, warnings: warnings)
    }

    private func cancelSavedRead(_ platform: LearningPlatform, request: UUID) {
        guard savedSessionReads.contains(platform) else { return }
        if platform == .cg {
            guard request == cgRequestID else { return }
            cgRequestID = UUID()
            cgBrowser?.close()
            cgBrowser = nil
            cgState = cgReport == nil ? .idle : .loaded
        } else {
            guard assignmentRequests[platform] == request else { return }
            assignmentRequests[platform] = nil
            assignmentBrowsers.removeValue(forKey: platform)?.close()
            if platform == .mooc { moocTask?.cancel(); moocTask = nil }
            assignmentStates[platform] = assignmentReports[platform] == nil ? .idle : .loaded
        }
        savedSessionReads.remove(platform)
    }

    /// A profile can resolve to another account before the web login epoch changes.
    /// Capture the repository generation when the learning browser is opened.
    func learningSyncValidator() -> (() -> Bool)? {
        guard let context = requestContext else { return nil }
        return { [weak self] in self?.isCurrent(context) == true }
    }

    @discardableResult
    func applyCGReport(_ report: CGAssignmentReport) -> Bool {
        guard requestContext != nil, !Task.isCancelled else { return false }
        guard report.hasCurrentRead else {
            // A failed browser sync must leave any independent in-flight refresh alone.
            if cgState != .loading { cgState = .failed(CGAssignmentReport.missingCurrentMessage) }
            return false
        }
        savedSessionReads.remove(.cg)
        cgRequestID = UUID()
        cgBrowser?.webView.stopLoading()
        cgBrowser = nil
        // Web sync, foreground retries and automatic reads share the same account-scoped fallback.
        let merged = retainingUnreadAssignments(in: report)
        cgReport = merged
        cgState = .loaded
        let received = Date()
        // Partial reads can change a deadline without qualifying as a fresh progress check.
        cgReportChangedAt = received
        if merged.assignments.contains(where: { !$0.history && $0.retained != true && $0.hasAllProblems && !$0.problems.isEmpty }) {
            cgUpdatedAt = received
        }
        saveAssignmentCache()
        session.persistWebSession()
        return true
    }

    /// True only when this request wrote a report. A partial CG list may leave the progress timestamp unchanged.
    @discardableResult
    func loadAssignments(_ platform: LearningPlatform, force: Bool = false, background: Bool = false) async -> Bool {
        if platform == .cg { return await loadCGAssignments(force: force, background: background) }
        let epoch = session.requestEpoch
        await ensureLoadedForCurrentUser()
        guard session.requestEpoch == epoch, let context = requestContext, !Task.isCancelled else { return false }
        if assignmentStates[platform] == .loading || (!force && assignmentReports[platform] != nil) { return false }
        if background { savedSessionReads.insert(platform) } else { savedSessionReads.remove(platform) }
        let request = UUID()
        assignmentRequests[platform] = request
        assignmentStates[platform] = .loading
        let previous = assignmentReports[platform]
        do {
            let report: LearningAssignmentReport
            if platform == .mooc {
                let task = Task { @MainActor in
                    guard isCurrent(context), assignmentRequests[platform] == request,
                          !Task.isCancelled else { throw CancellationError() }
                    let cookies = try await session.moocCookies(includeBrowser: !background)
                    guard isCurrent(context), assignmentRequests[platform] == request,
                          !Task.isCancelled else { throw CancellationError() }
                    let generation = session.client.sessionGeneration
                    let reader = LearningWebReader()
                    let report = try await reader.readMOOC(cookies: cookies, userAgent: session.client.browserUserAgent,
                                                           previous: previous)
                    guard isCurrent(context), assignmentRequests[platform] == request,
                          generation == session.client.sessionGeneration, !Task.isCancelled else { throw CancellationError() }
                    try session.acceptMOOCCookies(reader.moocCookies, replacing: cookies)
                    return report
                }
                moocTask = task
                report = try await withTaskCancellationHandler { try await task.value } onCancel: {
                    task.cancel()
                    if background {
                        Task { @MainActor [weak self] in self?.cancelSavedRead(platform, request: request) }
                    }
                }
            } else {
                let browser = PortalBrowser()
                assignmentBrowsers[platform] = browser
                browser.learningScopeIsCurrent = learningSyncValidator()
                if background {
                    defer { browser.close() }
                    report = try await withTaskCancellationHandler {
                        try await browser.startSavedLearning(platform, session: session)
                        try Task.checkCancellation()
                        return try await browser.syncAssignments(platform, previous: previous)
                    } onCancel: {
                        Task { @MainActor [weak self] in self?.cancelSavedRead(platform, request: request) }
                    }
                } else {
                    await browser.start(platform.entryURL, client: session.client, session: session)
                    report = try await browser.syncAssignments(platform, previous: previous)
                }
            }
            guard isCurrent(context), assignmentRequests[platform] == request, !Task.isCancelled else { throw CancellationError() }
            // Chaoxing can return progress or a course end date even if every homework page failed.
            if background, !report.courses.isEmpty, report.refreshedCourseKeys.isEmpty {
                throw NetworkError(message: report.warnings.first ?? "作业未读全，已保留上次结果。")
            }
            applyAssignments(report, platform: platform)
            return true
        } catch {
            guard isCurrent(context), assignmentRequests[platform] == request else { return false }
            if platform == .mooc { moocTask = nil }
            if Task.isCancelled || NetworkError.isCancellation(error) {
                assignmentStates[platform] = previous == nil ? .idle : .loaded
            } else {
                assignmentStates[platform] = .failed(NetworkError.from(error).message)
            }
            assignmentBrowsers[platform] = nil
            return false
        }
    }

    func applyAssignments(_ report: LearningAssignmentReport, platform: LearningPlatform) {
        savedSessionReads.remove(platform)
        assignmentRequests[platform] = UUID()
        if platform == .mooc { moocTask?.cancel(); moocTask = nil }
        assignmentBrowsers[platform]?.webView.stopLoading()
        assignmentBrowsers[platform] = nil
        assignmentReports[platform] = report.merging(assignmentReports[platform])
        assignmentSections[platform] = assignmentReports[platform]?.sections(for: platform)
        assignmentStates[platform] = .loaded
        assignmentUpdatedAt[platform] = Date()
        saveAssignmentCache()
        session.persistWebSession()
    }

    private func saveAssignmentCache() {
        guard let account = loadedForSID, !account.isEmpty else { return }
        do {
            try AssignmentCacheStore(account: account).save(.init(cg: cgReport, cgUpdatedAt: cgUpdatedAt,
                reports: assignmentReports, updatedAt: assignmentUpdatedAt))
            assignmentCacheWarning = nil
        } catch { assignmentCacheWarning = "本机作业缓存未能保存，重启后请重新同步。" }
        enqueueWidgetSnapshotPublication()
    }

    var grades: [GradeSemester] {
        gradesCache ?? []
    }

    func loadGrades(force: Bool = false) async {
        await ensureLoadedForCurrentUser()
        guard hasCurrentLiveActivityAccount else { return }
        if !force, gradesCache != nil {
            gradesState = .loaded
            return
        }
        if gradesState == .loading { return }
        guard let context = requestContext, !Task.isCancelled else { return }
        gradesState = .loading
        gradeRequestID += 1
        let requestID = gradeRequestID
        do {
            let list = try await withRecovery(retryInterruptedRequest: false) {
                try await self.session.client.fetchJwxtGrades()
            }
            try Task.checkCancellation()
            guard isCurrent(context), requestID == gradeRequestID else { return }
            applyGradeReport(list)
        } catch {
            guard isCurrent(context), requestID == gradeRequestID else { return }
            if NetworkError.isCancellation(error) || Task.isCancelled {
                gradesState = gradesCache == nil ? .idle : .loaded
                return
            }
            if gradesCache != nil {
                gradesWarning = "本次同步失败，保留上次结果：" + NetworkError.from(error).message
                gradesState = .loaded
            } else {
                gradesState = .failed(NetworkError.from(error).message)
            }
        }
    }

    func applyGradeReport(_ report: GradeReport) {
        gradeRequestID += 1
        gradesCache = report.semesters
        gradesUpdatedAt = Date()
        gradesWarning = report.failedTerms.isEmpty ? nil : "部分学期未能同步：" + report.failedTerms.joined(separator: "、")
        gradesState = .loaded
    }

    // MARK: - 原生教务只读查询

    var academicRequestContext: RepositoryRequestContext? { requestContext }
    var academicTerms: [AcademicTerm] {
        if case .terms(let terms)? = academicPayload(for: .terms) { return terms }
        return []
    }
    var academicPlans: [AcademicPlan] {
        if case .plans(let plans)? = academicPayload(for: .plans) { return plans }
        return []
    }
    var academicPageSnapshot: AcademicPageSnapshot? {
        guard let context = requestContext, academicPageCache?.account == context.account else { return nil }
        return academicPageCache
    }

    func academicPageSnapshot(for planID: String) -> AcademicPageSnapshot? {
        guard let context = requestContext, academicPlanPages[planID]?.account == context.account else { return nil }
        return academicPlanPages[planID]
    }

    func restoreAcademicPlan(_ planID: String) {
        guard let context = requestContext, academicPlanPages[planID] == nil else { return }
        if let saved = AcademicPlanCacheStore(account: context.account, planID: planID).load() {
            academicPlanPages[planID] = saved
        }
    }

    func clearAcademicPlan(_ planID: String) throws {
        guard let context = requestContext else { throw AcademicQueryError.accountMismatch }
        try AcademicPlanCacheStore(account: context.account, planID: planID).clear()
        academicPlanPages[planID] = nil
    }

    func academicPayload(for key: AcademicQueryKey) -> AcademicQueryPayload? {
        guard requestContext != nil else { return nil }
        return academicCache[key]
    }
    func academicState(for key: AcademicQueryKey) -> LoadState {
        guard requestContext != nil else { return .failed("尚未确认当前账号，请重试或在应用内更新正常网页登录") }
        return academicStates[key] ?? .idle
    }
    func academicUpdatedAt(for key: AcademicQueryKey) -> Date? {
        guard requestContext != nil else { return nil }
        return academicDates[key]
    }
    func academicWarning(for key: AcademicQueryKey) -> String? {
        guard requestContext != nil else { return nil }
        return academicWarnings[key]
    }

    /// 每项数据独立 loading / error / 缓存日期；同 key 去重，强制刷新取消上一请求。
    func loadAcademicQuery(_ key: AcademicQueryKey, force: Bool = false) async {
        await ensureLoadedForCurrentUser()
        guard let context = requestContext, !Task.isCancelled else { return }
        guard session.user?.sid == context.account else {
            academicStates[key] = .failed("尚未确认当前学号，请在应用内更新正常网页登录后重试")
            return
        }
        guard AcademicQueryPolicy.allows(key, terms: academicTerms, plans: academicPlans) else {
            academicStates[key] = .failed("当前查询不在已读取的学期 / 方案列表中，或日期无效；请先刷新列表后重试")
            return
        }
        if !force, let task = academicTasks[key], let request = academicRequests[key] {
            await waitForAcademicTask(task, key: key, request: request, context: context)
            return
        }
        if !force, academicCache[key] != nil, AcademicQueryPolicy.isFresh(academicDates[key], key: key) { return }
        academicTasks[key]?.cancel()
        let request = UUID()
        academicRequests[key] = request
        academicWaiters[key] = []
        academicStates[key] = .loading
        let task = Task { @MainActor in
            defer { if self.isCurrent(context), self.academicRequests[key] == request { self.academicTasks[key] = nil } }
            do {
                let value = try await self.withRecovery(retryInterruptedRequest: false) {
                    try await self.session.client.fetchAcademicQuery(key, expectedAccount: context.account)
                }
                try Task.checkCancellation()
                guard self.isCurrent(context), self.academicRequests[key] == request else { return }
                self.academicCache[key] = value
                self.updateTimetableCalendars(value)
                self.academicDates[key] = Date()
                self.academicWarnings[key] = nil
                self.academicStates[key] = .loaded
            } catch {
                guard self.isCurrent(context), self.academicRequests[key] == request else { return }
                if NetworkError.isCancellation(error) || Task.isCancelled {
                    self.academicStates[key] = self.academicCache[key] == nil ? .idle : .loaded
                } else if self.academicCache[key] != nil {
                    self.academicWarnings[key] = "本次读取失败，保留上次结果：" + NetworkError.from(error).message
                    self.academicStates[key] = .loaded
                } else {
                    self.academicStates[key] = .failed(NetworkError.from(error).message)
                }
            }
        }
        academicTasks[key] = task
        await waitForAcademicTask(task, key: key, request: request, context: context)
    }

    /// Hub and detail views can share a query. Leaving one view must not cancel
    /// a request still needed by another; the last cancelled waiter stops it.
    private func waitForAcademicTask(_ task: Task<Void, Never>, key: AcademicQueryKey,
                                     request: UUID, context: RepositoryRequestContext) async {
        let waiter = UUID()
        academicWaiters[key, default: []].insert(waiter)
        defer {
            if isCurrent(context), academicRequests[key] == request {
                academicWaiters[key]?.remove(waiter)
                if academicWaiters[key]?.isEmpty == true { academicWaiters[key] = nil }
            }
        }
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { @MainActor in
                guard self.isCurrent(context), self.academicRequests[key] == request else { return }
                self.academicWaiters[key]?.remove(waiter)
                if self.academicWaiters[key]?.isEmpty == true { task.cancel() }
            }
        }
    }

    /// 浏览器必须先核对官方 currentUser.userId，再带打开时的账号 / epoch / generation 回写。
    func applyAcademicPageSnapshot(_ snapshot: AcademicPageSnapshot, context: RepositoryRequestContext, planID: String? = nil) throws {
        try Task.checkCancellation()
        guard isCurrent(context), session.user?.sid == context.account,
              AcademicQueryPolicy.acceptsPageAccount(snapshot.account, expected: context.account) else {
            throw AcademicQueryError.accountMismatch
        }
        var bound = snapshot
        if let planID {
            guard academicPlans.contains(where: { $0.id == planID }) else { throw AcademicQueryError.invalid("培养方案") }
            bound.planID = planID
            let previous = academicPlanPages[planID] ?? AcademicPlanCacheStore(account: context.account, planID: planID).load()
            bound.courses = AcademicPlanPresentation.merge(previous?.courses ?? [], snapshot.courses)
            try AcademicPlanCacheStore(account: context.account, planID: planID).save(bound)
            academicPlanPages[planID] = bound
        }
        academicPageCache = bound
    }

    #if DEBUG
    /// 仅供临时截图 copy 显式注入合成数据；Release 无此入口，无环境变量自动回退。
    func seedAcademicPreview(_ values: [AcademicQueryKey: AcademicQueryPayload], page: AcademicPageSnapshot? = nil,
                             updatedAt: Date = Date()) {
        guard let context = requestContext else { return }
        for task in academicTasks.values { task.cancel() }
        academicTasks.removeAll(); academicRequests.removeAll(); academicWaiters.removeAll()
        academicCache = values
        academicDates = Dictionary(uniqueKeysWithValues: values.keys.map { ($0, updatedAt) })
        academicStates = Dictionary(uniqueKeysWithValues: values.keys.map { ($0, LoadState.loaded) })
        academicWarnings.removeAll()
        if let page, page.account == context.account {
            academicPageCache = page
            if let plan = academicPlans.first(where: { $0.selected }) ?? academicPlans.first {
                var bound = page; bound.planID = plan.id
                academicPlanPages[plan.id] = bound
            }
        }
    }
    #endif

    // MARK: - 一卡通 / 网费 / 电费

    /// 一卡通总览：余额、网费、电费并行拉取（校内直连，校外自动走 WebVPN）。
    private func cardResult<T>(_ operation: () async throws -> T) async -> Result<T, Error> {
        do { return .success(try await withRecovery(operation)) }
        catch { return .failure(error) }
    }

    /// Independent resource loaders share route preparation, not one loading flag.
    func loadCardOverview(force: Bool = false) async {
        async let card: Void = loadCardBalance(force: force)
        async let net: Void = loadNetInfo(force: force)
        async let electric: Void = loadElectric(force: force)
        _ = await (card, net, electric)
    }

    private func prepareWalletAccess(_ context: RepositoryRequestContext) async throws {
        if let task = walletAccessTask { await task.value }
        else {
            let request = UUID()
            walletAccessID = request
            let task = Task { @MainActor in
                await self.session.client.prepareAccess()
                if self.isCurrent(context), self.walletAccessID == request { self.walletAccessTask = nil }
            }
            walletAccessTask = task
            await task.value
        }
        try Task.checkCancellation()
        guard isCurrent(context) else { throw CancellationError() }
    }

    func loadCardBalance(force: Bool = false) async {
        await ensureLoadedForCurrentUser()
        guard let context = requestContext, !Task.isCancelled else { return }
        if !force, let task = cardTask { await task.value; return }
        if !force, cardBalance != nil, DataFreshness.isFresh(cardUpdatedAt, for: DataFreshness.wallet) { return }
        cardTask?.cancel()
        let request = UUID()
        cardRequestID = request
        let revision = cardBalanceRevision
        cardState = .loading
        let task = Task { @MainActor in
            defer { if self.isCurrent(context), self.cardRequestID == request { self.cardTask = nil } }
            let result = await self.cardResult {
                try await self.prepareWalletAccess(context)
                return try await self.cardBalanceWithWebRecovery()
            }
            guard self.isCurrent(context), self.cardRequestID == request, revision == self.cardBalanceRevision else { return }
            if Task.isCancelled { self.cardState = self.cardBalance == nil ? .idle : .loaded; return }
            switch result {
            case .success(let value):
                self.cardBalance = value
                self.cardUpdatedAt = Date()
                self.cardWarning = nil
                self.cardState = .loaded
                self.session.persistWebSession()
            case .failure(let error):
                if NetworkError.isCancellation(error) { self.cardState = self.cardBalance == nil ? .idle : .loaded }
                else if self.cardBalance != nil {
                    self.cardWarning = "本次同步失败，显示上次真实结果：" + NetworkError.from(error).message
                    self.cardState = .loaded
                } else { self.cardState = .failed(NetworkError.from(error).message) }
            }
        }
        cardTask = task
        await task.value
    }

    func loadNetInfo(force: Bool = false) async {
        await ensureLoadedForCurrentUser()
        guard let context = requestContext, !Task.isCancelled else { return }
        if !force, let task = netTask { await task.value; return }
        if !force, netInfo != nil, DataFreshness.isFresh(netUpdatedAt, for: DataFreshness.wallet) { return }
        netTask?.cancel()
        let request = UUID()
        netRequestID = request
        let sid = session.user?.sid ?? ""
        netState = .loading
        let task = Task { @MainActor in
            defer { if self.isCurrent(context), self.netRequestID == request { self.netTask = nil } }
            let result = await self.cardResult {
                try await self.prepareWalletAccess(context)
                return try await self.session.client.fetchNetInfo(sid: sid)
            }
            guard self.isCurrent(context), self.netRequestID == request else { return }
            if Task.isCancelled { self.netState = self.netInfo == nil ? .idle : .loaded; return }
            switch result {
            case .success(let value):
                self.netInfo = value
                self.netUpdatedAt = Date()
                self.netWarning = nil
                self.netState = .loaded
                self.session.persistWebSession()
            case .failure(let error):
                if NetworkError.isCancellation(error) { self.netState = self.netInfo == nil ? .idle : .loaded }
                else if self.netInfo != nil {
                    self.netWarning = "本次同步失败，显示上次结果：" + NetworkError.from(error).message
                    self.netState = .loaded
                } else { self.netState = .failed(NetworkError.from(error).message) }
            }
        }
        netTask = task
        await task.value
    }

    /// A room switch invalidates the old selection immediately, even while card
    /// balance is loading. Only the selected account + normalized room may write.
    func loadElectric(force: Bool = false) async {
        await ensureLoadedForCurrentUser()
        guard let context = requestContext, !Task.isCancelled else { return }
        let key = ElectricRoomKey(account: context.account, room: electricRoom)
        if !force, let task = electricTask { await task.value; return }
        if !force, electricInfo != nil, DataFreshness.isFresh(electricUpdatedAt, for: DataFreshness.electric) { return }
        electricTask?.cancel()
        electricTask = nil
        let request = UUID()
        electricRequestID = request
        if key.room.isEmpty {
            electricInfo = ElectricInfo(unbound: true, remainKwh: nil, roomNo: nil, roomLabel: nil, lastReadAt: nil)
            electricState = .loaded
            electricUpdatedAt = nil
            electricWarning = nil
            return
        }
        guard ElectricRoomKey.isValid(key.room) else {
            electricInfo = nil
            electricUpdatedAt = nil
            electricState = .failed("房间码应为 3 位宿舍加 4 位寝室数字")
            return
        }
        electricState = .loading
        let task = Task { @MainActor in
            defer { if self.isCurrent(context), self.electricRequestID == request { self.electricTask = nil } }
            let result = await self.cardResult {
                try await self.prepareWalletAccess(context)
                return try await self.session.client.fetchElectric(room: key.room)
            }
            guard self.isCurrent(context), self.electricRequestID == request,
                  key.room == self.electricRoom else { return }
            if Task.isCancelled { self.electricState = self.electricInfo == nil ? .idle : .loaded; return }
            switch result {
            case .success(let value):
                guard !value.unbound, ElectricRoomKey.normalize(value.roomNo ?? "") == key.room else {
                    let message = "电费响应房间与当前选择不一致，请重试"
                    self.electricWarning = message
                    self.electricState = self.electricInfo == nil ? .failed(message) : .loaded
                    return
                }
                let updated = Date()
                self.electricCache[key] = ElectricSnapshot(info: value, updatedAt: updated)
                self.electricInfo = value
                self.electricUpdatedAt = updated
                self.electricWarning = nil
                self.electricState = .loaded
                self.electricRoomHistory = ElectricRoomKey.recentRooms(selecting: key.room, in: self.electricRoomHistory)
                UserDefaults.standard.set(self.electricRoomHistory, forKey: "lumen.electric.history." + context.account)
                self.session.persistWebSession()
            case .failure(let error):
                if NetworkError.isCancellation(error) { self.electricState = self.electricInfo == nil ? .idle : .loaded }
                else if self.electricInfo != nil {
                    self.electricWarning = "本次同步失败，显示同一房间上次结果：" + NetworkError.from(error).message
                    self.electricState = .loaded
                } else { self.electricState = .failed(NetworkError.from(error).message) }
            }
        }
        electricTask = task
        await task.value
    }

    /// 拉取某自然月流水（历史月落缓存，不再自动刷新）。
    func loadBills(year: Int, month: Int, force: Bool = false) async {
        let epoch = session.requestEpoch
        await ensureLoadedForCurrentUser()
        guard let context = requestContext, context.epoch == epoch, !Task.isCancelled else { return }
        if !force, billsState == .loading, billsYear == year, billsMonth == month { return }
        let requestID = UUID()
        billsRequestID = requestID
        billsYear = year
        billsMonth = month
        let key = "\(year)-\(month)"
        // Never label another month's rows with the newly selected month.
        cardBills = billsCache[key] ?? []
        billTruncated = truncatedCache[key] ?? false
        billsUpdatedAt = billsDates[key]
        billsWarning = nil
        if !force, let cached = billsCache[key] {
            cardBills = cached
            billTruncated = truncatedCache[key] ?? false
            billsState = .loaded
            return
        }
        billsState = .loading
        do {
            let result = try await withRecovery {
                guard self.isCurrent(context), requestID == self.billsRequestID else { throw CancellationError() }
                if self.cardUsesWebKit { return try await self.cardWebBridge.bills(client: self.session.client, year: year, month: month) }
                do { return try await self.session.client.fetchCardBills(year: year, month: month) }
                catch {
                    guard self.isCurrent(context), requestID == self.billsRequestID,
                          !NetworkError.isCancellation(error), !Task.isCancelled else { throw CancellationError() }
                    let statement = try await self.cardWebBridge.bills(client: self.session.client, year: year, month: month)
                    guard self.isCurrent(context), requestID == self.billsRequestID, !Task.isCancelled else {
                        throw CancellationError()
                    }
                    self.cardUsesWebKit = true
                    return statement
                }
            }
            guard isCurrent(context), requestID == billsRequestID else { return }
            session.persistWebSession()
            billsCache[key] = result.bills
            truncatedCache[key] = result.truncated
            cardBills = result.bills
            billTruncated = result.truncated
            let updated = Date()
            billsDates[key] = updated
            billsUpdatedAt = updated
            billsWarning = nil
            billsState = .loaded
        } catch {
            guard isCurrent(context), requestID == billsRequestID else { return }
            if NetworkError.isCancellation(error) {
                billsState = billsCache[key] == nil ? .idle : .loaded
            } else if billsCache[key] == nil {
                billsState = .failed(NetworkError.from(error).message)
            } else {
                billsWarning = "本次查询失败，显示所选月份上次结果：" + NetworkError.from(error).message
                billsState = .loaded
            }
        }
    }

    /// 前后翻月（跨年自动进位）。
    func shiftBillsMonth(_ delta: Int) async {
        var month = billsMonth + delta
        var year = billsYear
        if month < 1 { month = 12; year -= 1 }
        if month > 12 { month = 1; year += 1 }
        await loadBills(year: year, month: month)
    }

    /// 按自然日聚合当前月流水（无流水日补 0，柱数 = 当月天数）。
    func daySpends() -> [CardDaySpend] {
        let cal = Calendar.current
        var buckets: [Date: (spend: Double, recharge: Double, count: Int)] = [:]
        for bill in cardBills {
            guard let time = bill.time else { continue }
            let day = cal.startOfDay(for: time)
            var bucket = buckets[day] ?? (0, 0, 0)
            if bill.amount < 0 {
                bucket.spend += -bill.amount
                bucket.count += 1
            } else if bill.amount > 0 {
                bucket.recharge += bill.amount
            }
            buckets[day] = bucket
        }
        guard let monthDate = cal.date(from: DateComponents(year: billsYear, month: billsMonth)),
              let dayCount = cal.range(of: .day, in: .month, for: monthDate)?.count else { return [] }
        var out: [CardDaySpend] = []
        out.reserveCapacity(dayCount)
        for day in 1...dayCount {
            guard let date = cal.date(from: DateComponents(year: billsYear, month: billsMonth, day: day)) else { continue }
            let bucket = buckets[cal.startOfDay(for: date)] ?? (0, 0, 0)
            out.append(CardDaySpend(date: date, spend: bucket.spend, recharge: bucket.recharge, count: bucket.count))
        }
        return out
    }

    /// 当月消费合计。
    var monthSpendTotal: Double {
        daySpends().reduce(0) { $0 + $1.spend }
    }

    /// 首页一卡通入口卡片的摘要。
    var cardSummaryText: String? {
        guard let balance = cardBalance else { return nil }
        return String(format: "%.2f", balance.balance)
    }

    func liveActivityDataIsReady(for kind: DynamicIslandStore.ContentKind, now: Date = Date()) -> Bool {
        guard hasCurrentLiveActivityAccount else { return false }
        switch kind {
        case .nextCourse: return activitySchedule(now: now).isReady
        case .cardBalance: return cardBalance != nil && cardUpdatedAt != nil
        case .netBalance: return netInfo != nil
        case .electricBalance: return electricInfo != nil
        case .assignments: return activityAssignments.hasLoadedData
        case .planner, .custom: return true
        case .dayOverview:
            let schedule = activitySchedule(now: now, dayOnly: true)
            return schedule.portalLoaded || !schedule.items.isEmpty
        case .academicOverview: return gradesCache != nil
        }
    }

    /// A nil state means unread, never an already loaded empty timetable.
    /// The coordinator can retain an existing Activity while contentReady is false.
    func liveActivityDataStatus(for kind: DynamicIslandStore.ContentKind, now: Date = Date()) -> String {
        guard hasCurrentLiveActivityAccount else { return "等待当前账号登录与缓存加载" }
        func sourceStatus(_ state: LoadState, ready: Bool) -> String {
            if ready { return "已读取当前账号数据" }
            switch state {
            case .loading: return "正在读取"
            case .failed(let message): return "未读取：" + message
            default: return "未读取，请同步所选来源"
            }
        }
        switch kind {
        case .nextCourse, .planner:
            let local = kind == .planner
            let schedule = activitySchedule(now: now, localOnly: local)
            switch schedule.availability {
            case .notLoaded: return sourceStatus(weekState, ready: false)
            case .empty: return local ? "未来七天暂无个人日程" : "未来七天暂无课程或日程"
            case .finished: return local ? "范围内个人日程全部已结束" : "范围内课程与日程全部已结束"
            case .upcoming, .ongoing:
                return schedule.portalLoaded ? "已读取当前账号事项" : "已有可用事项；门户课表尚未完整读取"
            }
        case .cardBalance: return sourceStatus(cardState, ready: cardBalance != nil)
        case .netBalance: return sourceStatus(netState, ready: netInfo != nil)
        case .electricBalance:
            if electricInfo?.unbound == true { return "已读取：尚未绑定宿舍" }
            return sourceStatus(electricState, ready: electricInfo != nil)
        case .assignments:
            let assignments = activityAssignments
            guard assignments.hasLoadedData else { return "作业未读取，请在学习页登录所需平台并同步" }
            return "已读取 \(assignments.loadedPlatformCount) 个平台；仅汇总已同步作业" + (assignments.hasUnreadData ? "（部分未读取）" : "")
        case .dayOverview:
            let schedule = activitySchedule(now: now, dayOnly: true)
            if !schedule.portalLoaded { return schedule.items.isEmpty ? sourceStatus(weekState, ready: false) : "已读取日程；门户课表尚未完整读取" }
            return schedule.items.isEmpty ? "今天暂无课程或日程" : schedule.remainingCount == 0 ? "今天的事项全部已结束" : "已读取今日课表与日程"
        case .academicOverview: return sourceStatus(gradesState, ready: gradesCache != nil)
        case .custom: return "只读当前账号已加载缓存；缺失变量显示未读取"
        }
    }

    func assignmentOverview(at now: Date) -> AssignmentOverview {
        var states = assignmentStates
        states[.cg] = cgState
        var dates = assignmentUpdatedAt
        dates[.cg] = cgUpdatedAt
        return AssignmentOverview(source: activityAssignments, now: now, states: states, dates: dates)
    }

    private var activityAssignments: LiveActivityAssignments {
        LiveActivityAssignments(cg: cgReport, reports: assignmentReports)
    }

    private var activityAssignmentsReadAt: Date? {
        let dates = [LearningPlatform.mooc, .chaoxing].compactMap { platform -> Date? in
            guard assignmentReports[platform] != nil else { return nil }
            return assignmentUpdatedAt[platform] ?? .distantPast
        }
        return (dates + (cgReport == nil ? [] : [cgUpdatedAt ?? .distantPast])).min()
    }

    private func activityTemplateSnapshot(now: Date, keys: Set<String>) -> (values: [String: String], expiration: Date?) {
        var values: [String: String] = [:]
        var expirations: [Date] = []
        let cal = Calendar.current
        if keys.contains("date") { values["date"] = LiveActivityDataPolicy.dateText(now, format: "yyyy-MM-dd") }
        if keys.contains("time") {
            values["time"] = LiveActivityDataPolicy.dateText(now, format: "HH:mm")
            expirations.append(cal.dateInterval(of: .minute, for: now)?.end ?? now.addingTimeInterval(60))
        }
        if keys.contains("week") {
            values["week"] = timetableWeekLabel(week: Semester.displayWeekNumber(containing: now)).compact
        }
        if !keys.isDisjoint(with: ["date", "week"]) {
            expirations.append(cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now))!)
        }
        if !keys.isDisjoint(with: ["course", "room", "start", "end"]) {
            let schedule = activitySchedule(now: now)
            if let next = schedule.next {
                values["course"] = next.occurrence.slot.name
                values["room"] = next.occurrence.slot.room
                values["start"] = LiveActivityDataPolicy.dateText(next.start, format: "MM-dd HH:mm")
                values["end"] = LiveActivityDataPolicy.dateText(next.end, format: "MM-dd HH:mm")
                expirations.append(next.isOngoing(at: now) ? next.end : next.start)
            } else if schedule.isReady {
                values["course"] = schedule.availability == .empty ? "无课程或日程" : "全部已结束"
                expirations.append(cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now))!)
            }
        }
        if keys.contains("card") {
            values["card"] = LiveActivityDataPolicy.money(cardBalance?.balance)
            if values["card"] != nil { expirations.append((cardUpdatedAt ?? .distantPast).addingTimeInterval(LiveActivityContentState.accountFreshness)) }
        }
        if keys.contains("net") {
            values["net"] = LiveActivityDataPolicy.money(netInfo?.balance)
            if values["net"] != nil { expirations.append((netUpdatedAt ?? .distantPast).addingTimeInterval(LiveActivityContentState.accountFreshness)) }
        }
        if keys.contains("electric"), let electric = electricInfo {
            if electric.unbound { values["electric"] = "未绑定" }
            else if let kwh = electric.remainKwh, kwh.isFinite { values["electric"] = String(format: "%.1f kWh", kwh) }
            if values["electric"] != nil, !electric.unbound {
                expirations.append((electricUpdatedAt ?? .distantPast).addingTimeInterval(LiveActivityContentState.accountFreshness))
            }
        }
        if keys.contains("pending") {
            values["pending"] = activityAssignments.pendingText
            if values["pending"] != nil, let timestamp = activityAssignmentsReadAt {
                expirations.append(timestamp.addingTimeInterval(LiveActivityContentState.accountFreshness))
            }
        }
        if keys.contains("gpa"), gradesCache != nil, let gpa = LiveActivityAcademic(semesters: grades).gpa {
            values["gpa"] = String(format: "%.2f", gpa)
            expirations.append((gradesUpdatedAt ?? .distantPast).addingTimeInterval(LiveActivityContentState.gradesFreshness))
        }
        return (values, expirations.min())
    }

    /// Pure publication from current-account caches. nil is reserved for unread sources.
    func liveActivityState(store: DynamicIslandStore, now: Date = Date()) -> NEULumenActivityAttributes.ContentState? {
        guard hasCurrentLiveActivityAccount else { return nil }
        func content(_ title: String, subtitle: String, value: String,
                     updatedAt: Date = .distantPast, start: Date? = nil, end: Date? = nil,
                     symbol: String? = nil, secondary: String? = nil, progress: Double? = nil,
                     countdown: String? = nil, destination: String = "settings",
                     details: [LiveActivityDetail] = [], phase: String? = nil,
                     staleAfter: Date? = nil, scheduleTime: String? = nil) -> NEULumenActivityAttributes.ContentState {
            NEULumenActivityAttributes.ContentState(title: String(title.prefix(80)), subtitle: String(subtitle.prefix(160)),
                  value: String(value.prefix(32)), kind: store.kind.rawValue, updatedAt: updatedAt,
                  startDate: start, endDate: end, accent: LiveActivityDataPolicy.accent(store.accent),
                  symbolName: LiveActivityDataPolicy.symbol(symbol ?? store.kind.icon),
                  secondaryValue: secondary.map { String($0.prefix(64)) },
                  progress: store.showProgress ? LiveActivityDataPolicy.progress(progress) : nil,
                  countdownTitle: countdown,
                  destinationPath: LiveActivityDataPolicy.destinations.contains(destination) ? destination : "settings",
                  staleAfter: staleAfter,
                  countdownTarget: ["距上课", "距开始", "距考试"].contains(countdown ?? "") ? "start" : end != nil ? "end" : nil,
                  detailItems: details.isEmpty ? nil : details, phase: phase, scheduleTime: scheduleTime).boundedText()
        }
        func detail(_ label: String, _ value: String?, temporal: Bool = false) -> LiveActivityDetail? {
            LiveActivityText.detail(label, value, timeSensitive: temporal)
        }
        func syncDetail(_ date: Date?) -> LiveActivityDetail? {
            guard let date, date != .distantPast, date.timeIntervalSinceReferenceDate.isFinite else { return nil }
            return detail("同步", LiveActivityDataPolicy.dateText(date, format: "MM-dd HH:mm"))
        }
        let dayEnd = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: now))!
        switch store.kind {
        case .nextCourse, .planner:
            let local = store.kind == .planner
            let schedule = activitySchedule(now: now, localOnly: local)
            guard schedule.isReady else { return nil }
            let readAt = local ? nil : activityScheduleReadAt(now: now)
            guard let next = schedule.next else {
                let empty = schedule.availability == .empty
                return content(local ? (empty ? "近期暂无个人日程" : "范围内日程已结束") :
                    (empty ? "暂无后续课程或日程" : "课程与日程已结束"),
                    subtitle: local ? "未来七天的本机日程已读取" : "未来七个自然日的课表与日程已读取",
                    value: empty ? "无事项" : "已结束", updatedAt: readAt ?? .distantPast, destination: "course",
                    details: [detail("范围", "未来七个自然日"), detail("已加载", "\(schedule.items.count) 项")].compactMap { $0 },
                    phase: empty ? "empty" : "finished", staleAfter: dayEnd)
            }
            let ongoing = next.isOngoing(at: now)
            let personal = next.occurrence.slot.kind == "custom"
            let exam = next.occurrence.slot.kind == "exam"
            let label = exam ? (ongoing ? "距交卷" : "距考试")
                : local || personal ? (ongoing ? "距结束" : "距开始") : (ongoing ? "距下课" : "距上课")
            let date = LiveActivityDataPolicy.dateText(next.start, format: "MM-dd HH:mm")
            let endFormat = Calendar.current.isDate(next.start, inSameDayAs: next.end) ? "HH:mm" : "MM-dd HH:mm"
            let scheduleTime = "课表记录 \(date)–" + LiveActivityDataPolicy.dateText(next.end, format: endFormat)
            let room = next.occurrence.slot.room.isEmpty ? "地点未读取" : next.occurrence.slot.room
            let partial = !schedule.portalLoaded ? " · 课表未完整读取" : ""
            let note = planner.events.first { $0.id == next.occurrence.slot.eventID }?.note
            let week = Semester.displayWeekNumber(containing: next.occurrence.date)
            var details = schedule.expandedDetails(for: next, at: now, note: note, weekLabel: timetableWeekLabel(week: week).compact)
            if !local && !schedule.portalLoaded, let row = detail("来源", "课表尚未完整读取") { details.insert(row, at: 0) }
            return content(next.occurrence.slot.name, subtitle: "\(room) · \(date)\(partial)",
                value: "", updatedAt: readAt ?? .distantPast,
                start: next.start, end: next.end, symbol: exam ? "pencil" : nil, secondary: ongoing ? "进行中" : "即将开始",
                progress: next.progress(at: now), countdown: label, destination: "course",
                details: details, phase: ongoing ? "ongoing" : "upcoming", scheduleTime: scheduleTime)
        case .cardBalance:
            guard let balance = LiveActivityDataPolicy.money(cardBalance?.balance), let updatedAt = cardUpdatedAt else { return nil }
            return content("校园卡余额", subtitle: cardWarning == nil ? "最近同步的真实可用余额" : "本次同步失败，保留上次真实余额",
                value: balance, updatedAt: updatedAt, secondary: cardBalance?.status, destination: "card",
                details: [detail("卡状态", cardBalance?.status), detail("补助", LiveActivityDataPolicy.money(cardBalance?.subsidy)),
                          detail(cardWarning == nil ? "来源" : "同步状态", cardWarning == nil ? "校园卡系统可用余额" : "本次失败，保留上次余额"),
                          syncDetail(updatedAt)].compactMap { $0 })
        case .custom:
            let keys = LiveActivityTemplate.dependencies(in: [store.customTitle, store.customSubtitle, store.customValue])
            let snapshot = activityTemplateSnapshot(now: now, keys: keys)
            let values = snapshot.values
            let rawTitle = store.customTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = LiveActivityTemplate.render(rawTitle.isEmpty ? "东大提醒" : rawTitle, values: values, limit: 80)
            let subtitle = LiveActivityTemplate.render(store.customSubtitle, values: values, limit: 160)
            var value = LiveActivityTemplate.render(store.customValue, values: values, limit: 32)
            let deadline = store.customDeadlineEnabled && store.customDeadline.timeIntervalSinceReferenceDate.isFinite ? store.customDeadline : nil
            if let deadline, value.isEmpty {
                value = deadline > now ? LiveActivityDataPolicy.countdown(to: deadline, at: now) : "已到期"
            }
            var customDetails: [LiveActivityDetail] = []
            if deadline != nil, !store.customValue.isEmpty, let row = detail("辅助值", value) { customDetails.append(row) }
            if let deadline, let row = detail("截止", LiveActivityDataPolicy.dateText(deadline, format: "MM-dd HH:mm")) { customDetails.append(row) }
            var state = content(title, subtitle: subtitle, value: value, end: deadline, symbol: store.customIcon,
                countdown: deadline.map { $0 > now ? "距截止" : "已到期" }, destination: "settings",
                details: customDetails)
            state.staleAfter = snapshot.expiration
            return state.boundedText()
        case .netBalance:
            guard let net = netInfo, let balance = LiveActivityDataPolicy.money(net.balance) else { return nil }
            let usage = net.usageFacts.map { detail($0.0, $0.1) }
            return content("校园网余额", subtitle: "最近成功同步的余额与用量", value: balance,
                updatedAt: netUpdatedAt ?? .distantPast,
                secondary: net.flowFromPortal ? "本月流量 \(net.usedFlowText)" : "本月流量未读取", destination: "card",
                details: (usage + [syncDetail(netUpdatedAt)]).compactMap { $0 })
        case .electricBalance:
            guard let electric = electricInfo else { return nil }
            let electricDetails = [detail("房间", electric.roomLabel), detail("房间码", electric.roomNo),
                                   detail("抄表", electric.lastReadAt), syncDetail(electricUpdatedAt)].compactMap { $0 }
            if electric.unbound {
                return content("宿舍电量", subtitle: "在校园卡页填写宿舍房间码后同步", value: "未绑定",
                    updatedAt: electricUpdatedAt ?? .distantPast, destination: "card",
                    details: [detail("绑定", "尚未绑定宿舍"), syncDetail(electricUpdatedAt)].compactMap { $0 })
            }
            guard let remaining = electric.remainKwh, remaining.isFinite else {
                return content("宿舍电量", subtitle: "接口已读取，但未提供可用余量", value: "未读取",
                    updatedAt: electricUpdatedAt ?? .distantPast, destination: "card", details: electricDetails)
            }
            return content("宿舍电量", subtitle: "最近读取的剩余电量", value: String(format: "%.1f kWh", remaining),
                updatedAt: electricUpdatedAt ?? .distantPast,
                secondary: remaining <= 5 ? "电量偏低，请及时检查缴费" : "以校园电费系统最新数据为准", destination: "card",
                details: electricDetails + [detail("提示", remaining <= 5 ? "余量偏低，请检查缴费" : "以电费系统最新数据为准")].compactMap { $0 })
        case .assignments:
            let assignments = activityAssignments
            guard assignments.hasLoadedData else { return nil }
            let timestamp = activityAssignmentsReadAt ?? .distantPast
            let expiration = assignments.pending.compactMap(\.deadline).filter { $0 > now }.min()
            let coverage = "仅汇总已同步的 \(assignments.loadedPlatformCount) 个平台" + (assignments.hasUnreadData ? " · 部分未读取" : "")
            let taskDetails = [detail("平台", "已同步 \(assignments.loadedPlatformCount) 个"),
                               detail("覆盖", assignments.hasUnreadData ? "部分未读取，不视为零待办" : "仅统计已同步作业"),
                               detail("已完成", "\(assignments.completedCount) 项", temporal: true)].compactMap { $0 }
            guard let pending = assignments.pendingText else {
                return content("学习作业", subtitle: coverage, value: "待同步", updatedAt: timestamp,
                    secondary: "请进入学习页完成平台登录与同步", destination: "learning",
                    details: taskDetails, staleAfter: expiration)
            }
            guard let next = assignments.next(at: now) else {
                return content("已同步作业已完成", subtitle: coverage, value: "待办 \(pending)", updatedAt: timestamp,
                    progress: assignments.progress, destination: "learning", details: taskDetails,
                    phase: "finished", staleAfter: expiration)
            }
            let deadline = next.deadline.flatMap { $0 > now ? $0 : nil }
            let overdue = assignments.overdueCount(at: now)
            let nearestDetails = [detail("待办", "\(pending) 项", temporal: true), detail("来源", next.platform),
                                  next.deadline.flatMap { detail("截止", LiveActivityDataPolicy.dateText($0, format: "MM-dd HH:mm")) },
                                  overdue > 0 ? detail("已截止未完成", "\(overdue) 项", temporal: true) : nil].compactMap { $0 }
            return content(next.title, subtitle: "\(next.platform) · \(coverage)", value: "待办 \(pending)",
                updatedAt: timestamp, end: deadline,
                secondary: overdue > 0 ? "\(overdue) 项已截止但未完成" : "按截止日期优先展示",
                progress: assignments.progress, countdown: deadline == nil ? nil : "距截止", destination: "learning",
                details: nearestDetails + taskDetails, staleAfter: expiration)
        case .dayOverview:
            let schedule = activitySchedule(now: now, dayOnly: true)
            guard schedule.isReady else { return nil }
            let next = schedule.next
            let readAt = activityScheduleReadAt(now: now, dayOnly: true)
            let summary = next.map { ($0.isOngoing(at: now) ? "正在进行：" : "下一项：") + $0.occurrence.slot.name }
                ?? (schedule.items.isEmpty ? "今天暂无已加载事项" : "今天已加载的事项已全部结束")
            let count = schedule.items.count
            let courseCount = schedule.items.filter { $0.occurrence.slot.kind == "course" }.count
            let examCount = schedule.items.filter { $0.occurrence.slot.kind == "exam" }.count
            var dayDetails = [detail("已读课程", "\(courseCount) 门"), detail("已读考试", "\(examCount) 场"),
                              detail("已读日程", "\(count - courseCount - examCount) 项"),
                              detail("待完成", "\(schedule.remainingCount) 项", temporal: true),
                              detail("已结束", "\(schedule.finishedCount) 项", temporal: true)].compactMap { $0 }
            if let next {
                if let row = detail(next.isOngoing(at: now) ? "当前" : "下一项", next.occurrence.slot.name, temporal: true) { dayDetails.insert(row, at: 0) }
                if let row = detail("时间地点", LiveActivityDataPolicy.dateText(next.start, format: "HH:mm") + " " + LiveActivityText.clean(next.occurrence.slot.room)) { dayDetails.append(row) }
            }
            if !schedule.portalLoaded, let row = detail("来源", "课表未完整读取") { dayDetails.insert(row, at: 0) }
            let boundary = schedule.items.flatMap { [$0.start, $0.end] }.filter { $0 > now }.min() ?? dayEnd
            return content("今日总览", subtitle: schedule.portalLoaded ? summary : summary + " · 课表未完整读取",
                value: "剩余 \(schedule.remainingCount)", updatedAt: readAt ?? .distantPast,
                secondary: "已结束 \(schedule.finishedCount) / 已加载 \(count)",
                progress: count > 0 ? Double(schedule.finishedCount) / Double(count) : nil, destination: "course",
                details: dayDetails, phase: schedule.availability.rawValue, staleAfter: min(dayEnd, boundary))
        case .academicOverview:
            guard gradesCache != nil else { return nil }
            let academic = LiveActivityAcademic(semesters: grades)
            guard let gpa = academic.gpa else {
                return content("学业总览", subtitle: academic.semester?.name ?? "成绩报告已读取", value: "暂无可统计成绩",
                    updatedAt: gradesUpdatedAt ?? .distantPast,
                    secondary: "缺失或未知成绩不会作为零分统计", destination: "learning",
                    details: [detail("学期", academic.semester?.name), detail("已加载", "\(academic.courseCount) 门"),
                              detail("统计", "缺失与未知成绩不按零分计入"), syncDetail(gradesUpdatedAt)].compactMap { $0 })
            }
            var details: [String] = []
            if let average = academic.weightedAverage { details.append(String(format: "均分 %.1f", average)) }
            if let credits = academic.credits { details.append(String(format: "计入 %.1f 学分", credits)) }
            return content("学业总览", subtitle: academic.semester?.name ?? "已加载学期",
                value: String(format: "GPA %.2f", gpa), updatedAt: gradesUpdatedAt ?? .distantPast,
                secondary: details.joined(separator: " · "), progress: academic.progress, destination: "learning",
                details: [detail("学期", academic.semester?.name),
                          academic.credits.flatMap { detail("计入学分", String(format: "%.1f 学分", $0)) },
                          academic.weightedAverage.flatMap { detail("加权均分", String(format: "%.1f", $0)) },
                          detail("有效成绩", "\(academic.scoredCount) / \(academic.courseCount) 门"),
                          syncDetail(gradesUpdatedAt)].compactMap { $0 })
        }
    }
}

/// 组合根：App 根部创建并注入。
extension PortalRepository {
    var hasCurrentReminderAccount: Bool { hasCurrentLiveActivityAccount }
    var latestReminderWeekUpdate: Date? { weekUpdatedAt.values.max() }

    func loadAcademicServices(force: Bool = false) async {
        let epoch = session.requestEpoch
        await ensureLoadedForCurrentUser()
        guard session.requestEpoch == epoch, let context = requestContext, !Task.isCancelled else { return }
        guard let account = session.user?.sid, !account.isEmpty else {
            academicServicesRequest = UUID()
            academicServices = []
            let message = "当前账号未提供学号，无法读取教务目录。"
            academicServicesError = message
            academicServicesState = .failed(message)
            return
        }
        if !force, academicServicesState == .loaded || academicServicesState == .loading { return }
        let token = UUID(); academicServicesRequest = token; academicServicesState = .loading; academicServicesError = nil
        defer {
            // A cancelled read can also return a value. Never strand a later page in .loading.
            if isCurrent(context), academicServicesRequest == token, academicServicesState == .loading {
                academicServicesState = academicServices.isEmpty ? .idle : .loaded
            }
        }
        do {
            let result = try await withRecovery { try await self.session.client.fetchAcademicServiceDirectory(expectedAccount: account) }
            guard isCurrent(context), academicServicesRequest == token, !Task.isCancelled else { return }
            academicServices = result; academicServicesState = .loaded
        } catch {
            guard isCurrent(context), academicServicesRequest == token else { return }
            if Task.isCancelled || NetworkError.isCancellation(error) { return }
            academicServicesError = NetworkError.from(error).message
            academicServicesState = academicServices.isEmpty ? .failed(academicServicesError!) : .loaded
        }
    }
    func academicExams(term: String) -> [AcademicExam] { academicExamCache[term] ?? [] }
    func academicExamsState(term: String) -> LoadState { academicExamStates[term] ?? .idle }
    func academicExamsDate(term: String) -> Date? { academicExamDates[term] }
    var latestAcademicExamUpdate: Date? { academicExamDates.values.max() }
    func academicExamsError(term: String) -> String? { academicExamErrors[term] }
    private var timetableExamTerm: AcademicTerm? { academicTerms.first(where: \.current) ?? academicTerms.first }

    var timetableExamStatus: String? {
        guard let term = timetableExamTerm else {
            if case .failed = academicState(for: .terms) { return "暂未同步教务考试，课表保留已读取的安排。" }
            if academicState(for: .terms) == .loaded { return "学校暂未返回学期，未能同步考试。可下拉刷新重试。" }
            return nil
        }
        if academicExamsError(term: term.code) != nil {
            return academicExamsDate(term: term.code) == nil ? "暂未同步教务考试，可刷新课表重试。" : "考试同步失败，显示上次读取的安排。"
        }
        return nil
    }

    private func loadScheduleExams(force: Bool) async {
        let epoch = session.requestEpoch
        await loadAcademicQuery(.terms, force: force)
        guard !Task.isCancelled, session.requestEpoch == epoch else { return }
        guard let term = timetableExamTerm, !term.code.isEmpty else {
            if timetableExamStatus != nil { systemCalendar.examReadFailed() }
            return
        }
        await loadAcademicExams(term: term.code, force: force)
    }

    func setAutomaticExamCalendar(_ enabled: Bool, term: String? = nil) async {
        guard let context = requestContext, !Task.isCancelled else { return }
        // The timetable and exam list share this setting. A permission sheet
        // can outlive a newer choice made from the other screen.
        let request = UUID()
        examCalendarRequest = request
        if enabled && !systemCalendar.eventsAllowed {
            await systemCalendar.requestAccess(events: true)
        }
        guard isCurrent(context), examCalendarRequest == request, !Task.isCancelled else { return }
        systemCalendar.setAutomaticExams(enabled)
        guard enabled, systemCalendar.automaticExams else { return }
        if let term, !term.isEmpty { await loadAcademicExams(term: term, force: true) }
        else { await loadScheduleExams(force: true) }
    }

    func loadAcademicExams(term: String, force: Bool = false) async {
        await ensureLoadedForCurrentUser()
        guard let context = requestContext, let account = session.user?.sid, !account.isEmpty, !term.isEmpty, !Task.isCancelled else { return }
        if let task = academicExamTasks[term] { await task.value; return }
        if !force, DataFreshness.isFresh(academicExamDates[term], for: 300) { return }
        let token = UUID(); academicExamRequests[term] = token; academicExamStates[term] = .loading; academicExamErrors[term] = nil
        let task = Task { @MainActor in
            await self.readAcademicExams(term: term, context: context, token: token)
        }
        academicExamTasks[term] = task
        await task.value
    }

    private func readAcademicExams(term: String, context: RepositoryRequestContext, token: UUID) async {
        defer {
            if isCurrent(context), academicExamRequests[term] == token { academicExamTasks[term] = nil }
        }
        do {
            let result = try await withRecovery {
                try await self.session.client.fetchAcademicExams(termCode: term, expectedAccount: context.account)
            }
            guard isCurrent(context), academicExamRequests[term] == token, !Task.isCancelled else { return }
            let updated = Date()
            let previous = academicExamCache[term] ?? []
            if academicExamCache[term] != result { academicExamRevision &+= 1 }
            academicExamCache[term] = result; academicExamStates[term] = .loaded; academicExamDates[term] = updated
            savedTimetable.exams[term] = .init(updatedAt: updated, entries: result)
            for entry in savedTimetable.exams.sorted(by: { $0.value.updatedAt < $1.value.updatedAt })
                .prefix(max(0, savedTimetable.exams.count - 8)) {
                savedTimetable.exams.removeValue(forKey: entry.key)
            }
            persistTimetable()
            if systemCalendar.automaticExams {
                systemCalendar.syncExams(ExamCalendarBatch(current: result, previous: previous, now: updated))
            }
            enqueueWidgetSnapshotPublication()
            if #available(iOS 26.0, *) {
                AcademicExamAlarmStore.shared.reconcile(exams: result, term: term, owner: CampusReminderStore.key(context.account))
            }
        } catch {
            guard isCurrent(context), academicExamRequests[term] == token else { return }
            if NetworkError.isCancellation(error) { academicExamStates[term] = academicExamCache[term] == nil ? .idle : .loaded; return }
            let message = NetworkError.from(error).message
            academicExamErrors[term] = message
            systemCalendar.examReadFailed()
            academicExamStates[term] = academicExamCache[term] == nil ? .failed(message) : .loaded
        }
    }

    func reminderSnapshot(preferences: CampusReminderPreferences, now: Date = Date()) -> CampusReminderSnapshot {
        guard hasCurrentLiveActivityAccount else { return .init() }
        var output = CampusReminderSnapshot()
        let start = Calendar.current.startOfDay(for: now)
        let end = Calendar.current.date(byAdding: .day, value: CampusReminderPolicy.horizonDays, to: start)!
        // Match portal duplicates exactly as the timetable does. The term loop
        // below supplies the official reminder, including start-only exams.
        let portal = timetableOccurrences(from: start, to: end, includeExamsWithoutEnd: true)
            .filter { $0.slot.examID == nil }
        let occurrences = portal + localOccurrences(from: start, to: end)
        output.readySources = Set(weekCache.keys.map { "week:" + AcademicQueryPolicy.schoolDay($0) }).union(["planner", "daily"])
        let schedule = LiveActivitySchedule.snapshot(occurrences, from: start, to: end, at: now, portalLoaded: true)
        func timed(_ id: String, _ kind: CampusReminderKind, _ title: String, _ body: String, _ event: Date, _ lead: Int, _ destination: String, _ source: String) {
            guard event > now else { return }
            var item = CampusReminderPolicy.timed(id: id, kind: kind, title: title, body: body, event: event, lead: lead, destination: destination)
            item.sourceKey = source
            if item.fireAt <= now { item.fireAt = now.addingTimeInterval(5) }
            output.planned.append(item)
        }
        for item in schedule.items {
            let slot = item.occurrence.slot
            let kind: CampusReminderKind = slot.eventID == nil ? (slot.kind == "exam" ? .exam : .course) : .planner
            let lead = kind == .planner ? preferences.plannerLead : kind == .exam ? preferences.examLead : preferences.courseLead
            let event = CampusReminderPolicy.clock(day: item.occurrence.date, minutes: slot.startMinutes) ?? item.start
            timed(item.occurrence.id, kind, slot.name + "即将开始", "\(slot.timeText) · \(slot.room)", event, lead, "course",
                kind == .planner ? "planner" : "week:" + AcademicQueryPolicy.schoolDay(LiveActivityDataPolicy.portalWeekStart(for: item.occurrence.date)))
        }
        for (term, exams) in academicExamCache {
            output.readySources.insert("exam:" + term)
            for exam in exams {
                guard let start = exam.start else { continue }
                timed("exam:" + exam.id, .exam, exam.title + "考试提醒", [exam.dateText, exam.timeText, exam.place, exam.seat.isEmpty ? "" : "座位 " + exam.seat].filter { !$0.isEmpty }.joined(separator: " · "), start, preferences.examLead, "academic", "exam:" + term)
            }
        }
        let assignments = LiveActivityAssignments(cg: cgReport, reports: assignmentReports)
        output.confirmedAssignments = assignments.confirmedIDs
        for platform in assignments.loadedPlatforms.subtracting(assignments.partialPlatforms) {
            output.readySources.insert("assignment:" + platform.title)
        }
        for item in assignments.pending {
            guard let deadline = item.deadline else { continue }
            // This deadline alone is sufficient to retire obsolete future notifications.
            if deadline <= now { output.confirmedAssignments.insert(item.id); continue }
            output.planned += CampusReminderPolicy.assignmentReminders(
                id: item.id, title: item.title, platform: item.platform, deadline: deadline,
                deadlineText: LiveActivityDataPolicy.dateText(deadline, format: "MM-dd HH:mm"),
                preferences: preferences, now: now)
        }
        if preferences.systemEvents {
            if systemCalendar.updatedAt != nil { output.readySources.insert("system") }
            for item in systemCalendar.agenda {
                let event = item.allDay ? (Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: item.date) ?? item.date) : item.date
                timed("system:" + item.id, .planner, item.title, item.source + (item.location.isEmpty ? "" : " · " + item.location), event,
                    item.allDay ? 0 : preferences.plannerLead, "course", "system")
            }
        } else { output.readySources.insert("system") }
        func balance(_ id: String, _ value: Double?, _ threshold: Double, _ updated: Date?, _ title: String, _ unit: String) {
            guard let value, value.isFinite, let updated else { return }
            let low = value < threshold
            output.changes.append(.init(id: "balance:" + id, kind: .balance,
                fingerprint: low ? "low:" + AcademicQueryPolicy.schoolDay(now) : "normal", title: low ? title : "",
                body: "最近同步余量 \(value.formatted(.number.precision(.fractionLength(0...2))))\(unit)，低于提醒阈值 \(threshold.formatted())\(unit)。",
                destination: "card", updatedAt: updated, notifyFirst: true))
        }
        balance("card", cardBalance?.balance, preferences.cardThreshold, cardUpdatedAt, "校园卡余额偏低", "元")
        balance("net", netInfo?.balance, preferences.netThreshold, netUpdatedAt, "网费余额偏低", "元")
        if electricInfo?.unbound == false {
            balance("electric:" + electricRoomCode, electricInfo?.remainKwh, preferences.electricityThreshold, electricUpdatedAt, "宿舍电量偏低", "度")
        }
        if let updated = gradesUpdatedAt, gradesWarning == nil {
            let raw = grades.map { term in term.name + ":" + term.courses.map { $0.id }.sorted().joined(separator: ";") }.sorted().joined(separator: "|")
            output.changes.append(.init(id: "grades", kind: .grades, fingerprint: CampusReminderStore.key(raw),
                title: "教务成绩有更新", body: "最新同步的成绩与上次记录有变化，点击查看成绩与绩点。", destination: "grades", updatedAt: updated))
        }
        if let updated = todosUpdatedAt {
            let raw = todos.map { $0.title + "|" + $0.instance + "|" + $0.node + "|" + String($0.percent) }.sorted().joined(separator: ";")
            output.changes.append(.init(id: "affairs", kind: .affairs, fingerprint: CampusReminderStore.key(raw),
                title: "办事进度有变化", body: "最新同步的在办事项或办理节点有变化。", destination: "affairs", updatedAt: updated))
        }
        if let updated = newsUpdatedAt, let item = news.first {
            output.changes.append(.init(id: "news", kind: .news, fingerprint: item.id, title: "校园资讯有更新",
                body: item.title, destination: "news", updatedAt: updated))
        }
        for offset in 0..<7 {
            guard let day = CampusReminderPolicy.calendar.date(byAdding: .day, value: offset, to: now),
                  let date = CampusReminderPolicy.calendar.date(bySettingHour: preferences.dailyHour, minute: preferences.dailyMinute, second: 0, of: day) else { continue }
            output.planned.append(.init(id: "daily:" + AcademicQueryPolicy.schoolDay(day), kind: .daily,
                title: "每日校园安排", body: "查看课程、本机日程、作业截止与校园账户，及时确认最新安排。", fireAt: date, destination: "course", sourceKey: "daily"))
        }
        return output
    }

    func prepareReminderData(preferences: CampusReminderPreferences, background: Bool = false,
                             onUpdate: (@MainActor () async -> Void)? = nil) async {
        await ensureLoadedForCurrentUser()
        guard hasCurrentReminderAccount, preferences.enabled, !Task.isCancelled else { return }
        var work: [Task<Void, Never>] = []
        if preferences.allows(.course) || preferences.allows(.exam) || preferences.allows(.daily) {
            work.append(Task { @MainActor in
                var week = LiveActivityDataPolicy.portalWeekStart(for: Date())
                for _ in 0..<3 {
                    guard !Task.isCancelled else { return }
                    await self.loadDisplayWeek(starting: week, force: background)
                    await onUpdate?()
                    week = Calendar.current.date(byAdding: .day, value: 7, to: week)!
                }
            })
        }
        if preferences.allows(.balance) {
            work.append(Task { @MainActor in
                await self.loadCardOverview(force: background)
                await onUpdate?()
            })
        }
        if preferences.allows(.exam) {
            work.append(Task { @MainActor in
                await self.loadAcademicQuery(.terms, force: background)
                guard !Task.isCancelled, let term = self.academicTerms.first(where: { $0.current }) ?? self.academicTerms.first else { return }
                await self.loadAcademicExams(term: term.code, force: background)
                await onUpdate?()
            })
        }
        if preferences.allows(.grades) {
            work.append(Task { @MainActor in
                await self.loadGrades(force: background)
                await onUpdate?()
            })
        }
        if preferences.allows(.affairs) || preferences.allows(.news) {
            work.append(Task { @MainActor in
                await self.refreshHome(force: background)
                await onUpdate?()
            })
        }
        if preferences.systemEvents {
            work.append(Task { @MainActor in
                await self.systemCalendar.refresh(start: Date(), end: Date().addingTimeInterval(14 * 86400))
                await onUpdate?()
            })
        }
        let requests = work
        await withTaskCancellationHandler {
            for task in requests { await task.value }
        } onCancel: { requests.forEach { $0.cancel() } }
    }
}
