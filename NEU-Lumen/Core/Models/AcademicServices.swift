import Foundation

struct AcademicServiceItem: Identifiable, Equatable {
    let id: String
    let title: String
    let category: String
    let path: String
    let url: URL?
    var isSchoolAcademicPage: Bool { url?.host == "jwxt.neu.edu.cn" }

    /// The school verified `kxjas/kxjscxxs` empty-classroom page on 2026-11-14.
    /// Only this same-school native route is eligible for an automatic entry.
    var isVerifiedClassroomAvailabilityPage: Bool {
        guard let url,
              url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "jwxt.neu.edu.cn",
              url.user == nil, url.password == nil,
              url.port == nil || url.port == 443,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.path == "/jwapp/sys/kxjas/*default/index.do",
              components.fragment == "/kxjscxxs" else { return false }
        return true
    }
}

enum AcademicClassroomQueryIntent: Equatable {
    case free
    case occupancy
    case usage
}

/// 教务授权目录的查询规则：支持多词 AND、目录分类和有边界的教室可用性查询意图。
struct AcademicServiceSearchQuery: Equatable {
    static let emptyClassroomPrefill = "空教室查询"

    let rawText: String
    let terms: [String]
    let classroomIntent: AcademicClassroomQueryIntent?
    private let remainingFilters: [String]

    init(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = Self.normalized(trimmed)
        let terms = normalized.split(whereSeparator: \.isWhitespace).map(String.init)
        let availability = Self.classroomAvailability(in: normalized)
        self.rawText = trimmed
        self.terms = terms
        self.classroomIntent = availability?.intent
        self.remainingFilters = availability?.remainingFilters ?? terms
    }

    var isEmpty: Bool { terms.isEmpty }
    var isFreeClassroomQuery: Bool { classroomIntent == .free }
    var isClassroomAvailabilityQuery: Bool { classroomIntent != nil }

    func matches(_ item: AcademicServiceItem, category: String? = nil) -> Bool {
        if let category, item.category != category { return false }
        guard !terms.isEmpty else { return true }
        let title = Self.normalized(item.title)
        let path = Self.normalized(item.path)
        let fields = [title, path, Self.normalized(item.category)]
        if let intent = classroomIntent {
            guard !Self.containsOperationWord(title) else { return false }
            let titleMatches = Self.containsAvailabilityPattern(title, intent: intent)
            if !titleMatches, Self.containsOperationWord(path) { return false }
            guard titleMatches || Self.containsAvailabilityPattern(path, intent: intent) else { return false }
            return remainingFilters.allSatisfy { term in fields.contains { $0.contains(term) } }
        }
        return terms.allSatisfy { term in fields.contains { $0.contains(term) } }
    }

    func filter(_ items: [AcademicServiceItem], category: String? = nil) -> [AcademicServiceItem] {
        items.filter { matches($0, category: category) }
    }

    private struct ClassroomAvailability {
        let intent: AcademicClassroomQueryIntent
        let remainingFilters: [String]
    }

    private static let operationWords = ["借", "审批", "审核", "驳回", "预约", "预订", "预定", "申请", "租借", "租用"]
    private static let lookupPrefixes = ["查询", "查找", "搜索", "查看", "寻找", "查", "找"]
    private static let lookupSuffixes = ["情况", "状态", "信息", "查询", "查找", "搜索", "查看", "寻找", "查", "找"]
    private static let availabilityPhrases: [(phrase: String, intent: AcademicClassroomQueryIntent)] = [
        ("空教室使用情况", .usage), ("空教室占用情况", .occupancy),
        ("教室使用情况", .usage), ("教室占用情况", .occupancy),
        ("空闲教室", .free), ("教室空闲", .free), ("空余教室", .free), ("教室空余", .free),
        ("教室占用", .occupancy), ("占用教室", .occupancy), ("教室使用", .usage), ("教室状态", .usage),
        ("空教室使用", .usage), ("空教室占用", .occupancy), ("空教室状态", .usage),
        ("使用情况", .usage), ("占用情况", .occupancy),
        ("空教室", .free), ("找教室", .free), ("空闲", .free), ("空余", .free), ("占用", .occupancy)
    ]
    private static let exactOnlyPhrases: Set<String> = ["空闲", "空余", "占用"]
    private static let freePatterns = ["空闲教室", "教室空闲", "空余教室", "教室空余", "空教室", "找教室", "空闲", "空余"]
    private static let occupancyPatterns = ["教室占用情况", "教室占用", "占用教室", "占用情况", "占用"]
    private static let usagePatterns = ["教室使用情况", "教室使用", "使用情况", "教室状态"]

    private static func normalized(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{3000}", with: " ")
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "zh_CN"))
            .lowercased()
    }

    private static func containsOperationWord(_ text: String) -> Bool {
        operationWords.contains { text.contains($0) }
    }

    private static func classroomAvailability(in text: String) -> ClassroomAvailability? {
        let characters = Array(text)
        let compact = characters.enumerated().filter { !$0.element.isWhitespace }
        let values = compact.map(\.element)
        let compactText = String(values)
        guard !containsOperationWord(compactText), !compactText.contains("航空教室"),
              let match = availabilityMatch(in: values) else { return nil }
        var start = match.range.lowerBound
        var end = match.range.upperBound
        var changed = true
        while changed {
            changed = false
            for word in lookupPrefixes {
                let pattern = Array(word)
                guard start >= pattern.count,
                      values[(start - pattern.count)..<start].elementsEqual(pattern) else { continue }
                start -= pattern.count
                changed = true
                break
            }
        }
        changed = true
        while changed {
            changed = false
            for word in lookupSuffixes {
                let pattern = Array(word)
                guard end + pattern.count <= values.count,
                      values[end..<(end + pattern.count)].elementsEqual(pattern) else { continue }
                end += pattern.count
                changed = true
                break
            }
        }
        let range = start..<end
        let removed = Set(compact[range].map(\.offset))
        let remaining = characters.enumerated().compactMap { removed.contains($0.offset) ? nil : $0.element }
        let remainingFilters = trimmedLookupFilters(
            String(remaining).split(whereSeparator: \.isWhitespace).map(String.init)
        )
        guard !(exactOnlyPhrases.contains(match.phrase) && !remainingFilters.isEmpty) else { return nil }
        return ClassroomAvailability(intent: match.intent, remainingFilters: remainingFilters)
    }

    private static func trimmedLookupFilters(_ filters: [String]) -> [String] {
        var values = filters
        while let first = values.first, lookupPrefixes.contains(first) { values.removeFirst() }
        while let last = values.last, lookupSuffixes.contains(last) { values.removeLast() }
        return values
    }

    private static func availabilityMatch(in values: [Character]) -> (range: Range<Int>, intent: AcademicClassroomQueryIntent, phrase: String)? {
        for entry in availabilityPhrases {
            let pattern = Array(entry.phrase)
            guard pattern.count <= values.count else { continue }
            for start in 0...(values.count - pattern.count) where values[start..<(start + pattern.count)].elementsEqual(pattern) {
                if entry.phrase == "空教室", start > 0, values[start - 1] == "航" { continue }
                return (start..<(start + pattern.count), entry.intent, entry.phrase)
            }
        }
        return nil
    }

    private static func containsAvailabilityPattern(_ text: String, intent: AcademicClassroomQueryIntent) -> Bool {
        let compact = String(text.filter { !$0.isWhitespace })
        guard compact.contains("教室"), !compact.contains("航空教室") else { return false }
        let patterns: [String]
        switch intent {
        case .free:
            patterns = freePatterns
        case .occupancy:
            patterns = freePatterns + occupancyPatterns
        case .usage:
            patterns = freePatterns + occupancyPatterns + usagePatterns
        }
        return patterns.contains { compact.contains($0) }
    }
}

enum AcademicClassroomMenuState: Equatable {
    case idle
    case loading
    case loaded
    case failed
}

enum AcademicClassroomEntryBlock: Equatable {
    case accountChanged
    case notDedicatedEntry
    case alreadyOpened
    case userFiltering
    case menuLoading
    case loadFailed
    case noMatch
    case multipleOptions
    case unavailable
    case unverifiedTarget
}

enum AcademicClassroomEntryDecision: Equatable {
    case open(URL)
    case stay(AcademicClassroomEntryBlock)
}

/// Decides whether the dedicated empty-classroom entry may open one verified native query automatically.
enum AcademicClassroomEntryPolicy {
    static func automaticDecision(
        dedicatedEntry: Bool,
        query: AcademicServiceSearchQuery,
        category: String?,
        didUserFilter: Bool,
        alreadyOpened: Bool,
        loadState: AcademicClassroomMenuState,
        loadError: String?,
        accountIsCurrent: Bool,
        items: [AcademicServiceItem]
    ) -> AcademicClassroomEntryDecision {
        guard accountIsCurrent else { return .stay(.accountChanged) }
        guard dedicatedEntry else { return .stay(.notDedicatedEntry) }
        guard !alreadyOpened else { return .stay(.alreadyOpened) }
        guard !didUserFilter, category == nil,
              query.rawText == AcademicServiceSearchQuery.emptyClassroomPrefill,
              query.isFreeClassroomQuery else { return .stay(.userFiltering) }
        switch loadState {
        case .idle, .loading:
            return .stay(.menuLoading)
        case .failed:
            return .stay(.loadFailed)
        case .loaded:
            if loadError != nil { return .stay(.loadFailed) }
        }
        let matches = query.filter(items)
        guard !matches.isEmpty else { return .stay(.noMatch) }
        guard matches.count == 1, let item = matches.first else { return .stay(.multipleOptions) }
        guard let url = item.url else { return .stay(.unavailable) }
        guard item.isVerifiedClassroomAvailabilityPage else { return .stay(.unverifiedTarget) }
        return .open(url)
    }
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
    // Older snapshots have no term field and cannot authorize calendar removals.
    var termCode: String? = nil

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
        guard !term.isEmpty, let rows = data as? [[String: Any]], rows.count <= 3000 else { throw AcademicQueryError.invalid("考试安排") }
        return try rows.map { row in
            if let reported = AcademicQueryParser.scalar(row["termCode"]), reported != term {
                throw AcademicQueryError.invalid("考试学期")
            }
            guard let title = AcademicQueryParser.scalar(row["courseDesc"]), !title.isEmpty else { throw AcademicQueryError.invalid("考试安排") }
            let rawDate = AcademicQueryParser.scalar(row["examDate"]) ?? ""
            let time = AcademicQueryParser.scalar(row["startTime"]) ?? ""
            let finish = AcademicQueryParser.scalar(row["endTime"]) ?? ""
            let description = AcademicQueryParser.scalar(row["examTimeDescription"]) ?? ""
            let date = examDay(in: rawDate) ?? examDay(in: description) ?? examDay(in: time) ?? examDay(in: finish) ?? rawDate
            let range = [description, time, rawDate].lazy.compactMap { clockRange($0, on: date) }.first
            let explicitEnd = fieldDate(finish, on: date)
            var start = fieldDate(time, on: date) ?? range?.0 ?? fieldDate(description, on: date, requireClock: true)
            // Some date columns include the start timestamp. A midnight date alone isn't a clock.
            if start == nil, time.isEmpty, let explicitEnd,
               let embedded = fieldDate(rawDate, on: date, requireClock: true),
               embedded != AcademicQueryPolicy.schoolDate(date), embedded < explicitEnd { start = embedded }
            let rangeEnd = range?.0 == start ? range?.1 : nil
            let end = [explicitEnd, rangeEnd].compactMap { $0 }.first { candidate in
                start.map { candidate > $0 } == true
            }
            let display: String
            if !description.isEmpty { display = description }
            else if let start, let end {
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
                display = [start, end].map {
                    String(format: "%02d:%02d", calendar.component(.hour, from: $0), calendar.component(.minute, from: $0))
                }.joined(separator: "–")
            } else { display = [time, finish].filter { !$0.isEmpty }.joined(separator: "–") }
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
                type: type, start: start, end: end, termCode: term)
        }
    }
    private static let dayPattern = try! NSRegularExpression(
        pattern: #"(?<![0-9])([12][0-9]{3})\s*[-./年]\s*([0-9]{1,2})\s*[-./月]\s*([0-9]{1,2})(?![0-9])日?"#)
    private static let rangePattern = try! NSRegularExpression(
        pattern: #"(?<!\d)(?<!\d:)(\d{1,2}:\d{2}(?::\d{2})?)\s*(?:-{1,2}|–|—{1,2}|~|至|到)\s*(?:(上午|下午|晚上|晚间)\s*)?(\d{1,2}:\d{2}(?::\d{2})?)(?![\d:])"#)

    private static func normalized(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: .widthInsensitive, locale: Locale(identifier: "zh_CN"))
            .replacingOccurrences(of: "：", with: ":").replacingOccurrences(of: "～", with: "~")
            .replacingOccurrences(of: "－", with: "-")
            .replacingOccurrences(of: #"(?<!\d)([12]\d{3})(\d{2})(\d{2})(?!\d)"#, with: "$1-$2-$3", options: .regularExpression)
            .replacingOccurrences(of: #"(:\d{2}:\d{2})\.0+(?!\d)"#, with: "$1", options: .regularExpression)
    }

    private static func timestamp(_ text: String) -> Date? {
        if [10, 13].contains(text.utf8.count), text.utf8.allSatisfy({ (48...57).contains($0) }), let value = Double(text) {
            return Date(timeIntervalSince1970: value / (text.utf8.count == 13 ? 1000 : 1))
        }
        guard text.contains("T"),
              text.range(of: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,3})?(?:Z|[+-]\d{2}:\d{2})$"#,
                         options: .regularExpression) != nil else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.isLenient = false
        formatter.dateFormat = text.contains(".") ? "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX" : "yyyy-MM-dd'T'HH:mm:ssXXXXX"
        return formatter.date(from: text)
    }

    private static func examDay(in raw: String) -> String? {
        let text = normalized(raw)
        // An absolute timestamp can be on a different civil day in Shanghai.
        if let instant = timestamp(text) { return AcademicQueryPolicy.schoolDay(instant) }
        let ns = text as NSString
        guard let match = dayPattern.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              let month = Int(ns.substring(with: match.range(at: 2))),
              let day = Int(ns.substring(with: match.range(at: 3))) else { return nil }
        return ns.substring(with: match.range(at: 1)) + String(format: "-%02d-%02d", month, day)
    }

    // An explicit field can be a clock or a full local timestamp. Never attach a different
    // day's clock, an entry time in prose or a period number to the selected exam.
    private static func fieldDate(_ raw: String, on day: String, requireClock: Bool = false) -> Date? {
        guard !raw.isEmpty else { return nil }
        var text = normalized(raw)
        if requireClock && !text.contains(":") { return nil }
        if let instant = timestamp(text) { return AcademicQueryPolicy.schoolDay(instant) == day ? instant : nil }
        if let embedded = examDay(in: text) {
            guard embedded == day else { return nil }
            guard let match = dayPattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  match.range.location == 0 else { return nil }
            text = (text as NSString).substring(from: NSMaxRange(match.range))
                .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "T")))
        }
        // JSON numbers lose the leading zero of a morning HHmm value.
        if (3...4).contains(text.count) && text.allSatisfy(\.isNumber) {
            text.insert(":", at: text.index(text.endIndex, offsetBy: -2))
        }
        if let period = ["上午", "下午", "晚上", "晚间"].first(where: { text.hasPrefix($0) }) {
            let clock = text.dropFirst(period.count).trimmingCharacters(in: .whitespaces)
            return examDate(day: day, time: clock, afternoon: period != "上午")
        }
        return examDate(day: day, time: text)
    }

    private static func clockRange(_ raw: String, on day: String) -> (Date, Date?)? {
        let source = normalized(raw)
        // The minus sign in a UTC offset does not separate two exam clocks.
        guard !source.contains("T") || timestamp(source) == nil else { return nil }
        let bounds = NSRange(source.startIndex..., in: source)
        let days = dayPattern.matches(in: source, range: bounds)
        guard days.allSatisfy({ examDay(in: (source as NSString).substring(with: $0.range)) == day }) else { return nil }
        let text = dayPattern.stringByReplacingMatches(in: source, range: bounds, withTemplate: " ")
            .replacingOccurrences(of: " T", with: " ")
        let ns = text as NSString
        let entryLabel = #"(?:入场|签到|检录|报到|候考)"#
        let before = entryLabel + #"(?:时间|时段)?\)?\s*为?[\s:(]*(?:上午|下午|晚上|晚间)?\s*$"#
        // “入场时间13:30” and “入场时间待定” introduce separate instructions.
        let after = #"^\s*\(?\s*(?:为|之间|期间|内)?\s*"# + entryLabel
            + #"(?:(?!时间|时段)|(?:时间|时段)\s*(?:$|[),，。;；]|考试|开考))"#
        let matches = rangePattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).filter { match in
            let prefix = ns.substring(to: match.range.location)
            let suffix = ns.substring(from: NSMaxRange(match.range))
            if suffix.range(of: after, options: .regularExpression) != nil { return false }
            if prefix.range(of: before, options: .regularExpression) == nil { return true }
            // Both ranges can be labelled after their clocks without a comma.
            return prefix.range(of: #"\d:\d{2}\s*"# + entryLabel + #"\s*$"#, options: .regularExpression) != nil
                && suffix.range(of: #"^\s*考试\s*$"#, options: .regularExpression) != nil
        }
        guard matches.count == 1, let match = matches.first else { return nil }
        let prefix = ns.substring(to: match.range.location)
        let afternoon = prefix.range(of: #"(?:下午|晚上|晚间)场?\s*[:(]?\s*$"#, options: .regularExpression) != nil
        let endPeriod = match.range(at: 2)
        let afternoonEnd = endPeriod.location == NSNotFound ? afternoon : ns.substring(with: endPeriod) != "上午"
        func clock(_ index: Int, afternoon: Bool) -> Date? {
            examDate(day: day, time: ns.substring(with: match.range(at: index)), afternoon: afternoon)
        }
        guard let start = clock(1, afternoon: afternoon) else { return nil }
        return (start, clock(3, afternoon: afternoonEnd))
    }

    static func examDate(day: String, time: String, afternoon: Bool = false) -> Date? {
        let time = time.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "：", with: ":")
        guard let date = AcademicQueryPolicy.schoolDate(String(day.prefix(10))),
              time.range(of: #"^[0-9]{1,2}:[0-9]{2}(:[0-9]{2})?$"#, options: .regularExpression) != nil else { return nil }
        let components = time.split(separator: ":").compactMap { Int($0) }
        guard components.count >= 2, (0...23).contains(components[0]), (0...59).contains(components[1]),
              components.count < 3 || (0...59).contains(components[2]) else { return nil }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let hour = afternoon && (1...11).contains(components[0]) ? components[0] + 12 : components[0]
        return calendar.date(bySettingHour: hour, minute: components[1], second: components.count == 3 ? components[2] : 0, of: date)
    }
}
