import Foundation

let all = ShenyangLife.places
precondition(Set(all.map(\.name)).count == all.count)
precondition(ShenyangLife.Group.allCases.allSatisfy { group in all.contains { $0.group == group } })
precondition(ShenyangLife.matches("  辽博 ").first?.name == "辽宁省博物馆")
precondition(ShenyangLife.matches("火车站").count == 3)
precondition(ShenyangLife.matches("自习").count >= 2)
precondition(ShenyangLife.matches("不存在的项目").isEmpty)
for (query, expected) in [(" 12306 ", "铁路 12306"), ("地铁", "沈阳地铁运营信息"), ("机场客运", "桃仙机场客运班线")] {
    guard let word = ShenyangLife.directoryQuery(query) else { fatalError("missing city result for " + query) }
    precondition(ShenyangLife.matchingResources(word).map(\.name) == [expected])
}
precondition(ShenyangLife.directoryQuery("  辽博 ") == "辽博")
precondition(ShenyangLife.directoryQuery("打印") == "打印")
precondition(ShenyangLife.directoryQuery("沈阳生活") == "")
precondition(ShenyangLife.directoryQuery("公交") == "")
precondition(ShenyangLife.directoryQuery("访客申请") == nil)
precondition(ShenyangLife.matchingResources("").count == ShenyangLife.resources.count)
let official = ShenyangLife.resources.map(\.url) + all.map(\.source)
precondition(official.allSatisfy { $0.scheme == "https" && $0.host != nil && $0.user == nil && $0.password == nil })
func query(_ url: URL, _ key: String) -> String? {
    URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == key }?.value
}
for place in all {
    for source in [Campus.nanhu, .hunnan, nil] {
        for modern in [true, false] {
            let url = place.directions(from: source, walking: false, unified: modern)
            precondition(url.scheme == "https" && url.host == "maps.apple.com")
            precondition(query(url, modern ? "source" : "saddr") == source?.address)
            precondition(query(url, modern ? "destination" : "daddr")?.contains(place.name) == true)
            precondition(query(url, modern ? "mode" : "dirflg") == (modern ? "transit" : "r"))
            let walk = place.directions(from: source, walking: true, unified: modern)
            precondition(query(walk, modern ? "mode" : "dirflg") == (modern ? "walking" : "w"))
            precondition(query(walk, modern ? "source" : "saddr") == source?.address)
        }
    }
}
precondition(query(ShenyangLife.nearby("打印 & 复印", campus: .hunnan), "q") == "沈阳市东北大学浑南校区附近 打印 & 复印")
precondition(query(ShenyangLife.nearby("文具店", campus: nil), "q") == "文具店")
print("Shenyang: \(all.count) places, aliases, official HTTPS links, both campus origins + current location and iOS 17/18 Maps links passed")
