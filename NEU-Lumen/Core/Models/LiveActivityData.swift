import Foundation

/// Foundation-only policy shared by the repository and native regression tests.
/// No networking, account identifiers or ActivityKit payloads are stored here.
enum LiveActivityDataPolicy {
    static let accents = ["cyan", "blue", "green", "orange", "pink", "purple"]
    static let symbols = LiveActivityContentState.allowedSymbols
    static let destinations = ["course", "card", "settings", "learning", "profile"]

    static func accent(_ value: String) -> String { accents.contains(value) ? value : "cyan" }
    static func symbol(_ value: String) -> String { symbols.contains(value) ? value : "sparkles" }
    static func progress(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return min(1, max(0, value))
    }
    static func accountMatches(current: String?, loaded: String?, authenticated: Bool) -> Bool {
        authenticated && current?.isEmpty == false && current == loaded
    }

    /// Unlike teaching-week arithmetic, this works before the semester anchor too.
    static func portalWeekStart(for day: Date, calendar: Calendar = .current) -> Date {
        let start = calendar.startOfDay(for: day)
        return calendar.date(byAdding: .day, value: 1 - calendar.component(.weekday, from: start), to: start)!
    }

    static func money(_ value: Double?) -> String? {
        guard let value, value.isFinite else { return nil }
        return String(format: "¥%.2f", value)
    }
    static func dateText(_ date: Date, format: String, calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = format
        return formatter.string(from: date)
    }
    static func countdown(to date: Date, at now: Date) -> String {
        let interval = date.timeIntervalSince(now)
        guard interval.isFinite else { return "时间未读取" }
        if interval > 9999 * 86400 { return "超过9999天" }
        let minutes = max(0, Int(ceil(max(0, interval) / 60)))
        if minutes >= 1440 { return "\(minutes / 1440)天\((minutes % 1440) / 60)小时" }
        if minutes >= 60 { return "\(minutes / 60)小时\(minutes % 60)分" }
        return "\(minutes)分钟"
    }
}

enum LiveActivityTemplate {
    struct Variable: Identifiable, Sendable {
        let key: String
        let description: String
        var token: String { "{\(key)}" }
        var id: String { key }
    }
    static let variables: [Variable] = [
        .init(key: "course", description: "未来七天内进行中或下一项课程/手动日程"),
        .init(key: "room", description: "下一项课程/手动日程的地点"),
        .init(key: "start", description: "下一项开始日期与时间"),
        .init(key: "end", description: "下一项结束日期与时间"),
        .init(key: "card", description: "已同步的校园卡余额"),
        .init(key: "net", description: "已同步的校园网余额"),
        .init(key: "electric", description: "已读取的宿舍剩余电量（kWh）"),
        .init(key: "pending", description: "已读取的待完成作业数；部分读取带 +"),
        .init(key: "gpa", description: "当前或最近有成绩学期的 GPA"),
        .init(key: "week", description: "当前教学周（非教学周会明确标注）"),
        .init(key: "date", description: "本机当前日期 yyyy-MM-dd"),
        .init(key: "time", description: "本机当前时间 HH:mm")
    ]
    private static let pattern = try! NSRegularExpression(pattern: #"\{([a-z]+)\}"#)

    static func dependencies(in texts: [String]) -> Set<String> {
        let allowed = Set(variables.map(\.key))
        var result = Set<String>()
        for text in texts {
            for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let range = Range(match.range(at: 1), in: text) else { continue }
                let key = String(text[range])
                if allowed.contains(key) { result.insert(key) }
            }
        }
        return result
    }

    /// Single pass: replacement data is never interpreted as another template.
    /// Unknown tokens remain literal; known but missing data is explicitly unread.
    static func render(_ text: String, values: [String: String], limit: Int) -> String {
        let keys = Set(variables.map(\.key))
        var output = text
        for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let keyRange = Range(match.range(at: 1), in: text),
                  let range = Range(match.range, in: output) else { continue }
            let key = String(text[keyRange])
            guard keys.contains(key) else { continue }
            let value = values[key].flatMap { $0.isEmpty ? nil : $0 } ?? "未读取"
            output.replaceSubrange(range, with: value)
        }
        return String(output.prefix(limit))
    }
}

struct LiveActivitySchedule {
    enum Availability: String { case notLoaded, empty, finished, upcoming, ongoing }
    struct Item {
        let occurrence: CourseOccurrence
        let start: Date
        let end: Date
        func isOngoing(at now: Date) -> Bool { start <= now && now < end }
        func progress(at now: Date) -> Double? {
            guard isOngoing(at: now) else { return nil }
            return LiveActivityDataPolicy.progress(now.timeIntervalSince(start) / end.timeIntervalSince(start))
        }
    }
    let items: [Item]
    let next: Item?
    let availability: Availability
    let portalLoaded: Bool
    let finishedCount: Int
    var isReady: Bool { availability != .notLoaded }
    var remainingCount: Int { items.count - finishedCount }

    /// An end clock earlier than the start clock represents an overnight event.
    /// Equal clocks and invalid slots are not fabricated into 24-hour events.
    static func interval(for occurrence: CourseOccurrence, calendar: Calendar = .current) -> Item? {
        let slot = occurrence.slot
        guard (0..<1440).contains(slot.startMinutes), (0...2880).contains(slot.endMinutes),
              slot.startMinutes != slot.endMinutes else { return nil }
        let day = calendar.startOfDay(for: occurrence.date)
        let endMinutes = slot.endMinutes < slot.startMinutes ? slot.endMinutes + 1440 : slot.endMinutes
        guard endMinutes - slot.startMinutes <= 1440,
              let start = calendar.date(byAdding: .minute, value: slot.startMinutes, to: day),
              let end = calendar.date(byAdding: .minute, value: endMinutes, to: day), start < end else { return nil }
        return Item(occurrence: occurrence, start: start, end: end)
    }

    static func snapshot(_ occurrences: [CourseOccurrence], from first: Date, to end: Date,
                         at now: Date, portalLoaded: Bool, calendar: Calendar = .current) -> Self {
        let items = occurrences.mergeConsecutive().compactMap { interval(for: $0, calendar: calendar) }
            .filter { $0.start < end && $0.end > first }
            .sorted { $0.start == $1.start ? $0.occurrence.id < $1.occurrence.id : $0.start < $1.start }
        let unfinished = items.filter { $0.end > now }
        // A currently running event wins even if another event starts later today.
        let next = unfinished.first { $0.isOngoing(at: now) } ?? unfinished.first
        let availability: Availability
        if let next { availability = next.isOngoing(at: now) ? .ongoing : .upcoming }
        else if !portalLoaded { availability = .notLoaded }
        else { availability = items.isEmpty ? .empty : .finished }
        return Self(items: items, next: next, availability: availability, portalLoaded: portalLoaded,
                    finishedCount: items.filter { $0.end <= now }.count)
    }

    /// Useful source facts, not placeholders. Exact portal clocks are required
    /// before naming teaching periods; arbitrary personal times are not classes.
    func expandedDetails(for item: Item, at now: Date, note: String? = nil,
                         calendar: Calendar = .current) -> [LiveActivityDetail] {
        let slot = item.occurrence.slot
        var rows: [LiveActivityDetail] = []
        func append(_ label: String, _ value: String?, temporal: Bool = false) {
            if let row = LiveActivityText.detail(label, value, timeSensitive: temporal) { rows.append(row) }
        }
        append("地点", slot.room)
        append("时间", LiveActivityDataPolicy.dateText(item.start, format: "MM-dd HH:mm", calendar: calendar)
            + "–" + LiveActivityDataPolicy.dateText(item.end, format: calendar.isDate(item.start, inSameDayAs: item.end) ? "HH:mm" : "MM-dd HH:mm", calendar: calendar))
        if slot.kind == "exam" {
            append("监考", slot.teacher)
        } else if slot.kind != "custom" {
            append("教师", slot.teacher)
            let week = Semester.displayWeekNumber(containing: item.occurrence.date)
            var teaching = (1...Semester.totalWeeks).contains(week) ? "第\(week)周" : "非教学周"
            if let first = TimetableClock.periodStarts.firstIndex(of: slot.startMinutes),
               let last = TimetableClock.periodEnds.firstIndex(of: slot.endMinutes),
               first <= last, last < TimetableClock.teachingPeriodCount {
                teaching += first == last ? " · 第\(first + 1)节" : " · 第\(first + 1)–\(last + 1)节"
            }
            append("周节", teaching)
        } else { append("备注", note) }
        let daily = items.filter { calendar.isDate($0.occurrence.date, inSameDayAs: item.occurrence.date) }
        append("当天", "已加载 \(daily.count) 项 · 待完成 \(daily.filter { $0.end > now }.count) 项", temporal: true)
        if let following = items.first(where: { $0.occurrence.id != item.occurrence.id && $0.start >= item.end && $0.end > now }) {
            append("后续", LiveActivityDataPolicy.dateText(following.start, format: "MM-dd HH:mm", calendar: calendar)
                + " " + following.occurrence.slot.name, temporal: true)
        }
        return Array(rows.prefix(LiveActivityContentState.maximumDetails))
    }
}

/// Counts only rows actually read by the existing learning bridges. Unread rows
/// and partial course syncs never turn into a fabricated zero pending count.
struct LiveActivityAssignments {
    struct Item {
        let target: AssignmentTarget
        var id: String { target.id }
        var source: LearningPlatform { target.platform }
        var platform: String { source.title }
        let title: String
        let deadline: Date?
        let completed: Bool
        var courseTitle = ""
        var retained = false
        var incomplete = false
    }

    struct Groups {
        var soon: [Item] = []
        var later: [Item] = []
        var overdue: [Item] = []
        var undated: [Item] = []
    }

    let items: [Item]
    let loadedPlatforms: Set<LearningPlatform>
    let partialPlatforms: Set<LearningPlatform>
    var hasLoadedData: Bool { !loadedPlatforms.isEmpty }
    var hasUnreadData: Bool { !partialPlatforms.isEmpty }
    var loadedPlatformCount: Int { loadedPlatforms.count }
    var confirmedIDs: Set<String> { Set(items.lazy.filter { !$0.retained && !$0.incomplete }.map(\.id)) }
    var pending: [Item] { items.filter { !$0.completed } }
    var pendingCounts: [LearningPlatform: Int] {
        pending.reduce(into: [:]) { counts, item in counts[item.source, default: 0] += 1 }
    }
    var completedCount: Int { items.filter(\.completed).count }
    var pendingText: String? {
        guard hasLoadedData else { return nil }
        let count = pending.count
        guard count > 0 || !hasUnreadData else { return nil }
        return "\(count)" + (hasUnreadData ? "+" : "")
    }
    var progress: Double? {
        guard !hasUnreadData, !items.isEmpty else { return nil }
        return Double(completedCount) / Double(items.count)
    }
    enum Coverage: Equatable {
        case missing, syncing, failed(hasCache: Bool), partial, cached, synced
    }

    func coverage(_ platform: LearningPlatform, state: LoadState, updatedAt: Date?, now: Date) -> Coverage {
        let loaded = loadedPlatforms.contains(platform)
        switch state {
        case .loading: return .syncing
        case .failed: return .failed(hasCache: loaded)
        case .idle, .loaded:
            guard loaded else { return .missing }
            if partialPlatforms.contains(platform) { return .partial }
            guard state == .loaded, let updatedAt, updatedAt <= now,
                  now.timeIntervalSince(updatedAt) < 48 * 3600 else { return .cached }
            return .synced
        }
    }

    func groups(at now: Date) -> Groups {
        let limit = now.addingTimeInterval(72 * 3600)
        var result = Groups()
        for item in pending {
            guard let deadline = item.deadline else { result.undated.append(item); continue }
            if deadline <= now { result.overdue.append(item) }
            else if deadline <= limit { result.soon.append(item) }
            else { result.later.append(item) }
        }
        func earliest(_ a: Item, _ b: Item) -> Bool {
            a.deadline == b.deadline ? a.id < b.id : (a.deadline ?? .distantFuture) < (b.deadline ?? .distantFuture)
        }
        result.soon.sort(by: earliest)
        result.later.sort(by: earliest)
        result.overdue.sort { earliest($1, $0) }
        result.undated.sort { $0.id < $1.id }
        return result
    }

    func next(at now: Date) -> Item? {
        let grouped = groups(at: now)
        return grouped.soon.first ?? grouped.later.first ?? grouped.overdue.first ?? grouped.undated.first
    }
    func overdueCount(at now: Date) -> Int { pending.filter { $0.deadline.map { $0 <= now } == true }.count }

    init(cg: CGAssignmentReport?, reports: [LearningPlatform: LearningAssignmentReport]) {
        var rows: [Item] = []
        var partial = Set<LearningPlatform>()
        var loaded = Set<LearningPlatform>()
        if let cg {
            loaded.insert(.cg)
            if !cg.warnings.isEmpty || !cg.assignments.contains(where: { !$0.history }) { partial.insert(.cg) }
            var seen = Set<String>()
            for assignment in cg.assignments where !assignment.history {
                let incomplete = !assignment.hasAllProblems || assignment.problemCount == 0
                let retained = assignment.retained == true || assignment.previouslyPending == true
                if retained || incomplete {
                    partial.insert(.cg)
                    guard assignment.hasPendingEvidence else { continue }
                }
                guard seen.insert(assignment.id).inserted else { continue }
                rows.append(.init(target: .init(platform: .cg, itemID: assignment.id), title: assignment.title,
                                  deadline: assignment.deadline, completed: assignment.isComplete,
                                  retained: retained, incomplete: incomplete))
            }
        }
        for platform in [LearningPlatform.mooc, .chaoxing] {
            guard let report = reports[platform] else { continue }
            loaded.insert(platform)
            if !report.warnings.isEmpty || report.courses.contains(where: { !report.refreshedCourseKeys.contains($0.key) }) {
                partial.insert(platform)
            }
            let assignments = report.assignments.filter { platform != .mooc || ["作业", "测验"].contains($0.kind) }
            var seen = Set<String>()
            for assignment in assignments where seen.insert(assignment.id).inserted {
                guard assignment.completed || (!assignment.statusText.contains("待确认") && !assignment.statusText.contains("未读取")) else {
                    partial.insert(platform); continue
                }
                let retained = !report.refreshedCourseKeys.contains(assignment.courseKey)
                if retained { partial.insert(platform) }
                rows.append(.init(target: .init(platform: platform, itemID: assignment.id), title: assignment.title,
                                  deadline: assignment.deadline, completed: assignment.completed,
                                  courseTitle: assignment.courseTitle, retained: retained))
            }
        }
        items = rows
        loadedPlatforms = loaded
        partialPlatforms = partial
    }
}

struct LiveActivityAcademic {
    let semester: GradeSemester?
    let scoredCount: Int
    let courseCount: Int
    let credits: Double?
    let gpa: Double?
    let weightedAverage: Double?
    var progress: Double? { courseCount > 0 ? Double(scoredCount) / Double(courseCount) : nil }

    /// Uses the same current/nonempty fallback as GradesView, without treating
    /// an unknown textual result (e.g. 缓考) or an empty report as a numeric 0 GPA.
    init(semesters: [GradeSemester]) {
        let selected = semesters.first { $0.current && !$0.courses.isEmpty }
            ?? semesters.first { !$0.courses.isEmpty }
            ?? semesters.first { $0.current } ?? semesters.first
        semester = selected
        courseCount = selected?.courses.count ?? 0
        let scored = (selected?.courses ?? []).compactMap { course -> (Double, Double)? in
            guard course.credit.isFinite, course.credit > 0, let value = course.normalizedScore else { return nil }
            return (value, course.credit)
        }
        scoredCount = scored.count
        let total = scored.reduce(0) { $0 + $1.1 }
        credits = total > 0 ? total : nil
        weightedAverage = total > 0 ? scored.reduce(0) { $0 + $1.0 * $1.1 } / total : nil
        gpa = total > 0 ? scored.reduce(0) { $0 + GradeSemester.gpaOf($1.0) * $1.1 } / total : nil
    }
}
