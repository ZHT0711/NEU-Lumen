import Foundation

struct SemesterConfiguration: Codable, Equatable {
    var name: String
    /// Civil date, not an absolute timestamp: changing time zones preserves the anchor day.
    var firstWeekSunday: String
    var teachingWeeks: Int
    var examWeeks: Int

    static let bundled = Self(name: "2026–2027 秋季学期", firstWeekSunday: "2026-08-30", teachingWeeks: 20, examWeeks: 0)
    var totalWeeks: Int { teachingWeeks + examWeeks }

    func anchor(calendar: Calendar = Semester.calendar) -> Date? {
        guard let parts = Self.dateParts(firstWeekSunday),
              let date = calendar.date(from: DateComponents(year: parts.year, month: parts.month, day: parts.day)),
              calendar.component(.year, from: date) == parts.year,
              calendar.component(.month, from: date) == parts.month,
              calendar.component(.day, from: date) == parts.day else { return nil }
        let start = calendar.startOfDay(for: date)
        let weekday = calendar.component(.weekday, from: start)
        return calendar.date(byAdding: .day, value: 1 - weekday, to: start)
    }

    var isValid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (1...40).contains(teachingWeeks)
            && (0...8).contains(examWeeks)
            && anchor() != nil
    }

    /// Empty sets are valid. Every other entry must be valid and occupy a distinct week range.
    static func isValidSet(_ values: [Self]) -> Bool {
        let calendar = Semester.calendar
        var spans: [(start: Date, end: Date)] = []
        spans.reserveCapacity(values.count)
        for value in values {
            guard value.isValid, let start = value.anchor(calendar: calendar) else { return false }
            let spanDays = value.totalWeeks * 7
            guard let end = calendar.date(byAdding: .day, value: spanDays, to: start) else { return false }
            spans.append((start: start, end: end))
        }
        spans.sort { lhs, rhs in
            lhs.start == rhs.start ? lhs.end < rhs.end : lhs.start < rhs.start
        }
        guard spans.count > 1 else { return true }
        for index in 1..<spans.count where spans[index].start < spans[index - 1].end {
            return false
        }
        return true
    }

    static func calibrated(name: String, firstWeekDay: Date, teachingWeeks: Int, examWeeks: Int, calendar: Calendar = Semester.calendar) -> Self {
        let sunday = calendar.date(byAdding: .day, value: 1 - calendar.component(.weekday, from: firstWeekDay), to: calendar.startOfDay(for: firstWeekDay))!
        let p = calendar.dateComponents([.year, .month, .day], from: sunday)
        return Self(name: String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60)),
                    firstWeekSunday: String(format: "%04d-%02d-%02d", p.year!, p.month!, p.day!),
                    teachingWeeks: teachingWeeks, examWeeks: examWeeks)
    }

    private static func dateParts(_ text: String) -> (year: Int, month: Int, day: Int)? {
        let bytes = Array(text.utf8)
        guard bytes.count == 10, bytes[4] == 45, bytes[7] == 45 else { return nil }
        func digits(_ range: Range<Int>) -> Int? {
            var value = 0
            for byte in bytes[range] {
                guard (48...57).contains(byte) else { return nil }
                value = value * 10 + Int(byte - 48)
            }
            return value
        }
        guard let year = digits(0..<4), let month = digits(5..<7), let day = digits(8..<10),
              (2000...2100).contains(year), (1...12).contains(month), (1...31).contains(day) else { return nil }
        return (year: year, month: month, day: day)
    }
}

/// Stable week keys for the portal. Number one is a fixed reference, independent
/// of personal calibrations. Only ScheduleTimeline turns a key into a term label.
enum Semester {
    static var calendar: Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = .current
        return result
    }

    private static func origin(_ calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 8, day: 30))!
    }

    static func weekNumberOf(_ day: Date) -> Int {
        let cal = calendar
        let days = cal.dateComponents([.day], from: origin(cal), to: weekStart(forDay: day)).day ?? 0
        return days / 7 + 1
    }

    static func weekStart(of week: Int) -> Date {
        let cal = calendar
        return cal.date(byAdding: .day, value: 7 * (week - 1), to: origin(cal))!
    }

    static func weekStart(forDay day: Date) -> Date {
        let cal = calendar
        let start = cal.startOfDay(for: day)
        return cal.date(byAdding: .day, value: 1 - cal.component(.weekday, from: start), to: start)!
    }

    /// A Sunday shown in the last column is the start of the next portal request.
    static func displayWeekNumber(containing date: Date) -> Int {
        weekNumberOf(date) - (calendar.component(.weekday, from: date) == 1 ? 1 : 0)
    }

    static func displayDate(in week: Int, matching date: Date) -> Date {
        let cal = calendar
        let offset = (cal.component(.weekday, from: date) + 5) % 7 + 1
        return cal.date(byAdding: .day, value: offset, to: weekStart(of: week))!
    }

    static func monday(of week: Int) -> Date {
        calendar.date(byAdding: .day, value: 1, to: weekStart(of: week))!
    }
}
