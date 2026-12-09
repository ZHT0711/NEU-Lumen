import UIKit

/// The five roots share the scene's existing dependencies; this factory owns no navigation state.
@MainActor
enum CampusTabAssembly {
    static func make(_ tab: AppTab, environment: AppEnvironment, sceneState: CampusSceneState,
                     scrollActivity: TabBarScrollActivity, tabBarRequest: @escaping @MainActor (Bool, UUID) -> Void,
                     select: @escaping (AppTab) -> Void) -> UINavigationController {
        switch tab {
        case .home:
            let home = CampusHomeController(environment: environment, sceneState: sceneState, scrollActivity: scrollActivity,
                tabBarRequest: tabBarRequest, select: select)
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
}
