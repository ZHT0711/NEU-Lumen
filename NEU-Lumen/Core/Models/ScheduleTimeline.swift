import Foundation

/// A week always identifies the same Monday–Sunday interval. Semesters supply
/// labels and shortcuts. They never change the dates used for portal reads.
struct ScheduleTimeline {
    /// A date shortcut only. It cannot supply a term code or mark a term current.
    struct SavedCalendar: Codable, Equatable {
        let name: String
        let startDate: String
        let endDate: String
    }

    struct Period: Equatable {
        enum Source: Equatable { case personal, academic(String), saved, published }
        let name: String
        private(set) var weeks: ClosedRange<Int>
        let source: Source
        private let teachingWeeks: Int?

        init?(_ value: SemesterConfiguration, source: Source = .personal) {
            guard value.isValid, let first = value.anchor() else { return nil }
            let key = Semester.weekNumberOf(first)
            name = value.name
            weeks = key...(key + value.totalWeeks - 1)
            self.source = source
            teachingWeeks = source == .personal ? value.teachingWeeks : nil
        }

        init?(term: AcademicTerm, calendar: AcademicCalendarDetails) {
            guard !term.code.isEmpty, term.code == calendar.termCode else { return nil }
            self.init(name: term.name, start: calendar.startDate, end: calendar.endDate, source: .academic(term.code))
        }

        init?(saved: SavedCalendar) {
            self.init(name: saved.name, start: saved.startDate, end: saved.endDate, source: .saved)
        }

        private init?(name: String, start: String?, end: String?, source: Source) {
            func date(_ value: String?) -> Date? {
                guard let value, value.utf8.count == 10, let result = PortalDate.day(value),
                      PortalDate.isoDay(result) == value else { return nil }
                return result
            }
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let start = date(start), let end = date(end), start <= end else { return nil }
            // The university may start its calendar on a Sunday. It is the
            // portal key preceding the first Monday, never an extra week zero.
            let first = Semester.weekNumberOf(start)
            let last = Semester.displayWeekNumber(containing: end)
            guard first <= last, last - first < 54 else { return nil }
            self.name = name
            weeks = first...last
            self.source = source
            teachingWeeks = nil
        }

        func number(at week: Int) -> Int? {
            weeks.contains(week) ? week - weeks.lowerBound + 1 : nil
        }

        func isExam(at week: Int) -> Bool {
            guard let teachingWeeks, let number = number(at: week) else { return false }
            return number > teachingWeeks
        }

        /// Some responses include the published vacation at the end of a
        /// semester. Match both boundaries before removing it from shortcuts.
        /// The original period continues to own exams throughout the vacation.
        fileprivate var navigable: Self {
            guard let known = ScheduleTimeline.published.first(where: {
                $0.weeks.lowerBound == weeks.lowerBound && $0.weeks.upperBound + 6 == weeks.upperBound
            }) else { return self }
            var trimmed = self
            trimmed.weeks = known.weeks
            return trimmed
        }

        // A shift in the start or a shorter exam period must not create two
        // week ones. A short summer course may legitimately be a separate term.
        fileprivate func coversSameTerm(as other: Self) -> Bool {
            let shared = min(weeks.upperBound, other.weeks.upperBound) - max(weeks.lowerBound, other.weeks.lowerBound) + 1
            return weeks.lowerBound == other.weeks.lowerBound || shared * 2 > max(weeks.count, other.weeks.count)
        }
    }

    // Published university calendars. These define calendar weeks only. The
    // dates of a student's actual classes and exams still come from school data.
    // https://aao.neu.edu.cn/2025/0425/c9405a283159/pagem.htm
    // https://aao.neu.edu.cn/2026/0520/c9405a454291/pagem.htm
    static let published: [Period] = [
        SemesterConfiguration(name: "2025–2026 秋季学期", firstWeekSunday: "2025-08-31", teachingWeeks: 20, examWeeks: 0),
        SemesterConfiguration(name: "2025–2026 春季学期", firstWeekSunday: "2026-03-01", teachingWeeks: 20, examWeeks: 0),
        .bundled,
        SemesterConfiguration(name: "2026–2027 春季学期", firstWeekSunday: "2027-02-28", teachingWeeks: 20, examWeeks: 0)
    ].compactMap { Period($0, source: .published) }

    let periods: [Period]
    private let official: [Period]

    init(personal: [SemesterConfiguration], school: [Period], saved: [SavedCalendar] = []) {
        let custom = personal.compactMap { Period($0) }
        official = school.filter { if case .academic = $0.source { return true }; return false }
        let calendars = official.map(\.navigable).filter { period in !custom.contains { $0.coversSameTerm(as: period) } }
        var preferred = custom + calendars
        for fallback in saved.compactMap({ Period(saved: $0)?.navigable }) + Self.published {
            if !preferred.contains(where: { $0.coversSameTerm(as: fallback) }) { preferred.append(fallback) }
        }
        periods = preferred.sorted { $0.weeks.lowerBound > $1.weeks.lowerBound }
    }

    func period(at week: Int) -> Period? {
        let matches = periods.filter { $0.weeks.contains(week) }
        return matches.first { $0.source == .personal } ?? matches.first { $0.source != .published } ?? matches.first
    }

    /// School codes can only originate in the authorized list and its own
    /// calendar response. Never derive a code from a name, year or user edit.
    func schoolTerms(at week: Int) -> [String] {
        official.compactMap { period in
            guard period.weeks.contains(week), case .academic(let code) = period.source else { return nil }
            return code
        }
    }

    func breakName(at week: Int) -> String? {
        guard period(at: week) == nil else { return nil }
        for (index, term) in Self.published.enumerated() where (1...6).contains(week - term.weeks.upperBound) {
            return index.isMultiple(of: 2) ? "寒假" : "暑假"
        }
        return nil
    }

    struct WeekLabel: Equatable {
        let title: String
        let subtitle: String
        let compact: String
        let exam: Bool
        var home: String {
            if exam { return title + " · 考试周" }
            return title == "按日期查看" ? "校园日程" : title
        }
    }

    func label(at week: Int, reportedWeek: String?) -> WeekLabel {
        let term = period(at: week)
        let name = term?.name ?? "教务周次"
        if let term, term.source == .personal, let number = term.number(at: week) {
            return .init(title: "第 \(number) 周", subtitle: name, compact: "第\(number)周", exam: term.isExam(at: week))
        }
        if let text = reportedWeek, let number = Int(text), (1...54).contains(number) {
            return .init(title: "第 \(number) 周", subtitle: name, compact: "第\(number)周", exam: false)
        }
        if let vacation = breakName(at: week) {
            return .init(title: vacation, subtitle: term?.name ?? "学校校历", compact: vacation, exam: false)
        }
        if let term, let number = term.number(at: week) {
            return .init(title: "校历第 \(number) 周", subtitle: name, compact: "校历第\(number)周", exam: false)
        }
        return .init(title: "按日期查看", subtitle: "学期与周次", compact: "周次待确认", exam: false)
    }

    /// Bound work on a week change. The year is a hint for ordering reads only.
    /// A returned calendar must actually intersect the dates before it can be used.
    static func calendarsToRead(terms: [AcademicTerm], week: Int, today: Int,
                                known: Set<String> = []) -> [AcademicTerm] {
        guard !terms.isEmpty else { return [] }
        let current = terms.firstIndex(where: \.current) ?? terms.startIndex
        let monday = Semester.monday(of: week)
        let year = Semester.calendar.component(.year, from: monday)
        let month = Semester.calendar.component(.month, from: monday)
        // January and February can still be listed under the preceding autumn.
        // Use the full academic year ahead of a match on just the civil year.
        let start = month < 8 ? year - 1 : year
        let preferred = String(month <= 2 ? year - 1 : year)
        func rank(_ index: Int) -> (Int, Int, Int) {
            let term = terms[index]
            if known.contains(term.code) { return (-1, 0, index) }
            if week == today && term.current { return (0, 0, index) }
            let hint = term.name + " " + term.code
            let fullYear = hint.contains(String(start)) && hint.contains(String(start + 1))
            let priority = fullYear ? 1 : hint.contains(preferred) ? 2 : hint.contains(String(year)) ? 3 : 4
            return (priority, abs(index - current), index)
        }
        let indices = terms.indices.sorted { rank($0) < rank($1) }
        // A successful calendar must not prevent a failed, overlapping short term
        // from being retried. Keep all known matches and fill the normal read budget.
        return indices.prefix(max(3, known.count)).map { terms[$0] }
    }
}
