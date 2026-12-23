import SwiftUI
import UIKit

/// Keeps navigation in UIKit while a destination still supplies a SwiftUI view.
final class CampusNavigationController: UINavigationController, UINavigationControllerDelegate {
    override func viewDidLoad() {
        super.viewDidLoad()
        delegate = self
        view.tintColor = AppTheme.interactiveTint
        navigationBar.tintColor = AppTheme.interactiveTint
    }

    func navigationController(_ navigationController: UINavigationController,
                              willShow viewController: UIViewController, animated: Bool) {
        setNavigationBarHidden(viewController is CampusHostedRoute, animated: animated)
    }

    func open(_ destination: AppDestination, environment: AppEnvironment, sceneState: CampusSceneState,
              tabBarRequest: (@MainActor (Bool, UUID) -> Void)?) {
        switch destination {
        case .web(let url):
            let browser = PortalBrowserController.navigation(request: .init(url: url),
                                                            environment: environment, sceneState: sceneState)
            browser.modalPresentationStyle = .fullScreen
            present(browser, animated: true)
        case .card: pushViewController(CampusCardController(environment: environment, sceneState: sceneState), animated: true)
        case .academic: pushHosted(AcademicCenterView(), environment: environment, sceneState: sceneState, tabBarRequest: tabBarRequest)
        case .emptyClassrooms(let query):
            pushHosted(AcademicServicesView(initialQuery: query),
                       environment: environment, sceneState: sceneState, tabBarRequest: tabBarRequest)
        case .ecode: pushViewController(ECodeController(environment: environment, sceneState: sceneState), animated: true)
        case .nativeService(let service):
            let host = NativeServiceHost(initial: service) { [weak self] in
                self?.popViewController(animated: true)
            }
            pushHosted(host, environment: environment, sceneState: sceneState, tabBarRequest: tabBarRequest,
                       providesOwnBackButton: true)
        }
    }

    func pushHosted<Content: View>(_ content: Content, environment: AppEnvironment, sceneState: CampusSceneState,
                                   tabBarRequest: (@MainActor (Bool, UUID) -> Void)? = nil, providesOwnBackButton: Bool = false) {
        let page = CampusHostedNavigationPage(environment: environment, sceneState: sceneState, content: content,
                                              tabBarRequest: tabBarRequest, providesOwnBackButton: providesOwnBackButton)
        pushViewController(page, animated: true)
    }
}

private protocol CampusHostedRoute {}

private final class CampusHostedNavigationPage<Content: View>:
    UIHostingController<CampusHostedContent<CampusHostedRouteContent<Content>>>, CampusHostedRoute {
    init(environment: AppEnvironment, sceneState: CampusSceneState, content: Content,
         tabBarRequest: (@MainActor (Bool, UUID) -> Void)?, providesOwnBackButton: Bool) {
        let action = CampusHostedBackAction()
        super.init(rootView: CampusHostedContent(environment: environment, sceneState: sceneState,
            content: CampusHostedRouteContent(content: content, back: providesOwnBackButton ? nil : action, tabBarRequest: tabBarRequest)))
        action.run = { [weak self] in self?.navigationController?.popViewController(animated: true) }
    }

    required dynamic init?(coder: NSCoder) { nil }
}

@MainActor
private final class CampusHostedBackAction {
    var run: (() -> Void)?
}

private struct CampusHostedRouteContent<Content: View>: View {
    let content: Content
    let back: CampusHostedBackAction?
    let tabBarRequest: (@MainActor (Bool, UUID) -> Void)?

    var body: some View {
        NavigationStack {
            if let back {
                content.toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("返回", systemImage: "chevron.backward") { back.run?() }
                            .labelStyle(.iconOnly)
                    }
                }
            } else {
                content
            }
        }
        .environment(\.campusTabBarRequest, tabBarRequest)
    }
}
