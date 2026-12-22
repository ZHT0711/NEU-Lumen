import Foundation

struct AcademicServiceItem: Identifiable, Equatable {
    let id: String
    let title: String
    let category: String
    let path: String
    let url: URL?
    var isSchoolAcademicPage: Bool { url?.host == "jwxt.neu.edu.cn" }
}

struct AcademicExam: Codable, Identifiable, Equatable {
    let id: String
    let title: String
    let dateText: String
    let timeText: String
    let place: String
    let teachers: String
    let seat: String
    let type: String
    let start: Date?
    var end: Date? = nil

    /// Convert school timestamps into clock minutes without filling in an unpublished end.
    var timetableClock: (day: String, start: Int, end: Int?)? {
        guard let start else { return nil }
        let day = AcademicQueryPolicy.schoolDay(start)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        func minutes(_ date: Date) -> Int {
            calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
        }
        let startMinute = minutes(start)
        let endMinute = end.flatMap { date -> Int? in
            guard calendar.isDate(date, inSameDayAs: start) else { return nil }
            let minute = minutes(date)
            return minute > startMinute ? minute : nil
        }
        return (day, startMinute, endMinute)
    }
}

enum AcademicServiceParser {
    /// Framework menus.do supplies the current role's complete tree. No fixed menu list.
    static func menus(_ raw: Any) throws -> [AcademicServiceItem] {
        let data = try AcademicQueryParser.payload(raw, title: "教务功能目录")
        guard let rows = data as? [[String: Any]], rows.count <= 1000 else { throw AcademicQueryError.invalid("教务功能目录") }
        var result: [AcademicServiceItem] = [], count = 0
        func visit(_ nodes: [[String: Any]], ancestors: [String], ids: [String], depth: Int) throws {
            guard depth <= 20 else { throw AcademicQueryError.invalid("教务功能层级") }
            for (index, row) in nodes.enumerated() {
                count += 1
                guard count <= 2000, let title = AcademicQueryParser.scalar(row["menuName"]), !title.isEmpty else { throw AcademicQueryError.invalid("教务功能目录") }
                let id = AcademicQueryParser.scalar(row["menuId"]) ?? String(index)
                let children = row["children"] as? [[String: Any]] ?? []
                if !children.isEmpty { try visit(children, ancestors: ancestors + [title], ids: ids + [id], depth: depth + 1); continue }
                let app = AcademicQueryParser.scalar(row["appName"]) ?? ""
                let code = AcademicQueryParser.scalar(row["menuCode"]) ?? ""
                let entry = AcademicQueryParser.scalar(row["entry"]) ?? ""
                let url: URL?
                if !entry.isEmpty { url = schoolURL(entry) }
                else if app.range(of: #"^[a-zA-Z][a-zA-Z0-9_]*$"#, options: .regularExpression) != nil,
                        !code.isEmpty, code.count < 256, !code.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
                    var parts = URLComponents(string: "https://jwxt.neu.edu.cn/jwapp/sys/" + app + "/*default/index.do")!
                    parts.queryItems = [URLQueryItem(name: "forceApp", value: app), URLQueryItem(name: "EMAP_LANG", value: "zh")]
                    parts.fragment = "/" + code
                    url = parts.url
                } else { url = nil }
                result.append(.init(id: (ids + [id, String(index)]).joined(separator: ":"), title: title,
                    category: ancestors.first ?? "其他功能", path: (ancestors + [title]).joined(separator: " › "), url: url))
            }
        }
        try visit(rows, ancestors: [], ids: [], depth: 0)
        return result
    }
    static func schoolURL(_ value: String) -> URL? {
        let base = URL(string: "https://jwxt.neu.edu.cn/jwapp/")!
        let path = value.hasPrefix("/sys/") ? "/jwapp" + value : value
        guard value.count <= 4096, !value.hasPrefix("#"),
              !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              let url = URL(string: path, relativeTo: base)?.absoluteURL,
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.user == nil, url.password == nil,
              url.host?.isEmpty == false else { return nil }
        return url
    }
    /// Verified student/exams.do fields used by the school's studentTab renderer.
    static func exams(_ raw: Any, term: String) throws -> [AcademicExam] {
        let data = try AcademicQueryParser.payload(raw, title: "考试安排")
        guard let rows = data as? [[String: Any]], rows.count <= 3000 else { throw AcademicQueryError.invalid("考试安排") }
        return try rows.map { row in
            guard let title = AcademicQueryParser.scalar(row["courseDesc"]), !title.isEmpty else { throw AcademicQueryError.invalid("考试安排") }
            let rawDate = AcademicQueryParser.scalar(row["examDate"]) ?? ""
            let time = AcademicQueryParser.scalar(row["startTime"]) ?? ""
            let finish = AcademicQueryParser.scalar(row["endTime"]) ?? ""
            let description = AcademicQueryParser.scalar(row["examTimeDescription"]) ?? ""
            let date = examDay(in: rawDate) ?? examDay(in: description) ?? examDay(in: time) ?? rawDate
            let range = [description, time, rawDate].lazy.compactMap { clockRange($0, on: date) }.first
            let start = fieldDate(time, on: date) ?? range?.0 ?? examDate(day: date, time: description)
            let explicitEnd = fieldDate(finish, on: date)
            let rangeEnd = range?.0 == start ? range?.1 : nil
            let end = [explicitEnd, rangeEnd].compactMap { $0 }.first { candidate in
                start.map { candidate > $0 } == true
            }
            let display = description.isEmpty ? [time, finish].filter { !$0.isEmpty }.joined(separator: "–") : description
            // Row positions change as new exams are published. A fallback must survive
            // reordering and rescheduling. Ambiguous matches are withheld from Calendar.
            let type = AcademicQueryParser.scalar(row["examType"]) ?? ""
            let course = AcademicQueryParser.scalar(row["courseCode"]) ?? title
            let identity = ["taskId", "examId"].compactMap { AcademicQueryParser.scalar(row[$0]) }.first { !$0.isEmpty }
                ?? "course:\(course.utf8.count):\(course):\(type)"
            return AcademicExam(id: term + ":" + identity, title: title,
                dateText: date, timeText: display.isEmpty && range != nil ? rawDate : display,
                place: AcademicQueryParser.scalar(row["examPlace"]) ?? "",
                teachers: AcademicQueryParser.scalar(row["teachers"]) ?? "", seat: AcademicQueryParser.scalar(row["examSeatNo"]) ?? "",
                type: type, start: start, end: end)
        }
    }
    private static let dayPattern = try! NSRegularExpression(
        pattern: #"(?<![0-9])([12][0-9]{3})\s*[-./年]\s*([0-9]{1,2})\s*[-./月]\s*([0-9]{1,2})(?![0-9])日?"#)
    private static let rangePattern = try! NSRegularExpression(
        pattern: #"(?<![\d:])(\d{1,2}:\d{2}(?::\d{2})?)\s*(?:-{1,2}|–|—|~|至|到)\s*(\d{1,2}:\d{2}(?::\d{2})?)(?![\d:])"#)

    private static func normalized(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: .widthInsensitive, locale: Locale(identifier: "zh_CN"))
            .replacingOccurrences(of: "：", with: ":").replacingOccurrences(of: "～", with: "~")
            .replacingOccurrences(of: "－", with: "-")
    }

    private static func examDay(in raw: String) -> String? {
        let text = normalized(raw)
        if text.utf8.allSatisfy({ (48...57).contains($0) }) {
            if text.count == 8 { return "\(text.prefix(4))-\(text.dropFirst(4).prefix(2))-\(text.suffix(2))" }
            if [10, 13].contains(text.count), let value = Double(text) {
                return AcademicQueryPolicy.schoolDay(Date(timeIntervalSince1970: value / (text.count == 13 ? 1000 : 1)))
            }
        }
        let ns = text as NSString
        guard let match = dayPattern.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              let month = Int(ns.substring(with: match.range(at: 2))),
              let day = Int(ns.substring(with: match.range(at: 3))) else { return nil }
        return ns.substring(with: match.range(at: 1)) + String(format: "-%02d-%02d", month, day)
    }

    // An explicit field can be a clock or a full local timestamp. Never attach a different
    // day's clock, an entry time in prose or a period number to the selected exam.
    private static func fieldDate(_ raw: String, on day: String) -> Date? {
        guard !raw.isEmpty else { return nil }
        var text = normalized(raw)
        if let embedded = examDay(in: text) {
            guard embedded == day else { return nil }
            if [10, 13].contains(text.count), text.allSatisfy(\.isNumber), let value = Double(text) {
                return Date(timeIntervalSince1970: value / (text.count == 13 ? 1000 : 1))
            }
            guard let match = dayPattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  match.range.location == 0 else { return nil }
            text = (text as NSString).substring(from: NSMaxRange(match.range))
                .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "T")))
        }
        if text.count == 4 && text.allSatisfy(\.isNumber) { text.insert(":", at: text.index(text.startIndex, offsetBy: 2)) }
        return examDate(day: day, time: text)
    }

    private static func clockRange(_ raw: String, on day: String) -> (Date, Date?)? {
        let source = normalized(raw)
        let bounds = NSRange(source.startIndex..., in: source)
        let days = dayPattern.matches(in: source, range: bounds)
        guard days.allSatisfy({ examDay(in: (source as NSString).substring(with: $0.range)) == day }) else { return nil }
        let text = dayPattern.stringByReplacingMatches(in: source, range: bounds, withTemplate: " ")
            .replacingOccurrences(of: " T", with: " ")
        let ns = text as NSString
        let matches = rangePattern.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard matches.count == 1, let match = matches.first,
              let start = examDate(day: day, time: ns.substring(with: match.range(at: 1))) else { return nil }
        return (start, examDate(day: day, time: ns.substring(with: match.range(at: 2))))
    }

    static func examDate(day: String, time: String) -> Date? {
        let time = time.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "：", with: ":")
        guard let date = AcademicQueryPolicy.schoolDate(String(day.prefix(10))),
              time.range(of: #"^\d{1,2}:\d{2}(:\d{2})?$"#, options: .regularExpression) != nil else { return nil }
        let components = time.split(separator: ":").compactMap { Int($0) }
        guard components.count >= 2, (0...23).contains(components[0]), (0...59).contains(components[1]),
              components.count < 3 || (0...59).contains(components[2]) else { return nil }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar.date(bySettingHour: components[0], minute: components[1], second: components.count == 3 ? components[2] : 0, of: date)
    }
}
