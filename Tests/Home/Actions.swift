import Foundation

// The Python test appends the production handlers to this disposable harness.
// Only navigation and the receiving grid are stand-ins. No web page is loaded.
final class HomeHarness {
    final class Session { var requestEpoch = UUID() }
    final class Environment { let session = Session() }
    final class Scene {
        enum Phase { case active, inactive }
        var phase = Phase.active
    }
    final class View { var window: Int? = 1 }
    class Navigation { weak var topViewController: HomeHarness? }
    final class Tabs { weak var selectedViewController: Navigation? }
    final class CampusNavigationController: Navigation { var tabBarController: Tabs? }
    final class CampusHomeFavoritesGrid {
        let apps: [PortalApp]
        let open: (PortalApp) -> Void
        init(apps: [PortalApp], open: @escaping (PortalApp) -> Void) {
            self.apps = apps
            self.open = open
        }
        func press() { open(apps[0]) }
    }
    enum CampusListRow { case custom(() -> CampusHomeFavoritesGrid) }

    let environment = Environment()
    let sceneState = Scene()
    var viewIfLoaded: View? = View()
    var accountEpoch: UUID?
    var navigationController: Navigation?
    var presentedViewController: Int?
    var events: [AppDestination] = []
    func open(_ destination: AppDestination) { events.append(destination) }
    func open(_ app: PortalApp) { if let destination = AppDestination.service(app) { open(destination) } }
}

@main struct HomeActions {
    static func main() {
        let home = HomeHarness(), nav = HomeHarness.CampusNavigationController(), tabs = HomeHarness.Tabs()
        home.navigationController = nav
        nav.tabBarController = tabs
        tabs.selectedViewController = nav
        nav.topViewController = home
        home.accountEpoch = home.environment.session.requestEpoch
        let portal = AppDestination.web(URL(string: "https://personal.neu.edu.cn/portal")!)
        home.titleDoubleTapped()
        precondition(home.events == [portal])
        home.presentedViewController = 1
        precondition(!home.accessibilityAction())
        home.presentedViewController = nil
        nav.topViewController = nil
        precondition(!home.accessibilityAction())
        nav.topViewController = home
        tabs.selectedViewController = nil
        precondition(!home.accessibilityAction())
        tabs.selectedViewController = nav
        home.viewIfLoaded?.window = nil
        precondition(!home.accessibilityAction())
        home.viewIfLoaded?.window = 1
        home.sceneState.phase = .inactive
        precondition(!home.accessibilityAction())
        home.sceneState.phase = .active
        precondition(home.accessibilityAction() && home.events == [portal, portal])

        func app(_ url: String) -> PortalApp {
            PortalApp(name: "测试", appId: "1", url: url, mobileUrl: "", iconUrl: "", desc: "", category: "", visits: 1)
        }
        let first = app("https://old.example/"), second = app("https://new.example/")
        let make = home.favorites([first]), previous = make()
        precondition(previous !== make())
        previous.press()
        let current = home.favorites([second])()
        current.press()
        home.environment.session.requestEpoch = UUID()
        previous.press()
        current.press()
        precondition(!home.accessibilityAction())
        home.accountEpoch = home.environment.session.requestEpoch
        precondition(home.accessibilityAction())
        precondition(home.events == [portal, portal, .web(URL(string: first.url)!), .web(URL(string: second.url)!), portal])
    }
}
