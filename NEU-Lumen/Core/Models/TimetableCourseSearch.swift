import Foundation

/// 普通门户课程的跨学期索引。初始化一次完成过滤、合并、学期归属与排序；查询只扫描已排好序的索引。
struct TimetableCourseSearch: Sendable {
    struct Hit: Equatable, Sendable {
        let occurrence: CourseOccurrence
        let term: String?
    }

    private struct Entry: Sendable {
        let hit: Hit
        let day: Date
        let startMinutes: Int
        let id: String
        let text: String
        let upcoming: Bool
    }

    private let entries: [Entry]

    init(courses: [CourseOccurrence], timeline: ScheduleTimeline, today: Date) {
        let calendar = Semester.calendar
        let startOfToday = calendar.startOfDay(for: today)
        entries = courses.filter(Self.isOrdinary).mergeConsecutive().map { occurrence in
            let slot = occurrence.slot
            let term = timeline.period(at: Semester.displayWeekNumber(containing: occurrence.date))?.name
            let text = [PortalDate.isoDay(occurrence.date), slot.name, slot.teacher, slot.room, term ?? ""]
                .map { Self.normalized(CourseOccurrence.shareLine($0)) }
                .joined(separator: " ")
            let day = calendar.startOfDay(for: occurrence.date)
            return Entry(
                hit: Hit(occurrence: occurrence, term: term),
                day: day,
                startMinutes: slot.startMinutes,
                id: occurrence.id,
                text: text,
                upcoming: day >= startOfToday
            )
        }.sorted(by: Self.ordered)
    }

    func matches(_ query: String) -> [Hit] {
        let tokens = Self.normalized(query).split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return entries.map(\.hit) }
        return entries.filter { entry in
            tokens.allSatisfy { entry.text.range(of: $0, options: .literal) != nil }
        }.map(\.hit)
    }

    private static func isOrdinary(_ occurrence: CourseOccurrence) -> Bool {
        let slot = occurrence.slot
        guard slot.kind == "course", slot.eventID == nil, slot.examID == nil,
              occurrence.date.timeIntervalSinceReferenceDate.isFinite,
              !PortalDate.isoDay(occurrence.date).isEmpty,
              slot.resolvedEndMinutes != nil else { return false }
        return !CourseOccurrence.shareLine(slot.name).isEmpty
    }

    private static func ordered(_ lhs: Entry, _ rhs: Entry) -> Bool {
        if lhs.upcoming != rhs.upcoming { return lhs.upcoming }
        if lhs.day != rhs.day { return lhs.upcoming ? lhs.day < rhs.day : lhs.day > rhs.day }
        if lhs.startMinutes != rhs.startMinutes { return lhs.startMinutes < rhs.startMinutes }
        return lhs.id < rhs.id
    }

    private static func normalized(_ value: String) -> String {
        value.precomposedStringWithCompatibilityMapping.lowercased()
    }
}
