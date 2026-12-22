import Foundation

/// Published addresses are bundled for offline lookup. Times and tickets stay on the operators' sites.
enum ShenyangLife {
    enum Group: String, CaseIterable, Identifiable {
        case travel = "车站与机场", reading = "阅读与自习", exhibits = "看展与历史", outdoors = "公园与散步"
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .travel: "tram.fill"
            case .reading: "books.vertical.fill"
            case .exhibits: "building.columns.fill"
            case .outdoors: "leaf.fill"
            }
        }
    }

    struct Resource: Identifiable {
        let name: String
        let icon: String
        let url: URL
        var id: String { name }
    }

    struct Place: Identifiable {
        let name: String
        let group: Group
        let address: String
        let keywords: String
        let source: URL
        var id: String { name }
        var query: String { "沈阳市 " + name }
        var location: URL { ShenyangLife.map(path: "/", items: [.init(name: "q", value: query)]) }

        func directions(from campus: Campus?, walking: Bool, unified: Bool) -> URL {
            var items = [URLQueryItem(name: unified ? "destination" : "daddr", value: query),
                         URLQueryItem(name: unified ? "mode" : "dirflg", value: unified ?
                            (walking ? "walking" : "transit") : (walking ? "w" : "r"))]
            if let campus { items.append(.init(name: unified ? "source" : "saddr", value: campus.address)) }
            return ShenyangLife.map(path: unified ? "/directions" : "/", items: items)
        }
    }

    private static let metro = URL(string: "https://www.symtc.com/")!
    private static let railway = URL(string: "https://www.12306.cn/index/")!
    private static let airport = URL(string: "https://jtj.shenyang.gov.cn/xyfw/ky/sytxkyzjj/")!
    private static let scenic = URL(string: "https://wlgd.shenyang.gov.cn/bsfw/bmfw/202604/t20260403_5011097.html")!
    private static let libraries = URL(string: "https://wlgd.shenyang.gov.cn/zwgk/fdzdgknr/ggwhfw/202501/t20250107_4792022.html")!
    private static let provincialLibrary = URL(string: "https://www.ln.gov.cn/web/sqgk/whly/cg/qstsg/2025101315310072944/index.shtml")!
    private static let palace = URL(string: "https://www.sypm.org.cn/")!

    static let resources = [
        Resource(name: "沈阳地铁运营信息", icon: "tram", url: metro),
        Resource(name: "铁路 12306", icon: "train.side.front.car", url: railway),
        Resource(name: "桃仙机场客运班线", icon: "airplane", url: airport)
    ]
    static let conveniences = ["打印复印", "便利店", "超市", "餐馆", "咖啡馆", "快递站"]
    static let places = [
        Place(name: "沈阳站", group: .travel, address: "铁路客运", keywords: "火车站 高铁站", source: railway),
        Place(name: "沈阳北站", group: .travel, address: "铁路客运", keywords: "火车站 高铁站", source: railway),
        Place(name: "沈阳南站", group: .travel, address: "铁路客运", keywords: "火车站 高铁站", source: railway),
        Place(name: "沈阳桃仙国际机场", group: .travel, address: "航空出行", keywords: "大巴 飞机 机场巴士", source: airport),
        Place(name: "沈阳市图书馆", group: .reading, address: "沈河区青年大街 205 号", keywords: "市图 自习 借书", source: libraries),
        Place(name: "辽宁省图书馆", group: .reading, address: "浑南区智慧二街 168 号", keywords: "省图 自习 借书", source: provincialLibrary),
        Place(name: "辽宁省博物馆", group: .exhibits, address: "浑南区智慧三街 157 号", keywords: "辽博 省博", source: scenic),
        Place(name: "沈阳故宫博物院", group: .exhibits, address: "沈河区沈阳路 171 号", keywords: "中街 盛京", source: palace),
        Place(name: "沈阳工业博物馆", group: .exhibits, address: "铁西区卫工北街 14 号", keywords: "工博 铁西", source: scenic),
        Place(name: "九一八历史博物馆", group: .exhibits, address: "大东区望花南街 46 号", keywords: "九·一八 918", source: scenic),
        Place(name: "北陵公园", group: .outdoors, address: "皇姑区泰山路 12 号", keywords: "清昭陵", source: scenic),
        Place(name: "东陵公园", group: .outdoors, address: "浑南区东陵路 210 号", keywords: "清福陵", source: scenic),
        Place(name: "丁香湖公园", group: .outdoors, address: "于洪区北陵街道广业路 19 号", keywords: "湖边", source: scenic)
    ]

    static func matches(_ search: String) -> [Place] {
        let word = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if word.isEmpty { return places }
        return places.filter { place in
            [place.name, place.group.rawValue, place.address, place.keywords].contains { $0.localizedCaseInsensitiveContains(word) }
        }
    }

    static func matchingResources(_ word: String) -> [Resource] {
        resources.filter { word.isEmpty || $0.name.localizedCaseInsensitiveContains(word) }
    }

    /// Specific matches survive the transition from the service directory. General
    /// queries open the full list so that the route options remain discoverable.
    static func directoryQuery(_ search: String) -> String? {
        let word = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if word.isEmpty { return "" }
        if !matchingResources(word).isEmpty || !matches(word).isEmpty ||
            conveniences.contains(where: { $0.localizedCaseInsensitiveContains(word) }) { return word }
        return "沈阳生活 城市出行 公交".localizedCaseInsensitiveContains(word) ? "" : nil
    }

    static func nearby(_ keyword: String, campus: Campus?) -> URL {
        let prefix = campus.map { "沈阳市东北大学" + $0.title + "附近 " } ?? ""
        return map(path: "/", items: [URLQueryItem(name: "q", value: prefix + keyword)])
    }

    private static func map(path: String, items: [URLQueryItem]) -> URL {
        var url = URLComponents()
        url.scheme = "https"
        url.host = "maps.apple.com"
        url.path = path
        url.queryItems = items
        return url.url!
    }
}
