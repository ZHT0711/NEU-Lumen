import Foundation

enum LearningPlatform: String, CaseIterable, Identifiable, Codable {
    case cg, mooc, chaoxing
    var id: String { rawValue }
    var title: String {
        switch self {
        case .cg: "NEUCSECG"
        case .mooc: "慕课"
        case .chaoxing: "学习通"
        }
    }
}

/// Only selects a native row. Links and notification records never supply a browser URL.
struct AssignmentTarget: Hashable {
    let platform: LearningPlatform
    let itemID: String
    var id: String { platform.rawValue + "." + itemID }

    init(platform: LearningPlatform, itemID: String) {
        self.platform = platform
        self.itemID = itemID
    }

    init?(id: String) {
        guard id.utf8.count <= 1024, let separator = id.firstIndex(of: "."),
              let source = LearningPlatform(rawValue: String(id[..<separator])) else { return nil }
        let value = String(id[id.index(after: separator)...])
        guard !value.isEmpty, value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        self.init(platform: source, itemID: value)
    }

    var url: URL {
        var link = URLComponents()
        link.scheme = "neulumen"
        link.host = "activity"
        link.path = "/learning"
        link.queryItems = [URLQueryItem(name: "assignment", value: id)]
        return link.url!
    }
}
