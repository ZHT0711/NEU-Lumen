import Foundation

/// A pure interpretation of the incoming URL. A recognized activity with no sheet still refreshes the
/// selected tab and dismisses the previous sheet; nil means the tab controller does nothing at all.
struct CampusActivityRoute: Equatable {
    enum Destination: Equatable {
        case reminders, widgetSettings, todaySchedule, exams, card, hosted(HostedDestination)
    }

    enum HostedDestination: Equatable {
        case settings, mathExams, service(NativeCampusService)
    }

    var tab: AppTab? = nil
    var learningSection: String? = nil
    var assignment: AssignmentTarget? = nil
    var destination: Destination? = nil

    /// External scene URLs pass this check. App Intents enqueue their own already-constructed URLs.
    static func acceptsSceneURL(_ url: URL) -> Bool {
        guard url.scheme == "neulumen", let host = url.host else { return false }
        return ["activity", "dynamic-island"].contains(host)
    }

    static func resolve(_ url: URL) -> Self? {
        let parameters = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if url.host == "dynamic-island" || url.path == "/settings" { return .init(destination: .hosted(.settings)) }
        guard url.host == "activity" else { return nil }
        switch url.path {
        case "/card": return .init(destination: .card)
        case "/reminders": return .init(destination: .reminders)
        case "/widget-settings": return .init(destination: .widgetSettings)
        case "/exams": return .init(destination: .exams)
        case "/math-exams": return .init(tab: .services, destination: .hosted(.mathExams))
        case "/services":
            let name = parameters.first { $0.name == "native" }?.value
            let destination: Destination? = name.flatMap(NativeCampusService.init(rawValue:)).map { .hosted(.service($0)) }
            return .init(tab: .services, destination: destination)
        case "/course":
            return .init(tab: .schedule, destination: parameters.contains { $0.name == "today" && $0.value == "1" } ? .todaySchedule : nil)
        case "/profile": return .init(tab: .profile)
        case "/learning":
            let section = parameters.first { $0.name == "section" }?.value
            if section == "grades" { return .init(tab: .grades, learningSection: "成绩") }
            let tasks = parameters.filter { $0.name == "assignment" }
            let task = tasks.count == 1 ? tasks[0].value.flatMap(AssignmentTarget.init(id:)) : nil
            return .init(tab: .grades, learningSection: "作业", assignment: task)
        default: return .init()
        }
    }
}
