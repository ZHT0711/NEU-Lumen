import Foundation

func runScheduleTimelineTests() {
    func key(_ dayText: String) -> Int { Semester.displayWeekNumber(containing: day(dayText)) }
    let table = ScheduleTimeline(personal: [], school: [])
    func number(_ dayText: String) -> Int? {
        let week = key(dayText)
        return table.period(at: week)?.number(at: week)
    }
    precondition(number("2025-09-01") == 1 && number("2026-01-18") == 20)
    precondition(number("2026-01-19") == nil && number("2026-03-01") == nil)
    precondition(number("2026-03-02") == 1 && number("2026-07-19") == 20)
    precondition(number("2026-07-20") == nil && number("2026-08-30") == nil)
    precondition(number("2026-08-31") == 1 && number("2027-01-17") == 20)
    precondition(number("2027-01-18") == nil && number("2027-02-28") == nil)
    precondition(number("2027-03-01") == 1 && number("2027-07-18") == 20)
    precondition(number("2027-07-19") == nil && number("2028-01-01") == nil)
    precondition(table.periods.count == 4)
    precondition(table.breakName(at: key("2027-02-01")) == "寒假")
    precondition(table.breakName(at: key("2027-08-09")) == "暑假")
    precondition(table.breakName(at: key("2028-01-01")) == nil)
    precondition(table.period(at: key("2026-12-28"))?.isExam(at: key("2026-12-28")) == false)
    // A new academic year must not change previous/next or move a Sunday course to Monday.
    for start in ["2025-08-31", "2026-01-18", "2026-08-30", "2027-01-17", "2027-02-28", "2027-07-18"] {
        let sunday = day(start)
        let monday = Calendar.current.date(byAdding: .day, value: 1, to: sunday)!
        let current = key(start)
        precondition(Semester.displayWeekNumber(containing: monday) == current + 1)
        precondition(Semester.weekStart(of: current + 1) == sunday)
        precondition(Semester.displayDate(in: current, matching: sunday) == sunday)
        precondition(Semester.displayDate(in: current + 1, matching: monday) == monday)
    }
    let spring = AcademicTerm(code: "s", name: "教务春季", current: true)
    let fall = AcademicTerm(code: "f", name: "教务秋季", current: false)
    func official(_ term: AcademicTerm, _ start: String?, _ end: String?) -> ScheduleTimeline.Period? {
        .init(term: term, calendar: AcademicCalendarDetails(termCode: term.code, startDate: start,
                                                           endDate: end, holidays: []))
    }
    let first = official(fall, "2026-08-30", "2027-01-16")!
    let second = official(spring, "2027-03-01", "2027-07-18")!
    precondition(first.weeks.count == 20 && second.weeks.count == 20)
    precondition(first.number(at: key("2026-08-30")) == nil)
    precondition(second.number(at: key("2027-07-18")) == 20)
    precondition(official(spring, nil, "2027-03-01") == nil)
    precondition(official(spring, "2027-02-29", "2027-07-01") == nil)
    precondition(official(spring, "2027-09-01", "2027-07-01") == nil)
    precondition(official(spring, "2027-02-01", "2030-09-01") == nil)
    precondition(ScheduleTimeline.Period(term: fall, calendar: .init(termCode: "s", startDate: "2027-03-01",
        endDate: "2027-07-18", holidays: [])) == nil)
    let personal = SemesterConfiguration(name: "个人春季", firstWeekSunday: "2027-03-07", teachingWeeks: 16, examWeeks: 2)
    let merged = ScheduleTimeline(personal: [personal], school: [second, first])
    precondition(merged.periods.count == 4, "A calibration replaces duplicate semester choices")
    precondition(merged.period(at: key("2026-12-28"))?.name == "教务秋季")
    precondition(merged.period(at: key("2027-03-08"))?.name == "个人春季")
    precondition(merged.period(at: key("2027-03-01")) == nil, "Week one must not appear twice")
    precondition(merged.period(at: key("2027-06-28"))?.isExam(at: key("2027-06-28")) == true)
    precondition(merged.schoolTerms(at: key("2027-03-01")) == ["s"], "Personal changes must not alter exam routing")
    precondition(merged.schoolTerms(at: key("2027-01-24")).isEmpty)
    precondition(merged.schoolTerms(at: key("2026-09-01")) == ["f"])
    let crossover = official(spring, "2027-01-15", "2027-04-20")!
    let shared = ScheduleTimeline(personal: [], school: [crossover, first])
    precondition(Set(shared.schoolTerms(at: key("2027-01-11"))) == ["s", "f"])
    precondition(Set(shared.schoolTerms(at: key("2027-01-18"))) == ["s"])
    let summer = SemesterConfiguration(name: "暑期实践", firstWeekSunday: "2027-07-25", teachingWeeks: 3, examWeeks: 0)
    let extra = ScheduleTimeline(personal: [summer], school: [])
    precondition(extra.periods.count == 5 && extra.period(at: key("2027-08-02"))?.number(at: key("2027-08-02")) == 2)
    precondition(extra.breakName(at: key("2027-08-02")) == nil)
    precondition(merged.label(at: key("2027-03-08"), reportedWeek: "9").compact == "第1周")
    precondition(merged.label(at: key("2027-06-28"), reportedWeek: nil).exam)
    precondition(table.label(at: key("2026-12-28"), reportedWeek: "17").compact == "第17周")
    precondition(table.label(at: key("2026-12-28"), reportedWeek: "0").compact == "校历第18周")
    precondition(table.label(at: key("2029-12-28"), reportedWeek: nil).compact == "周次待确认")
    precondition(table.label(at: key("2027-02-01"), reportedWeek: nil).home == "寒假")
    let longSpring = official(spring, "2027-02-28", "2027-08-28")!
    let school = ScheduleTimeline(personal: [], school: [longSpring])
    precondition(school.label(at: key("2027-08-01"), reportedWeek: nil).compact == "暑假")
    precondition(school.period(at: key("2027-03-01"))?.weeks == second.weeks,
                 "An official 26-week calendar should not add six teaching weeks to navigation or calibration")
    precondition(school.period(at: key("2027-08-01")) == nil)
    precondition(school.schoolTerms(at: key("2027-08-01")) == [spring.code],
                 "The full academic date range still routes summer exams")
    let summerTerm = official(fall, "2027-07-25", "2027-08-14")!
    let summerTable = ScheduleTimeline(personal: [], school: [longSpring, summerTerm])
    precondition(summerTable.label(at: key("2027-07-26"), reportedWeek: nil).compact == "校历第1周")
    precondition(summerTable.schoolTerms(at: key("2027-07-26")) == [spring.code, fall.code])
    let unknownYear = official(fall, "2030-09-01", "2031-03-01")!
    precondition(ScheduleTimeline(personal: [], school: [unknownYear]).period(at: key("2031-02-10"))?.weeks.count == 26)
    let archive = ScheduleTimeline.SavedCalendar(name: "往年秋季", startDate: "2030-09-01", endDate: "2031-03-01")
    let restored = try! JSONDecoder().decode(ScheduleTimeline.SavedCalendar.self, from: JSONEncoder().encode(archive))
    let offline = ScheduleTimeline(personal: [], school: [], saved: [restored])
    precondition(offline.period(at: key("2031-01-10"))?.source == .saved)
    precondition(offline.schoolTerms(at: key("2031-01-10")).isEmpty, "An offline shortcut cannot authorize exam reads")
    precondition(ScheduleTimeline(personal: [], school: [unknownYear], saved: [restored]).periods ==
                 ScheduleTimeline(personal: [], school: [unknownYear]).periods, "Fresh dates replace an offline shortcut")
    let invalid = ScheduleTimeline.SavedCalendar(name: "bad", startDate: "2030-02-29", endDate: "2030-07-11")
    precondition(ScheduleTimeline(personal: [], school: [], saved: [invalid]).periods == table.periods)
    let old = AcademicTerm(code: "t", name: "2022-2023 学年", current: false)
    let many = [spring, fall, AcademicTerm(code: "z", name: "其他", current: false), old]
    let candidates = ScheduleTimeline.calendarsToRead(terms: many, week: key("2022-10-01"), today: key("2026-09-02"))
    precondition(candidates.count == 3 && candidates.first == old)
    let mixed = ScheduleTimeline.calendarsToRead(terms: many, week: key("2022-10-01"), today: 1,
                                                known: ["z"])
    precondition(mixed.count == 3 && mixed.first?.code == "z" && mixed.contains(old))
    let allKnown = ScheduleTimeline.calendarsToRead(terms: many, week: 1, today: 1,
                                                   known: Set(many.map(\.code)))
    precondition(allKnown == many, "Do not drop an authorized, overlapping term to make space for a guess")
    let winter = AcademicTerm(code: "a", name: "2024–2025 学年秋季", current: false)
    let nearby = ["2025–2026 学年春季", "2025–2026 学年秋季", "2025–2026 暑期"].enumerated().map {
        AcademicTerm(code: String($0.offset), name: $0.element, current: $0.offset == 0)
    }
    let january = ScheduleTimeline.calendarsToRead(terms: nearby + [winter], week: key("2025-01-06"), today: key("2026-05-11"))
    precondition(january.first == winter, "January belongs to the academic year that began in the previous year")
    let autumnOnly = AcademicTerm(code: "b", name: "2024 秋", current: false)
    precondition(ScheduleTimeline.calendarsToRead(terms: nearby + [autumnOnly], week: key("2025-01-06"), today: 1).contains(autumnOnly))
    precondition(ScheduleTimeline.calendarsToRead(terms: [], week: 1, today: 1).isEmpty)
    print("PASS: multi-semester navigation, civil weeks, breaks, authority, overlapping exam scopes")
}
