import Observation
import SwiftUI
import UIKit

enum AppTab: CaseIterable, Hashable {
    case home, schedule, services, grades, profile

    var title: String {
        switch self {
        case .home: "首页"
        case .schedule: "课表"
        case .services: "服务"
        case .grades: "学习"
        case .profile: "我的"
        }
    }

    var symbol: String {
        switch self {
        case .home: "house.fill"
        case .schedule: "calendar"
        case .services: "square.grid.2x2.fill"
        case .grades: "book.closed.fill"
        case .profile: "person.fill"
        }
    }
}

extension UISelectionFeedbackGenerator {
    /// Use view-bound feedback when available, including on apps still targeting iOS 17.0.
    @MainActor static func campusSelection(in view: UIView) -> UISelectionFeedbackGenerator {
        if #available(iOS 17.5, *) { return UISelectionFeedbackGenerator(view: view) }
        return UISelectionFeedbackGenerator()
    }
}

@MainActor
final class CampusMainTabController: UITabBarController, UITabBarControllerDelegate {
    private enum ActivityDestination {
        case reminders, widgetSettings, todaySchedule, exams, card, hosted(HostedActivityDestination)
    }

    private enum HostedActivityDestination {
        case settings, service(NativeCampusService)
    }

    private let environment: AppEnvironment
    private let sceneState: CampusSceneState
    private let navigation = CampusTabNavigation()
    private let scrollActivity = TabBarScrollActivity()
    private var selectionFeedback: UISelectionFeedbackGenerator?
    private weak var activityController: UIViewController?
    private var lastTabTap: (index: Int, time: TimeInterval)?
    private var observing = false

    init(environment: AppEnvironment, sceneState: CampusSceneState) {
        self.environment = environment
        self.sceneState = sceneState
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        delegate = self
        view.tintColor = AppTheme.tintColor
        setViewControllers(AppTab.allCases.map { tab in
            let navigation = controller(for: tab)
            navigation.view.tintColor = AppTheme.interactiveTint
            navigation.navigationBar.tintColor = AppTheme.interactiveTint
            let image = UIImage(systemName: tab.symbol)
            navigation.viewControllers.first?.tabBarItem = UITabBarItem(title: tab.title, image: image, selectedImage: nil)
            navigation.tabBarItem = UITabBarItem(title: tab.title, image: image, selectedImage: nil)
            return navigation
        }, animated: false)
        customizableViewControllers = []
        selectionFeedback = .campusSelection(in: tabBar)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !observing else { return }
        observing = true
        observeNavigation()
    }

    func tabBarController(_ tabBarController: UITabBarController, didSelect viewController: UIViewController) {
        let index = tabBarController.selectedIndex
        guard AppTab.allCases.indices.contains(index) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let lastTabTap, lastTabTap.index == index, now - lastTabTap.time <= 0.45 {
            self.lastTabTap = nil
            let visible = (viewController as? UINavigationController)?.visibleViewController ?? viewController
            if let root = visible.viewIfLoaded {
                scrollToTop(in: root)
            }
            scrollActivity.restore()
        } else {
            lastTabTap = (index, now)
        }
        guard navigation.selection != AppTab.allCases[index] else { return }
        selectionFeedback?.selectionChanged()
        scrollActivity.restore()
        navigation.selection = AppTab.allCases[index]
    }

    private func scrollToTop(in root: UIView) {
        func find(in view: UIView) -> UIScrollView? {
            let frame = view.convert(view.bounds, to: root)
            guard !view.isHidden, view.alpha > 0.01, root.bounds.intersects(frame) else { return nil }
            if let scroll = view as? UIScrollView, scroll.isScrollEnabled,
               scroll.contentOffset.y > -scroll.adjustedContentInset.top + 0.5 {
                return scroll
            }
            for child in view.subviews.reversed() {
                if let scroll = find(in: child) { return scroll }
            }
            return nil
        }
        if let scroll = find(in: root) {
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: -scroll.adjustedContentInset.top),
                                    animated: !UIAccessibility.isReduceMotionEnabled)
        }
    }

    private func observeNavigation() {
        let (selection, hidesBar, direction, phase, pending) = withObservationTracking {
            (navigation.selection, navigation.hidesBar, scrollActivity.direction, sceneState.phase, environment.pendingActivityURL)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeNavigation() }
        }
        if let index = AppTab.allCases.firstIndex(of: selection), selectedIndex != index {
            selectedIndex = index
            scrollActivity.restore()
        }
        if #available(iOS 18.0, *) {
            if isTabBarHidden != hidesBar { setTabBarHidden(hidesBar, animated: false) }
        } else if tabBar.isHidden != hidesBar {
            tabBar.isHidden = hidesBar
        }
        if #available(iOS 26.0, *) {
            tabBarMinimizeBehavior = switch direction {
            case .up: .onScrollUp
            case .down: .onScrollDown
            case nil: .never
            }
        }
        if phase != .active { scrollActivity.restore() }
        if let pending, viewIfLoaded?.window != nil {
            environment.pendingActivityURL = nil
            route(pending)
        }
    }

    private func route(_ url: URL) {
        let parameters = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let destination: ActivityDestination?
        if url.host == "dynamic-island" || url.path == "/settings" {
            destination = .hosted(.settings)
        } else if url.host == "activity" {
            switch url.path {
            case "/card": destination = .card
            case "/reminders": destination = .reminders
            case "/widget-settings": destination = .widgetSettings
            case "/exams": destination = .exams
            case "/services":
                navigation.selection = .services
                let name = parameters.first { $0.name == "native" }?.value
                destination = name.flatMap(NativeCampusService.init(rawValue:)).map { .hosted(.service($0)) }
            case "/course":
                navigation.selection = .schedule
                destination = parameters.contains { $0.name == "today" && $0.value == "1" } ? .todaySchedule : nil
            case "/profile":
                navigation.selection = .profile
                destination = nil
            case "/learning":
                navigation.selection = .grades
                let section = parameters.first { $0.name == "section" }?.value
                environment.pendingLearningSection = section == "grades" ? "成绩" : "作业"
                destination = nil
            default: destination = nil
            }
        } else { return }

        if let index = AppTab.allCases.firstIndex(of: navigation.selection), selectedIndex != index {
            selectedIndex = index
            scrollActivity.restore()
        }
        if let presented = activityController, presented.presentingViewController != nil {
            presented.dismiss(animated: false) { [weak self] in
                if let destination { self?.showActivity(destination) }
            }
        } else if let destination {
            showActivity(destination)
        }
    }

    private func showActivity(_ destination: ActivityDestination) {
        guard viewIfLoaded?.window != nil else { return }
        let controller: UIViewController
        switch destination {
        case .reminders:
            let reminders = CampusReminderController(environment: environment)
            reminders.onClose = { [weak reminders] in reminders?.dismiss(animated: true) }
            controller = UINavigationController(rootViewController: reminders)
        case .widgetSettings:
            let widgets = WidgetSettingsController(repository: environment.repository)
            widgets.title = "小组件"
            widgets.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done,
                primaryAction: UIAction { [weak widgets] _ in widgets?.dismiss(animated: true) })
            controller = UINavigationController(rootViewController: widgets)
        case .todaySchedule:
            let agenda = NativeAgendaController(environment: environment, sceneState: sceneState, showCoursesFirst: true)
            agenda.onClose = { [weak agenda] in agenda?.dismiss(animated: true) }
            controller = UINavigationController(rootViewController: agenda)
        case .exams:
            let exams = AcademicExamsController(environment: environment, sceneState: sceneState)
            exams.onClose = { [weak exams] in exams?.dismiss(animated: true) }
            controller = UINavigationController(rootViewController: exams)
        case .card:
            let card = CampusCardController(environment: environment, sceneState: sceneState)
            card.onClose = { [weak card] in card?.dismiss(animated: true) }
            controller = UINavigationController(rootViewController: card)
        case .hosted(let page):
            controller = host(NavigationStack {
                activityContent(page)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { [weak self] in self?.activityController?.dismiss(animated: true) }
                        }
                    }
            })
        }
        var presenter: UIViewController = self
        while let next = presenter.presentedViewController, !next.isBeingDismissed { presenter = next }
        activityController = controller
        presenter.present(controller, animated: true)
    }

    @ViewBuilder private func activityContent(_ destination: HostedActivityDestination) -> some View {
        switch destination {
        case .settings: LiveActivitySettingsView()
        case .service(let service): NativeServiceHost(initial: service)
        }
    }

    private func controller(for tab: AppTab) -> UINavigationController {
        let navigation = self.navigation
        let tabBarRequest: @MainActor (Bool, UUID) -> Void = { hidden, request in
            navigation.setBarHidden(hidden, for: tab, request: request)
        }
        switch tab {
        case .home:
            let home = CampusHomeController(environment: environment, sceneState: sceneState, scrollActivity: scrollActivity,
                tabBarRequest: tabBarRequest, select: { navigation.selection = $0 })
            return CampusNavigationController(rootViewController: home)
        case .schedule:
            let schedule = CampusScheduleController(environment: environment, sceneState: sceneState, scrollActivity: scrollActivity)
            return UINavigationController(rootViewController: schedule)
        case .services:
            return ServiceDirectoryController.navigation(environment: environment, sceneState: sceneState,
                scrollActivity: scrollActivity, tabBarRequest: tabBarRequest)
        case .grades:
            return CampusLearningController.navigation(environment: environment, sceneState: sceneState,
                                                       scrollActivity: scrollActivity)
        case .profile:
            let profile = CampusProfileController(environment: environment, sceneState: sceneState,
                                                  scrollActivity: scrollActivity, tabBarRequest: tabBarRequest)
            let controller = CampusNavigationController(rootViewController: profile)
            controller.navigationBar.prefersLargeTitles = true
            return controller
        }
    }

    private func host<Content: View>(_ content: Content) -> UIViewController {
        UIHostingController(rootView: CampusHostedContent(environment: environment, sceneState: sceneState, content: content))
    }
}

/// Keeps the simulator fixture on the same tab controller as the production scene.
struct MainTabView: UIViewControllerRepresentable {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.scenePhase) private var phase
    @State private var sceneState = CampusSceneState()

    func makeUIViewController(context: Context) -> CampusMainTabController {
        sceneState.phase = phase
        return CampusMainTabController(environment: environment, sceneState: sceneState)
    }

    func updateUIViewController(_ controller: CampusMainTabController, context: Context) {
        let desiredPhase = phase
        guard sceneState.phase != desiredPhase else { return }
        Task { @MainActor in self.sceneState.phase = desiredPhase }
    }
}

@MainActor @Observable
private final class CampusTabNavigation {
    var selection: AppTab = .home
    private var barRequests: [AppTab: Set<UUID>] = [:]
    var hidesBar: Bool { barRequests[selection]?.isEmpty == false }

    func setBarHidden(_ hidden: Bool, for tab: AppTab, request: UUID) {
        if hidden { barRequests[tab, default: []].insert(request) }
        else { barRequests[tab]?.remove(request) }
    }
}

private struct CampusTabBarRequestKey: EnvironmentKey {
    static let defaultValue: (@MainActor (Bool, UUID) -> Void)? = nil
}

extension EnvironmentValues {
    var campusTabBarRequest: (@MainActor (Bool, UUID) -> Void)? {
        get { self[CampusTabBarRequestKey.self] }
        set { self[CampusTabBarRequestKey.self] = newValue }
    }
}

private struct CampusTabBarHidden: ViewModifier {
    @Environment(\.campusTabBarRequest) private var setHidden
    @State private var request = UUID()

    func body(content: Content) -> some View {
        content
            .toolbar(.hidden, for: .tabBar)
            .onAppear { setHidden?(true, request) }
            .onDisappear { setHidden?(false, request) }
    }
}

extension View {
    func hidesCampusTabBar() -> some View { modifier(CampusTabBarHidden()) }
}
