import SwiftUI
import UIKit

/// Builds the requested content only; the scene controller still owns presentation, dismissal and timing.
@MainActor
struct CampusActivityAssembly {
    let environment: AppEnvironment
    let sceneState: CampusSceneState

    func controller(for destination: CampusActivityRoute.Destination,
                    closeHosted: @escaping @MainActor () -> Void) -> UIViewController {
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
                            Button("完成") { closeHosted() }
                        }
                    }
            })
        }
        return controller
    }

    @ViewBuilder private func activityContent(_ destination: CampusActivityRoute.HostedDestination) -> some View {
        switch destination {
        case .settings: LiveActivitySettingsView()
        case .mathExams: MathExamReminderView()
        case .service(let service): NativeServiceHost(initial: service)
        }
    }

    private func host<Content: View>(_ content: Content) -> UIViewController {
        UIHostingController(rootView: CampusHostedContent(environment: environment, sceneState: sceneState, content: content))
    }
}
