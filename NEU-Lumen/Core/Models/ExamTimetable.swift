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

        init?(_ exam: AcademicExam) {
            guard !exam.id.isEmpty, let start = exam.start, let end = exam.end, start < end,
                  let occurrence = exam.timetableOccurrence, !occurrence.slot.hasUnpublishedExamEnd else { return nil }
            self.exam = exam
            self.start = start
            self.end = end
            self.occurrence = occurrence
        }
    }
    let scheduled: [Entry]
    let unresolved: Int
    let withdrawn: [Entry]
    let previousEntries: [String: Entry]

    init(current: [AcademicExam], previous: [AcademicExam], now: Date) {
        let groups = Dictionary(grouping: current, by: \.id)
        var items: [Entry] = []
        var unresolved = 0
        for exam in current {
            if let end = exam.end, end <= now { continue }
            guard groups[exam.id]?.count == 1, let item = Entry(exam) else {
                unresolved += 1
                continue
            }
            items.append(item)
        }
        self.scheduled = items.sorted { $0.start < $1.start }
        self.unresolved = unresolved
        let term = current.first?.termCode
        let sameTerm = term != nil && current.allSatisfy { $0.termCode == term }
        let oldGroups = Dictionary(grouping: previous, by: \.id)
        let previousEvents = previous.compactMap { exam -> Entry? in
            guard oldGroups[exam.id]?.count == 1, let end = exam.end, end > now,
                  (sameTerm && exam.termCode == term) || (exam.termCode == nil && groups[exam.id] != nil) else { return nil }
            return Entry(exam)
        }
        previousEntries = Dictionary(uniqueKeysWithValues: previousEvents.map { ($0.exam.id, $0) })
        // A blank, past-only or incomplete response cannot authorize removal of future exams.
        withdrawn = items.isEmpty || unresolved > 0 ? [] : previousEvents.filter { groups[$0.exam.id] == nil }
    }
}

/// A week is selected by local civil dates. Only published school exams use Shanghai instants.
struct CalendarWeekExport {
    struct Item: Equatable {
        let occurrence: CourseOccurrence
        let start: Date
        let end: Date
    }

    let items: [Item]
    let lookup: DateInterval
    private let week: Range<Date>

    init(_ occurrences: [CourseOccurrence], start: Date, end: Date, exams: [AcademicExam]) {
        let dates = start..<end
        week = dates
        let selected = occurrences.filter { dates.contains($0.date) }
        let visibleIDs = Dictionary(grouping: selected.compactMap(\.slot.examID), by: { $0 })
        let records = Dictionary(grouping: exams, by: \.id)
        items = selected.compactMap { occurrence in
            let slot = occurrence.slot
            if let id = slot.examID {
                // The grid folds identical rows and only contains this week. Check the
                // whole term for duplicates and use the original instants, including seconds.
                guard visibleIDs[id]?.count == 1, let rows = records[id], rows.count == 1,
                      let entry = ExamCalendarBatch.Entry(rows[0]), entry.occurrence == occurrence else { return nil }
                return Item(occurrence: occurrence, start: entry.start, end: entry.end)
            }
            func localTime(_ minutes: Int) -> Date {
                Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: occurrence.date)
                    ?? Calendar.current.startOfDay(for: occurrence.date).addingTimeInterval(Double(minutes * 60))
            }
            return Item(occurrence: occurrence, start: localTime(slot.startMinutes), end: localTime(slot.endMinutes))
        }
        // Find existing stable exam markers even after a move across weeks or time zones.
        let margin: TimeInterval = visibleIDs.isEmpty ? 0 : 366 * 86400
        lookup = DateInterval(start: start.addingTimeInterval(-margin), end: end.addingTimeInterval(margin))
    }

    /// A weekly course refresh has no authority to withdraw an exam, even when automation is off.
    func permitsRemoval(_ url: URL?, account: String, at date: Date) -> Bool {
        guard week.contains(date), !account.isEmpty, let url, url.scheme == "lumen-course", url.host == account,
              url.path.range(of: #"^/[0-9a-f]{64}$"#, options: .regularExpression) != nil else { return false }
        return url.absoluteString == "lumen-course://\(account)\(url.path)"
    }
}
