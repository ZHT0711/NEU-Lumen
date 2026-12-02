import AppIntents
import UIKit

@main
final class NEULumenApp: UIResponder, UIApplicationDelegate {
    let environment = AppEnvironment()
    private let backgroundDelegate = CampusApplicationDelegate()

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let registered = backgroundDelegate.application(application, didFinishLaunchingWithOptions: options)
        let environment = self.environment
        let pageRouter = CampusPageRouter { environment.pendingActivityURL = $0 }
        AppDependencyManager.shared.add(dependency: environment)
        AppDependencyManager.shared.add(dependency: pageRouter)
        CampusAppShortcuts.updateAppShortcutParameters()
        return registered
    }

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = NEULumenSceneDelegate.self
        return configuration
    }
}

final class NEULumenSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var root: CampusRootController? { window?.rootViewController as? CampusRootController }

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene, let app = UIApplication.shared.delegate as? NEULumenApp else { return }
        let controller = CampusRootController(environment: app.environment)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = controller
        self.window = window
        window.makeKeyAndVisible()
        for context in options.urlContexts { controller.open(context.url) }
    }

    func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
        for context in contexts { root?.open(context.url) }
    }

    func sceneWillEnterForeground(_ scene: UIScene) { root?.becomeInactive() }
    func sceneDidBecomeActive(_ scene: UIScene) { root?.becomeActive() }
    func sceneWillResignActive(_ scene: UIScene) { root?.becomeInactive() }
    func sceneDidEnterBackground(_ scene: UIScene) { root?.enterBackground() }
}
