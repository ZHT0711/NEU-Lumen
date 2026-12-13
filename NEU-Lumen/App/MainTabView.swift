import Observation
import SwiftUI
import UIKit

extension UISelectionFeedbackGenerator {
    /// Use view-bound feedback when available, including on apps still targeting iOS 17.0.
    @MainActor static func campusSelection(in view: UIView) -> UISelectionFeedbackGenerator {
        if #available(iOS 17.5, *) { return UISelectionFeedbackGenerator(view: view) }
        return UISelectionFeedbackGenerator()
    }
}

@MainActor
final class CampusMainTabController: UITabBarController, UITabBarControllerDelegate {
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
        guard let route = CampusActivityRoute.resolve(url) else { return }
        if let tab = route.tab { navigation.selection = tab }
        if let section = route.learningSection {
            environment.pendingLearningPlatform = nil
            environment.pendingAssignment = route.assignment.map { ($0, environment.session.requestEpoch) }
            environment.pendingLearningSection = section
        }
        let destination = route.destination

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

    private func showActivity(_ destination: CampusActivityRoute.Destination) {
        guard viewIfLoaded?.window != nil else { return }
        let controller = CampusActivityAssembly(environment: environment, sceneState: sceneState)
            .controller(for: destination) { [weak self] in self?.activityController?.dismiss(animated: true) }
        var presenter: UIViewController = self
        while let next = presenter.presentedViewController, !next.isBeingDismissed { presenter = next }
        activityController = controller
        presenter.present(controller, animated: true)
    }

    private func controller(for tab: AppTab) -> UINavigationController {
        let navigation = self.navigation
        let tabBarRequest: @MainActor (Bool, UUID) -> Void = { hidden, request in
            navigation.setBarHidden(hidden, for: tab, request: request)
        }
        return CampusTabAssembly.make(tab, tabs: self, environment: environment, sceneState: sceneState,
            scrollActivity: scrollActivity, tabBarRequest: tabBarRequest, select: { navigation.selection = $0 })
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
