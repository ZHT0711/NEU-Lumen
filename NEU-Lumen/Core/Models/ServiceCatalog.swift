import Foundation

extension PortalApp {
    var serviceCategory: String {
        let trimmed = category.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "其他服务" : trimmed
    }
}

/// 分类来自门户数据，按应用数量降序排列；同数量时保持稳定顺序。
struct ServiceCategory: Identifiable, Equatable {
    let name: String
    let count: Int

    var id: String { name }
}

struct ServiceSearchQuery {
    private let terms: [String]

    init(_ text: String) {
        terms = text.split(whereSeparator: \.isWhitespace).map { $0.lowercased() }
    }

    func matches(_ service: NativeCampusService) -> Bool {
        matches(fields: [service.title, service.subtitle], aliases: Self.nativeAliases[service] ?? [])
    }

    func matches(_ app: PortalApp) -> Bool {
        matches(fields: [app.name, app.desc, app.serviceCategory])
    }

    func matches(fields: [String], aliases: Set<String> = []) -> Bool {
        terms.allSatisfy { term in
            aliases.contains(term) || fields.contains { $0.localizedCaseInsensitiveContains(term) }
        }
    }

    /// 别名只匹配完整词，避免输入一个字母就命中多个缩写。仅用于搜索，不改变门户跳转。
    private static let nativeAliases: [NativeCampusService: Set<String>] = [
        .academic: ["xycx", "jwxt", "教务", "教务系统", "教务查询", "查成绩", "成绩查询", "gpa", "绩点", "学分",
                    "课程表", "空教室", "空闲教室", "选课", "考试", "考试安排"],
        .payment: ["jfdt", "宿舍", "宿舍电费", "电量", "电费", "交电费", "查电费", "网费", "交网费",
                   "校园网", "校园卡", "饭卡", "一卡通", "ykt", "充值", "校园卡充值", "网费充值", "生活缴费"],
        .vpn: ["校外访问"],
        .affairs: ["bsdt"],
        .mail: ["xxyx", "校园邮箱", "email"],
        .news: ["xyzx", "校园新闻"],
        .agenda: ["xyrc"],
        .downloads: ["xzzx", "pdf", "下载pdf", "pdf下载"],
        .analysis: ["cjfx", "未及格", "不及格", "挂科", "加权均分", "加权平均分"],
        .map: ["xydt", "校内导航", "校园导航"],
        .library: ["tsg", "借书", "还书"],
        .telephone: ["xndhb", "校园电话簿", "通讯录"]
    ]
}

struct ServiceCatalog {
    let apps: [PortalApp]

    /// 门户提供的 e码通入口优先，缺失时直达学校实际出码站。
    var ecodeURL: URL {
        let preferred = apps.filter {
            $0.name.localizedCaseInsensitiveContains("e码通") || $0.name.contains("校园码")
        }
        for app in preferred {
            if let url = URL(string: app.entryUrl()), ["http", "https"].contains(url.scheme ?? "") {
                return url
            }
        }
        return URL(string: "https://ecode.neu.edu.cn/ecode/#/")!
    }

    /// 短的公开目录不删除已有入口；新响应优先更新同一应用的非空字段。
    static func merging(_ catalogs: [[PortalApp]]) -> [PortalApp] {
        var order: [String] = []
        var merged: [String: PortalApp] = [:]
        func pick(_ next: String, _ old: String) -> String { next.isEmpty ? old : next }
        for app in catalogs.flatMap({ $0 }) where !app.name.isEmpty {
            let key = app.appId.isEmpty ? "name:" + app.name : "id:" + app.appId
            if let old = merged[key] {
                merged[key] = PortalApp(name: app.name, appId: app.appId,
                    url: pick(app.url, old.url), mobileUrl: pick(app.mobileUrl, old.mobileUrl),
                    iconUrl: pick(app.iconUrl, old.iconUrl), desc: pick(app.desc, old.desc),
                    category: pick(app.category, old.category), visits: app.visits)
            } else {
                order.append(key)
                merged[key] = app
            }
        }
        return order.compactMap { merged[$0] }
    }

    var categories: [ServiceCategory] {
        var counts: [String: Int] = [:]
        for app in apps { counts[app.serviceCategory, default: 0] += 1 }
        return counts.map { ServiceCategory(name: $0.key, count: $0.value) }
            .sorted {
                $0.count == $1.count ? $0.name < $1.name : $0.count > $1.count
            }
    }

    func filtered(query: String, category: String?) -> [PortalApp] {
        filtered(query: ServiceSearchQuery(query), category: category)
    }

    func filtered(query: ServiceSearchQuery, category: String?) -> [PortalApp] {
        apps.filter { app in
            (category == nil || app.serviceCategory == category) && query.matches(app)
        }
    }
}
