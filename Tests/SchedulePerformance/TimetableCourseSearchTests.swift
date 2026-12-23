import Foundation

func testTimetableCourseSearch() {
    let autumn = SemesterConfiguration(
        name: "2026–2027 秋季学期", firstWeekSunday: "2026-08-30", teachingWeeks: 20, examWeeks: 0
    )
    let spring = SemesterConfiguration(
        name: "2026–2027 春季学期", firstWeekSunday: "2027-02-28", teachingWeeks: 20, examWeeks: 0
    )
    let timeline = ScheduleTimeline(personal: [autumn, spring], school: [])
    let today = PortalDate.day("2026-12-23")!

    func course(
        _ iso: String, _ start: Int, _ end: Int, _ name: String,
        room: String = "", teacher: String = "", kind: String = "course",
        eventID: String? = nil, examID: String? = nil, weekday: Int? = nil
    ) -> CourseOccurrence {
        let date = PortalDate.day(iso)!
        return CourseOccurrence(date: date, slot: CourseSlot(
            weekday: weekday ?? PlannerEvent.mondayBasedWeekday(date),
            startMinutes: start, endMinutes: end, name: name, room: room,
            teacher: teacher, kind: kind, eventID: eventID, examID: examID
        ))
    }

    let autumnMath = course("2026-12-22", 630, 675, "高等数学", room: "A101", teacher: "张老师")
    let adjustedMath = course(
        "2026-12-24", 510, 555, "高等数学", room: "A101", teacher: "张老师", weekday: 1
    )
    let springMath = course("2027-03-01", 540, 585, "高等数学", room: "A101", teacher: "张老师")
    let todayOther = course("2026-12-23", 480, 525, "程序设计", room: "Lab-3B", teacher: "Dr. Alice")
    let mergeFirst = course("2026-12-23", 840, 885, "数据结构", room: "R101", teacher: "赵老师")
    let mergeSecond = course("2026-12-23", 895, 940, "数据结构", room: "R101", teacher: "赵老师")
    let gapCourse = course("2027-02-22", 600, 645, "假期课程")
    let springSunday = course("2027-07-18", 660, 705, "周日课程", room: "S101", teacher: "陈老师")
    let anchorSunday = course("2027-02-28", 660, 705, "边界周日")
    let selfStudy = course("2026-12-25", 960, 1005, "自习课程")

    let excluded = [
        course("2026-12-23", 510, 555, "机密考试", kind: "exam", examID: "EXAM-SECRET"),
        course("2026-12-23", 565, 610, "伪装考试", examID: "EXAM-SECRET"),
        course("2026-12-23", 630, 675, "本机日程", kind: "custom", eventID: "LOCAL-SECRET"),
        course("2026-12-23", 685, 730, "伪装日程", eventID: "LOCAL-SECRET"),
        course("2026-12-23", 840, 885, "大小写类型", kind: "Course"),
        course("2026-12-23", -1, 45, "异常时间"),
        course("2026-12-23", 510, 510, "零时长"),
        course("2026-12-23", 0, 3000, "超长时间"),
        course("2026-12-23", 960, 1005, " \n\t"),
        CourseOccurrence(
            date: Date(timeIntervalSinceReferenceDate: .nan),
            slot: CourseSlot(weekday: 3, startMinutes: 510, endMinutes: 555, name: "异常日期", room: "")
        ),
        CourseOccurrence(
            date: Date(timeIntervalSinceReferenceDate: 1e15),
            slot: CourseSlot(weekday: 3, startMinutes: 510, endMinutes: 555, name: "异常极值日期", room: "")
        )
    ]

    let fixture = [
        autumnMath, adjustedMath, springMath, todayOther,
        mergeFirst, mergeSecond, mergeFirst, gapCourse,
        springSunday, anchorSunday, selfStudy
    ] + excluded
    let search = TimetableCourseSearch(courses: fixture, timeline: timeline, today: today)
    let all = search.matches("")

    precondition(all.count == 9, "Empty query must return every valid merged course only")
    precondition(search.matches(" \t\n\u{3000}").map(\.occurrence) == all.map(\.occurrence))

    let math = search.matches("高等数学 张老师 a101")
    precondition(math.map(\.occurrence) == [adjustedMath, springMath, autumnMath])
    precondition(math.map(\.term) == [autumn.name, spring.name, autumn.name])
    precondition(search.matches("高等数学 秋季学期").map(\.occurrence) == [adjustedMath, autumnMath])
    precondition(search.matches("高等数学 2027-03-01 春季学期 张老师 Ａ１０１")
        == [.init(occurrence: springMath, term: spring.name)])

    // A makeup uses the displayed target date, not its original weekday or date.
    precondition(search.matches("高等数学 2026-12-24 A101").map(\.occurrence) == [adjustedMath])
    precondition(search.matches("高等数学 2026-12-21").isEmpty)

    let fullWidth = search.matches("ＤＲ．　ＡＬＩＣＥ　ＬＡＢ－３Ｂ　２０２６－１２－２３")
    precondition(fullWidth == [.init(occurrence: todayOther, term: autumn.name)])
    precondition(search.matches("DR. ALICE LAB-3B 2026-12-23") == fullWidth)
    precondition(search.matches("高等数学\t张老师\n2026-12-24").count == 1)
    precondition(search.matches("高等数学 张老师 不存在").isEmpty)

    let merged = search.matches("数据结构 赵老师")
    precondition(search.matches("数据结构").count == 1 && merged.count == 1)
    precondition(merged.first?.occurrence.slot.startMinutes == 840)
    precondition(merged.first?.occurrence.slot.endMinutes == 940)

    // Sunday membership follows the displayed week; a missing term still keeps the course.
    let sundayHits = search.matches("周日课程 2027-07-18")
    let anchorHits = search.matches("边界周日 2027-02-28")
    let gapHits = search.matches("假期课程")
    precondition(sundayHits.count == 1 && sundayHits[0].term == spring.name)
    precondition(anchorHits.count == 1 && anchorHits[0].occurrence == anchorSunday && anchorHits[0].term == nil)
    precondition(gapHits.count == 1 && gapHits[0].occurrence == gapCourse && gapHits[0].term == nil)

    for name in ["机密考试", "伪装考试", "本机日程", "伪装日程", "大小写类型",
                 "异常时间", "零时长", "超长时间", "异常日期", "异常极值日期", "EXAM-SECRET", "LOCAL-SECRET"] {
        precondition(search.matches(name).isEmpty, "Excluded course leaked: \(name)")
    }

    let ordering = [
        course("2026-12-21", 900, 945, "ORDER-旧日"),
        course("2026-12-22", 840, 885, "ORDER-昨天晚"),
        course("2026-12-22", 480, 525, "ORDER-昨天早"),
        course("2026-12-23", 1080, 1125, "ORDER-今天晚"),
        course("2026-12-23", 480, 525, "ORDER-今天早"),
        course("2026-12-24", 540, 585, "ORDER-明天"),
        course("2026-12-23", 720, 765, "ORDER-并列B"),
        course("2026-12-23", 720, 765, "ORDER-并列A")
    ]
    let orderSearch = TimetableCourseSearch(courses: ordering, timeline: timeline, today: today)
    let ordered = orderSearch.matches("order")
    precondition(ordered.map(\.occurrence.slot.name) == [
        "ORDER-今天早", "ORDER-并列A", "ORDER-并列B", "ORDER-今天晚",
        "ORDER-明天", "ORDER-昨天早", "ORDER-昨天晚", "ORDER-旧日"
    ])
    precondition(TimetableCourseSearch(courses: ordering.reversed(), timeline: timeline, today: today)
        .matches("ORDER") == ordered)
    let evening = Semester.calendar.date(byAdding: .hour, value: 20, to: today)!
    precondition(TimetableCourseSearch(courses: ordering, timeline: timeline, today: evening)
        .matches("") == ordered)

    print("PASS: timetable course search terms, Sundays, ordering, makeups, privacy and multi-word matching")
}
