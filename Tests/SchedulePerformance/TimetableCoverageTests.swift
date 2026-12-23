import Foundation

func runTimetableCoverageTests() {
    let calendar = Semester.calendar
    func iso(_ dates: [Date]) -> [String] { dates.map(PortalDate.isoDay) }
    func portalSunday(_ value: String) -> Date { Semester.weekStart(forDay: PortalDate.day(value)!) }
    func time(_ seconds: TimeInterval) -> Date { Date(timeIntervalSinceReferenceDate: seconds) }

    // The range ceiling accepts 54 display weeks and rejects larger or unchecked ranges.
    let maximum = TimetableCoverage(weeks: 1...54, replacements: [:], saved: [:])
    precondition(maximum.weeks.count == 54 && maximum.weeks.last?.number == 54 && maximum.weeks.last?.key == 54)

    let invalidRanges: [ClosedRange<Int>] = [
        ClosedRange(uncheckedBounds: (5, 4)),
        1...55,
        Int.min...Int.max,
        Int.min...Int.min,
        Int.max...Int.max,
        (Int.max - 1)...Int.max
    ]
    for range in invalidRanges {
        let coverage = TimetableCoverage(weeks: range, replacements: [:], saved: [:])
        precondition(coverage.weeks.isEmpty && coverage.missing.isEmpty && coverage.savedCount == 0)
    }

    // A display week runs Monday through Sunday but requires two raw portal Sundays.
    let crossYear = TimetableCoverage(weeks: 18...19, replacements: [:], saved: [:])
    precondition(crossYear.weeks.count == 2)
    precondition(crossYear.weeks.map(\.number) == [1, 2], "Week numbers are local to the requested range")
    precondition(crossYear.weeks.map(\.key) == [18, 19], "Keys remain absolute Semester week codes")
    precondition(crossYear.weeks[0].sourceWeeks == Set([
        portalSunday("2026-12-27"), portalSunday("2027-01-03")
    ]))
    precondition(crossYear.weeks[1].sourceWeeks == Set([
        portalSunday("2027-01-03"), portalSunday("2027-01-10")
    ]))
    precondition(iso(crossYear.missing) == ["2026-12-27", "2027-01-03", "2027-01-10"])
    precondition(crossYear.savedCount == 0 && crossYear.weeks.allSatisfy { $0.savedAt == nil })
    precondition(PortalDate.isoDay(Semester.monday(of: 18)) == "2026-12-28")
    precondition(iso([crossYear.missing[0]]) == ["2026-12-27"], "Missing starts at the portal Sunday, not the display Monday")

    // Cross-week replacements add reference weeks, including Sunday targets; duplicates collapse.
    let sundayReplacements = [
        "2026-12-28": "2027-01-11",
        "2026-12-29": "2027-01-12",
        "2026-12-30": "2026-12-29",
        "2026-12-31": "2027-01-16",
        "2027-01-03": "2027-01-19",
        "2027-01-04": "2027-02-01"
    ]
    let replaced = TimetableCoverage(weeks: 18...18, replacements: sundayReplacements, saved: [:])
    let replacedWeek = replaced.weeks[0]
    let expectedReplacedSources: Set<Date> = Set([
        portalSunday("2026-12-27"), portalSunday("2027-01-03"),
        portalSunday("2027-01-10"), portalSunday("2027-01-17")
    ])
    precondition(replacedWeek.sourceWeeks == expectedReplacedSources)
    precondition(iso(replaced.missing) == ["2026-12-27", "2027-01-03", "2027-01-10", "2027-01-17"])
    let replacementFirst = Semester.monday(of: 18)
    let replacementEnd = calendar.date(byAdding: .day, value: 7, to: replacementFirst)!
    precondition(replacedWeek.sourceWeeks == ScheduleWeekSnapshot.portalWeeks(
        from: replacementFirst, to: replacementEnd, replacements: sundayReplacements, calendar: calendar
    ))

    // Invalid replacement dates or noncanonical values never add sources.
    let invalidReplacements = [
        "2026-12-28": "2027/01/19",
        "2026-12-29": "2027-1-19",
        "2026-12-30": "2027-02-29",
        "2026-12-31": "not-a-date",
        " 2026-12-27 ": "2027-01-19",
        "2027-01-03": "2027-01-19 "
    ]
    let ignoredReplacements = TimetableCoverage(weeks: 18...18, replacements: invalidReplacements, saved: [:])
    precondition(ignoredReplacements.weeks[0].sourceWeeks == Set([
        portalSunday("2026-12-27"), portalSunday("2027-01-03")
    ]))
    precondition(iso(ignoredReplacements.missing) == ["2026-12-27", "2027-01-03"])

    // A partial cache never marks its week saved and reports only the absent Sunday.
    let partial = TimetableCoverage(
        weeks: 18...19,
        replacements: [:],
        saved: ["2026-12-27": time(30), "2027-01-03": time(20)]
    )
    precondition(partial.savedCount == 1)
    precondition(partial.weeks[0].savedAt == time(20), "A complete week uses its oldest source timestamp")
    precondition(partial.weeks[1].savedAt == nil)
    precondition(iso(partial.missing) == ["2027-01-10"])

    let incompleteWeek = TimetableCoverage(
        weeks: 18...18,
        replacements: [:],
        saved: ["2026-12-27": time(30)]
    )
    precondition(incompleteWeek.savedCount == 0 && incompleteWeek.weeks[0].savedAt == nil)
    precondition(iso(incompleteWeek.missing) == ["2027-01-03"])

    // A successful empty timetable is represented by its saved timestamp just like any other week.
    let emptyTimetableSaved = TimetableCoverage(
        weeks: 18...18,
        replacements: [:],
        saved: ["2026-12-27": time(8), "2027-01-03": time(3)]
    )
    precondition(emptyTimetableSaved.savedCount == 1 && emptyTimetableSaved.missing.isEmpty)
    precondition(emptyTimetableSaved.weeks[0].savedAt == time(3))

    // Full coverage across adjacent weeks uses each week's oldest source timestamp.
    let full = TimetableCoverage(
        weeks: 18...19,
        replacements: [:],
        saved: [
            "2026-12-27": time(30),
            "2027-01-03": time(20),
            "2027-01-10": time(10),
            "2027-02-07": time(1)
        ]
    )
    precondition(full.savedCount == 2 && full.missing.isEmpty)
    precondition(full.weeks.map(\.savedAt) == [time(20), time(10)])

    // Malformed saved keys, non-Sunday keys and non-finite timestamps do not count as saved.
    let invalidSaved: [String: Date] = [
        "2026-12-27": Date(timeIntervalSinceReferenceDate: .nan),
        "2026/12/28": time(100),
        "2026-12-28": time(100),
        "2027-01-03": time(4),
        " 2027-01-03 ": time(1)
    ]
    let ignoredSaved = TimetableCoverage(weeks: 18...18, replacements: [:], saved: invalidSaved)
    precondition(ignoredSaved.savedCount == 0 && ignoredSaved.weeks[0].savedAt == nil)
    precondition(iso(ignoredSaved.missing) == ["2026-12-27"])

    // Separate semesters share one absolute-key model while week numbers restart locally.
    let autumn = SemesterConfiguration(
        name: "2026 秋", firstWeekSunday: "2026-08-30", teachingWeeks: 20, examWeeks: 0
    )
    let spring = SemesterConfiguration(
        name: "2027 春", firstWeekSunday: "2027-02-28", teachingWeeks: 20, examWeeks: 0
    )
    let autumnStart = Semester.weekNumberOf(autumn.anchor()!)
    let springStart = Semester.weekNumberOf(spring.anchor()!)
    precondition(autumnStart == 1 && springStart == 27)
    let crossSemesterSaved = [
        "2026-08-30": time(50),
        "2026-09-06": time(40),
        "2027-02-28": time(30),
        "2027-03-07": time(20)
    ]
    let autumnCoverage = TimetableCoverage(
        weeks: autumnStart...(autumnStart + autumn.totalWeeks - 1),
        replacements: [:], saved: crossSemesterSaved
    )
    let springCoverage = TimetableCoverage(
        weeks: springStart...(springStart + spring.totalWeeks - 1),
        replacements: [:], saved: crossSemesterSaved
    )
    precondition(autumnCoverage.weeks.first?.number == 1 && autumnCoverage.weeks.first?.key == 1)
    precondition(springCoverage.weeks.first?.number == 1 && springCoverage.weeks.first?.key == 27)
    precondition(springCoverage.weeks.last?.number == 20 && springCoverage.weeks.last?.key == 46)
    precondition(autumnCoverage.weeks.first?.savedAt == time(40) && autumnCoverage.savedCount == 1)
    precondition(springCoverage.weeks.first?.savedAt == time(20) && springCoverage.savedCount == 1)
    precondition(springCoverage.weeks[0].sourceWeeks == Set([
        portalSunday("2027-02-28"), portalSunday("2027-03-07")
    ]))

    let historical = TimetableCoverage(weeks: -51...(-51), replacements: [:], saved: [:])
    precondition(historical.weeks.first?.number == 1 && historical.weeks.first?.key == -51)
    precondition(iso(historical.missing) == ["2025-08-31", "2025-09-07"])

    // A partly saved semester can contain the oldest week in a full cache.
    // Filling it once must not immediately evict another week of the same term.
    var crowded = Dictionary(uniqueKeysWithValues: (0..<TimetableCoverage.cacheLimit).map {
        (PortalDate.isoDay(Semester.weekStart(of: $0)), time(Double($0 + 1)))
    })
    let required = TimetableCoverage(weeks: 0...19, replacements: ["2026-08-24": "2025-09-01"], saved: crowded)
    precondition(iso(required.missing) == ["2025-08-31"])
    crowded["2025-08-31"] = time(200)
    let ordinary = TimetableCoverage.evictions(in: crowded, keeping: [])
    precondition(ordinary == ["2026-08-23"])
    let evicted = TimetableCoverage.evictions(in: crowded, keeping: required.sourceKeys)
    precondition(evicted == [PortalDate.isoDay(Semester.weekStart(of: 21))])
    for key in evicted { crowded[key] = nil }
    precondition(crowded.count == TimetableCoverage.cacheLimit)
    precondition(TimetableCoverage(weeks: 0...19, replacements: ["2026-08-24": "2025-09-01"], saved: crowded).savedCount == 20)

    print("PASS: timetable coverage, cross-year Sundays, replacements, partial/full saves and cross-semester keys")
}
