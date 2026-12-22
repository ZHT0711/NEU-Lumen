import Foundation

typealias Route = CampusActivityRoute
func expect(_ check: @autoclosure () -> Bool, _ reason: String) {
    if !check() { fatalError(reason) }
}
func route(_ suffix: String) -> Route? { Route.resolve(URL(string: "neulumen://activity/" + suffix)!) }
func check(_ suffix: String, _ expected: Route) { expect(route(suffix) == expected, suffix) }

check("unknown", .init()) // No modal still means dismiss a previous activity.
check("", .init())
check("profile", .init(tab: .profile))
check("card", .init(destination: .card))
check("reminders", .init(destination: .reminders))
check("widget-settings", .init(destination: .widgetSettings))
check("exams", .init(destination: .exams))
check("math-exams", .init(tab: .services, destination: .hosted(.mathExams)))
check("services", .init(tab: .services))
check("services?native=unknown&native=mail", .init(tab: .services))
for service in NativeCampusService.allCases {
    check("services?native=" + service.rawValue, .init(tab: .services, destination: .hosted(.service(service))))
}
check("services?native=m%61il&native=vpn", .init(tab: .services, destination: .hosted(.service(.mail))))
check("course", .init(tab: .schedule))
check("course?today=0&today=1", .init(tab: .schedule, destination: .todaySchedule))
check("course?Today=1", .init(tab: .schedule))
check("learning?section=grades&section=assignments", .init(tab: .grades, learningSection: "成绩"))
check("learning?section=assignments&section=grades", .init(tab: .grades, learningSection: "作业"))
check("learning", .init(tab: .grades, learningSection: "作业"))
let task = AssignmentTarget(platform: .chaoxing, itemID: "1.same&section=grades#示例")
let taskRoute = Route(tab: .grades, learningSection: "作业", assignment: task)
expect(Route.resolve(task.url) == taskRoute, "Do not split escaped assignment IDs into new parameters")
expect(Route.resolve(task.url) == taskRoute, "Repeated selections must still resolve")
for invalid in ["unknown.1", "cg.", "mooc.%0A", "cg.1&assignment=mooc.2", String(repeating: "cg.", count: 350)] {
    check("learning?assignment=" + invalid, .init(tab: .grades, learningSection: "作业"))
}
check("learning?section=grades&assignment=cg.1", .init(tab: .grades, learningSection: "成绩"))
check("settings", .init(destination: .hosted(.settings)))
check("Settings", .init())
let island = URL(string: "neulumen://dynamic-island/anything")!
expect(Route.acceptsSceneURL(island) && Route.resolve(island) == .init(destination: .hosted(.settings)), "island host precedence")
for rejected in ["https://activity/profile", "neulumen://unknown/settings", "neulumen:/course"] {
    expect(!Route.acceptsSceneURL(URL(string: rejected)!), "Scene guard: " + rejected)
}
let mixedHost = URL(string: "neulumen://ACTIVITY/card")!
expect(Route.acceptsSceneURL(mixedHost) == (mixedHost.host == "activity"), "preserve Foundation host casing")
expect(Route.resolve(URL(string: "neulumen://unknown/not-settings")!) == nil, "unknown host")
expect(Route.resolve(URL(string: "neulumen://unknown/settings")!) == .init(destination: .hosted(.settings)), "consumer priority differs from external ingress")
expect(AppTab.allCases == [.home, .schedule, .services, .grades, .profile], "tab order")
expect(AppTab.allCases.map(\.title) == ["首页","课表","服务","学习","我的"], "tab labels")
expect(AppTab.allCases.map(\.symbol) == ["house.fill","calendar","square.grid.2x2.fill","book.closed.fill","person.fill"], "tab icons")
let app = PortalApp(name: "", appId: "a123", url: "", mobileUrl: "", iconUrl: "", desc: "", category: "", visits: 0)
expect(app.entryUrl() == "https://personal.neu.edu.cn/portal/pages/mimipath/mimipath?appId=a123", "link without client")

print("All activity paths, native services, scene boundary, precedence, tab identities and portal address passed.")
