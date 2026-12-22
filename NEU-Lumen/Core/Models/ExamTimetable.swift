import Foundation

extension AcademicExam {
    /// The timetable uses a local civil day. EventKit and reminders use the original
    /// Shanghai instants, even when the device's current time zone is different.
    var timetableOccurrence: CourseOccurrence? {
        guard let clock = timetableClock, let day = PortalDate.day(clock.day) else { return nil }
        return CourseOccurrence(date: day, slot: CourseSlot(weekday: PlannerEvent.mondayBasedWeekday(day),
            startMinutes: clock.start, endMinutes: clock.end ?? clock.start, name: title, room: place,
            teacher: teachers, kind: "exam", examID: id))
    }
}

/// Only a successful, account-checked term response may produce an automatic calendar update.
/// A missing clock never turns into a made-up duration or removes an already exported exam.
struct ExamCalendarBatch {
    struct Entry {
        let exam: AcademicExam
        let start: Date
        let end: Date
        let occurrence: CourseOccurrence
    }
    let scheduled: [Entry]
    let unresolved: Int
    let withdrawn: [CourseOccurrence]
    let previousOccurrences: [String: CourseOccurrence]

    init(current: [AcademicExam], previous: [AcademicExam], now: Date) {
        let groups = Dictionary(grouping: current, by: \.id)
        var items: [Entry] = []
        var unresolved = 0
        for exam in current {
            if let end = exam.end, end <= now { continue }
            guard !exam.id.isEmpty, groups[exam.id]?.count == 1,
                  let start = exam.start, let end = exam.end, start < end,
                  let occurrence = exam.timetableOccurrence, !occurrence.slot.hasUnpublishedExamEnd else {
                unresolved += 1
                continue
            }
            items.append(Entry(exam: exam, start: start, end: end, occurrence: occurrence))
        }
        self.scheduled = items.sorted { $0.start < $1.start }
        self.unresolved = unresolved
        let previousEvents = previous.compactMap { exam -> CourseOccurrence? in
            guard let end = exam.end, end > now else { return nil }
            return exam.timetableOccurrence
        }
        previousOccurrences = Dictionary(previousEvents.compactMap { event in
            event.slot.examID.map { ($0, event) }
        }, uniquingKeysWith: { first, _ in first })
        // A transient blank or partial response cannot authorize a mass removal.
        withdrawn = current.isEmpty || unresolved > 0 ? [] : previousEvents.filter {
            guard let id = $0.slot.examID else { return false }
            return groups[id] == nil
        }
    }
}
