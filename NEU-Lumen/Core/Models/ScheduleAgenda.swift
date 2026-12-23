import Foundation

/// A read-only projection of the selected teaching week. Deadlines are points in time,
/// not class periods or calendar events, and never follow holiday makeup mappings.
struct ScheduleAgenda {
    enum Entry {
        case course(CourseOccurrence)
        case assignment(LiveActivityAssignments.Item)
        case system(SystemAgendaItem)
    }

    private let calendar: Calendar
    let deadlines: [Date: [LiveActivityAssignments.Item]]
    let undatedCount: Int

    /// Suggest only pending work with a known due time in the displayed week.
    /// A retained or incomplete record may no longer require submission.
    func studySuggestions(on date: Date, windows: [StudyTimeWindow])
        -> [(item: LiveActivityAssignments.Item, window: StudyTimeWindow)] {
        guard !windows.isEmpty else { return [] }
        return deadlines.keys.sorted().flatMap { deadlines[$0] ?? [] }.compactMap { item in
            guard !item.retained, !item.incomplete, let due = item.deadline else { return nil }
            for window in windows {
                if let available = window.before(due, on: date, calendar: calendar) { return (item, available) }
            }
            return nil
        }
    }

    init(assignments: LiveActivityAssignments?, dates: [Date], calendar: Calendar = .current) {
        self.calendar = calendar
        let days = Set(dates.map { calendar.startOfDay(for: $0) })
        var grouped: [Date: [LiveActivityAssignments.Item]] = [:]
        var undated = 0
        for item in assignments?.items ?? [] where !item.completed {
            guard let due = item.deadline else { undated += 1; continue }
            let day = calendar.startOfDay(for: due)
            if days.contains(day) { grouped[day, default: []].append(item) }
        }
        deadlines = grouped.mapValues { items in
            items.sorted { a, b in
                a.deadline == b.deadline ? a.id < b.id : (a.deadline ?? .distantFuture) < (b.deadline ?? .distantFuture)
            }
        }
        undatedCount = undated
    }

    func entries(on date: Date, courses: [CourseOccurrence], system: [SystemAgendaItem]) -> [Entry] {
        let day = calendar.startOfDay(for: date)
        var timed: [(at: Date, entry: Entry)] = []
        for item in system where item.occurs(on: day, calendar: calendar) {
            timed.append((item.allDay ? .distantPast : item.date, .system(item)))
        }
        for course in courses where calendar.isDate(course.date, inSameDayAs: day) {
            // A start-only exam is still a real appointment.
            let minute = course.slot.startMinutes
            let start = calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: day)
            timed.append((start ?? day, .course(course)))
        }
        for item in deadlines[day] ?? [] {
            if let due = item.deadline { timed.append((due, .assignment(item))) }
        }
        // Swift's stable sort preserves the original ordering for simultaneous events.
        return timed.sorted { $0.at < $1.at }.map(\.entry)
    }
}
