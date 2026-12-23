import UIKit

/// The five roots share the scene's existing dependencies; this factory owns no navigation state.
@MainActor
enum CampusTabAssembly {
    static func make(_ tab: AppTab, tabs: UITabBarController, environment: AppEnvironment, sceneState: CampusSceneState,
                     scrollActivity: TabBarScrollActivity, tabBarRequest: @escaping @MainActor (Bool, UUID) -> Void,
                     select: @escaping (AppTab) -> Void) -> UINavigationController {
        switch tab {
        case .home:
            let home = CampusHomeController(environment: environment, sceneState: sceneState, scrollActivity: scrollActivity,
                tabBarRequest: tabBarRequest, select: select,
                courseDetails: { occurrence in
                    CourseDetailController.navigation(occurrence: occurrence, environment: environment) {
                        [repo = environment.repository] id in repo.planner.remove(id: id)
                    }
                },
                showToday: { [weak tabs] in
                    // Use this scene's existing root. A normal tab tap keeps the last week.
                    let schedule = tabs?.viewControllers?.compactMap {
                        ($0 as? UINavigationController)?.viewControllers.first as? CampusScheduleController
                    }.first
                    schedule?.showToday()
                    select(.schedule)
                })
            return CampusNavigationController(rootViewController: home)
        case .schedule:
            let schedule = CampusScheduleController(environment: environment, sceneState: sceneState, scrollActivity: scrollActivity)
            return CampusNavigationController(rootViewController: schedule)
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
