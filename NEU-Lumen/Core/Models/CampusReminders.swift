import Foundation

enum CampusReminderKind: String, Codable, CaseIterable, Identifiable {
    case course, exam, planner, assignment, balance, grades, affairs, mail, news, daily, custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .course: "上课提醒"
        case .exam: "考试提醒"
        case .planner: "本机日程"
        case .assignment: "作业与测验截止"
        case .balance: "余额与电量不足"
        case .grades: "成绩更新"
        case .affairs: "办事进度变化"
        case .mail: "邮箱未读变化"
        case .news: "校园资讯更新"
        case .daily: "每日安排提醒"
        case .custom: "自定义提醒"
        }
    }
    var symbol: String {
        switch self {
        case .course: "book.closed"
        case .exam: "pencil.and.list.clipboard"
        case .planner, .daily: "calendar.badge.clock"
        case .assignment: "checklist"
        case .balance: "bolt.circle"
        case .grades: "chart.bar.doc.horizontal"
        case .affairs: "list.clipboard"
        case .mail: "envelope.badge"
        case .news: "newspaper"
        case .custom: "bell.badge"
        }
    }
}

struct CampusReminderPreferences: Codable, Equatable {
    var enabled = false
    var background = true
    var backgroundLearning = true
    var backgroundMail = true
    var systemEvents = false
    var kinds = Set(CampusReminderKind.allCases.filter { $0 != .news && $0 != .daily }.map(\.rawValue))
    var courseLead = 15
    var examLead = 60
    var plannerLead = 30
    var assignmentLead = 120
    var assignmentDayBefore = true
    var cardThreshold = 20.0
    var netThreshold = 10.0
    var electricityThreshold = 10.0
    var dailyHour = 20
    var dailyMinute = 0
    var quiet = false
    var quietStart = 22
    var quietEnd = 8
    var detailsOnLockScreen = true
    var sound = true

    func allows(_ kind: CampusReminderKind) -> Bool { enabled && kinds.contains(kind.rawValue) }
    mutating func set(_ kind: CampusReminderKind, enabled: Bool) {
        if enabled { kinds.insert(kind.rawValue) } else { kinds.remove(kind.rawValue) }
    }
}

/// Notification permission only governs publishing, never reading saved learning sessions.
struct LearningRefreshPlan {
    let platforms: [LearningPlatform]

    init(preferences: CampusReminderPreferences, sessions: Set<LearningPlatform>, manual: Bool,
         foreground: Bool = false, updated: [LearningPlatform: Date] = [:], now: Date = Date()) {
        guard (manual || preferences.background) && preferences.backgroundLearning else {
            platforms = []
            return
        }
        platforms = LearningPlatform.allCases.filter { platform in
            guard sessions.contains(platform) else { return false }
            guard foreground, let date = updated[platform] else { return true }
            return now.timeIntervalSince(date) >= 30 * 60
        }
    }

    func summary(fresh: Set<LearningPlatform>) -> String {
        func names(_ items: [LearningPlatform]) -> String { items.map { $0 == .cg ? "CG" : $0.title }.joined(separator: "、") }
        let success = platforms.filter(fresh.contains)
        let failed = platforms.filter { !fresh.contains($0) }
        return (success.isEmpty ? "" : "\(names(success)) 作业已更新。")
            + (failed.isEmpty ? "" : "\(names(failed)) 未取得新数据，保留上次结果，请检查登录状态。")
    }
}

struct CampusReminderCandidate: Identifiable, Codable, Equatable {
    var id: String
    var kind: CampusReminderKind
    var title: String
    var body: String
    var fireAt: Date
    var destination: String
    var eventAt: Date? = nil
    var read = false
    var cancelled = false
    var sourceKey: String? = nil

    var url: URL { Self.openURL(id: id, kind: kind, destination: destination) }

    var isPersonalMath: Bool {
        kind == .custom && destination == MathExamReminderSource.destination && sourceKey == "personal"
    }

    var isPersonalShuttle: Bool {
        kind == .custom && sourceKey == "personal" && destination == "reminders" && id.hasPrefix("personal:shuttle.")
    }

    // Timed records have always ended in :eventSeconds:leadMinutes. Strip from
    // the right so a platform's own ID can contain punctuation, including colons.
    static func assignmentTarget(record: String, destination: String) -> AssignmentTarget? {
        if destination.hasPrefix("assignment:") {
            return AssignmentTarget(id: String(destination.dropFirst("assignment:".count)))
        }
        guard destination == "learning",
              let lead = record.lastIndex(of: ":"), Int(record[record.index(after: lead)...]) != nil,
              let time = record[..<lead].lastIndex(of: ":"), Int(record[record.index(after: time)..<lead]) != nil else { return nil }
        return AssignmentTarget(id: String(record[..<time]))
    }

    var snoozeDestination: String {
        guard kind == .assignment, let task = Self.assignmentTarget(record: id, destination: destination) else { return destination }
        return "assignment:" + task.id
    }

    static func openURL(id: String, kind: CampusReminderKind?, destination: String) -> URL {
        // Older notifications only stored "learning". Their ID survives history pruning;
        // snoozed reminders use a personal ID but retain the kind in history.
        let legacyGrade = destination == "learning" && (kind == .grades || id.hasPrefix("change:grades:"))
        if destination == "grades" || legacyGrade {
            return URL(string: "neulumen://activity/learning?section=grades")!
        }
        if let target = assignmentTarget(record: id, destination: destination) { return target.url }
        switch destination {
        case "mail", "affairs", "academic", "news":
            return URL(string: "neulumen://activity/services?native=" + destination)!
        case "course", "card", "learning", "profile", "reminders", "math-exams":
            return URL(string: "neulumen://activity/" + destination)!
        default: return URL(string: "neulumen://activity/reminders")!
        }
    }
}

struct CampusReminderChange: Equatable {
    let id: String
    let kind: CampusReminderKind
    let fingerprint: String
    let title: String
    let body: String
    let destination: String
    let updatedAt: Date
    var notifyFirst = false
}

struct CampusReminderSnapshot: Equatable {
    var planned: [CampusReminderCandidate] = []
    var changes: [CampusReminderChange] = []
    var readySources: Set<String> = []
    var confirmedAssignments: Set<String> = []
}

/// Preserve the original constraint independently of the user's editable title, note and alarm time.
struct MathExamReminderSource: Codable, Equatable {
    static let destination = "math-exams"
    enum Kind: String, Codable {
        case first = "可选首日"
        case last = "可选末日"
        case booked = "已约考试"
        var includesTime: Bool { self == .booked }
    }
    let kind: Kind
    let date: Date
    var reminderDeadline: Date {
        if kind.includesTime { return date }
        return CampusReminderPolicy.calendar.dateInterval(of: .day, for: date)?.end ?? date
    }
}

struct CampusPersonalReminder: Identifiable, Codable, Equatable {
    var id = UUID().uuidString
    var title: String
    var body = ""
    var date: Date
    var kind: CampusReminderKind = .custom
    var destination = "reminders"
    var mathExam: MathExamReminderSource? = nil
    var candidate: CampusReminderCandidate {
        .init(id: "personal:" + id, kind: kind, title: title, body: body, fireAt: date, destination: destination, sourceKey: "personal")
    }

    /// The store queues the plan before submitting it to iOS. Only matching history
    /// confirms that this particular revision was accepted or already present.
    func hasConfirmedSchedule(upcoming: [CampusReminderCandidate], history: [CampusReminderCandidate]) -> Bool {
        let expected = candidate
        func matches(_ row: CampusReminderCandidate) -> Bool {
            !row.cancelled && row.id == expected.id && row.fireAt == date && row.kind == kind &&
                row.destination == destination && row.title == String(title.prefix(100)) && row.body == String(body.prefix(500))
        }
        return upcoming.contains(where: matches) && history.contains(where: matches)
    }
}

enum CampusReminderPolicy {
    static let maximumPending = 60
    static let horizonDays = 14
    static var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return value
    }
    static func clock(day: Date, minutes: Int) -> Date? {
        // The displayed timetable day and school clock, even while travelling abroad.
        let components = Calendar.current.dateComponents([.year, .month, .day], from: day)
        guard let base = calendar.date(from: components) else { return nil }
        return calendar.date(byAdding: .minute, value: minutes, to: base)
    }
    static func timed(id: String, kind: CampusReminderKind, title: String, body: String, event: Date,
                      lead: Int, destination: String) -> CampusReminderCandidate {
        .init(id: id + ":" + String(Int(event.timeIntervalSince1970)) + ":" + String(lead), kind: kind,
              title: title, body: body, fireAt: event.addingTimeInterval(-Double(max(0, lead)) * 60), destination: destination, eventAt: event)
    }
    static func assignmentReminders(id: String, title: String, platform: String, deadline: Date,
                                    deadlineText: String, preferences: CampusReminderPreferences,
                                    now: Date) -> [CampusReminderCandidate] {
        guard deadline > now else { return [] }
        func reminder(lead: Int, suffix: String) -> CampusReminderCandidate {
            var item = timed(id: id, kind: .assignment, title: title + suffix,
                             body: platform + " · 截止 " + deadlineText, event: deadline,
                             lead: lead, destination: "learning")
            item.sourceKey = "assignment:" + platform
            return item
        }

        // 首次读到临期作业时只补主提醒，保留原 ID 供历史记录去重。
        var primary = reminder(lead: preferences.assignmentLead, suffix: "即将截止")
        if primary.fireAt <= now { primary.fireAt = min(now.addingTimeInterval(5), deadline) }
        guard preferences.assignmentDayBefore, preferences.assignmentLead != 1440 else { return [primary] }
        var previousDay = reminder(lead: 1440, suffix: "将于明天截止")
        guard previousDay.fireAt >= now else { return [primary] }
        if previousDay.fireAt == now { previousDay.fireAt = now.addingTimeInterval(5) }
        return previousDay.fireAt == primary.fireAt ? [primary] : [primary, previousDay]
    }

    static func planned(_ source: [CampusReminderCandidate], preferences: CampusReminderPreferences,
                        now: Date) -> [CampusReminderCandidate] {
        guard preferences.enabled else { return [] }
        let end = calendar.date(byAdding: .day, value: horizonDays, to: now)!
        var seen = Set<String>()
        return source.compactMap { original -> CampusReminderCandidate? in
            guard preferences.allows(original.kind), !original.id.isEmpty, seen.insert(original.id).inserted,
                  original.fireAt.timeIntervalSinceReferenceDate.isFinite, original.fireAt > now,
                  original.kind == .custom || original.fireAt <= end else { return nil }
            var item = original
            // Time-bound lessons/exams/deadlines stay at the chosen time. Quiet hours
            // defer only optional changes and daily digests, without making a late reminder.
            if preferences.quiet, [.balance, .grades, .affairs, .mail, .news, .daily].contains(item.kind),
               (0...23).contains(preferences.quietStart), (0...23).contains(preferences.quietEnd),
               preferences.quietStart != preferences.quietEnd {
                let hour = calendar.component(.hour, from: item.fireAt)
                let start = preferences.quietStart, finish = preferences.quietEnd
                let inside = start < finish ? (hour >= start && hour < finish) : (hour >= start || hour < finish)
                if inside {
                    var day = calendar.startOfDay(for: item.fireAt)
                    if start > finish, hour >= start { day = calendar.date(byAdding: .day, value: 1, to: day)! }
                    item.fireAt = calendar.date(byAdding: .hour, value: finish, to: day)!
                }
            }
            item.title = String(item.title.prefix(100)); item.body = String(item.body.prefix(500))
            return item
        }.sorted {
            $0.fireAt == $1.fireAt ? $0.id < $1.id : $0.fireAt < $1.fireAt
        }.prefix(maximumPending).map { $0 }
    }
    static func reconciled(_ incoming: [CampusReminderCandidate], previous: [CampusReminderCandidate],
                           readySources: Set<String>, confirmedAssignments: Set<String> = [],
                           history: [CampusReminderCandidate],
                           preferences: CampusReminderPreferences, now: Date) -> [CampusReminderCandidate] {
        let ready = readySources.union(["personal"])
        // A retained assignment may still have a deadline. Rebuilding its lead times
        // replaces only that task's old schedule, without confirming its submission.
        let replanned = Set(incoming.compactMap { item -> String? in
            guard item.kind == .assignment, item.sourceKey?.hasPrefix("assignment:") == true,
                  !item.cancelled, item.eventAt != nil, item.fireAt > now else { return nil }
            return CampusReminderCandidate.assignmentTarget(record: item.id, destination: item.destination)?.id
        })
        let retained = previous.filter { item in
            guard !item.cancelled, item.fireAt > now, !ready.contains(item.sourceKey ?? "unread") else { return false }
            // A partial platform refresh may still prove that one assignment was submitted or moved.
            if item.kind == .assignment,
               let target = CampusReminderCandidate.assignmentTarget(record: item.id, destination: item.destination) {
                return !confirmedAssignments.contains(target.id) && !replanned.contains(target.id)
            }
            return true
        }
        let fired = Dictionary(grouping: history.filter { !$0.cancelled && $0.fireAt <= now }, by: \.id)
        let eligible = (incoming + retained).filter { item in
            guard let earlier = fired[item.id] else { return true }
            // A later explicit revision can reuse a stable exam or departure ID.
            // The original minute and all other source types stay suppressed.
            return earlier.allSatisfy { old in
                old.fireAt < item.fireAt && ((item.isPersonalMath && old.isPersonalMath) ||
                    (item.isPersonalShuttle && old.isPersonalShuttle))
            }
        }
        return planned(eligible, preferences: preferences, now: now)
    }
}
