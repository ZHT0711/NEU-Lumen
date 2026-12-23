"""Create a disposable Debug-simulator fixture; other build modes fail at compile time."""
from pathlib import Path
import shutil
import sys

from ui_layout_fixture import inject as inject_measured_ui
from haptics_ui_fixture import inject as inject_haptics_ui

root = Path(__file__).resolve().parents[1]
destination = Path(sys.argv[1]).resolve()
# Reject all paths inside/above the Release source tree, including symlink aliases.
if destination == root or root in destination.parents or destination in root.parents:
    raise RuntimeError("UI fixture destination must be outside the production repository")
destination.mkdir(parents=True, exist_ok=True)
for name in ["NEU-Lumen", "NEU-LumenLiveActivity", "NEU-Lumen.xcodeproj"]:
    shutil.copytree(root / name, destination / name, dirs_exist_ok=True)
shutil.copyfile(root / "LICENSE", destination / "LICENSE")
inject_measured_ui(root, destination)
inject_haptics_ui(root, destination)
demo_source = destination / "NEU-Lumen/Core/Services/DemoData.swift"
demo_source.write_text(demo_source.read_text(encoding="utf-8").replace(
    'department: "计算机科学与工程学院"', 'department: "未来技术学院"'
), encoding="utf-8")
repository = destination / "NEU-Lumen/Core/Services/PortalRepository.swift"
repository.write_text(repository.read_text(encoding="utf-8").replace(
    'let intelligence = CampusIntelligenceStore()',
    '''let intelligence = CampusIntelligenceStore(availability: {
        ProcessInfo.processInfo.arguments.contains("--screen=home")
    }, generate: { input in
        input.feature == .news
            ? "模拟器合成要闻摘要，用于检查摘要卡片与新闻列表的布局，不代表真实新闻内容。"
            : "模拟器合成作业摘要：请在学习页查看待完成的演示作业；此摘要仅用于界面验证。"
    })'''
), encoding="utf-8")
with repository.open("a", encoding="utf-8") as stream:
    stream.write(r'''

// Only in the disposable UI validation copy.
extension PortalRepository {
    func verifyRequestRecovery() async throws {
        var attempts = 0
        let value = try await withRecovery { () async throws -> Int in
            attempts += 1
            if attempts == 1 { throw CancellationError() }
            return 42
        }
        guard value == 42, attempts == 2 else { throw NetworkError(message: "Interrupted card request was not retried") }

        var cancelledAttempts = 0
        let cancelled = Task { @MainActor in
            try await self.withRecovery { () async throws -> Int in
                cancelledAttempts += 1
                withUnsafeCurrentTask { $0?.cancel() }
                throw CancellationError()
            }
        }
        do {
            _ = try await cancelled.value
            throw NetworkError(message: "Cancelled view task returned success")
        } catch is CancellationError { }
        guard cancelledAttempts == 1 else { throw NetworkError(message: "Cancelled view task was replayed") }

        let savedGeneration = accountGeneration
        defer { accountGeneration = savedGeneration }
        var staleAttempts = 0
        do {
            _ = try await withRecovery { () async throws -> Int in
                staleAttempts += 1
                self.accountGeneration = UUID()
                throw CancellationError()
            }
            throw NetworkError(message: "Old account request returned success")
        } catch is CancellationError { }
        guard staleAttempts == 1 else { throw NetworkError(message: "Old account request was replayed") }
    }

    func seedUIValidation() {
        loadedForSID = session.user?.sid.isEmpty == false ? session.user!.sid : (session.user?.uid ?? "")
        loadedForEpoch = session.requestEpoch
        planner.activate(account: loadedForSID)
        // Synthetic screenshot-only source values; never uploaded or used by the Release IPA.
        user = DemoData.user
        dataCards = DemoData.dataCards
        apps = DemoData.apps
        appsLoaded = true
        appsUpdatedAt = Date()
        favorites.activate(account: loadedForSID ?? "", apps: apps)
        cardBalance = CardBalance(balance: 66.50, subsidy: 7.50, status: "正常卡")
        cardState = .loaded
        cardUpdatedAt = Date()
        netInfo = NetUsageInfo(balance: 25.00, monthBytes: 3 * 1024 * 1024 * 1024,
            monthSeconds: 7200, monthTimes: 12, flowFromPortal: true)
        netState = .loaded
        electricRoom = "1234567"
        electricRoomHistory = ["1234567", "2345678"]
        electricInfo = ElectricInfo(unbound: false, remainKwh: 48.5, roomNo: "1234567", roomLabel: "合成房间", lastReadAt: "合成抄表时间")
        electricState = .loaded
        cardBills = [
            CardBill(time: Date(), timeText: "09:00", subject: "餐费", amount: -8.50, fee: 0, balanceAfter: 66.50, station: "第一食堂"),
            CardBill(time: Date().addingTimeInterval(-86400), timeText: "12:10", subject: "餐费", amount: -12.00, fee: 0, balanceAfter: 75.00, station: "第二食堂")
        ]
        billsCache["\(billsYear)-\(billsMonth)"] = cardBills
        billsState = .loaded
        news = DemoData.news.enumerated().map { index, item in
            NewsItem(id: item.id, title: item.title, date: item.date, category: item.category,
                url: "http://127.0.0.1:8787/article.html?id=\(index)", picUrl: "")
        }
        hotSearch = DemoData.hotSearch
        hotSearchReadAt = Date()
        homeState = .loaded
        homeUpdatedAt = Date()
        gradesCache = [GradeSemester(name: "2026–2027 秋季学期", termCode: "fixture", current: true,
            courses: [GradeCourse(name: "高等数学", credit: 5, category: "必修", score: 92, scoreRaw: ""),
                      GradeCourse(name: "大学英语", credit: 3, category: "必修", score: 88, scoreRaw: "")])]
        gradesState = .loaded
        cgReport = CGAssignmentReport(assignments: [CGAssignment(id: "fixture", title: "第 3 次课后作业",
            url: nil, deadlineText: LiveActivityDataPolicy.dateText(Date().addingTimeInterval(-3600),
                format: "yyyy-MM-dd HH:mm:ss", calendar: CampusReminderPolicy.calendar), late: false, history: false, loaded: true,
            problems: [CGProblem(id: "fixture.1", title: "分支与循环", url: nil, statusText: "完全正确"),
                       CGProblem(id: "fixture.2", title: "数组练习", url: nil, statusText: "还未提交")])], warnings: [])
        cgState = .loaded
        cgUpdatedAt = Date()
        campusOverride = .hunnan
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date())!
        let taskDeadline = Calendar.current.date(bySettingHour: 12, minute: 30, second: 0, of: tomorrow)!
        for platform in [LearningPlatform.mooc, .chaoxing] {
            let url = platform.entryURL
            let course = LearningCourse(id: platform.rawValue, termID: "fixture", title: "程序设计基础", url: url,
                progress: platform == .chaoxing ? LearningCourseProgress(completed: 28, total: 40) : nil,
                deadline: platform == .chaoxing ? Date().addingTimeInterval(30 * 86400) : nil)
            assignmentReports[platform] = LearningAssignmentReport(courses: [course], assignments: [
                LearningAssignment(id: "task.1", courseKey: course.key, courseTitle: course.title, title: "第 5 周作业", kind: "作业",
                    url: url, deadline: taskDeadline, deadlineText: "", statusText: "未提交", completed: false, scoreText: ""),
                LearningAssignment(id: "task.2", courseKey: course.key, courseTitle: course.title, title: "第 4 周测验", kind: "测验",
                    url: url, deadline: nil, deadlineText: "", statusText: "已完成", completed: true, scoreText: "10 / 10")
            ], warnings: [], refreshedCourseKeys: [course.key])
            if platform == .mooc {
                assignmentReports[platform]?.courses.append(LearningCourse(id: "empty", termID: "fixture", title: "只有课程信息", url: url))
            }
            assignmentSections[platform] = assignmentReports[platform]?.sections(for: platform)
            assignmentStates[platform] = .loaded
            assignmentUpdatedAt[platform] = Date()
        }
        let start = Semester.weekStart(of: Semester.displayWeekNumber(containing: Date()))
        var items: [CourseOccurrence] = []
        for day in [1, 2, 4] {
            let date = Calendar.current.date(byAdding: .day, value: day, to: start)!
            for period in 0..<4 {
                items.append(CourseOccurrence(date: date, slot: CourseSlot(weekday: day,
                    startMinutes: TimetableClock.periodStarts[period], endMinutes: TimetableClock.periodEnds[period],
                    name: day == 2 ? "程序设计基础" : "高等数学", room: "浑南 A101")))
            }
        }
        if !items.contains(where: { Calendar.current.isDateInToday($0.date) }) {
            items.append(CourseOccurrence(date: Date(), slot: CourseSlot(weekday: PlannerEvent.mondayBasedWeekday(Date()),
                startMinutes: 600, endMinutes: 695, name: "合成课程：程序设计基础", room: "合成教室 A101")))
        }
        if ProcessInfo.processInfo.arguments.contains("--screen=schedule"),
           let examDay = Calendar.current.date(byAdding: .day, value: 3, to: start) {
            let date = PortalDate.isoDay(examDay)
            academicExamCache["fixture-timetable"] = try? AcademicServiceParser.exams(["code": 0, "datas": [
                ["taskId": "exam", "courseDesc": "合成期末考试", "examDate": date, "examTimeDescription": "第 3 场（13：30－15：40）", "examPlace": "合成考场"],
                ["taskId": "start-only", "courseDesc": "合成开考提醒", "examDate": date, "examTimeDescription": "16:00", "examPlace": "合成考场"]
            ]], term: "fixture-timetable")
            precondition(academicExamCache["fixture-timetable"]?.first?.timetableOccurrence?.slot.endMinutes == 940)
            items.append(CourseOccurrence(date: examDay, slot: CourseSlot(weekday: PlannerEvent.mondayBasedWeekday(examDay),
                startMinutes: 1250, endMinutes: 1320, name: "合成晚课", room: "合成教室 B201")))
            academicExamRevision &+= 1
        }
        weekCache[start] = items
        weekCache[Calendar.current.date(byAdding: .day, value: 7, to: start)!] = []
        weekCache[Calendar.current.date(byAdding: .day, value: -7, to: start)!] = []
        if ProcessInfo.processInfo.arguments.contains("--screen=home"), let sunday = PortalDate.day("2025-11-23") {
            let historical = CourseSlot(weekday: 7, startMinutes: 510, endMinutes: 555,
                name: "合成往期课程", room: "S303", teacher: "合成教师")
            weekCache[sunday, default: []].append(CourseOccurrence(date: sunday, slot: historical))
        }
        for key in weekCache.keys {
            weekStates[key] = .loaded
            weekUpdatedAt[key] = Date()
        }
        weekState = .loaded
        gradesUpdatedAt = Date()
        netUpdatedAt = Date()
        electricUpdatedAt = Date()
        if intelligence.available {
            let source = LiveActivityAssignments(cg: cgReport, reports: assignmentReports)
            let facts = source.pending.compactMap { item in
                item.deadline.map { IntelligenceAssignmentFact(id: item.id, title: item.title, platform: item.platform, deadline: $0) }
            }
            intelligenceAssignments = CampusIntelligenceInput.dueSoon(facts, now: Date())
            intelligenceAssignmentPartial = source.hasUnreadData || source.loadedPlatformCount < LearningPlatform.allCases.count
            intelligence.request(.assignments(intelligenceAssignments, partial: intelligenceAssignmentPartial, now: Date()), for: .assignments)
            intelligence.request(.news(news.prefix(3).map { IntelligenceNewsFact(title: $0.title, date: $0.date, text: "") }), for: .news)
        }
    }

    private func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw NetworkError(message: message) }
    }

    func verifyExamProjection() throws {
        let examDay = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date()))!
        let examDayText = PortalDate.isoDay(examDay)
        let exam = AcademicExam(id: "fixture-exam", title: "合成高数", dateText: examDayText, timeText: "09:00–11:00",
            place: "教务考场", teachers: "", seat: "12", type: "期末",
            start: AcademicServiceParser.examDate(day: examDayText, time: "09:00"),
            end: AcademicServiceParser.examDate(day: examDayText, time: "11:00"))
        let week = LiveActivityDataPolicy.portalWeekStart(for: examDay)
        let originalWeek = weekCache[week]
        let originalExams = academicExamCache["fixture-term"]
        defer {
            academicExamCache["fixture-term"] = originalExams
            weekCache[week] = originalWeek
        }
        let duplicate = CourseOccurrence(date: examDay, slot: .init(weekday: PlannerEvent.mondayBasedWeekday(examDay),
            startMinutes: 9 * 60, endMinutes: 11 * 60, name: "合成高数（考试）", room: "门户考场", kind: "exam"))
        weekCache[week, default: []].append(duplicate)
        academicExamCache["fixture-term"] = [exam]
        let endOfExamDay = Calendar.current.date(byAdding: .day, value: 1, to: examDay)!
        let timedExams = timetableOccurrences(from: examDay, to: endOfExamDay)
            .filter { $0.slot.examID == exam.id || $0 == duplicate }
        try require(timedExams.count == 1 && timedExams.first?.slot.room == "教务考场", "Timetable duplicated or dropped the official exam")
        try require(timedExams.first.flatMap { scheduleExam(for: $0) }?.exam.seat == "12", "Exam details lost the authoritative seat")
        guard let examStart = exam.start else { throw NetworkError(message: "Missing fixture exam time") }
        let beforeExam = examStart.addingTimeInterval(-7200)
        let notices = reminderSnapshot(preferences: CampusReminderPreferences(), now: beforeExam).planned.filter {
            $0.kind == .exam && $0.eventAt == examStart && $0.title.contains(exam.title)
        }
        try require(notices.count == 1 && notices.first?.sourceKey == "exam:fixture-term" && notices.first?.body.contains("座位 12") == true,
                    "Duplicate exam notifications or lost official room and seat")
        let saved = CampusScheduleCacheStore.Week(updatedAt: Date(), occurrences: [duplicate])
        let roundTripWeek = try JSONDecoder().decode(CampusScheduleCacheStore.Week.self, from: JSONEncoder().encode(saved))
        try require(roundTripWeek.occurrences == [duplicate], "Saved timetable changed the event's civil date or slot")
    }

    func verifyLiveActivityPublication() throws {
        try verifyActivityBoundaries()
        try verifyExamProjection()

        let suite = "live-activity-publication." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = DynamicIslandStore(defaults: defaults)
        let now = Date()
        for kind in DynamicIslandStore.ContentKind.allCases {
            store.kind = kind
            store.accent = "purple"
            guard let state = liveActivityState(store: store, now: now) else {
                throw NetworkError(message: "Seeded source has no payload: " + kind.rawValue)
            }
            try require(state.kind == kind.rawValue && state.accent == "purple", "Source/style mapping changed")
            try require(state.destination.scheme == "neulumen", "Source has an unsafe deep link")
            try require(try JSONEncoder().encode(state).count < 4096, "Activity payload exceeds system size budget")
        }
        let savedAccount = loadedForSID
        loadedForSID = "another-fixture-account"
        store.kind = .custom
        try require(liveActivityState(store: store, now: now) == nil, "Old account data leaked into custom activity")
        loadedForSID = savedAccount
        let savedBalance = cardBalance
        cardBalance = CardBalance(balance: 0, subsidy: 0, status: "正常卡")
        store.kind = .cardBalance
        try require(liveActivityState(store: store, now: now)?.value == "¥0.00", "Real zero balance became unread")
        cardBalance = savedBalance
        let savedWeeks = weekCache
        weekCache = [:]
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: now)!
        let event = PlannerEvent(name: "Fixture future manual", dateIso: PortalDate.isoDay(tomorrow), startMinutes: 600, endMinutes: 660)
        try require(planner.add(event), "Synthetic planner write failed before checking publication")
        defer { planner.remove(id: event.id); weekCache = savedWeeks; loadedForSID = savedAccount; cardBalance = savedBalance }
        for kind in [DynamicIslandStore.ContentKind.nextCourse, .planner] {
            store.kind = kind
            try require(liveActivityState(store: store, now: now)?.title == event.name, "Future manual event depends on remote timetable cache")
        }
        store.kind = .custom
        store.customTitle = "{course}"
        store.customSubtitle = "余额 {card} · 未读取电量 {electric}"
        store.customValue = "{pending}"
        store.customIcon = "bell.fill"
        store.customDeadlineEnabled = true
        store.customDeadline = now.addingTimeInterval(3600)
        let custom = liveActivityState(store: store, now: now)
        try require(custom?.title == event.name && custom?.symbol == "bell.fill", "Custom variables/icon were not applied")
        try require(custom?.endDate == store.customDeadline && custom?.countdownTitle == "距截止", "Custom target countdown lost its date")
    }
}
''')
# Parent-supplied reliability checks are private-access extensions in this disposable file only.
with repository.open("a", encoding="utf-8") as stream:
    stream.write("\n" + (root / "scripts/repository_validation.swift").read_text(encoding="utf-8") + "\n")
# Screenshot-only fixture routing: never replace real app networking in the IPA,
# and leave browser/session/ActivityKit integration checks on their real code paths.
fixture_source = repository.read_text(encoding="utf-8")
for signature in [
    'func loadCardOverview(force: Bool = false) async {',
    'func loadDisplayWeek(starting sunday: Date, force: Bool = false) async {',
    'func loadTimetable(starting sunday: Date, force: Bool = false) async {',
    'private func loadScheduleExams(force: Bool) async {',
    'func refreshHome(force: Bool = false) async {',
    'func loadCardBalance(force: Bool = false) async {',
    'func loadNetInfo(force: Bool = false) async {',
    'func loadElectric(force: Bool = false) async {',
]:
    if fixture_source.count(signature) != 1:
        raise RuntimeError(f"Screenshot fixture hook changed: {signature}")
    fixture_source = fixture_source.replace(signature, signature + '''
        if ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("--screen=") }) { return }
''')
repository.write_text(fixture_source, encoding="utf-8")
session_source = destination / "NEU-Lumen/Core/Services/SessionStore.swift"
with session_source.open("a", encoding="utf-8") as stream:
    stream.write('''
// Only in the disposable simulator screenshot copy; no authentication or persistence.
extension SessionStore {
    func seedLearningValidationSession(account: String) {
        user = PortalUser(uid: account, name: "Fixture", sid: account, identity: "", department: "", email: "", avatarUrl: "")
        phase = .loggedIn
    }

    func seedScreenshotSession() {
        user = DemoData.user
        phase = .loggedIn
    }
}
''')
(destination / "NEU-Lumen/App/NEULumenApp.swift").write_text(r'''
#if DEBUG && targetEnvironment(simulator)
import SwiftUI
import UIKit
import WebKit
import AppIntents

@main
final class UIValidationApp: UIResponder, UIApplicationDelegate {
    let environment = AppEnvironment()

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = FixtureSceneDelegate.self
        return configuration
    }
}

private final class FixtureSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private let sceneState = CampusSceneState()

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene, let app = UIApplication.shared.delegate as? UIValidationApp else { return }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: CampusHostedContent(
            environment: app.environment, sceneState: sceneState, content: UIValidationRoot()))
        self.window = window
        window.makeKeyAndVisible()
    }

    func sceneDidBecomeActive(_ scene: UIScene) { sceneState.phase = .active }
    func sceneWillResignActive(_ scene: UIScene) { sceneState.phase = .inactive }
    func sceneDidEnterBackground(_ scene: UIScene) { sceneState.phase = .background }
}

@MainActor private func verifyUIKitTabs() async throws {
    func find(in controller: UIViewController) -> CampusMainTabController? {
        if let tabs = controller as? CampusMainTabController { return tabs }
        for child in controller.children {
            if let tabs = find(in: child) { return tabs }
        }
        return nil
    }
    let result = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow?.rootViewController }
        .lazy.compactMap { find(in: $0) }.first
    guard let result else { throw NetworkError(message: "Main scene has no UIKit tab controller") }
    let tabs = result.viewControllers ?? []
    let titles = result.tabBar.items?.compactMap(\.title) ?? []
    let roots = tabs.compactMap { ($0 as? UINavigationController)?.viewControllers.first }
    let expectedTypes: [UIViewController.Type] = [CampusHomeController.self, CampusScheduleController.self,
                                                   ServiceDirectoryController.self, CampusLearningController.self,
                                                   CampusProfileController.self]
    let expectedRoots = expectedTypes.map { String(describing: $0) }
    let rootTypes = roots.map { String(describing: type(of: $0)) }
    guard tabs.count == 5, result.selectedIndex == 0, titles == ["首页", "课表", "服务", "学习", "我的"],
          rootTypes == expectedRoots else {
        throw NetworkError(message: "UIKit tabs: selected=\(result.selectedIndex), count=\(tabs.count), titles=\(titles), roots=\(rootTypes)")
    }
    guard let home = roots[0] as? CampusHomeController, home.verifyHomeHeader() else {
        throw NetworkError(message: "Home header lost a host, its appearance or the portal gesture")
    }
    guard BrowserDownloadCell.verifyReuse() else {
        throw NetworkError(message: "Download card spacing or progress did not survive cell reuse")
    }
    try CampusModelCanvas.verifyModels()
    guard let schedule = roots[1] as? CampusScheduleController, schedule.verifyDayNavigation() else {
        throw NetworkError(message: "Daily timetable selection, Sunday rollover or return to today failed")
    }
    guard schedule.verifyDeadlineNavigation() else {
        throw NetworkError(message: "Weekly deadline, daily agenda or assignment route did not match the fixture")
    }
    guard schedule.verifySemesterNavigation() else {
        throw NetworkError(message: "The timetable lost its date across a semester, break or Sunday boundary")
    }
    guard await schedule.verifyCourseSearchNavigation() else {
        throw NetworkError(message: "Cross-semester course lookup did not open the correct Sunday in the daily timetable")
    }
    guard AddEventController.verifyPlannerAndSharing() else {
        throw NetworkError(message: "Planner times, stable edit ID or teacher sharing opt-in failed")
    }
    guard let learning = roots[3] as? CampusLearningController, learning.verifyAssignmentNavigation() else {
        throw NetworkError(message: "Assignment inbox selection, platform isolation or CG expansion failed")
    }
}

struct NativeMailNavigationFixture: View {
    var body: some View {
        NativeServiceNavigationFixture(service: .mail, caption: "模拟器合成邮箱 · 非真实邮件")
    }
}

struct NativeServiceNavigationFixture: View {
    let service: NativeCampusService
    let caption: String

    var body: some View {
        NativeServiceRouteFixture(service: service).nativeUIFixtureCaption(caption)
    }
}

private struct NativeServiceRouteFixture: UIViewControllerRepresentable {
    let service: NativeCampusService
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.scenePhase) private var phase
    @State private var sceneState = CampusSceneState()

    func makeUIViewController(context: Context) -> CampusNavigationController {
        sceneState.phase = phase
        let root = UIViewController()
        root.title = "服务大厅"
        root.view.backgroundColor = .systemGroupedBackground
        let controller = CampusNavigationController(rootViewController: root)
        controller.loadViewIfNeeded()
        controller.open(.nativeService(service), environment: environment, sceneState: sceneState, tabBarRequest: nil)
        return controller
    }

    func updateUIViewController(_ controller: CampusNavigationController, context: Context) {
        let current = phase
        guard sceneState.phase != current else { return }
        Task { @MainActor in sceneState.phase = current }
    }
}

@MainActor
struct UIValidationRoot: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var ready = false
    @State private var testBrowser = PortalBrowser()
    private var screen: String {
        ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--screen=") }?.replacingOccurrences(of: "--screen=", with: "") ?? "home"
    }
    var body: some View {
        Group {
            if ready {
                switch screen {
                case "haptics-about", "haptics-ocean", "haptics-credits", "haptics-checks":
                    HapticValidationPage(screen: screen)
                case "schedule": ScheduleView()
                case "services", "services-directory": ServicesView()
                case "services-art": NativeServiceNavigationFixture(service: .map, caption: "本次构建服务切换面板 · 各服务校园线稿")
                case "profile":
                    CampusExploreContent(startAtCampuses: true)
                        .nativeUIFixtureCaption("本次构建校园线稿 · 参考学校公开校园照片")
                case "favorites": FavoritesEditor()
                case "holidays": ScheduleSettingsSheet()
                case "calendar": SystemCalendarSheet(sunday: Semester.weekStart(forDay: Date()))
                case "grades", "mooc", "chaoxing": GradesView()
                case "card": CardView()
                case "native-ecode": NativeECodeView().nativeUIFixtureCaption("模拟器合成校园码 · 不是有效身份或付款凭证")
                case "live-activity", "live-activity-custom": NavigationStack { LiveActivitySettingsView() }
                case "academic-center": NativeServiceNavigationFixture(service: .academic, caption: "模拟器合成学业查询 · 非真实账号数据")
                case "academic-calendar": NavigationStack { AcademicCalendarView().nativeUIFixtureCaption("模拟器合成校历与周次 · 非学校实际安排") }
                case "academic-plan": NavigationStack { PersonalAcademicProgramDetail(program: PersonalAcademicProgram(id: "SYNTH-PROGRAM", name: "合成个人培养方案 · UI 验证", minimumCredits: "154", facts: [])).nativeUIFixtureCaption("模拟器合成培养方案 · 非真实修读记录") }
                case "academic-services": NavigationStack { AcademicServicesView().nativeUIFixtureCaption("模拟器合成功能目录 · 非账号实际权限") }
                case "academic-exams": NavigationStack { AcademicExamsView().academicDetailTitle("考试安排").nativeUIFixtureCaption("模拟器合成考试 · 非真实考试安排") }
                case "notifications": CampusReminderView().nativeUIFixtureCaption("模拟器合成提醒设置 · 非系统通知到达证明")
                case "native-payment", "native-electricity", "native-bills": NavigationStack { NativeServiceHost(initial: .payment).nativeUIFixtureCaption("模拟器合成缴费账户 · 非真实账单") }
                case "native-analysis": NativeServiceNavigationFixture(service: .analysis, caption: "模拟器合成成绩分析 · 非真实修读记录")
                case "native-map": NativeServiceNavigationFixture(service: .map, caption: "楼门为公开图上配准 · 其他地点为合成演示")
                case "campus-journey": NavigationStack { CampusJourneyView(destination: "浑南一号楼 A102").nativeUIFixtureCaption("模拟器跨楼规划表单 · 未连接现场楼门坐标") }
                case "indoor-navigation", "indoor-route", "indoor-points": NavigationStack { IndoorNavigationView(destination: "浑南一号楼 A102").nativeUIFixtureCaption("模拟器原生导航 · 合成路线与楼层图，非现场验证") }
                case "native-library": NavigationStack { NativeServiceHost(initial: .library).nativeUIFixtureCaption("原生图书馆入口 · 本次构建运行界面") }
                case "native-telephone": NavigationStack { NativeServiceHost(initial: .telephone).nativeUIFixtureCaption("模拟器合成办公电话 · 非真实联系方式") }
                case "native-vpn": NavigationStack { NativeServiceHost(initial: .vpn).nativeUIFixtureCaption("模拟器合成 WebVPN 目录 · 非真实账号资源") }
                case "native-affairs": NativeServiceNavigationFixture(service: .downloads, caption: "模拟器合成办事进度 · 非真实申请")
                case "native-mail": NativeMailNavigationFixture()
                case "native-news": NavigationStack { NativeServiceHost(initial: .news).nativeUIFixtureCaption("模拟器合成资讯 · 非学校实际新闻") }
                case "native-agenda": NavigationStack { NativeServiceHost(initial: .agenda).nativeUIFixtureCaption("模拟器合成日程 · 非真实课程安排") }
                case "native-downloads": NativeServiceNavigationFixture(service: .downloads, caption: "模拟器合成下载 · 非真实账号文件")
                case let token where token.hasPrefix("live-expanded-"):
                    LiveActivityExpandedPreview(token: String(token.dropFirst("live-expanded-".count)))
                case "downloads":
                    BrowserDownloadsView(store: BrowserDownloadStore.shared)
                        .safeAreaInset(edge: .bottom) {
                            Text("模拟器演示下载 · 非真实账号数据")
                                .font(.caption).foregroundStyle(.secondary).padding(6)
                                .frame(maxWidth: .infinity).background(.regularMaterial)
                        }
                case "browser":
                    TabView {
                        NavigationStack { PortalWebViewScreen(url: URL(string: "http://127.0.0.1:8787/index.html")!) }
                            .tabItem { Label("浏览器", systemImage: "globe") }
                    }
                default: MainTabView()
                }
            } else { ProgressView() }
        }
        .background {
            if ready {
                LiveActivityCoordinator()
                BrowserDownloadCoordinator()
                Color.clear.task {
                    guard ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("--screen=") }) else { return }
                    let marker = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                        .appendingPathComponent("screen-ready.txt")
                    do {
                        if screen == "home" { try await verifyCampusImageCache() }
                        try await Task.sleep(for: .milliseconds(750))
                        if screen == "haptics-checks" {
                            try await runHapticsUIKitChecks()
                        } else if screen.hasPrefix("haptics-") {
                            try verifyHapticsMounted(screen: screen)
                            if ProcessInfo.processInfo.arguments.contains("--haptics-preview") {
                                try await Task.sleep(for: .milliseconds(350))
                                try verifyHapticsPreviewRunning(screen: screen)
                            }
                        }
                        if screen == "home" { try await verifyUIKitTabs() }
                        if screen == "schedule" {
                            try environment.repository.verifyExamProjection()
                            let week = Semester.weekStart(of: Semester.displayWeekNumber(containing: Date()))
                            let placements = environment.repository.displayWeekSnapshot(starting: week).days.flatMap(\.placements)
                            guard let exam = placements.first(where: { $0.occurrence.slot.examID == "fixture-timetable:exam" }),
                                  exam.firstPeriod == 5, exam.lastPeriod == 6,
                                  let startOnly = placements.first(where: { $0.occurrence.slot.examID == "fixture-timetable:start-only" }),
                                  startOnly.firstPeriod == 7, startOnly.lastPeriod == 7,
                                  startOnly.occurrence.slot.hasUnpublishedExamEnd,
                                  let late = placements.first(where: { $0.occurrence.slot.name == "合成晚课" }),
                                  late.firstPeriod == TimetableClock.periodStarts.count,
                                  late.periodText == "20:50-22:00" else {
                                throw NetworkError(message: "Missing exam range, start-only exam or late class in timetable")
                            }
                        }
                        try ("PASS: screenshot page mounted " + screen).write(to: marker, atomically: true, encoding: .utf8)
                    } catch {
                        guard !Task.isCancelled else { return }
                        try? ("FAIL: " + error.localizedDescription).write(to: marker, atomically: true, encoding: .utf8)
                    }
                }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if ProcessInfo.processInfo.arguments.contains("--browser-checks") ||
                ProcessInfo.processInfo.arguments.contains("--download-checks") || screen == "downloads" || screen == "native-downloads" {
                PortalWebView(browser: testBrowser).frame(width: 1, height: 1).opacity(0.01)
            }
        }
        .task {
            let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let downloadBase = URL(string: "http://127.0.0.1:8787")!
            if let arg = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--system-island=") }) {
                await prepareSystemIsland(kind: String(arg.dropFirst("--system-island=".count)), manager: environment.liveActivityManager)
                return
            }

            if ProcessInfo.processInfo.arguments.contains("--academic-web-sync-checks") {
                environment.session.seedScreenshotSession()
                await runAcademicWebSyncChecks(environment)
                return
            }
            if ProcessInfo.processInfo.arguments.contains("--live-activity-layout-checks") {
                await runLiveActivityLayoutChecks()
                return
            }
            if ProcessInfo.processInfo.arguments.contains("--learning-save-check") ||
                ProcessInfo.processInfo.arguments.contains("--learning-restore-check") {
                let save = ProcessInfo.processInfo.arguments.contains("--learning-save-check")
                let output = documents.appendingPathComponent(save ? "learning-save.txt" : "learning-restore.txt")
                do {
                    try await verifyLearningProcessRestart(save: save, base: downloadBase)
                    try "PASS: MOOC/Chaoxing localStorage, IndexedDB and session cookies across process restart; account/platform isolation and logout rotation".write(to: output, atomically: true, encoding: .utf8)
                } catch { try? ("FAIL: " + error.localizedDescription).write(to: output, atomically: true, encoding: .utf8) }
                return
            }
            if ProcessInfo.processInfo.arguments.contains("--download-checks") {
                let output = documents.appendingPathComponent("download-checks.txt")
                do {
                    try await verifyBrowserDownloads(browser: testBrowser, client: environment.session.client, base: downloadBase)
                    try await verifyNativeServiceDocument(browser: testBrowser, base: downloadBase)
                    try await verifyECodeDocument(browser: testBrowser, base: downloadBase)
                    try await verifyNativeMailReader(client: environment.session.client, base: downloadBase)
                    try "PASS: real WKDownload original PDF bytes, cookies/Referer, POST safety, blob/data, duplicate names, progress, cancel/failure, browser close, account isolation and manifest recovery".write(to: output, atomically: true, encoding: .utf8)
                } catch {
                    try? ("FAIL: " + error.localizedDescription).write(to: output, atomically: true, encoding: .utf8)
                }
                return
            }
            if ProcessInfo.processInfo.arguments.contains("--download-save-check") ||
                ProcessInfo.processInfo.arguments.contains("--download-restore-check") {
                let save = ProcessInfo.processInfo.arguments.contains("--download-save-check")
                let output = documents.appendingPathComponent(save ? "download-save.txt" : "download-restore.txt")
                do { try await verifyBrowserDownloadProcessRestart(save: save, base: downloadBase, marker: output) }
                catch { try? ("FAIL: " + error.localizedDescription).write(to: output, atomically: true, encoding: .utf8) }
                return
            }
            if ProcessInfo.processInfo.arguments.contains("--session-save-check") {
                runSessionPersistenceCheck(save: true)
                return
            }
            if ProcessInfo.processInfo.arguments.contains("--session-restore-check") {
                runSessionPersistenceCheck(save: false)
                return
            }
            if ProcessInfo.processInfo.arguments.contains("--live-activity-data-checks") {
                environment.session.seedScreenshotSession()
                environment.repository.seedUIValidation()
                let output = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("live-activity-data-checks.txt")
                do {
                    try environment.repository.verifyLiveActivityPublication()
                    try "PASS: activity boundary checks, nine real repository payloads, 4KB budget, account isolation, zero balance, future manual without portal cache and custom target/templates".write(to: output, atomically: true, encoding: .utf8)
                } catch {
                    try? ("FAIL: " + error.localizedDescription).write(to: output, atomically: true, encoding: .utf8)
                }
                return
            }
            if ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("--screen=") }) {
                environment.session.seedScreenshotSession()
                let user = DemoData.user
                BrowserDownloadStore.shared.activate(account: user.sid.isEmpty ? user.uid : user.sid,
                                                     epoch: environment.session.requestEpoch)
                environment.dynamicIslandStore.kind = screen == "live-activity-custom" ? .custom : .nextCourse
            }
            environment.repository.seedUIValidation()
            if screen == "notifications" { environment.reminders.seedReminderScreenshot() }
            if screen.hasPrefix("academic-") || screen.hasPrefix("native-") {
                do { try await seedAcademicUIValidation(environment) }
                catch {
                    try? ("FAIL: " + error.localizedDescription).write(to: documents.appendingPathComponent(screen + "-screenshot.txt"), atomically: true, encoding: .utf8)
                    return
                }
            }
            if screen == "live-activity-custom" {
                environment.dynamicIslandStore.customTitle = "{course}"
                environment.dynamicIslandStore.customSubtitle = "{sf:creditcard.fill} {card} · {sf:wifi} {net}"
                environment.dynamicIslandStore.customValue = "{week}"
                environment.dynamicIslandStore.customIcon = "bell.fill"
                environment.dynamicIslandStore.accent = "purple"
                environment.dynamicIslandStore.customDeadlineEnabled = true
                environment.dynamicIslandStore.customDeadline = Date().addingTimeInterval(3600)
            }
            switch screen {
            case "grades": environment.pendingLearningSection = "成绩"
            case "mooc": environment.pendingLearningPlatform = .mooc
            case "chaoxing": environment.pendingLearningPlatform = .chaoxing
            default: break
            }
            if screen == "home-nanhu" { environment.repository.setCampusOverride(.nanhu) }
            if screen == "downloads" || screen == "native-downloads" {
                // Only synthetic localhost responses enter this disposable simulator container.
                let user = DemoData.user
                BrowserDownloadStore.shared.activate(account: user.sid.isEmpty ? user.uid : user.sid)
                let output = documents.appendingPathComponent("download-screenshot.txt")
                do {
                    try await seedBrowserDownloadScreenshot(browser: testBrowser, client: environment.session.client, base: downloadBase)
                    ready = true
                    try "PASS: real WKDownload synthetic screenshot has active, complete, cancelled and failed rows; no campus account data".write(to: output, atomically: true, encoding: .utf8)
                } catch { try? ("FAIL: " + error.localizedDescription).write(to: output, atomically: true, encoding: .utf8) }
                return
            }
            ready = true
            await writeNativeUIValidationMarker(screen: screen, environment: environment)
            if ProcessInfo.processInfo.arguments.contains("--live-activity-checks") {
                await runLiveActivityChecks(environment.liveActivityManager)
            }
            if ProcessInfo.processInfo.arguments.contains("--browser-checks") {
                await runBrowserChecks(testBrowser, client: environment.session.client)
            }
        }
    }
}

@MainActor
func runSessionPersistenceCheck(save: Bool) {
    let output = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent(save ? "session-save.txt" : "session-restore.txt")
    let vault = KeychainWebSessionStore()
    let learningVault = KeychainWebSessionStore(account: "learning.restart-fixture")
    let cache = AssignmentCacheStore(account: "restart-fixture")
    do {
        if save {
            let cookie = HTTPCookie(properties: [.name:"wengine_vpn_ticket", .value:"restart-fixture",
                .domain:"webvpn.neu.edu.cn", .path:"/https/fixture/portal", .secure:"TRUE",
                HTTPCookiePropertyKey(rawValue:"HttpOnly"):"TRUE"])!
            try vault.save(SavedWebSession(user: DemoData.user, userAgent: "Fixture WebKit", cookies: [cookie]))
            let learningCookie = HTTPCookie(properties: [.name: "NTESSTUDYSI", .value: "learning-fixture",
                .domain: ".icourse163.org", .path: "/", .secure: "TRUE"])!
            try learningVault.save(SavedWebSession(user: DemoData.user, userAgent: "Fixture WebKit", cookies: [learningCookie]))
            let course = LearningCourse(id: "fixture", termID: "1", title: "缓存课程", url: LearningPlatform.mooc.entryURL)
            let row = LearningAssignment(id: "fixture-task", courseKey: course.key, courseTitle: course.title,
                title: "缓存作业", kind: "作业", url: course.url, deadline: nil, deadlineText: "",
                statusText: "已提交", completed: true, scoreText: "")
            let report = LearningAssignmentReport(courses: [course], assignments: [row], warnings: [],
                refreshedCourseKeys: [course.key], accountKey: "fixture")
            try cache.save(.init(cg: nil, cgUpdatedAt: nil, reports: [.mooc: report], updatedAt: [.mooc: Date()]))
        } else {
            guard let saved = vault.load(), saved.user == DemoData.user, saved.userAgent == "Fixture WebKit",
                  let cookie = saved.restoredCookies().first, cookie.value == "restart-fixture",
                  cookie.path == "/https/fixture/portal", cookie.isSecure, cookie.isHTTPOnly else {
                throw NetworkError(message: "Saved browser session did not survive process restart")
            }
            guard learningVault.load()?.restoredCookies().first?.value == "learning-fixture",
                  cache.load()?.reports[.mooc]?.assignments.first?.completed == true,
                  AssignmentCacheStore(account: "different-restart-fixture").load() == nil else {
                throw NetworkError(message: "Learning session or account-scoped homework cache did not survive restart")
            }
            learningVault.clear()
            vault.clear()
            guard vault.load() == nil else { throw NetworkError(message: "Session logout cleanup failed") }
        }
        try "PASS: Keychain portal/learning sessions and account-scoped homework cache \(save ? "save" : "restore after process restart and clear")".write(to: output, atomically: true, encoding: .utf8)
    } catch {
        try? ("FAIL: " + error.localizedDescription).write(to: output, atomically: true, encoding: .utf8)
    }
}

@MainActor
func runBrowserChecks(_ browser: PortalBrowser, client: PortalClient) async {
    let output = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("browser-checks.txt")
    func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<240 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw NetworkError(message: "Browser check timed out, title=\(browser.title), error=\(browser.error ?? "none")")
    }
    do {
        let evening = Calendar.current.date(bySettingHour: 21, minute: 0, second: 0, of: Date())!
        let morning = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date())!
        guard AppTheme.daylightSymbol(at: evening) == "moon.stars.fill", AppTheme.daylightSymbol(at: morning) == "sun.max.fill" else {
            throw NetworkError(message: "Day/night launch symbol incorrect")
        }
        let requestRepository = PortalRepository(session: SessionStore(client: client))
        try await requestRepository.verifyRequestRecovery()
        try await requestRepository.verifyDataReliability()
        let scrollActivity = TabBarScrollActivity()
        scrollActivity.moved(by: 20)
        guard scrollActivity.direction == .down else { throw NetworkError(message: "Downward tab minimization failed") }
        scrollActivity.moved(by: -20)
        guard scrollActivity.direction == .up else { throw NetworkError(message: "Upward tab minimization failed") }
        // A held finger can pause without producing a new scroll phase.
        try await waitFor { scrollActivity.direction == nil }
        guard scrollActivity.direction == nil else { throw NetworkError(message: "Paused scroll did not restore tabs") }
        scrollActivity.moved(by: 20)
        scrollActivity.ended()
        try await waitFor { scrollActivity.direction == nil }
        guard scrollActivity.direction == nil else { throw NetworkError(message: "Idle scroll did not restore tabs") }
        scrollActivity.moved(by: 20)
        scrollActivity.ended()
        scrollActivity.moved(by: -20)
        await Task.yield()
        guard scrollActivity.direction == .up else { throw NetworkError(message: "Cancelled restore interrupted a new scroll") }
        scrollActivity.restore()
        scrollActivity.moved(by: 0.1)
        guard scrollActivity.direction == nil else { throw NetworkError(message: "Tab scroll jitter or reset failed") }
        for key in ["NSLocationWhenInUseUsageDescription", "NSCameraUsageDescription", "NSMicrophoneUsageDescription", "NSMotionUsageDescription"] {
            guard let purpose = Bundle.main.object(forInfoDictionaryKey: key) as? String, !purpose.isEmpty else {
                throw NetworkError(message: "Missing web permission purpose: \(key)")
            }
        }
        let downloads = BrowserDownloadStore.shared
        let fixtureUser = DemoData.user
        downloads.activate(account: fixtureUser.sid.isEmpty ? fixtureUser.uid : fixtureUser.sid)
        await browser.start(URL(string: "http://127.0.0.1:8787/index.html")!, client: client)
        try await waitFor { browser.title == "校园网页功能验证" && !browser.isLoading }
        guard browser.webView.findInteraction != nil else { throw NetworkError(message: "Find unavailable") }
        let geolocation = try await browser.webView.evaluateJavaScript("window.isSecureContext && typeof navigator.geolocation.getCurrentPosition === 'function' && typeof navigator.geolocation.watchPosition === 'function'") as? Bool
        guard geolocation == true else { throw NetworkError(message: "Web geolocation API unavailable") }
        let userAgent = try await browser.webView.evaluateJavaScript("navigator.userAgent") as? String
        guard userAgent == (client.browserUserAgent ?? HTTPClient.userAgent) else { throw NetworkError(message: "Browser and HTTP session UA mismatch") }
        _ = try await browser.webView.evaluateJavaScript("document.getElementById('popup').click()")
        try await waitFor { browser.title == "第二页" && browser.canGoBack }
        browser.webView.goBack()
        try await waitFor { browser.title == "校园网页功能验证" && browser.canGoForward }
        browser.webView.goForward()
        try await waitFor { browser.title == "第二页" }
        browser.toggleDesktop()
        try await waitFor { !browser.isLoading && browser.title == "第二页" }
        browser.webView.pageZoom = 1.3
        guard abs(browser.webView.pageZoom - 1.3) < 0.01 else { throw NetworkError(message: "Zoom failed") }
        let priorExports = Set(downloads.records.map(\.id))
        await browser.exportPDF()
        guard let exported = downloads.records.first(where: {
            !priorExports.contains($0.id) && $0.kind == .webpagePDF && $0.state == .completed
        }), let pdf = downloads.previewURL(for: exported.id),
            (try Data(contentsOf: pdf)).starts(with: Data("%PDF-".utf8)) else {
            throw NetworkError(message: "Persisted webpage PDF export failed")
        }
        browser.showsDownloads = false
        browser.goToEntry()
        try await waitFor { browser.title == "校园网页功能验证" && !browser.isLoading }
        let priorFiles = Set(downloads.records.map(\.id))
        _ = try await browser.webView.evaluateJavaScript("document.getElementById('download').click()")
        try await waitFor { downloads.records.contains { !priorFiles.contains($0.id) && $0.state == .completed } }
        guard let item = downloads.records.first(where: { !priorFiles.contains($0.id) && $0.state == .completed }),
              let download = downloads.previewURL(for: item.id),
              try String(contentsOf: download, encoding: .utf8) == "NEU-Lumen download fixture" else {
            throw NetworkError(message: "Persisted original download contents failed")
        }
        browser.webView.load(URLRequest(url: URL(string: "http://127.0.0.1:8787/balance-labels.html")!))
        try await waitFor { browser.title == "Visible wallet" && !browser.isLoading }
        let visibleBalance = try await browser.syncCardBalance()
        guard visibleBalance.balance == 32.10 && visibleBalance.subsidy == 0 && visibleBalance.status == "正常卡" else {
            throw NetworkError(message: "Visible website wallet was not synchronized")
        }
        let cardBridge = CardWebBridge(baseURL: URL(string: "http://127.0.0.1:8787")!, entryURL: URL(string: "http://127.0.0.1:8787/card-login.html")!)
        let cardStore = WKWebsiteDataStore.nonPersistent()
        cardBridge.use(store: cardStore)
        let balance = try await cardBridge.balance(client: client)
        guard balance.balance == 66.5 && balance.subsidy == 7.5 else { throw NetworkError(message: "WebKit card balance incorrect") }
        let refreshed = try await cardBridge.balance(client: client)
        guard refreshed.balance == balance.balance else { throw NetworkError(message: "Card refresh lost its authenticated session") }
        let statement = try await cardBridge.bills(client: client, year: 2026, month: 10)
        guard statement.bills.count == 2 && !statement.truncated,
              statement.bills.allSatisfy({ $0.amount == -5 && $0.station == "一食堂" && $0.time != nil }) else {
            throw NetworkError(message: "WebKit card GB2312 decoding, header columns or stateful paging incorrect")
        }
        for mode in ["repeat-bills", "unknown-bills", "empty-bills"] {
            let cookie = HTTPCookie(properties: [.name: mode, .value: "1", .domain: "127.0.0.1", .path: "/"])!
            await cardStore.httpCookieStore.setCookie(cookie)
            do {
                let result = try await cardBridge.bills(client: client, year: 2026, month: 10)
                guard mode == "empty-bills", result.bills.isEmpty else {
                    throw NetworkError(message: "Invalid card response was accepted as a statement")
                }
            } catch {
                let message = NetworkError.from(error).message
                guard (mode == "repeat-bills" && message.contains("翻页未推进"))
                    || (mode == "unknown-bills" && message.contains("结构未识别")) else { throw error }
            }
            await cardStore.httpCookieStore.deleteCookie(cookie)
        }
        let hiddenWallet = HTTPCookie(properties: [.name: "hide-wallet", .value: "1", .domain: "127.0.0.1", .path: "/"])!
        await cardStore.httpCookieStore.setCookie(hiddenWallet)
        let withoutWallet = try await cardBridge.bills(client: client, year: 2026, month: 10)
        guard withoutWallet.bills.count == 2 else { throw NetworkError(message: "Bills depended on wallet field parsing") }
        await cardStore.httpCookieStore.deleteCookie(hiddenWallet)
        let adopted = CardWebBridge(baseURL: URL(string: "http://127.0.0.1:8787")!, entryURL: URL(string: "http://127.0.0.1:8787/card-login.html")!)
        adopted.use(store: cardStore, currentURL: URL(string: "http://127.0.0.1:8787/selfsearch/User/ConsumeInfo.aspx")!)
        let adoptedBalance = try await adopted.balance(client: client)
        guard adoptedBalance.balance == 66.5 else { throw NetworkError(message: "Adopted website session was replaced by SSO") }
        browser.webView.load(URLRequest(url: URL(string: "http://127.0.0.1:8787/assignment/")!))
        try await waitFor { browser.title == "CG 作业" && !browser.isLoading }
        let cg = try await browser.syncCGAssignments()
        guard cg.assignments.count == 3, cg.warnings.count == 1,
              let first = cg.assignments.first(where: { $0.id == "1" }), first.problems.count == 2, first.completedCount == 1,
              first.problems[1].status == .notSubmitted, first.deadlineText == "2026-11-10 23:59:59",
              let second = cg.assignments.first(where: { $0.id == "2" }), second.late, second.loaded,
              second.deadlineText == first.deadlineText, second.expectedProblemCount == 2,
              second.problems.map(\.title) == ["题目1", "题目2"],
              second.problems.map(\.status) == [.needsWork, .submitted],
              cg.assignments.first(where: { $0.id == "3" })?.loaded == false else {
            let summary = cg.assignments.map { "\($0.id)=\($0.problems.map(\.status)) deadline=\($0.deadlineText)" }.joined(separator: "; ")
            throw NetworkError(message: "CG assignment enumeration, deadlines, status or partial failure incorrect: \(summary), warnings=\(cg.warnings)")
        }
        let proxied = try await browser.webView.callAsyncJavaScript(CGAssignmentReport.browserScript,
            arguments: ["rootURL": "http://127.0.0.1:8787/http/fixture/assignment/", "originalRootURL": "http://neucsecg.neu.edu.cn/assignment/"], in: nil, contentWorld: .page)
        let proxiedCG = try CGAssignmentReport.decode(proxied ?? [:])
        guard proxiedCG.assignments.count == 3,
              proxiedCG.assignments.first(where: { $0.id == "2" })?.problems.count == 2 else {
            throw NetworkError(message: "CG gateway root-relative or relative links failed")
        }
        let moocCourse = ["id": "NEU-1", "termID": "1", "title": "测试课程", "url": "https://www.icourse163.org/mooc/learn/NEU-1/assessments?tid=1"]
        let moocData: [String: Any] = ["chapters": [["id": 1, "lessons": [], "homeworks": [
            ["id": 1, "name": "第一周作业", "contentType": 3, "deadline": 1893456000000, "usedTryCount": 1],
            ["id": 2, "name": "第一周测验", "contentType": 2, "deadline": 1893456000000]
        ]]]]
        let moocJSON = String(data: try JSONSerialization.data(withJSONObject: moocData), encoding: .utf8)!
        let moocRaw = try await browser.webView.callAsyncJavaScript(MOOCScripts.readCourse,
            arguments: ["html": "<html></html>", "responses": [["raw": moocJSON, "termID": "1"]], "course": moocCourse], in: nil, contentWorld: .page)
        guard let moocPayload = moocRaw as? [String: Any], moocPayload["recognized"] as? Bool == true else {
            throw NetworkError(message: "MOOC outline was not recognized")
        }
        let moocRows = try LearningAssignmentReport.decodeRows(moocPayload["assignments"] ?? [], platform: .mooc)
        guard moocRows.count == 2, moocRows[0].completed, !moocRows[1].completed, moocRows[0].deadline != nil,
              moocRows[0].url.path.hasSuffix("/assessments") else { throw NetworkError(message: "MOOC fields or destination incorrect") }
        let cxHTML = """
        <html><ul class="work-list"><li data="https://mooc1.chaoxing.com/mooc-ans/mooc2/work/task?workId=1"><p class="overHidden2">未交作业</p><p class="status">未交</p><div class="time notOver">剩余90小时37分钟</div></li>
        <li data="https://mooc1.chaoxing.com/mooc-ans/mooc2/work/task?workId=2"><p class="overHidden2">待批阅作业</p><p class="status">待批阅</p></li></ul><div id="page"><li>1</li><li>3</li></div></html>
        """
        let cxRaw = try await browser.webView.callAsyncJavaScript(ChaoxingAssignments.pageScript,
            arguments: ["html": cxHTML, "pageURL": "https://mooc1.chaoxing.com/mooc-ans/mooc2/work/list", "courseKey": "1.1", "courseTitle": "测试课程"], in: nil, contentWorld: .page)
        guard let cxPayload = cxRaw as? [String: Any], cxPayload["pages"] as? Int == 3 else { throw NetworkError(message: "Chaoxing pagination incorrect") }
        let cxRows = try LearningAssignmentReport.decodeRows(cxPayload["assignments"] ?? [], platform: .chaoxing)
        guard cxRows.count == 2, !cxRows[0].completed, cxRows[1].completed, cxRows[0].deadline != nil,
              cxRows[1].deadline == nil else { throw NetworkError(message: "Chaoxing status or deadline incorrect") }
        browser.webView.load(URLRequest(url: URL(string: "http://127.0.0.1:8787/home.htm")!))
        try await waitFor { browser.title == "MOOC courses" && !browser.isLoading }
        try await verifyMOOCCourseCards(source: browser.webView)
        try await verifyMOOCAllCourses(source: browser.webView)
        browser.webView.load(URLRequest(url: URL(string: "http://127.0.0.1:8787/card-menu.html")!))
        try await waitFor { browser.title == "Card menu" && !browser.isLoading }
        try await browser.openCardQuery("交易汇总信息")
        try await waitFor { browser.title == "Card summary" && !browser.isLoading }
        let thumbnail = await client.fetchNewsThumbnail(NewsItem(id: "thumbnail", title: "测试", date: "", category: "", url: "http://127.0.0.1:8787/article.html", picUrl: ""))
        guard let thumbnail, UIImage(data: thumbnail) != nil else { throw NetworkError(message: "Article first image not decoded") }
        try "PASS: CG legacy/AI-panel problems and gateway URLs, MOOC assignment fields and one-click multi-page MOOC/SPOC sync, Chaoxing pagination/status/deadlines, day/night launch symbols, interrupted request retry, real cancellation and account isolation, visible wallet synchronization, live input properties and iframe wallet, bills without wallet fields, tab scroll directions, pause/idle restore, cancelled restore, reset/jitter, web permission purposes, geolocation API, WebKit card SSO, required Referer, authenticated refresh and adopted session, real balance, ASP.NET hidden state, bill query/pagination, article first image, page load, session UA, find, target-blank, back, forward, desktop, zoom, PDF, entry, download".write(to: output, atomically: true, encoding: .utf8)
    } catch {
        try? ("FAIL: " + error.localizedDescription).write(to: output, atomically: true, encoding: .utf8)
    }
}
#else
#error("Disposable haptics validation requires DEBUG and an iOS simulator")
#endif
''', encoding="utf-8")
# Real WebKit download checks live outside the Release source tree.
shutil.copyfile(root / "Tests/BrowserDownloads/WebKitValidation.swift",
                destination / "NEU-Lumen/App/BrowserDownloadValidation.swift")
shutil.copyfile(root / "Tests/NativeMail/WebKitValidation.swift",
                destination / "NEU-Lumen/App/NativeMailValidation.swift")
shutil.copyfile(root / "Tests/Learning/PersistenceValidation.swift",
                destination / "NEU-Lumen/App/LearningPersistenceValidation.swift")
fixtures = destination / "fixtures"
fixtures.mkdir(exist_ok=True)
(fixtures / "index.html").write_text('''<!doctype html><html lang="zh"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>校园网页功能验证</title><style>body{font:17px -apple-system;padding:24px;color:#213060;background:#f3f5fb}h1{font-size:28px}a{display:block;background:white;border-radius:16px;padding:18px;margin:14px 0;color:#3553a2;text-decoration:none}small{color:#6d7487}</style><small>NEU · 校园浏览器</small><h1>更顺手的校园网页</h1><p>查找、缩放、分享和下载，都在手边。</p><a id="popup" target="_blank" href="second.html">打开新窗口链接 ↗</a><a id="download" download="campus-guide.txt" href="download.txt">下载校园指南 ↓</a><p>下方工具栏提供前进、后退、刷新与分享。</p></html>''', encoding="utf-8")
(fixtures / "second.html").write_text('<meta charset="utf-8"><title>第二页</title><h1>导航成功</h1>', encoding="utf-8")
(fixtures / "balance-labels.html").write_text('<meta charset="utf-8"><title>Visible wallet</title><div>卡状态：正常卡</div><div>主钱包余额：32.10元</div><div>补助余额：0元</div>', encoding="utf-8")
(fixtures / "card-menu.html").write_text('<title>Card menu</title><iframe src="card-links.html"></iframe>', encoding="utf-8")
(fixtures / "card-links.html").write_text('<meta charset="utf-8"><a target="_top" href="card-summary.html">交易汇总信息</a>', encoding="utf-8")
(fixtures / "card-summary.html").write_text('<meta charset="utf-8"><title>Card summary</title><p>汇总查询已打开</p>', encoding="utf-8")
(fixtures / "download.txt").write_text("NEU-Lumen download fixture", encoding="utf-8")
(fixtures / "home.htm").write_text('''<meta charset="utf-8"><title>MOOC courses</title><div id="j-coursewrap">
<a onclick="window.open('/mooc/learn/NEU-1/assessments?tid=42')"><img alt="课程一"></a>
<a onclick="location.href='/spoc/learn/NEU-2?tid=43'"><img alt="课程二"></a></div>''', encoding="utf-8")

shutil.copyfile(root / "NEU-Lumen/Assets.xcassets/NEULogo.imageset/logo.png", fixtures / "article-first.png")
(fixtures / "article.html").write_text('<html><header><img src="/missing-logo.png"></header><div class="wp_articlecontent"><p>正文</p><img src="article-first.png"></div></html>', encoding="utf-8")
(fixtures / "card-login.html").write_text('<html><form action="/selfsearch/SSOLogin.aspx" method="post"><input name="username" value="fixture"><input name="timestamp" value="123"><input name="auid" value="signed"></form><script>document.forms[0].submit()</script></html>', encoding="utf-8")

grades_source = destination / "NEU-Lumen/Features/Grades/GradesView.swift"
grades_source.write_text(grades_source.read_text(encoding="utf-8").replace(
    '@State private var platform = LearningPlatform.cg',
    '@State private var platform = ProcessInfo.processInfo.arguments.contains("--screen=mooc") ? LearningPlatform.mooc : ProcessInfo.processInfo.arguments.contains("--screen=chaoxing") ? .chaoxing : .cg'
).replace(
    '@State private var section = "作业"',
    '@State private var section = ProcessInfo.processInfo.arguments.contains("--screen=grades") ? "成绩" : "作业"'
), encoding="utf-8")

platform_source = destination / "NEU-Lumen/Core/Models/LearningAssignments.swift"
platform_source.write_text(platform_source.read_text(encoding="utf-8").replace(
    'return host == "www.icourse163.org" || host == "icourse163.org"',
    'return host == "127.0.0.1" || host == "www.icourse163.org" || host == "icourse163.org"'
), encoding="utf-8")
reader_source = destination / "NEU-Lumen/Core/Networking/LearningWebReader.swift"
with reader_source.open("a", encoding="utf-8") as stream:
    stream.write(r'''

@MainActor
func verifyMOOCCourseCards(source: WKWebView) async throws {
    let courses = try await MOOCCourseNavigator(source: source).discover()
    guard courses.count == 2, courses[0].id == "NEU-1", courses[0].termID == "42",
          courses[1].id == "NEU-2", courses[1].termID == "43", courses[1].activeTermID == "99" else {
        throw NetworkError(message: "MOOC no-href card discovery or target-blank navigation incorrect")
    }
}


final class LearningFixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "www.icourse163.org" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        do {
            let url = request.url!
            let payload: String
            if url.path.contains("getMyLearnedCoursePanelList") {
                var body = request.httpBody ?? Data()
                if body.isEmpty, let stream = request.httpBodyStream {
                    stream.open()
                    defer { stream.close() }
                    var buffer = [UInt8](repeating: 0, count: 4096)
                    while stream.hasBytesAvailable {
                        let count = stream.read(&buffer, maxLength: buffer.count)
                        if count <= 0 { break }
                        body.append(contentsOf: buffer.prefix(count))
                    }
                }
                let fields = URLComponents(string: "https://fixture.invalid/?" + String(decoding: body, as: UTF8.self))?.queryItems
                func field(_ name: String) -> Int? {
                    guard let value = fields?.first(where: { $0.name == name })?.value else { return nil }
                    return Int(value)
                }
                guard request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("application/x-www-form-urlencoded") == true,
                      field("type") == 30, field("psize") == 50,
                      let page = field("p"), let type = field("courseType") else {
                    throw NetworkError(message: "Incorrect course-list request")
                }
                let ids = type == 1 ? (page == 1 ? Array(1...50) : [51]) : [52]
                let courses: [[String: Any]] = ids.map { id in
                    ["id": id, "name": "课程 \(id)", "mode": type == 1 ? 0 : 20,
                     "schoolPanel": ["shortName": "NEU"], "termPanel": ["id": id + 100]]
                }
                payload = String(data: try JSONSerialization.data(withJSONObject: ["code": 0,
                    "result": ["result": courses, "pagination": ["totleCount": type == 1 ? 51 : 1]]]), encoding: .utf8)!
            } else if url.path.contains("courseBean.") {
                payload = #"{"result":{"id":99,"name":"软件测试课程","endTime":1794326399000,"chapters":[{"id":1,"name":"作业与测验章节","endTime":1794326399000,"lessons":[],"homeworks":[{"id":1,"name":"极限简答作业","contentType":3,"test":{"userSubmitStatus":1}},{"id":2,"name":"单元测验","contentType":2,"test":{"usedTryCount":1}},{"id":3,"name":"考试","contentType":6,"test":{"userSubmitStatus":1}}]}]}}"#
            } else if url.path.contains("/learn/") {
                payload = "<html><title>课程</title></html>"
            } else {
                throw NetworkError(message: "Unexpected learning fixture URL")
            }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json; charset=utf-8"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(payload.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
}

@MainActor
func verifyMOOCAllCourses(source: WKWebView) async throws {
    let cookie = HTTPCookie(properties: [.name: "NTESSTUDYSI", .value: "fixture-learning", .domain: ".icourse163.org", .path: "/", .secure: "TRUE"])!
    await source.configuration.websiteDataStore.httpCookieStore.setCookie(cookie)
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [LearningFixtureProtocol.self]
    let report = try await LearningWebReader(webView: source, configuration: configuration).read(.mooc)
    guard report.courses.count == 52, report.refreshedCourseKeys.count == 52,
          report.assignments.count == 104, report.assignments.allSatisfy(\.completed),
          report.assignments.allSatisfy({ ["作业", "测验"].contains($0.kind) }), report.warnings.isEmpty,
          report.courses.last?.url.path == "/spoc/learn/NEU-52" else {
        throw NetworkError(message: "One-click sync did not read all paginated MOOC and SPOC courses")
    }
}
''')

browser_source = destination / "NEU-Lumen/Features/Web/PortalWebView.swift"
browser_source.write_text(browser_source.read_text(encoding="utf-8").replace(
    'guard original.host == "ecard.neu.edu.cn" else {',
    'guard ["ecard.neu.edu.cn", "127.0.0.1"].contains(original.host ?? "") else {'
).replace(
    'guard original.host == "neucsecg.neu.edu.cn" else {',
    'guard ["neucsecg.neu.edu.cn", "127.0.0.1"].contains(original.host ?? "") else {'
), encoding="utf-8")

manager_source = destination / 'NEU-Lumen/Core/Services/DynamicIslandActivityManager.swift'
with manager_source.open('a', encoding='utf-8') as stream:
    stream.write(r'''

extension DynamicIslandActivityManager {
    func settleForValidation() async throws {
        for _ in 0..<200 {
            if worker == nil { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw NetworkError(message: "ActivityKit operations did not settle")
    }
}
''')

(destination / 'NEU-Lumen/App/LiveActivityValidation.swift').write_text(r'''
import ActivityKit
import SwiftUI

@MainActor
func runLiveActivityChecks(_ manager: DynamicIslandActivityManager) async {
    let output = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("live-activity-checks.txt")
    func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw NetworkError(message: message) }
    }
    func waitFor(_ condition: () -> Bool, _ message: String) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw NetworkError(message: message)
    }
    func active() -> [Activity<NEULumenActivityAttributes>] {
        Activity<NEULumenActivityAttributes>.activities.filter {
            $0.activityState == .active || $0.activityState == .stale
        }
    }
    do {
        for _ in 0..<100 {
            if UIApplication.shared.applicationState == .active { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        try require(UIApplication.shared.applicationState == .active, "Fixture is not foreground")
        try require(ActivityAuthorizationInfo().areActivitiesEnabled, "Simulator disabled Live Activities")
        let legacy = try JSONDecoder().decode(NEULumenActivityAttributes.self,
            from: Data(#"{"campus":"浑南校区"}"#.utf8))
        try require(legacy.accountID == nil, "Legacy activity attributes failed to decode")
        let legacyState = try JSONDecoder().decode(NEULumenActivityAttributes.ContentState.self,
            from: Data(#"{"title":"旧配置","subtitle":"","value":"","kind":"custom","updatedAt":0}"#.utf8))
        try require(legacyState.endDate == nil && legacyState.symbol == "sparkles", "Legacy state failed to decode")
        try require(legacyState.accent == nil && legacyState.symbolName == nil && legacyState.secondaryValue == nil && legacyState.progress == nil,
            "Legacy content did not decode optional new fields")

        var request = DynamicIslandActivityManager.Request(enabled: true, accountID: "fixture-a",
            campus: "浑南校区", state: .init(title: "原生实时活动", subtitle: "ActivityKit 生命周期验证",
            value: "", kind: "custom", updatedAt: .distantPast), isForeground: true,
            refreshDate: Date(), contentKind: "custom")
        manager.synchronize(request)
        try await manager.settleForValidation()
        try await waitFor({ manager.isRunning && active().count == 1 },
            "Native start failed: \(manager.status) \(manager.lastError ?? "")")
        let firstID = active()[0].id
        request.state?.title = "已更新的原生实时活动"
        request.isForeground = false
        await manager.synchronizeInBackground(request)
        try await waitFor({ active().first?.id == firstID && active().first?.content.state.title == request.state?.title },
            "Native update did not propagate: id=\(active().first?.id ?? "none"), title=\(active().first?.content.state.title ?? "none")")
        request.isForeground = true

        request.state?.accent = "pink"
        request.state?.symbolName = "heart.fill"
        request.state?.secondaryValue = "附加信息"
        request.state?.progress = 0.5
        let customTarget = Date().addingTimeInterval(3600)
        request.state?.endDate = customTarget
        request.state?.countdownTitle = "距截止"
        manager.synchronize(request)
        try await manager.settleForValidation()
        try await waitFor({ active().first?.content.state.accent == "pink" && active().first?.content.state.symbol == "heart.fill" },
            "Native theme/icon update did not reach ActivityKit")
        try require(abs((active().first?.content.staleDate ?? .distantPast).timeIntervalSince(customTarget)) < 1,
            "Custom countdown did not expire at its target")

        request.enabled = false
        manager.synchronize(request)
        try await manager.settleForValidation()
        try await waitFor({ !manager.isRunning && active().isEmpty }, "Disabling left an activity running")
        request.enabled = true
        request.isForeground = false
        manager.synchronize(request)
        try await manager.settleForValidation()
        try require(active().isEmpty, "Started an activity in the background")
        request.isForeground = true
        manager.synchronize(request)
        try await manager.settleForValidation()
        try await waitFor({ active().count == 1 }, "Foreground resume did not start an activity")

        request.accountID = "fixture-b"
        request.state?.title = "另一个账号的实时活动"
        manager.synchronize(request)
        try await manager.settleForValidation()
        try await waitFor({ active().count == 1 && active().first?.attributes.accountID == "fixture-b" },
            "Account switch kept the previous account's activity")
        let dismissed = active()[0]
        await dismissed.end(nil, dismissalPolicy: .immediate)
        for _ in 0..<100 {
            if !manager.isRunning { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        try require(!manager.isRunning, "System end was not observed")
        manager.synchronize(request)
        try await manager.settleForValidation()
        try require(active().isEmpty, "A dismissed activity was automatically recreated")
        manager.restart()
        try await manager.settleForValidation()
        try await waitFor({ active().count == 1 }, "Explicit restart failed")

        let restored = DynamicIslandActivityManager()
        let restoredID = active()[0].id
        var loading = request
        loading.state = nil
        loading.contentReady = false
        restored.synchronize(loading)
        try await restored.settleForValidation()
        try require(active().count == 1 && active()[0].id == restoredID,
            "Loading account data discarded or duplicated the restored activity")
        restored.synchronize(request)
        try await restored.settleForValidation()
        try require(active().first?.id == restoredID, "Restore created a duplicate")
        request.accountID = nil
        restored.synchronize(request)
        try await restored.settleForValidation()
        try await waitFor({ active().isEmpty }, "Logout left account content visible")

        // Leave a real course activity visible for a system screenshot.
        request.accountID = "fixture-preview"
        request.state = .init(title: "程序设计基础", subtitle: "浑南 A101", value: "09:00",
            kind: "nextCourse", updatedAt: .distantPast,
            startDate: Date().addingTimeInterval(-600), endDate: Date().addingTimeInterval(2400))
        manager.synchronize(request)
        try await manager.settleForValidation()
        try await waitFor({ active().count == 1 }, "Preview activity failed to start")
        try "PASS: native ActivityKit start, update, disable, foreground, account isolation, dismissal, restart, restore, logout; id=\(active()[0].id)"
            .write(to: output, atomically: true, encoding: .utf8)
    } catch {
        try? ("FAIL: " + error.localizedDescription).write(to: output, atomically: true, encoding: .utf8)
    }
}
''', encoding='utf-8')

shutil.copyfile(root / "scripts/system_island_fixture.swift", destination / "NEU-Lumen/App/SystemIslandValidation.swift")

# Explicitly synthetic service fixtures, applied only to this disposable Debug copy.
def service_fixture(relative, signature, insertion, extension=''):
    path = destination / relative
    source = path.read_text(encoding='utf-8')
    if source.count(signature) != 1:
        raise RuntimeError(f'Native service fixture hook changed: {signature}')
    path.write_text(source.replace(signature, signature + insertion) + extension, encoding='utf-8')

service_fixture('NEU-Lumen/Features/Services/CampusModelCanvas.swift', 'import UIKit', '', r'''

extension CampusModelCanvas {
    static func verifyModels() throws {
        let catalog = try IndoorCatalog.bundled()
        let doors = try CampusEntranceCatalog.bundled(catalog: catalog)
        let indoor = IndoorNavigationStore()
        indoor.prepare(destination: "", campus: "south")
        let journey = CampusJourneyStore()
        journey.prepare(campus: "south", target: "")
        func render(_ canvas: CampusModelCanvas) -> Data {
            canvas.frame = CGRect(x: 0, y: 0, width: 340, height: 362)
            canvas.layoutIfNeeded()
            canvas.setNeedsDisplay()
            canvas.layer.displayIfNeeded()
            return UIGraphicsImageRenderer(size: canvas.bounds.size).pngData { canvas.layer.render(in: $0.cgContext) }
        }
        for campus in Campus.allCases {
            let mesh = try CampusMeshResources.load(campus: campus)
            let entries = doors.entrances.compactMap { gate -> CampusEntranceMapPlace? in
                guard let building = catalog.buildings.first(where: { $0.id == gate.buildingID }),
                      building.campus == (campus == .hunnan ? "south" : "main") else { return nil }
                return CampusEntranceMapPlace(building: building, entrance: gate)
            }
            guard let info = entries.first(where: { $0.building.name == "信息" }) else { throw IndoorNavigationError.catalog }
            let canvas = CampusModelCanvas(mesh: mesh, scene: .site(campus, entries, nil))
            let original = render(canvas)
            if campus == .nanhu {
                let chemistry = Set(["HuaXueA", "HuaXueB"])
                guard canvas.hits.contains(where: { hit in
                    Set(entries.filter { hit.keys.contains($0.id) }.map { $0.building.id }) == chemistry
                }) else { throw NetworkError(message: "Shared chemistry footprint lost a building choice") }
            }
            canvas.camera.rotate(by: .pi / 3, tilt: 0.20)
            guard !original.isEmpty, original != render(canvas), !canvas.hits.isEmpty else {
                throw NetworkError(message: "3D campus did not rotate or expose selectable buildings")
            }
            canvas.show(.site(campus, entries, info.id))
            _ = render(canvas)
            indoor.start(at: info.entrance)
            journey.arrive(at: info.entrance)
            guard canvas.hits.contains(where: { $0.keys == [info.id] }),
                  indoor.buildingID == info.building.id, indoor.startID == info.entrance.gateID, indoor.endID.isEmpty,
                  journey.destination.buildingID == info.building.id, journey.destination.gateID == info.entrance.gateID,
                  journey.origin.buildingID != journey.destination.buildingID else {
                throw NetworkError(message: "3D selection changed campus or lost a chosen gate")
            }
        }
        let points = [IndoorCoordinate(x: 18, y: 11), IndoorCoordinate(x: 43, y: 70)]
        let route = IndoorRoute(steps: [
            IndoorRouteStep(id: 0, imageKey: "BuildingOne-2-S", points: points, fromFloor: nil, toFloor: nil, elevator: false),
            IndoorRouteStep(id: 1, imageKey: nil, points: [], fromFloor: "2", toFloor: "1", elevator: true),
            IndoorRouteStep(id: 2, imageKey: "BuildingOne-1-S", points: points, fromFloor: nil, toFloor: nil, elevator: false)
        ])
        let stack = IndoorRouteStack(route: route)
        let model = CampusModelCanvas(mesh: try CampusMeshResources.load(), scene: .route(stack, [:], nil))
        let all = render(model)
        model.show(.route(stack, [:], 2))
        guard !all.isEmpty, all != render(model) else { throw NetworkError(message: "3D route focus failed") }
    }
}
''')

service_fixture('NEU-Lumen/Features/Web/BrowserDownloadCell.swift', 'import UIKit', '', r'''

extension BrowserDownloadCell {
    static func verifyReuse() -> Bool {
        let cell = BrowserDownloadCell(style: .default, reuseIdentifier: "File")
        cell.frame = CGRect(x: 0, y: 0, width: 342, height: 180)
        var record = BrowserDownloadRecord(filename: "合成测试.pdf")
        func update() {
            cell.configure(record, category: "PDF", statusText: "合成状态", actions: UIMenu(children: []))
            cell.setNeedsLayout()
            cell.layoutIfNeeded()
            cell.contentView.layoutIfNeeded()
        }
        update()
        guard cell.spinner.isAnimating, cell.progress.isHidden, abs(cell.card.frame.minY - 6) < 0.5,
              abs(cell.contentView.bounds.maxY - cell.card.frame.maxY - 6) < 0.5 else { return false }
        record.totalBytes = 128
        record.receivedBytes = 32
        update()
        guard !cell.spinner.isAnimating, !cell.progress.isHidden, cell.progress.progress == 0.25 else { return false }
        record.state = .failed
        record.failure = .network
        update()
        guard !cell.failure.isHidden, cell.progress.isHidden else { return false }
        record.state = .completed
        record.failure = nil
        update()
        return cell.failure.isHidden && cell.progress.isHidden && !cell.spinner.isAnimating
    }
}
''')

service_fixture('NEU-Lumen/Features/Home/HomeView.swift', 'import Observation', '', r'''

extension CampusHomeController {
    func verifyHomeHeader() -> Bool {
        loadViewIfNeeded()
        guard let row = sections(at: Date()).first?.rows.first, case .custom(true, let make) = row,
              let first = make() as? CampusHomeHeader, let next = make() as? CampusHomeHeader,
              let gestures = navigationItem.titleView?.gestureRecognizers,
              gestures.contains(where: { ($0 as? UITapGestureRecognizer)?.numberOfTapsRequired == 2 }) else { return false }
        let outgoing = UIView(), incoming = UIView()
        outgoing.addSubview(first)
        incoming.addSubview(next)
        guard first.superview === outgoing, next.superview === incoming else { return false }
        for style in [UIUserInterfaceStyle.dark, .light, .dark] {
            next.overrideUserInterfaceStyle = style
            next.frame = CGRect(x: 0, y: 0, width: 350, height: 178)
            next.setNeedsLayout()
            next.layoutIfNeeded()
            if !next.verifyPalette() { return false }
        }
        return first.accessibilityIdentifier == "home.ecode"
    }
}

extension CampusHomeHeader {
    func verifyPalette() -> Bool {
        guard let colors = cardSurface.gradient.colors as? [CGColor] else { return false }
        return colors == AppTheme.brandCardColors(for: traitCollection) && !cardSurface.bounds.isEmpty
    }
}
''')

service_fixture('NEU-Lumen/Features/Grades/GradesView.swift', 'import Observation', '', r'''

extension CampusLearningController {
    // Exercise the real row actions on the inactive tab. No platform website is opened.
    func verifyAssignmentNavigation() -> Bool {
        loadViewIfNeeded()
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 780)
        view.layoutIfNeeded()
        guard abs(list.view.bounds.width - view.safeAreaLayoutGuide.layoutFrame.width) < 1 else { return false }
        guard section == .assignments, platform == nil, repo.hasCurrentLiveActivityAccount,
              let all = platformButtons.first(where: { $0.0 == nil })?.1 else { return false }
        let soon = repo.assignmentOverview(at: Date()).source.groups(at: Date()).soon
        guard Set(soon.map(\.id)) == ["mooc.task.1", "chaoxing.task.1"] else { return false }
        for (row, item) in soon.enumerated() {
            guard list.tableView(list.tableView, numberOfRowsInSection: 0) == 2 else { return false }
            list.tableView(list.tableView, didSelectRowAt: IndexPath(row: row, section: 0))
            guard platform == item.source, focus == "task.1",
                  focusedRow(in: platformSections(item.source)) != nil else { return false }
            all.sendActions(for: .primaryActionTriggered)
            guard platform == nil, focus == nil else { return false }
        }
        let last = list.numberOfSections(in: list.tableView) - 1
        guard last > 0, list.tableView(list.tableView, numberOfRowsInSection: last) == 1 else { return false }
        list.tableView(list.tableView, didSelectRowAt: IndexPath(row: 0, section: last))
        guard platform == .cg, focus == "fixture", expanded == ["fixture"],
              focusedRow(in: platformSections(.cg)) != nil else { return false }
        all.sendActions(for: .primaryActionTriggered)
        return platform == nil && focus == nil && expanded.isEmpty
    }
}
''')

service_fixture('NEU-Lumen/Features/Schedule/CourseDetails.swift', 'import Observation', '', r'''

extension AddEventController {
    // No account data is read or written and the system share sheet is never presented.
    static func verifyPlannerAndSharing() -> Bool {
        guard let day = PortalDate.day("2026-12-23") else { return false }
        let calendar = Calendar.current
        var saved: [PlannerEvent] = []
        let record: (PlannerEvent) -> PlannerEventStore.SaveResult = { event in
            saved.append(event)
            return .saved
        }
        let study = AddEventController(date: day, mode: .study(.init(startMinutes: 749, endMinutes: 845)),
                                       conflicts: { _ in [] }, onAdd: record)
        study.onClose = {}
        study.loadViewIfNeeded()
        guard study.timeMode.selectedSegmentIndex == 1, study.save.isEnabled,
              study.selectedMinutes.start == 749, study.selectedMinutes.end == 809 else { return false }
        study.endTime.date = study.startTime.date
        study.endTime.sendActions(for: .valueChanged)
        study.saveEvent()
        guard saved.isEmpty, !study.save.isEnabled, !study.timeWarning.isHidden else { return false }
        study.endTime.date = calendar.date(bySettingHour: 13, minute: 17, second: 0, of: day)!
        study.endTime.sendActions(for: .valueChanged)
        study.saveEvent()
        guard saved.count == 1, let original = saved.first, original.name == "自习", original.dateIso == "2026-12-23",
              original.startMinutes == 749, original.endMinutes == 797 else { return false }
        let edit = AddEventController(date: day, mode: .edit(original), conflicts: { _ in [] }, onAdd: record)
        edit.onClose = {}
        edit.loadViewIfNeeded()
        edit.nameField.text = "  复习  "
        edit.endTime.date = calendar.startOfDay(for: day)
        edit.endTime.sendActions(for: .valueChanged)
        guard !edit.timeWarning.isHidden, edit.timeWarning.text?.contains("次日零点") == true else { return false }
        edit.saveEvent()
        guard saved.count == 2, let updated = saved.last, updated.id == original.id,
              updated.name == "复习", updated.endMinutes == 1440, updated.startMinutes == 749 else { return false }
        let overlapping = AddEventController(date: day, mode: .edit(updated), conflicts: { _ in
            ["合成课程 · 13:00–13:40", "合成日程", "合成考试", "第四项"]
        }, onAdd: record)
        overlapping.onClose = {}
        overlapping.loadViewIfNeeded()
        guard let alert = overlapping.conflictAlert(for: updated), alert.actions.count == 2,
              alert.actions[0].style == .cancel, alert.actions[0].title == "调整时间",
              alert.actions[1].title == "仍然保存", alert.message?.contains("另有 1 项") == true,
              saved.count == 2 else { return false }
        overlapping.commit(updated)
        overlapping.commit(updated)
        guard saved.count == 3, saved.last == updated else { return false }
        let slot = CourseSlot(weekday: 3, startMinutes: 510, endMinutes: 610, name: "合成课程", room: "合成教室", teacher: "示例教师")
        let lesson = CourseOccurrence(date: day, slot: slot)
        guard let content = lesson.shareContent else { return false }
        let panel = CourseShareConfirmationController(courses: [lesson], isCurrent: { true })
        panel.loadViewIfNeeded()
        func preview() -> String? {
            let cell = panel.tableView(panel.tableView, cellForRowAt: IndexPath(row: 0, section: 0))
            return (cell.contentConfiguration as? UIListContentConfiguration)?.text
        }
        guard panel.tableView(panel.tableView, numberOfRowsInSection: 0) == 2,
              preview() == content.withoutTeacher, !content.withoutTeacher.contains(slot.teacher) else { return false }
        let row = panel.tableView(panel.tableView, cellForRowAt: IndexPath(row: 1, section: 0))
        guard let stack = row.contentView.subviews.compactMap({ $0 as? UIStackView }).first,
              let control = stack.arrangedSubviews.compactMap({ $0 as? UISwitch }).first, !control.isOn else { return false }
        control.isOn = true
        control.sendActions(for: .valueChanged)
        guard preview()?.contains(slot.teacher) == true else { return false }
        control.isOn = false
        control.sendActions(for: .valueChanged)
        guard preview() == content.withoutTeacher else { return false }
        var other = slot
        other.name = "第二节课"
        let week = CourseShareConfirmationController(courses: [lesson, CourseOccurrence(date: day, slot: updated.toSlot()),
            CourseOccurrence(date: day, slot: other)], isCurrent: { true })
        week.loadViewIfNeeded()
        guard week.navigationItem.rightBarButtonItem?.isEnabled == false,
              week.tableView(week.tableView, numberOfRowsInSection: 1) == 3 else { return false }
        let index = IndexPath(row: 1, section: 1)
        week.tableView(week.tableView, didSelectRowAt: index)
        guard week.navigationItem.rightBarButtonItem?.isEnabled == true else { return false }
        week.tableView(week.tableView, didSelectRowAt: index)
        return week.navigationItem.rightBarButtonItem?.isEnabled == false
    }
}
''')

service_fixture('NEU-Lumen/Features/Schedule/TimetableCourseSearchController.swift', 'import UIKit', '', r'''

extension TimetableCourseSearchController {
    func selectHistoricalCourse() async -> Bool {
        loadViewIfNeeded()
        await indexing?.value
        guard index != nil else { return false }
        searchBar.text = "合成往期课程 S303 2025-11-23"
        searchBar.delegate?.searchBar?(searchBar, textDidChange: searchBar.text ?? "")
        let path = IndexPath(row: 0, section: 1)
        guard numberOfSections(in: tableView) == 2,
              self.tableView(tableView, numberOfRowsInSection: 1) == 1,
              self.tableView(tableView, cellForRowAt: path).accessibilityIdentifier == "schedule.search.result" else { return false }
        self.tableView(tableView, didSelectRowAt: path)
        return true
    }
}
''')

service_fixture('NEU-Lumen/Features/Schedule/ScheduleView.swift', 'import EventKit', '', r'''

extension CampusScheduleController {
    func verifyCourseSearchNavigation() async -> Bool {
        guard !active, !isDaily, let overview = TimetableOverviewController(repository: repo, week: displayWeek,
            onSelect: { [weak self] date, daily in
                if let date, daily { self?.openCourseDay(date) }
            }) else { return false }
        defer { showToday() }
        let search = overview.makeCourseSearch()
        let selected = await search.selectHistoricalCourse()
        withExtendedLifetime(overview) {}
        return selected && isDaily && PortalDate.isoDay(selectedDate) == "2025-11-23" &&
            selectedDate == weekDates.last && weekTask == nil
    }

    func verifySemesterNavigation() -> Bool {
        guard !active, !isDaily, let first = PortalDate.day("2027-03-01"),
              let sunday = PortalDate.day("2027-02-28"), let prior = PortalDate.day("2026-09-07") else { return false }
        defer { showToday() }
        selectDay(first)
        let start = displayWeek
        guard selectedDate == first, weekStartSunday == sunday,
              case let .customView(header, _) = scheduleSections.first?.rows.first else { return false }
        func collect(_ root: UIView) -> [UIButton] {
            var buttons = root.subviews.flatMap { collect($0) }
            if let button = root as? UIButton { buttons.append(button) }
            return buttons
        }
        let buttons = collect(header)
        guard let picker = buttons.first(where: { $0.accessibilityIdentifier == "schedule.termPicker" }),
              picker.menu != nil, let back = buttons.first(where: { $0.accessibilityLabel == "上一周" }), back.isEnabled else { return false }
        back.sendActions(for: .primaryActionTriggered)
        guard displayWeek == start - 1, weekDates.last == sunday, selectedDate == weekDates.first else { return false }
        selectDay(sunday)
        changeWeek(.next)
        guard displayWeek == start, selectedDate == weekDates.last else { return false }
        changeWeek(.select(Semester.displayWeekNumber(containing: prior)))
        return weekDates.first == prior && selectedDate == weekDates.last && weekTask == nil
    }

    // The fixture has two pending tasks tomorrow and an earlier CG deadline. Exercise
    // the actual weekly row and both daily actions without opening an external page.
    func verifyDeadlineNavigation() -> Bool {
        let overview = repo.assignmentOverview(at: Date())
        let tasks = overview.source.groups(at: overview.now).soon
        guard !active, !isDaily, let due = tasks.first?.deadline,
              Set(tasks.map(\.id)) == ["mooc.task.1", "chaoxing.task.1"] else { return false }
        let previous = environment.pendingActivityURL
        defer {
            environment.pendingActivityURL = previous
            showToday()
        }
        selectDay(due)
        func actions(_ id: String) -> [() -> Void] {
            scheduleSections.flatMap(\.rows).compactMap { row in
                guard case .text(_, _, _, let identifier, _, _, _, let action?) = row,
                      identifier == id else { return nil }
                return action
            }
        }
        let weekly = actions("schedule.deadlineDay." + PortalDate.isoDay(due))
        guard weekly.count == 1, let jump = weekly.first else { return false }
        jump()
        guard isDaily, Calendar.current.isDate(selectedDate, inSameDayAs: due) else { return false }
        let open = actions("schedule.assignment")
        guard open.count == tasks.count else { return false }
        for (action, task) in zip(open, tasks) {
            environment.pendingActivityURL = nil
            action()
            guard let url = environment.pendingActivityURL,
                  CampusActivityRoute.resolve(url)?.assignment == task.target else { return false }
        }
        return true
    }

    // Exercise the existing, inactive tab without fetching data or changing the visible home screen.
    func verifyDayNavigation() -> Bool {
        loadViewIfNeeded()
        guard !active, !isDaily, let sunday = weekDates.last else { return false }
        mode.selectedSegmentIndex = 1
        mode.sendActions(for: .valueChanged)
        guard isDaily, daySwipes.count == 2, daySwipes.allSatisfy({ $0.isEnabled }),
              case let .customView(strip, _) = scheduleSections[1].rows[0],
              let buttons = (strip as? UIStackView)?.arrangedSubviews as? [UIButton],
              buttons.count == 7 else { return false }
        buttons[6].sendActions(for: .primaryActionTriggered)
        guard selectedDate == sunday, let monday = Calendar.current.date(byAdding: .day, value: 1, to: sunday) else { return false }
        selectDay(monday)
        guard selectedDate == monday, weekOffset == 1, weekTask == nil else { return false }
        changeWeek(.today)
        guard weekOffset == 0, Calendar.current.isDateInToday(selectedDate), isDaily else { return false }
        showToday()
        return !isDaily && daySwipes.allSatisfy { !$0.isEnabled } && weekTask == nil
    }
}
''')

service_fixture('NEU-Lumen/Features/Academic/PersonalAcademicProgramView.swift',
                'func load(session: SessionStore, program: PersonalAcademicProgram? = nil) async {', r'''
        if ProcessInfo.processInfo.arguments.contains("--screen=academic-plan") {
            let sample = PersonalAcademicProgram(id: "SYNTH-PROGRAM", name: "合成个人培养方案 · UI 验证", minimumCredits: "154", facts: [])
            programs = [sample]
            tree = AcademicProgramTree(program: sample, nodes: [
                AcademicProgramNode(id: sample.id, parentID: nil, name: sample.name, minimumCredits: "154", minimumGroups: nil, kind: "培养方案", inherited: false, referenced: false, mustPass: false),
                AcademicProgramNode(id: "SYNTH-PLATFORM", parentID: sample.id, name: "合成通识教育平台", minimumCredits: "48", minimumGroups: "2", kind: "平台", inherited: false, referenced: false, mustPass: false),
                AcademicProgramNode(id: "SYNTH-GROUP-A", parentID: "SYNTH-PLATFORM", name: "合成公共基础课组", minimumCredits: "24", minimumGroups: nil, kind: "课组", inherited: false, referenced: true, mustPass: true),
                AcademicProgramNode(id: "SYNTH-GROUP-B", parentID: "SYNTH-PLATFORM", name: "合成人文素养课组", minimumCredits: "8", minimumGroups: nil, kind: "课组", inherited: false, referenced: false, mustPass: false)])
            loading = false; error = nil; return
        }
''')
# Open the actual native detail diagram in this screenshot-only copy.
program_view = destination / 'NEU-Lumen/Features/Academic/PersonalAcademicProgramView.swift'
program_source = program_view.read_text(encoding='utf-8').replace('private struct PersonalAcademicProgramDetail:', 'struct PersonalAcademicProgramDetail:')
for target, observation in (
    ('.frame(width: width * displayedZoom, height: height * displayedZoom, alignment: .topLeading)',
     '.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { ProgramViewportValidation.shared.content = $0 }'),
    ('.onChange(of: geometry.size, initial: true)',
     '.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { ProgramViewportValidation.shared.viewport = $0 }\n          .onChange(of: geometry.size, initial: true)'),
):
    if program_source.count(target) != 1:
        raise RuntimeError('Program viewport measurement hook changed: ' + target)
    program_source = program_source.replace(target, target + '\n                    ' + observation if target.startswith('.frame(') else observation)
program_view.write_text(program_source, encoding='utf-8')

service_fixture('NEU-Lumen/Core/Services/CampusReminderStore.swift',
                'func refreshAuthorization() async {', r'''
        if ProcessInfo.processInfo.arguments.contains("--screen=notifications") { authorization = .authorized; return }
''', r'''
extension CampusReminderStore {
    func seedReminderScreenshot() {
        restoring = true
        accountKey = "SYNTHETIC-REMINDER-ACCOUNT"; authorization = .authorized
        preferences.enabled = true
        lastBackgroundAttempt = Date().addingTimeInterval(-300)
        lastBackgroundSuccess = Date().addingTimeInterval(-300)
        lastTrigger = "模拟器合成状态"
        backgroundMessage = "合成后台状态：仅用于 UI 检查，不代表系统已调度或真实校园数据已更新。"
        upcoming = [.init(id: "SYNTH-R-1", kind: .course, title: "合成课程即将开始", body: "合成教室 A101", fireAt: Date().addingTimeInterval(1800), destination: "course")]
        restoring = false
    }
}
''')
service_fixture('NEU-Lumen/Core/Services/PortalRepository.swift',
                'func loadAcademicServices(force: Bool = false) async {', r'''
        if ProcessInfo.processInfo.arguments.contains("--screen=academic-services") {
            academicServices = [AcademicServiceItem(id: "SYNTH-1", title: "合成选课查询", category: "合成选课", path: "合成选课 › 合成选课查询", url: URL(string: "https://jwxt.neu.edu.cn/jwapp/sys/synthetic/index.do")),
                AcademicServiceItem(id: "SYNTH-2", title: "合成考试报名", category: "合成考试", path: "合成考试 › 合成考试报名", url: URL(string: "https://jwxt.neu.edu.cn/jwapp/sys/synthetic/index.do")),
                AcademicServiceItem(id: "SYNTH-3", title: "合成学籍信息查询", category: "合成学籍", path: "合成学籍 › 合成学籍信息查询", url: URL(string: "https://jwxt.neu.edu.cn/jwapp/sys/synthetic/index.do")),
                AcademicServiceItem(id: "SYNTH-4", title: "合成教学评价", category: "合成评价", path: "合成评价 › 合成教学评价", url: URL(string: "https://jwxt.neu.edu.cn/jwapp/sys/synthetic/index.do"))]
            academicServicesState = .loaded; return
        }
''')
service_fixture('NEU-Lumen/Core/Services/PortalRepository.swift',
                'func loadAcademicExams(term: String, force: Bool = false) async {', r'''
        if ProcessInfo.processInfo.arguments.contains("--screen=academic-exams") {
            academicExamCache[term] = [AcademicExam(id: "SYNTH-EXAM", title: "合成考试：程序设计基础", dateText: "2026-12-01", timeText: "14:00–16:00", place: "合成考场 A101", teachers: "合成教师", seat: "12", type: "合成期末考试", start: Date().addingTimeInterval(2 * 86400))]
            academicExamStates[term] = .loaded; academicExamDates[term] = Date(); return
        }
''')
service_fixture('NEU-Lumen/Features/Services/NativeNewsView.swift',
                'func load(session: SessionStore, reset: Bool) async {', r'''
        if ProcessInfo.processInfo.arguments.contains("--screen=native-news") {
            channels = [NewsChannel(id: "synthetic", name: "合成校园资讯")]; channelID = "synthetic"
            items = [NewsItem(id: "SYNTH-N-1", title: "合成资讯：校园科技文化节活动预告", date: "2026-11-14", category: "合成校园资讯", url: "http://127.0.0.1:8787/article.html", picUrl: ""),
                     NewsItem(id: "SYNTH-N-2", title: "合成资讯：图书馆阅读活动与开放安排", date: "2026-11-13", category: "合成校园资讯", url: "http://127.0.0.1:8787/article.html", picUrl: "")]
            busy = false; hasMore = false; return
        }
''')
service_fixture('NEU-Lumen/Core/Services/NativeMailStore.swift',
                'func connect(session: SessionStore, apps: [PortalApp], server: URL? = nil) async {', r'''
        if ProcessInfo.processInfo.arguments.contains("--screen=native-mail") { seedServiceScreenshot(); return }
''', r'''
extension NativeMailStore {
    func seedServiceScreenshot() {
        email = "synthetic@stu.neu.edu.cn"
        folders = [NativeMailFolder(id: "1", name: "收件箱", total: 3, unread: 1),
                   NativeMailFolder(id: "2", name: "已发送", total: 1, unread: 0)]
        messages = [NativeMailMessage(id: "SYNTH-M-1", subject: "合成通知：图书馆预约提醒", sender: "合成图书馆通知", dateText: "今天 09:00", unread: true),
                    NativeMailMessage(id: "SYNTH-M-2", subject: "合成邮件：本周校园活动", sender: "合成校园服务", dateText: "昨天 15:30", unread: false)]
        loaded = true; loadingWeb = false; busy = false; hasMore = false
    }
}
''')
service_fixture('NEU-Lumen/Features/Services/NativeVPNView.swift',
                'private func check(force: Bool) async {', r'''
        if ProcessInfo.processInfo.arguments.contains("--screen=native-vpn") {
            campus = false; ticket = true; checkedAt = Date(); return
        }
''')
service_fixture('NEU-Lumen/Features/Services/NativeCampusPages.swift',
                'func load(session: SessionStore, reset: Bool) async {', r'''
        if ProcessInfo.processInfo.arguments.contains("--screen=native-affairs") {
            items = [TodoItem(title: "合成申请：在读证明", instance: "合成办事流水 SYNTH-001", node: "合成节点：审核中", percent: 50, time: "今天 09:00", url: "https://ehall.neu.edu.cn/"),
                     TodoItem(title: "合成申请：场地预约", instance: "合成办事流水 SYNTH-002", node: "合成节点：待受理", percent: 0, time: "昨天 16:00", url: "https://ehall.neu.edu.cn/")]
            loaded = true; hasMore = false; loading = false; updatedAt = Date()
            let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            try? "PASS: native pager switched from downloads to affairs and loaded synthetic requests"
                .write(to: folder.appendingPathComponent("affairs-page-state.txt"), atomically: true, encoding: .utf8)
            return
        }
''')

# Render each reorganized payment section and the full directory in the real views.
service_fixture('NEU-Lumen/Features/Services/NativeCampusPages.swift',
                '            section = .account', r'''
            if ProcessInfo.processInfo.arguments.contains("--screen=native-electricity") { section = .electricity }
            if ProcessInfo.processInfo.arguments.contains("--screen=native-bills") { section = .bills }
''')
service_fixture('NEU-Lumen/Features/Services/ServicesView.swift',
                '            directory = false', r'''
            directory = ProcessInfo.processInfo.arguments.contains("--screen=services-directory")
''')

# Exercise the new telephone and map views with synthetic local data only.
service_fixture('NEU-Lumen/Features/Services/NativeVPNView.swift',
                'func load(client: PortalClient, force: Bool = false) async {', r'''
        if ProcessInfo.processInfo.arguments.contains("--screen=native-vpn") {
            let resource: [String: Any] = ["id": 1, "name": "合成教务站点", "url": "https://jwxt.neu.edu.cn/", "redirect": "/https/abcdef/"]
            let database: [String: Any] = ["id": 2, "name": "合成图书数据库", "url": "https://example.org/library", "redirect": "/https/123abc/library"]
            directory = try? WebVPNDirectory.parse(groups: ["data": [["type": "common", "group": ["id": 3, "group_name": "合成校内网站"], "resource": [resource]], ["type": "common", "group": ["id": 4, "group_name": "合成图书馆资源"], "resource": [database]]]], recent: ["data": [resource]])
            error = nil; loading = false; updatedAt = Date()
            if directory?.resources.count == 2 {
                let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                try? "PASS: actual native WebVPN groups, database routes and recent resources loaded with synthetic account data".write(to: folder.appendingPathComponent("vpn-directory-screenshot.txt"), atomically: true, encoding: .utf8)
            }
            return
        }
''')
service_fixture('NEU-Lumen/Features/Services/IndoorNavigationView.swift',
                'prepared = true', r'''
            if ProcessInfo.processInfo.arguments.contains(where: { $0 == "--screen=indoor-navigation" || $0 == "--screen=indoor-route" || $0 == "--screen=indoor-points" }) {
                self.campus = "south"; selectBuilding("BuildingOne")
                if let gate = building?.rooms.first(where: { $0.isGate }) { select(gate, forStart: true) }
                if let end = building?.rooms.first(where: { $0.name == "A102" }) { select(end, forStart: false) }
                if canSearch {
                    let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                    try? "PASS: actual native campus, building and room selectors with bundled Pathly data and synthetic endpoints".write(to: folder.appendingPathComponent("indoor-navigation-screenshot.txt"), atomically: true, encoding: .utf8)
                }
            }
''')
service_fixture('NEU-Lumen/Features/Services/IndoorNavigationView.swift',
                'store.prepare(destination: destination, campus: environment.repository.campus == .hunnan ? "south" : "main")', r'''
        if ProcessInfo.processInfo.arguments.contains("--screen=indoor-points") {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                self?.openPicker(forStart: true)
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--screen=indoor-route") {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                self?.startSearch()
            }
        }
''')
service_fixture('NEU-Lumen/Features/Services/IndoorNavigationView.swift',
                'navigationItem.title = building.name + (forStart ? " · 起点" : " · 终点")', r'''
        if ProcessInfo.processInfo.arguments.contains("--screen=indoor-points"), building.floors.contains(where: { $0.id == 1 }) {
            floor = 1
            let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            try? "PASS: actual native floor and room picker with gate map and elevator reference controls".write(to: folder.appendingPathComponent("indoor-points-screenshot.txt"), atomically: true, encoding: .utf8)
        }
''')
service_fixture('NEU-Lumen/Core/Networking/PathlyClient.swift',
                'func route(building: IndoorBuilding, start: String, end: String, preference: IndoorRoutePreference) async throws -> IndoorRoute {', r'''
        if ProcessInfo.processInfo.arguments.contains("--screen=indoor-route") {
            let payload: [String: Any] = ["code":200, "data":["steps":[["type":"PLAN", "picName":"BuildingOne-1-N", "points":[4,55,56,32]]]]]
            return try IndoorRoute.parse(payload, building: building)
        }
''')
pathly_fixture = destination / 'NEU-Lumen/Core/Networking/PathlyClient.swift'
pathly_fixture.write_text('import UIKit\n' + pathly_fixture.read_text(encoding='utf-8'), encoding='utf-8')
service_fixture('NEU-Lumen/Core/Networking/PathlyClient.swift',
                'func image(_ url: URL) async throws -> Data {', r'''
        if ProcessInfo.processInfo.arguments.contains("--screen=indoor-route") {
            let size = CGSize(width: 1000, height: 760)
            let image = UIGraphicsImageRenderer(size: size).image { context in
                UIColor.white.setFill(); context.fill(CGRect(origin: .zero, size: size))
                UIColor.darkGray.setStroke()
                for column in 0..<4 {
                    for row in 0..<3 {
                        let rect = CGRect(x: 70 + column * 220, y: 140 + row * 160, width: 170, height: 115)
                        UIBezierPath(rect: rect).stroke()
                    }
                }
                ("合成楼层图 · 非实际建筑平面图" as NSString).draw(at: CGPoint(x: 70, y: 40), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 30), .foregroundColor: UIColor.black])
                ("A102" as NSString).draw(at: CGPoint(x: 500, y: 260), withAttributes: [.font: UIFont.systemFont(ofSize: 28), .foregroundColor: UIColor.black])
            }
            return image.pngData()!
        }
''')
service_fixture('NEU-Lumen/Features/Services/IndoorRouteMap.swift',
                'image = rendered', r'''
            if ProcessInfo.processInfo.arguments.contains("--screen=indoor-route"), self.image != nil, step.points.count == 4 {
                let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                try? "PASS: actual native route decoder and UIKit line rendering on a synthetic floor image".write(to: folder.appendingPathComponent("indoor-route-screenshot.txt"), atomically: true, encoding: .utf8)
            }
''')
service_fixture('NEU-Lumen/Features/Services/NativeCampusMapView.swift',
                'func search(campus: Campus, keyword: String) async {', r'''
        if ProcessInfo.processInfo.arguments.contains(where: { $0 == "--screen=native-map" || $0 == "--screen=services-art" }) {
            let center = CampusMapProjection.shared.coordinate(latitude: 41.65285, longitude: 123.41846)
            let location = CLLocation(latitude: center.latitude, longitude: center.longitude)
            let item: MKMapItem
            if #available(iOS 26.0, *) { item = MKMapItem(location: location, address: nil) }
            else { item = MKMapItem(placemark: MKPlacemark(coordinate: location.coordinate)) }
            item.name = "合成校园地点"
            places = [CampusMapPlace(item: item)]; loading = false; error = nil
            let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            try? ("PASS: actual map loaded bundled WGS84 entrances through " + CampusMapProjection.shared.datum.rawValue + " projection; MapKit search coordinates are not converted twice; public map UI only, not field validation")
                .write(to: folder.appendingPathComponent("map-datum-screenshot.txt"), atomically: true, encoding: .utf8)
            return
        }
''')
journey_view = destination / 'NEU-Lumen/Features/Services/CampusJourneyView.swift'
journey_source = journey_view.read_text(encoding='utf-8')
journey_hook = '            store.prepare(campus: environment.repository.campus == .hunnan ? "south" : "main", target: destination)'
if journey_source.count(journey_hook) != 1:
    raise RuntimeError('Campus journey preset fixture hook changed')
journey_view.write_text(journey_source.replace(journey_hook, journey_hook + r'''
            if ProcessInfo.processInfo.arguments.contains("--screen=campus-journey") {
                let output = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("campus-entrances-screenshot.txt")
                do {
                    try verifyCampusEntranceDefaults()
                    guard store.originDoor != nil, store.destinationDoor != nil else {
                        throw NetworkError(message: "Mounted journey has no preset doors")
                    }
                    try "PASS: actual journey store loaded all 57 GCJ02 entrance defaults; saved datum, legacy preset migration, no double conversion, first-use planning, gate switching, swap and reset passed; no field or live MapKit routing validation"
                        .write(to: output, atomically: true, encoding: .utf8)
                } catch {
                    try? ("FAIL: " + error.localizedDescription).write(to: output, atomically: true, encoding: .utf8)
                }
            }
'''), encoding='utf-8')
host_view = destination / 'NEU-Lumen/Features/Services/NativeServicesCarousel.swift'
host_source = host_view.read_text(encoding='utf-8')
host_hook = '        .sheet(isPresented: $showSwitcher) {'
if host_source.count(host_hook) != 1: raise RuntimeError('Service switcher fixture hook changed')
host_view.write_text(host_source.replace(host_hook, '''        .task {
            if ProcessInfo.processInfo.arguments.contains("--screen=native-affairs"), initial == .downloads {
                do { try await Task.sleep(for: .milliseconds(800)) } catch { return }
                if selected == .downloads { withAnimation { selected = .affairs } }
            }
            if ProcessInfo.processInfo.arguments.contains("--screen=services-art") {
                selected = .telephone
                let deadline = ContinuousClock.now.advanced(by: .seconds(12))
                while telephoneBrowser?.telephoneDirectory == nil, ContinuousClock.now < deadline, !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                guard let browser = telephoneBrowser, let directory = browser.telephoneDirectory else {
                    let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                    try? "FAIL: embedded telephone directory did not load".write(
                        to: folder.appendingPathComponent("services-panel-state.txt"), atomically: true, encoding: .utf8)
                    return
                }
                selected = .library
                try? await Task.sleep(for: .milliseconds(200))
                selected = .telephone
                try? await Task.sleep(for: .milliseconds(200))
                guard telephoneBrowser === browser, browser.telephoneDirectory?.document.token == directory.document.token else {
                    let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                    try? "FAIL: switching pages rebuilt the telephone directory".write(
                        to: folder.appendingPathComponent("services-panel-state.txt"), atomically: true, encoding: .utf8)
                    return
                }
                selected = initial
                let scrubberDeadline = ContinuousClock.now.advanced(by: .seconds(3))
                while !NativeServiceScrubberControl.activateMountedFixture(), ContinuousClock.now < scrubberDeadline, !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                if !showSwitcher {
                    let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                    try? "FAIL: UIKit service indicator did not open the panel".write(
                        to: folder.appendingPathComponent("services-panel-state.txt"), atomically: true, encoding: .utf8)
                }
            }
        }
''' + host_hook), encoding='utf-8')
service_fixture('NEU-Lumen/Features/Services/NativeServiceScrubber.swift', 'import UIKit', '', r'''

extension NativeServiceScrubberControl {
    static func activateMountedFixture() -> Bool {
        func find(in view: UIView) -> NativeServiceScrubberControl? {
            if let control = view as? NativeServiceScrubberControl, !control.bounds.isEmpty,
               control.onOpen != nil { return control }
            // Taking the first element of a lazy compactMap can revisit the same subtree at every level.
            for subview in view.subviews {
                if let control = find(in: subview) { return control }
            }
            return nil
        }
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            if let window = scene.keyWindow, let control = find(in: window) { return control.accessibilityActivate() }
        }
        return false
    }

    static func fixtureChecks() -> Bool {
        let control = NativeServiceScrubberControl()
        control.frame = CGRect(x: 0, y: 0, width: 120, height: 44)
        control.semanticContentAttribute = .forceLeftToRight
        control.title.font = .systemFont(ofSize: 17, weight: .semibold)
        control.layoutIfNeeded()
        guard !control.title.isHidden, control.chevron.image != nil, !control.chevron.isHidden,
              control.chevron.frame.minX > control.title.frame.maxX,
              control.bounds.contains(control.chevron.frame),
              !control.chevron.isUserInteractionEnabled, !control.chevron.isAccessibilityElement else { return false }
        guard control.index(at: -4) == 0, control.index(at: 60) == 6, control.index(at: 124) == 11 else { return false }
        control.semanticContentAttribute = .forceRightToLeft
        control.title.font = .systemFont(ofSize: 48)
        control.setNeedsLayout()
        control.layoutIfNeeded()
        guard control.title.isHidden, !control.symbol.isHidden, !control.chevron.isHidden,
              control.chevron.frame.maxX < control.symbol.frame.minX,
              control.bounds.contains(control.chevron.frame) else { return false }
        guard control.index(at: 0) == 11, control.index(at: 120) == 0 else { return false }
        var changes: [NativeCampusService] = []
        control.onSelect = { changes.append($0) }
        control.accessibilityDecrement()
        control.accessibilityIncrement()
        control.accessibilityDecrement()
        return changes == [.payment, .academic] && control.accessibilityValue?.contains("1/12") == true
    }
}
''')
panel_view = destination / 'NEU-Lumen/Features/Services/NativeServiceSwitcherPanel.swift'
panel_source = panel_view.read_text(encoding='utf-8')
panel_hook = '    private static func makeLayout() -> UICollectionViewLayout {'
if panel_source.count(panel_hook) != 1: raise RuntimeError('UIKit service panel fixture hook changed')
panel_view.write_text(panel_source.replace(panel_hook, r'''
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if ProcessInfo.processInfo.arguments.contains("--screen=services-art") {
            collectionView.layoutIfNeeded()
            let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let cells = collectionView.visibleCells
            let passed = collectionView.numberOfItems(inSection: 0) == 12 && !cells.isEmpty
                && cells.allSatisfy { ($0 as? NativeServiceSwitcherCell)?.fixtureHasRenderedContent == true }
                && NativeServiceScrubberControl.fixtureChecks()
            try? (passed ? "PASS: UIKit service indicator opened 12-item collection; index, VoiceOver and visible cells checked"
                         : "FAIL: UIKit service switcher layout or indicator behavior mismatch")
                .write(to: folder.appendingPathComponent("services-panel-state.txt"), atomically: true, encoding: .utf8)
        }
    }
''' + panel_hook) + r'''
private extension NativeServiceSwitcherCell {
    var fixtureHasRenderedContent: Bool {
        layoutIfNeeded()
        return name.text == accessibilityLabel && name.text?.isEmpty == false
            && icon.image != nil && illustration.path?.isEmpty == false
    }
}
''', encoding='utf-8')
service_fixture('NEU-Lumen/Core/Models/NativeCampusService.swift',
                'func owns(host: String) -> Bool {', r'''
        if host == "127.0.0.1", self == .telephone { return true }
''')
service_fixture('NEU-Lumen/Core/Models/NativeCampusService.swift',
                'func allowsNativeDocument(_ url: URL) -> Bool {', r'''
        if url.host == "127.0.0.1", self == .telephone { return true }
''')
phone_view = destination / 'NEU-Lumen/Features/Services/NativeLibraryView.swift'
phone_source = phone_view.read_text(encoding='utf-8')
phone_hook = 'private let entryURL = NativeCampusService.telephone.fallbackURL'
if phone_source.count(phone_hook) != 1:
    raise RuntimeError('Telephone fixture entry hook changed')
phone_view.write_text(phone_source.replace(phone_hook, 'private let entryURL = URL(string: "http://127.0.0.1:8787/telephone.html")!'), encoding='utf-8')
(fixtures / 'telephone.html').write_text('''<!doctype html><meta charset="utf-8"><title>校内电话簿 · 合成数据</title>
<label>搜索部门<input id="search" wire:model.live.debounce.500ms="search" oninput="document.getElementById('department').textContent=this.value || '合成部门'"></label>
<table><thead><tr><th>部门名称</th><th>办公室名称</th><th>办公电话</th><th>办公地址</th></tr></thead>
<tbody><tr><td id="department">合成部门</td><td>合成办公室</td><td>00000000</td><td>合成校区 A101</td></tr></tbody></table>
<nav role="navigation"><button wire:click="nextPage('page')" onclick="document.getElementById('department').textContent='合成部门第2页'">Next »</button></nav>
''', encoding='utf-8')

service_fixture('NEU-Lumen/Features/Services/NativeServiceDocumentView.swift',
                'document = result', r'''
            if service == .telephone, ProcessInfo.processInfo.arguments.contains("--screen=native-telephone") {
                let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                if result.fields.contains(where: { $0.commit == "live" }) && !result.tables.isEmpty && result.actions.contains(where: { $0.isPaging }) {
                    try? "PASS: actual native telephone query field, office table and paging are ready with synthetic data".write(to: folder.appendingPathComponent("telephone-screenshot.txt"), atomically: true, encoding: .utf8)
                } else {
                    try? "fields=\(result.fields.count); tables=\(result.tables.count); actions=\(result.actions.count)".write(to: folder.appendingPathComponent("telephone-diagnostics.txt"), atomically: true, encoding: .utf8)
                }
            }
''')

# The actual production e-code reader and view run against an explicitly synthetic
# local canvas. This page is not a usable QR credential and never enters the IPA.
shutil.copyfile(root / 'Tests/ECode/WebKitValidation.swift', destination / 'NEU-Lumen/App/ECodeValidation.swift')
(fixtures / 'ecode.html').write_text('''<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>合成 e码通</title></head>
<body><h1>合成 e码通 · 非有效校园凭证</h1><p>学号：20250001</p><p>姓名：合成学子</p>
<div class="qr-code"><span class="code"><canvas id="qrcode" width="240" height="240"></canvas></span></div><script>
const c=document.getElementById('qrcode'),x=c.getContext('2d');x.fillStyle='white';x.fillRect(0,0,240,240);
x.fillStyle='#204198';for(let r=0;r<20;r++)for(let k=0;k<20;k++)if((r*7+k*11)%5<2)x.fillRect(20+k*10,20+r*10,8,8);
x.fillStyle='white';x.fillRect(35,95,170,45);x.fillStyle='#204198';x.font='bold 19px sans-serif';x.fillText('SYNTHETIC',52,123);
const image=new Image();image.src=c.toDataURL();c.replaceWith(image);
</script></body></html>''', encoding='utf-8')
ecode_model = destination / 'NEU-Lumen/Core/Models/ECodeDocument.swift'
ecode_source = ecode_model.read_text(encoding='utf-8')
ecode_hook = 'static func allows(_ url: URL) -> Bool {'
if ecode_source.count(ecode_hook) != 1:
    raise RuntimeError('E-code origin fixture hook changed')
ecode_model.write_text(ecode_source.replace(ecode_hook, ecode_hook + '\n        if url.host == "127.0.0.1" { return true }'), encoding='utf-8')
ecode_view = destination / 'NEU-Lumen/Features/Card/NativeECodeView.swift'
ecode_source = ecode_view.read_text(encoding='utf-8')
ecode_hook = '.start(environment.repository.ecodeEntryURL, client: session.client, session: session)'
if ecode_source.count(ecode_hook) != 1:
    raise RuntimeError('E-code entry fixture hook changed')
ecode_source = ecode_source.replace(ecode_hook, '.start(ProcessInfo.processInfo.arguments.contains("--screen=native-ecode") ? URL(string: "http://127.0.0.1:8787/ecode.html")! : environment.repository.ecodeEntryURL, client: session.client, session: session)')
ecode_hook = '            render()\n            do { try await Task.sleep(for: .seconds(1)) }'
if ecode_source.count(ecode_hook) != 1:
    raise RuntimeError('E-code screenshot marker hook changed')
ecode_source = ecode_source.replace(ecode_hook, '''            render()
            if image != nil, ProcessInfo.processInfo.arguments.contains("--screen=native-ecode") {
                let output = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("ecode-screenshot.txt")
                try? "PASS: actual native e-code view mounted with production reader; synthetic canvas is not a credential".write(to: output, atomically: true, encoding: .utf8)
            }
            do { try await Task.sleep(for: .seconds(1)) }''')
ecode_hook = '        while owner == runOwner, !Task.isCancelled, session.requestEpoch == epoch, session.phase == .loggedIn {'
if ecode_source.count(ecode_hook) != 1:
    raise RuntimeError('E-code lifecycle diagnostic hook changed')
ecode_source = ecode_source.replace(ecode_hook, ecode_hook + '''
            if ProcessInfo.processInfo.arguments.contains("--screen=native-ecode") {
                let output = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("ecode-diagnostics.txt")
                let flags = "foreground=" + String(foreground) + "; loading=" + String(browser.isLoading) + "; website=" + String(showWebsite) + "; connected=" + String(session.networkAvailable) + "; error=" + (browser.error ?? "nil") + "; state=" + (document?.state ?? "nil")
                try? flags.write(to: output, atomically: true, encoding: .utf8)
            }
''')
ecode_view.write_text(ecode_source, encoding='utf-8')
