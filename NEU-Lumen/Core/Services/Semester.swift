import Foundation
import Observation

/// Used from the main UI/repository. Reading configuration participates in Observation
/// so existing Semester facade users update without duplicating an anchor in each view.
@Observable
final class SemesterSettings {
    static let shared = SemesterSettings()
    private(set) var configuration = SemesterConfiguration.bundled
    private(set) var isCustomized = false
    private let defaults: UserDefaults
    private var account = ""

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    private var key: String { "lumen.semester." + account }

    func activate(account: String) {
        guard self.account != account else { return }
        self.account = account
        if !account.isEmpty, let data = defaults.data(forKey: key),
           let saved = try? JSONDecoder().decode(SemesterConfiguration.self, from: data), saved.isValid {
            configuration = saved
            isCustomized = true
        } else {
            configuration = .bundled
            isCustomized = false
        }
    }

    @discardableResult
    func save(_ value: SemesterConfiguration) -> Bool {
        guard !account.isEmpty, value.isValid, let data = try? JSONEncoder().encode(value) else { return false }
        defaults.set(data, forKey: key)
        configuration = value
        isCustomized = true
        return true
    }

    func reset() {
        if !account.isEmpty { defaults.removeObject(forKey: key) }
        configuration = .bundled
        isCustomized = false
    }
}

/// Teaching-week labels are configurable; portal requests still use civil weeks.
enum Semester {
    static var week1Start: Date { SemesterSettings.shared.configuration.anchor() ?? SemesterConfiguration.bundled.anchor()! }
    static var teachingWeeks: Int { SemesterSettings.shared.configuration.teachingWeeks }
    static var examWeeks: Int { SemesterSettings.shared.configuration.examWeeks }
    static var totalWeeks: Int { teachingWeeks + examWeeks }

    /// 该日期所在教学周序号（1 起；<1 或 >totalWeeks 即假期）。
    static func weekNumberOf(_ day: Date) -> Int {
        let cal = Calendar.current
        let start = cal.startOfDay(for: day)
        let dow = cal.component(.weekday, from: start) // 1=周日
        let sunday = cal.date(byAdding: .day, value: -(dow - 1), to: start)!
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: week1Start), to: sunday).day ?? 0
        return days / 7 + 1
    }

    static func weekStart(of week: Int) -> Date {
        cal.date(byAdding: .day, value: 7 * (week - 1), to: cal.startOfDay(for: week1Start))!
    }

    /// 某天所在教学周的周日（门户周起始约定）。
    static func weekStart(forDay day: Date) -> Date {
        weekStart(of: weekNumberOf(day))
    }

    /// 界面从周一排到周日；门户的周日键本身已属于下一次请求。
    static func displayWeekNumber(containing date: Date) -> Int {
        weekNumberOf(date) - (Calendar.current.component(.weekday, from: date) == 1 ? 1 : 0)
    }

    static func displayDate(in week: Int, matching date: Date) -> Date {
        let offset = (Calendar.current.component(.weekday, from: date) + 5) % 7 + 1
        return Calendar.current.date(byAdding: .day, value: offset, to: weekStart(of: week))!
    }

    static func isExamWeek(_ week: Int) -> Bool {
        week > teachingWeeks && week <= totalWeeks
    }

    static func minutesNow() -> Int {
        let now = Date()
        return Calendar.current.component(.hour, from: now) * 60
            + Calendar.current.component(.minute, from: now)
    }

    private static let cal = Calendar.current
}
