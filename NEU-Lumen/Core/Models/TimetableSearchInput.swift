import Foundation

/// A value snapshot for an open search screen. Projection and indexing run off the main actor.
struct TimetableSearchInput: Sendable {
    let weeks: [Date: [CourseOccurrence]]
    let timeline: ScheduleTimeline
    let replacements: [String: String]
    let holidaysEnabled: Bool
    let holidays: [String: HolidayYear.Day]
    let overrides: [String: SchoolDayOverride]

    var weekCount: Int { weeks.count }

    func search(today: Date) -> TimetableCourseSearch {
        guard let first = weeks.keys.min(), let last = weeks.keys.max(),
              let end = Semester.calendar.date(byAdding: .day, value: 7, to: last) else {
            return TimetableCourseSearch(courses: [], timeline: timeline, today: today)
        }
        // Gaps between semesters are real. A makeup rule cannot fill an unread target week.
        let known = replacements.filter { target, _ in
            guard let day = PortalDate.day(target) else { return false }
            return weeks[Semester.weekStart(forDay: day)] != nil
        }
        let projected = HolidayRules.project(weeks.values.flatMap { $0 }, from: first, to: end, replacements: known)
        let courses = HolidayRules.apply(projected, enabled: holidaysEnabled, days: holidays, overrides: overrides)
        return TimetableCourseSearch(courses: courses, timeline: timeline, today: today)
    }
}
