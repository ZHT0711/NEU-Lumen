import Foundation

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
