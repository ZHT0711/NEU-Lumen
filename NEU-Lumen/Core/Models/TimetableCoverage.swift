import Foundation

/// Offline coverage for a requested absolute display-week range.
/// Display weeks start on Monday, while persisted portal weeks are keyed by Sunday.
struct TimetableCoverage {
    // Two academic years, a Sunday boundary and a makeup source.
    static let cacheLimit = 106

    static func evictions(in saved: [String: Date], keeping protected: Set<String>) -> [String] {
        guard saved.count > cacheLimit else { return [] }
        return saved.sorted { a, b in
            let keepA = protected.contains(a.key), keepB = protected.contains(b.key)
            if keepA != keepB { return !keepA }
            return a.value == b.value ? a.key < b.key : a.value < b.value
        }.prefix(saved.count - cacheLimit).map(\.key)
    }

    struct Week {
        /// One-based position inside the requested range.
        let number: Int
        /// Absolute week code from `Semester`.
        let key: Int
        /// Portal Sunday cache entries required to render this display week.
        let sourceWeeks: Set<Date>
        /// Oldest successful save time only when every source week is available.
        let savedAt: Date?
    }

    let weeks: [Week]
    let missing: [Date]

    var sourceKeys: Set<String> {
        Set(weeks.flatMap(\.sourceWeeks).map { PortalDate.isoDay($0) })
    }

    var savedCount: Int {
        weeks.reduce(0) { $0 + ($1.savedAt == nil ? 0 : 1) }
    }

    init(weeks: ClosedRange<Int>, replacements: [String: String], saved: [String: Date]) {
        func canonicalDay(_ raw: String) -> Date? {
            guard raw.utf8.count == 10, let day = PortalDate.day(raw),
                  PortalDate.isoDay(day) == raw else { return nil }
            return day
        }

        // Keep absolute codes and range arithmetic well inside civil-date limits.
        let maximumWeeks = 54
        let safeWeekCodes = -100_000...100_000
        let (span, overflow) = weeks.upperBound.subtractingReportingOverflow(weeks.lowerBound)
        guard !overflow, span >= 0, span < maximumWeeks,
              safeWeekCodes.contains(weeks.lowerBound), safeWeekCodes.contains(weeks.upperBound) else {
            self.weeks = []
            self.missing = []
            return
        }

        var validReplacements: [String: String] = [:]
        for (target, source) in replacements {
            guard canonicalDay(target) != nil, canonicalDay(source) != nil else { continue }
            validReplacements[target] = source
        }

        let calendar = Semester.calendar
        var builtWeeks: [Week] = []
        builtWeeks.reserveCapacity(span + 1)
        var missingWeeks = Set<Date>()
        var valid = true

        for offset in 0...span {
            let key = weeks.lowerBound + offset
            let sunday = Semester.weekStart(of: key)
            guard let first = calendar.date(byAdding: .day, value: 1, to: sunday),
                  let end = calendar.date(byAdding: .day, value: 8, to: sunday) else {
                valid = false
                break
            }
            let sources = ScheduleWeekSnapshot.portalWeeks(
                from: first, to: end, replacements: validReplacements, calendar: calendar
            )
            var timestamps: [Date] = []
            timestamps.reserveCapacity(sources.count)
            var complete = !sources.isEmpty

            for source in sources {
                if let updated = saved[PortalDate.isoDay(source)],
                   updated.timeIntervalSinceReferenceDate.isFinite {
                    timestamps.append(updated)
                } else {
                    complete = false
                    missingWeeks.insert(source)
                }
            }

            builtWeeks.append(Week(
                number: offset + 1,
                key: key,
                sourceWeeks: sources,
                savedAt: complete ? timestamps.min() : nil
            ))
        }

        self.weeks = valid ? builtWeeks : []
        self.missing = valid ? missingWeeks.sorted() : []
    }
}
