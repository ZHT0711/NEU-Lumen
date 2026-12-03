import Observation
import SwiftUI
import UIKit

@MainActor @Observable
final class CampusSceneState {
    var phase: ScenePhase = .inactive
}

@MainActor
final class CampusRootController: UIViewController {
    private enum Screen { case launch, login, dashboard }

    private struct WidgetAccess: Equatable {
        let phase: SessionStore.Phase
        let epoch: UUID
        let enabled: Bool
        let foreground: Bool
    }

    private struct State {
        let phase: SessionStore.Phase
        let online: Bool
        let reconnecting: Bool
        let networkRevision: Int
        let activityRunning: Bool
        let activityRefreshEnabled: Bool
        let downloadAccount: String?
        let sessionEpoch: UUID
        let widgets: WidgetAccess
        let holidayRevision: Int
    }

    private let environment: AppEnvironment
    private let sceneState = CampusSceneState()
    private let networkMonitor = CampusNetworkMonitor()
    private let content = UIView()
    private let banner = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
    private let bannerText = UILabel()
    private let bannerIcon = UIImageView(image: UIImage(systemName: "wifi.slash"))
    private let bannerSpinner = UIActivityIndicatorView(style: .medium)
    private var current: UIViewController?
    private var screen: Screen?
    private var previousState: State?
    private var networkTask: Task<Void, Never>?
    private var widgetTask: Task<Void, Never>?

    init(environment: AppEnvironment) {
        self.environment = environment
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        networkTask?.cancel()
        widgetTask?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        view.tintColor = AppTheme.tintColor
        setUpLayout()
        install(host(CampusSystemCoordinators()), in: view, behindContent: true)
        observeSession()
        networkMonitor.start { [weak self] connected, isInitial in
            self?.environment.session.networkDidChange(isConnected: connected, isInitial: isInitial)
        }
        Task { [weak self, session = environment.session] in
            await session.restoreSession(showCachedHome: true)
            if self?.sceneState.phase == .active { session.applicationDidBecomeActive() }
        }
    }

    func open(_ url: URL) {
        guard url.scheme == "neulumen", let host = url.host,
              ["activity", "dynamic-island"].contains(host) else { return }
        environment.pendingActivityURL = url
    }

    func becomeActive() { move(to: .active) }
    func becomeInactive() { move(to: .inactive) }
    func enterBackground() { move(to: .background) }

    private func move(to phase: ScenePhase) {
        guard sceneState.phase != phase else { return }
        sceneState.phase = phase
        if phase == .inactive || phase == .background { environment.session.persistWebSession() }
        if phase == .background { CampusBackgroundRefresh.shared.schedule() }
        if phase == .active { environment.session.applicationDidBecomeActive() }
    }

    private func observeSession() {
        let state = withObservationTracking {
            let session = environment.session
            let repository = environment.repository
            return State(phase: session.phase, online: session.networkAvailable,
                  reconnecting: session.recoveringNetwork, networkRevision: session.networkRevision,
                  activityRunning: environment.liveActivityManager.isRunning,
                  activityRefreshEnabled: environment.dynamicIslandStore.backgroundRefresh,
                  downloadAccount: environment.liveActivityAccount, sessionEpoch: session.requestEpoch,
                  widgets: WidgetAccess(phase: session.phase, epoch: session.requestEpoch,
                                        enabled: repository.widgetSharingEnabled, foreground: sceneState.phase == .active),
                  holidayRevision: repository.holidays.revision)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeSession() }
        }
        render(state)
        if state.networkRevision > 0, previousState?.networkRevision != state.networkRevision {
            networkTask?.cancel()
            networkTask = Task { [repository = environment.repository] in await repository.recoverAfterNetworkChange() }
        }
        if let previousState, previousState.activityRunning != state.activityRunning ||
                previousState.activityRefreshEnabled != state.activityRefreshEnabled {
            CampusBackgroundRefresh.shared.schedule()
        }
        if previousState?.sessionEpoch != state.sessionEpoch || previousState?.downloadAccount != state.downloadAccount {
            BrowserDownloadStore.shared.activate(account: state.downloadAccount, epoch: state.sessionEpoch)
        }
        if previousState?.widgets != state.widgets {
            widgetTask?.cancel()
            widgetTask = Task { [repository = environment.repository] in
                await repository.refreshWidgetSnapshot(foreground: state.widgets.foreground)
            }
        }
        if let previousState, previousState.holidayRevision != state.holidayRevision {
            environment.repository.enqueueWidgetSnapshotPublication()
        }
        previousState = state
    }

    private func render(_ state: State) {
        banner.isHidden = state.phase != .loggedIn || (state.online && !state.reconnecting)
        bannerText.text = state.online ? "正在恢复连接…" : "网络已断开，连接恢复后自动重试"
        bannerIcon.isHidden = state.online
        if !banner.isHidden && state.online { bannerSpinner.startAnimating() }
        else { bannerSpinner.stopAnimating() }

        let next: Screen
        switch state.phase {
        case .booting: next = .launch
        case .loggedOut, .loggingIn: next = .login
        case .loggedIn: next = .dashboard
        }
        guard next != screen else { return }
        let controller: UIViewController
        switch next {
        case .launch: controller = CampusLaunchController()
        case .login: controller = CampusLoginController(environment: environment)
        case .dashboard: controller = CampusMainTabController(environment: environment, sceneState: sceneState)
        }
        let outgoing = current
        outgoing?.dismiss(animated: false)
        outgoing?.willMove(toParent: nil)
        install(controller, in: content)
        outgoing?.view.removeFromSuperview()
        outgoing?.removeFromParent()
        current = controller
        screen = next
    }

    private func setUpLayout() {
        let message = UIStackView(arrangedSubviews: [bannerIcon, bannerSpinner, bannerText])
        message.spacing = 8
        message.alignment = .center
        bannerText.font = .preferredFont(forTextStyle: .caption1)
        bannerText.adjustsFontForContentSizeCategory = true
        bannerText.numberOfLines = 0
        bannerText.textAlignment = .center
        bannerIcon.contentMode = .scaleAspectFit
        banner.addPinnedMessage(message)

        let stack = UIStackView(arrangedSubviews: [banner, content])
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    private func host<Content: View>(_ content: Content) -> UIViewController {
        UIHostingController(rootView: CampusHostedContent(environment: environment, sceneState: sceneState, content: content))
    }

    private func install(_ controller: UIViewController, in container: UIView, behindContent: Bool = false) {
        addChild(controller)
        let child = controller.view!
        child.translatesAutoresizingMaskIntoConstraints = false
        if behindContent {
            child.backgroundColor = .clear
            child.isUserInteractionEnabled = false
            child.accessibilityElementsHidden = true
            container.insertSubview(child, at: 0)
        } else { container.addSubview(child) }
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            child.topAnchor.constraint(equalTo: container.topAnchor),
            child.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        controller.didMove(toParent: self)
    }
}

struct CampusHostedContent<Content: View>: View {
    let environment: AppEnvironment
    let sceneState: CampusSceneState
    let content: Content

    var body: some View {
        content.environment(environment).environment(\.scenePhase, sceneState.phase).tint(AppTheme.accent)
    }
}

private struct CampusSystemCoordinators: View {
    var body: some View {
        Color.clear
            .background { LiveActivityCoordinator() }
            .background { CampusReminderCoordinator() }
            .background { CampusIntelligenceCoordinator() }
            .background { if #available(iOS 26.0, *) { AcademicExamAlarmCoordinator() } }
    }
}

private final class CampusLaunchController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        let icon = UIImageView(image: UIImage(named: "NEUEmblemDark")?.withRenderingMode(.alwaysTemplate))
        icon.tintColor = AppTheme.interactiveTint
        icon.contentMode = .scaleAspectFit
        icon.widthAnchor.constraint(equalToConstant: 72).isActive = true
        icon.heightAnchor.constraint(equalTo: icon.widthAnchor).isActive = true
        let title = UILabel()
        title.text = "NEU-Lumen"
        title.font = AppTheme.font(.title2, weight: .semibold, design: .rounded)
        title.adjustsFontForContentSizeCategory = true
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.color = AppTheme.interactiveTint
        spinner.accessibilityLabel = "正在打开应用"
        spinner.startAnimating()
        let stack = UIStackView(arrangedSubviews: [icon, title, spinner])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor)
        ])
    }
}

private extension UIVisualEffectView {
    func addPinnedMessage(_ message: UIView) {
        message.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(message)
        NSLayoutConstraint.activate([
            message.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            message.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: 16),
            message.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -16),
            message.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 8),
            message.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8)
        ])
    }
}
