import Foundation

struct SemesterConfiguration: Codable, Equatable {
    var name: String
    /// Civil date, not an absolute timestamp: changing time zones preserves the anchor day.
    var firstWeekSunday: String
    var teachingWeeks: Int
    var examWeeks: Int

    static let bundled = Self(name: "2026-2027 第一学期", firstWeekSunday: "2026-08-30", teachingWeeks: 16, examWeeks: 2)
    var totalWeeks: Int { teachingWeeks + examWeeks }

    func anchor(calendar: Calendar = .current) -> Date? {
        let parts = firstWeekSunday.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (2000...2100).contains(parts[0]), (1...12).contains(parts[1]),
              (1...31).contains(parts[2]), let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
              calendar.component(.year, from: date) == parts[0], calendar.component(.month, from: date) == parts[1],
              calendar.component(.day, from: date) == parts[2] else { return nil }
        return calendar.date(byAdding: .day, value: 1 - calendar.component(.weekday, from: date), to: calendar.startOfDay(for: date))
    }
    var isValid: Bool { !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (1...40).contains(teachingWeeks) && (0...8).contains(examWeeks) && anchor() != nil }

    static func calibrated(name: String, firstWeekDay: Date, teachingWeeks: Int, examWeeks: Int, calendar: Calendar = .current) -> Self {
        let sunday = calendar.date(byAdding: .day, value: 1 - calendar.component(.weekday, from: firstWeekDay), to: calendar.startOfDay(for: firstWeekDay))!
        let p = calendar.dateComponents([.year, .month, .day], from: sunday)
        return Self(name: String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60)),
                    firstWeekSunday: String(format: "%04d-%02d-%02d", p.year!, p.month!, p.day!),
                    teachingWeeks: teachingWeeks, examWeeks: examWeeks)
    }
}
