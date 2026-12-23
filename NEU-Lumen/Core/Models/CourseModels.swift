import Foundation

enum TimetableClock {
    // 门户的 10 个节次之后保留晚课显示区间。它不对应额外的教务节次。
    static let teachingPeriodCount = 10
    static let periodStarts: [Int] = [510, 565, 630, 685, 840, 895, 960, 1015, 1110, 1165, 1250]
    static let periodEnds: [Int] = [555, 610, 675, 730, 885, 940, 1005, 1060, 1155, 1250, 1320]
    static let timetableBands = stride(from: 0, to: periodStarts.count, by: 2).map {
        $0...min($0 + 1, periodStarts.count - 1)
    }

    static func hm(_ minutes: Int) -> String {
        String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }

    /// 从首个尚未结束的小节开始，课间开始的考试放在下一节。
    static func periodOf(startMinutes: Int) -> Int {
        guard let index = periodEnds.firstIndex(where: { $0 > startMinutes }) else { return periodEnds.count }
        return index + 1
    }

    /// 到最后一个已开始的小节结束，结束时间恰好等于下一节开始时不占下一节。
    static func endPeriod(of endMinutes: Int) -> Int {
        (periodStarts.lastIndex { $0 < endMinutes } ?? 0) + 1
    }
}

/// 一条课表事件（按周模板存放：weekday 1=周一 … 7=周日）。
struct CourseSlot: Codable, Hashable {
    var weekday: Int
    var startMinutes: Int
    var endMinutes: Int
    var name: String
    var room: String
    var teacher: String = ""
    /// kind: course=课程, exam=考试, custom=自定义日程
    var kind: String = "course"
    /// 生效教学周范围（含两端）；0,0 表示不限。
    var weekStart: Int = 1
    var weekEnd: Int = 99
    /// kind=custom 时对应的本机日程 id。
    var eventID: String?
    var examID: String? = nil

    func coversWeek(_ week: Int) -> Bool {
        weekStart == 0 || (week >= weekStart && week <= weekEnd)
    }

    var hasUnpublishedExamEnd: Bool { examID != nil && startMinutes == endMinutes }

    /// Midnight may be expressed as 00:00 on the following day or 24:00 on this one.
    /// A missing exam end is not an interval and is handled separately by each caller.
    var resolvedEndMinutes: Int? {
        guard (0..<1440).contains(startMinutes), (0...2880).contains(endMinutes), endMinutes != startMinutes else { return nil }
        let end = endMinutes < startMinutes ? endMinutes + 1440 : endMinutes
        return end - startMinutes <= 1440 ? end : nil
    }

    var timeText: String {
        if hasUnpublishedExamEnd { return TimetableClock.hm(startMinutes) + " 开始 · 结束待公布" }
        return String(format: "%02d:%02d-%02d:%02d", startMinutes / 60, startMinutes % 60, endMinutes / 60, endMinutes % 60)
    }
}

/// 展开到具体某一天的事件。
struct CourseOccurrence: Identifiable, Hashable {
    let date: Date
    let slot: CourseSlot

    var id: String {
        "\(PortalDate.isoDay(date))|\(slot.startMinutes)|\(slot.endMinutes)|\(slot.teacher)|\(slot.name)|\(slot.room)|\(slot.kind)|\(slot.eventID ?? slot.examID ?? "")"
    }

    var isOngoing: Bool {
        let cal = Calendar.current
        guard cal.isDateInToday(date) else { return false }
        let minutes = cal.component(.hour, from: Date()) * 60 + cal.component(.minute, from: Date())
        return minutes >= slot.startMinutes && minutes < slot.endMinutes
    }

    struct ShareContent: Equatable {
        let withoutTeacher: String
        let withTeacher: String?

        var hasTeacher: Bool { withTeacher != nil }

        func text(includeTeacher: Bool) -> String {
            includeTeacher ? (withTeacher ?? withoutTeacher) : withoutTeacher
        }
    }

    /// 普通课程的白名单分享内容；考试、本机日程和未知类型不提供分享。
    var shareContent: ShareContent? {
        guard slot.kind == "course", slot.eventID == nil, slot.examID == nil,
              let end = slot.resolvedEndMinutes else { return nil }
        let name = Self.shareLine(slot.name)
        guard !name.isEmpty else { return nil }
        let endText = (end >= 1440 ? "次日 " : "") + TimetableClock.hm(end % 1440)
        var lines = [name, "\(PortalDate.isoDay(date)) \(TimetableClock.hm(slot.startMinutes))-\(endText)"]
        let room = Self.shareLine(slot.room)
        if !room.isEmpty { lines.append("地点：\(room)") }
        let withoutTeacher = lines.joined(separator: "\n")
        let teacher = Self.shareLine(slot.teacher)
        guard !teacher.isEmpty else {
            return ShareContent(withoutTeacher: withoutTeacher, withTeacher: nil)
        }
        lines.append("教师：\(teacher)")
        return ShareContent(withoutTeacher: withoutTeacher, withTeacher: lines.joined(separator: "\n"))
    }

    /// 默认不含教师；含教师的文本只由用户在分享确认页显式选择。
    var shareText: String? { shareContent?.text(includeTeacher: false) }

    static func shareLine(_ value: String) -> String {
        var result = ""
        var pendingSpace = false
        for scalar in value.unicodeScalars {
            if scalar.properties.isWhitespace {
                if !result.isEmpty { pendingSpace = true }
            } else if scalar.properties.generalCategory != .control {
                if pendingSpace { result.append(" "); pendingSpace = false }
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }
}

private struct CourseMergeKey: Hashable {
    let day: Date
    let name: String
    let room: String
    let teacher: String
    let kind: String
    let eventID: String?
}

extension Array where Element == CourseOccurrence {
    /// 先按日期和课程身份分组，再合并连续/重叠节次，避免整周课程互相打断。
    func mergeConsecutive() -> [CourseOccurrence] {
        func normalized(_ value: String) -> String {
            value.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined()
        }
        let calendar = Calendar.current
        let groups = Dictionary(grouping: self) { occurrence in
            CourseMergeKey(day: calendar.startOfDay(for: occurrence.date),
                name: normalized(occurrence.slot.name), room: normalized(occurrence.slot.room),
                teacher: normalized(occurrence.slot.teacher), kind: occurrence.slot.kind,
                eventID: occurrence.slot.eventID ?? occurrence.slot.examID)
        }
        var result: [CourseOccurrence] = []
        for group in groups.values {
            var merged: [CourseOccurrence] = []
            for current in group.sorted(by: {
                $0.slot.startMinutes == $1.slot.startMinutes
                    ? $0.slot.endMinutes < $1.slot.endMinutes
                    : $0.slot.startMinutes < $1.slot.startMinutes
            }) {
                // 教务考试是完整场次。同一编号可以有多场，只折叠时间完全相同的重复行。
                if let previous = merged.last,
                   current.slot.examID == nil || (current.slot.startMinutes == previous.slot.startMinutes &&
                       current.slot.endMinutes == previous.slot.endMinutes),
                   current.slot.startMinutes <= Swift.min(previous.slot.endMinutes, Int.max - 35) + 35 {
                    var slot = previous.slot
                    slot.endMinutes = Swift.max(slot.endMinutes, current.slot.endMinutes)
                    slot.weekStart = Swift.min(slot.weekStart, current.slot.weekStart)
                    slot.weekEnd = Swift.max(slot.weekEnd, current.slot.weekEnd)
                    merged[merged.count - 1] = CourseOccurrence(date: previous.date, slot: slot)
                } else {
                    merged.append(current)
                }
            }
            result.append(contentsOf: merged)
        }
        return result.sorted {
            let lhs = calendar.startOfDay(for: $0.date)
            let rhs = calendar.startOfDay(for: $1.date)
            if lhs != rhs { return lhs < rhs }
            if $0.slot.startMinutes != $1.slot.startMinutes { return $0.slot.startMinutes < $1.slot.startMinutes }
            return $0.id < $1.id
        }
    }
}

/// 同一事件只生成一个跨节次的块；冲突事件占独立列，均可点开。
struct TimetablePlacement: Identifiable {
    let occurrence: CourseOccurrence
    let firstPeriod: Int
    let lastPeriod: Int
    let lane: Int
    let laneCount: Int

    var id: String { occurrence.id }
    var periodCount: Int { lastPeriod - firstPeriod + 1 }
    var periodText: String? {
        let slot = occurrence.slot
        let isLocalEvent = slot.eventID != nil || slot.kind == "custom"
        let alignsToTeachingPeriod = firstPeriod >= 1 && lastPeriod >= firstPeriod &&
            lastPeriod <= TimetableClock.teachingPeriodCount &&
            TimetableClock.periodStarts[firstPeriod - 1] == slot.startMinutes &&
            TimetableClock.periodEnds[lastPeriod - 1] == slot.endMinutes
        // 本机日程可落在任意分钟；只有精确对齐真实节次时才使用节次标签。
        if isLocalEvent && !alignsToTeachingPeriod { return slot.timeText }
        // The evening band has no teaching period number. Its actual time may
        // start later than the band and cannot be inferred from the grid.
        if periodCount == 1 {
            return lastPeriod > TimetableClock.teachingPeriodCount && !slot.hasUnpublishedExamEnd ? slot.timeText : nil
        }
        if slot.kind == "exam" { return "考试 · " + slot.timeText }
        if lastPeriod > TimetableClock.teachingPeriodCount { return slot.timeText }
        return "第\(firstPeriod)–\(lastPeriod)节"
    }

    static func layout(_ occurrences: [CourseOccurrence], on date: Date) -> [TimetablePlacement] {
        let calendar = Calendar.current
        // 合并按自然日分组；先筛选当天，避免七列各自重复合并整周。
        let daily = occurrences.filter { calendar.isDate($0.date, inSameDayAs: date) }.mergeConsecutive()
        return layoutMerged(daily)
    }

    /// Input is already merged and sorted by the week projection.
    static func layoutMerged(_ daily: [CourseOccurrence]) -> [TimetablePlacement] {
        var assigned: [(CourseOccurrence, Int, Int, Int)] = []
        var laneEnds: [Int] = []
        for occurrence in daily {
            let first = TimetableClock.periodOf(startMinutes: occurrence.slot.startMinutes)
            let last = Swift.max(first, TimetableClock.endPeriod(of: occurrence.slot.endMinutes))
            let lane = laneEnds.firstIndex { $0 < first } ?? laneEnds.count
            if lane == laneEnds.count { laneEnds.append(last) } else { laneEnds[lane] = last }
            assigned.append((occurrence, first, last, lane))
        }
        return assigned.map {
            TimetablePlacement(occurrence: $0.0, firstPeriod: $0.1, lastPeriod: $0.2,
                               lane: $0.3, laneCount: Swift.max(1, laneEnds.count))
        }
    }
}

struct ScheduleWeekSnapshot {
    /// Include the raw makeup source week, even when it is outside the displayed range.
    static func portalWeeks(from first: Date, to end: Date, replacements: [String: String], calendar: Calendar = .current) -> Set<Date> {
        func sunday(_ date: Date) -> Date {
            calendar.date(byAdding: .day, value: 1 - calendar.component(.weekday, from: date), to: calendar.startOfDay(for: date))!
        }
        var result = Set<Date>()
        var day = calendar.startOfDay(for: first)
        if replacements.isEmpty {
            guard day < end else { return [] }
            var week = sunday(day)
            while week < end {
                result.insert(week)
                week = calendar.date(byAdding: .day, value: 7, to: week)!
            }
            return result
        }
        while day < end {
            result.insert(sunday(day))
            if !replacements.isEmpty, let source = replacements[PortalDate.isoDay(day)], let date = PortalDate.day(source) {
                result.insert(sunday(date))
            }
            day = calendar.date(byAdding: .day, value: 1, to: day)!
        }
        return result
    }

    struct Day: Identifiable {
        let date: Date
        let placements: [TimetablePlacement]
        var id: Date { date }
    }
    let days: [Day]
    let occurrences: [CourseOccurrence]
    init(sunday: Date, occurrences: [CourseOccurrence], calendar: Calendar = .current) {
        self.occurrences = occurrences
        let grouped = Dictionary(grouping: occurrences) { calendar.startOfDay(for: $0.date) }
        days = (1...7).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: offset, to: sunday) else { return nil }
            return Day(date: date, placements: TimetablePlacement.layoutMerged(grouped[calendar.startOfDay(for: date)] ?? []))
        }
    }
}

/// Main-actor-owned, bounded memoization; the build closure is never evaluated on a hit.
final class ScheduleWeekCache {
    struct WeekRevision: Hashable {
        let sunday: Date
        let revision: Int
    }
    struct Key: Hashable {
        let sunday: Date
        let courses: [WeekRevision]
        let holidays: Int
        let planner: Int
        var exams = 0
        let calendar: String
        let timeZone: String
    }
    private var values: [Key: ScheduleWeekSnapshot] = [:]
    private var order: [Key] = []
    func value(for key: Key, build: () -> ScheduleWeekSnapshot) -> ScheduleWeekSnapshot {
        if let saved = values[key] { return saved }
        let value = build()
        values[key] = value; order.append(key)
        while order.count > 8 { values.removeValue(forKey: order.removeFirst()) }
        return value
    }
    func removeAll() { values.removeAll(); order.removeAll() }
}

/// 手动添加的日程（考试、事务、提醒…），落到具体某天，本机持久化。
struct PlannerEvent: Identifiable, Codable, Hashable {
    var id: String
    var name: String
    var dateIso: String
    var startMinutes: Int
    var endMinutes: Int
    var room: String
    var note: String
    var kind: String
    var deletable: Bool

    init(
        id: String = UUID().uuidString,
        name: String,
        dateIso: String,
        startMinutes: Int,
        endMinutes: Int,
        room: String = "",
        note: String = "",
        kind: String = "custom",
        deletable: Bool = true
    ) {
        self.id = id
        self.name = name
        self.dateIso = dateIso
        self.startMinutes = startMinutes
        self.endMinutes = endMinutes
        self.room = room
        self.note = note
        self.kind = kind
        self.deletable = deletable
    }

    /// 转成课表网格/时间轴可渲染的槽位。
    func toSlot(on date: Date? = nil) -> CourseSlot {
        let weekday = (date ?? PortalDate.day(dateIso)).map(Self.mondayBasedWeekday) ?? 1
        return CourseSlot(
            weekday: weekday,
            startMinutes: startMinutes,
            endMinutes: endMinutes,
            name: name,
            room: room.trimmingCharacters(in: .whitespaces).isEmpty ? "待定" : room.trimmingCharacters(in: .whitespaces),
            kind: kind,
            eventID: id
        )
    }

    static func mondayBasedWeekday(_ date: Date) -> Int {
        let swiftWeekday = Calendar.current.component(.weekday, from: date) // 1=周日
        return (swiftWeekday + 5) % 7 + 1 // 1=周一 … 7=周日
    }
}
