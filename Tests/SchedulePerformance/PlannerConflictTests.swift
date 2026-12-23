import Foundation

func runPlannerConflictTests() {
    func testMixedSourcesAndHalfOpenBoundaries() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!

        func localDate(_ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
            var components = DateComponents()
            components.timeZone = calendar.timeZone
            components.year = 2026
            components.month = 9
            components.day = day
            components.hour = hour
            components.minute = minute
            return calendar.date(from: components)!
        }

        func course(
            _ name: String,
            on date: Date,
            _ start: Int,
            _ end: Int,
            kind: String = "course",
            eventID: String? = nil,
            examID: String? = nil
        ) -> CourseOccurrence {
            CourseOccurrence(date: date, slot: CourseSlot(
                weekday: PlannerEvent.mondayBasedWeekday(date),
                startMinutes: start, endMinutes: end, name: name, room: "",
                kind: kind, eventID: eventID, examID: examID))
        }

        func system(
            _ id: String,
            _ title: String,
            start: Date,
            end: Date?,
            allDay: Bool = false,
            reminder: Bool = false
        ) -> SystemAgendaItem {
            SystemAgendaItem(id: id, title: title, date: start, end: end,
                             allDay: allDay, location: "", source: "", isReminder: reminder)
        }

        let event = PlannerEvent(
            id: "mine", name: "正在编辑", dateIso: "2026-09-28",
            startMinutes: 600, endMinutes: 660)
        let target = localDate(28)

        let courses = [
            course("正在编辑", on: target, 570, 630, kind: "custom", eventID: "mine"),
            course("线性代数", on: target, 630, 690),
            course("早课前段", on: target, 570, 630),
            course("高等数学", on: target, 600, 645),
            course("边界前", on: target, 540, 600),
            course("边界后", on: target, 660, 720),
            course("昨天的课", on: localDate(27), 600, 660),
            course("明天的课", on: localDate(29), 600, 660),
            course("别的本机日程", on: target, 615, 630, kind: "custom", eventID: "other"),
            course("已公布考试", on: target, 585, 615, kind: "exam", examID: "published"),
        ]

        let systemItems = [
            system("all-day", "全天日程", start: localDate(28, 10), end: localDate(28, 11), allDay: true),
            system("reminder", "提醒", start: localDate(28, 10), end: localDate(28, 11), reminder: true),
            system("open", "没有结束", start: localDate(28, 10), end: nil),
            system("overnight-in", "跨日夜间", start: localDate(27, 23, 30), end: localDate(28, 10, 30)),
            system("inside", "普通系统日程", start: localDate(28, 10, 20), end: localDate(28, 10, 50)),
            system("before", "边界系统前", start: localDate(28, 9), end: localDate(28, 10)),
            system("after", "边界系统后", start: localDate(28, 11), end: localDate(28, 12)),
            system("overnight-out", "次日跨日", start: localDate(28, 10, 50), end: localDate(29, 2)),
        ]

        let result = PlannerConflict.matches(
            event, courses: courses, system: systemItems, calendar: calendar)
        precondition(result == [
            "跨日夜间 · 09-27 23:30–09-28 10:30",
            "早课前段 · 09:30–10:30",
            "已公布考试 · 09:45–10:15",
            "高等数学 · 10:00–10:45",
            "别的本机日程 · 10:15–10:30",
            "普通系统日程 · 10:20–10:50",
            "线性代数 · 10:30–11:30",
            "次日跨日 · 09-28 10:50–09-29 02:00",
        ])
    }

    func testStableOrderingForEqualStarts() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!

        func localDate(_ day: Int, _ hour: Int, _ minute: Int) -> Date {
            var components = DateComponents()
            components.timeZone = calendar.timeZone
            components.year = 2026
            components.month = 9
            components.day = day
            components.hour = hour
            components.minute = minute
            return calendar.date(from: components)!
        }

        func course(_ name: String, _ start: Int, _ end: Int) -> CourseOccurrence {
            CourseOccurrence(date: localDate(28, 0, 0), slot: CourseSlot(
                weekday: 1, startMinutes: start, endMinutes: end, name: name, room: ""))
        }

        let event = PlannerEvent(
            id: "stable", name: "编辑", dateIso: "2026-09-28",
            startMinutes: 600, endMinutes: 660)
        let first = course("课程甲", 615, 645)
        let second = course("课程乙", 615, 630)
        let third = SystemAgendaItem(
            id: "system", title: "系统丙", date: localDate(28, 10, 15),
            end: localDate(28, 10, 45), allDay: false, location: "", source: "",
            isReminder: false)

        let result = PlannerConflict.matches(
            event, courses: [first, second], system: [third], calendar: calendar)
        precondition(result == [
            "课程甲 · 10:15–10:45",
            "课程乙 · 10:15–10:30",
            "系统丙 · 10:15–10:45",
        ])
    }

    func testUnpublishedExamStartsOnlyWithinCurrentPeriod() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!

        func localDate(_ hour: Int, _ minute: Int) -> Date {
            var components = DateComponents()
            components.timeZone = calendar.timeZone
            components.year = 2026
            components.month = 9
            components.day = 28
            components.hour = hour
            components.minute = minute
            return calendar.date(from: components)!
        }

        func exam(
            _ name: String,
            _ start: Int,
            _ end: Int,
            id: String? = nil
        ) -> CourseOccurrence {
            CourseOccurrence(date: localDate(0, 0), slot: CourseSlot(
                weekday: 1, startMinutes: start, endMinutes: end, name: name,
                room: "", kind: "exam", examID: id ?? (start == end ? "open-\(start)" : "published-\(start)")))
        }

        let event = PlannerEvent(
            id: "exam-edit", name: "编辑", dateIso: "2026-09-28",
            startMinutes: 600, endMinutes: 660)
        let courses = [
            exam("开始前的待定考试", 540, 540),
            exam("发布考试前段", 570, 615),
            exam("发布考试贴边前", 570, 600),
            exam("开考即冲突", 600, 600),
            exam("开考在时段内", 645, 645),
            exam("开考贴边后", 660, 660),
            exam("发布考试贴边后", 660, 690),
            exam("结束后的待定考试", 690, 690),
        ]

        let result = PlannerConflict.matches(event, courses: courses, system: [], calendar: calendar)
        precondition(result == [
            "发布考试前段 · 09:30–10:15",
            "开考即冲突 · 10:00 开始 · 结束待公布",
            "开考在时段内 · 10:45 开始 · 结束待公布",
        ])
    }

    func testMidnightEndAndCrossDayCourses() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!

        func localDate(_ day: Int, _ hour: Int, _ minute: Int) -> Date {
            var components = DateComponents()
            components.timeZone = calendar.timeZone
            components.year = 2026
            components.month = 9
            components.day = day
            components.hour = hour
            components.minute = minute
            return calendar.date(from: components)!
        }

        func course(_ name: String, day: Int, _ start: Int, _ end: Int) -> CourseOccurrence {
            let date = localDate(day, 0, 0)
            return CourseOccurrence(date: date, slot: CourseSlot(
                weekday: PlannerEvent.mondayBasedWeekday(date),
                startMinutes: start, endMinutes: end, name: name, room: ""))
        }

        let event = PlannerEvent(
            id: "late", name: "夜间编辑", dateIso: "2026-09-28",
            startMinutes: 1380, endMinutes: 1440)
        let courses = [
            course("前一日跨到零点", day: 27, 1410, 1440),
            course("贴边结束课程", day: 28, 1350, 1380),
            course("夜间课程", day: 28, 1410, 1425),
            course("跨零点课程", day: 28, 1410, 1440),
            course("次日零点课程", day: 29, 0, 30),
        ]
        let systemItems = [
            SystemAgendaItem(
                id: "cross", title: "跨零点系统", date: localDate(28, 22, 30),
                end: localDate(29, 0, 30), allDay: false, location: "", source: "",
                isReminder: false),
            SystemAgendaItem(
                id: "adjacent", title: "零点后系统", date: localDate(29, 0, 0),
                end: localDate(29, 1, 0), allDay: false, location: "", source: "",
                isReminder: false),
        ]

        let result = PlannerConflict.matches(
            event, courses: courses, system: systemItems, calendar: calendar)
        precondition(result == [
            "跨零点系统 · 09-28 22:30–09-29 00:30",
            "夜间课程 · 23:30–23:45",
            "跨零点课程 · 09-28 23:30–09-29 00:00",
        ])

        let afterMidnight = PlannerConflict.matches(
            PlannerEvent(id: "next", name: "次日零点", dateIso: "2026-09-29",
                         startMinutes: 0, endMinutes: 30),
            courses: [course("夜间课程", day: 28, 1410, 1440)],
            system: [systemItems[0]], calendar: calendar)
        precondition(afterMidnight == [
            "跨零点系统 · 09-28 22:30–09-29 00:30",
        ])
    }

    func testCalendarAlignmentAndInvalidInputs() {
        var losAngeles = Calendar(identifier: .gregorian)
        losAngeles.timeZone = TimeZone(identifier: "America/Los_Angeles")!

        func laDate(_ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
            var components = DateComponents()
            components.timeZone = losAngeles.timeZone
            components.year = 2026
            components.month = month
            components.day = day
            components.hour = hour
            components.minute = minute
            return losAngeles.date(from: components)!
        }

        let event = PlannerEvent(
            id: "zone", name: "时区编辑", dateIso: "2026-11-01",
            startMinutes: 540, endMinutes: 600)
        let courseOccurrence = CourseOccurrence(
            date: laDate(11, 1, 12), slot: CourseSlot(
                weekday: PlannerEvent.mondayBasedWeekday(laDate(11, 1, 12)),
                startMinutes: 570, endMinutes: 585, name: "时区课程", room: ""))
        let previousDay = CourseOccurrence(
            date: laDate(10, 31, 12), slot: CourseSlot(
                weekday: PlannerEvent.mondayBasedWeekday(laDate(10, 31, 12)),
                startMinutes: 570, endMinutes: 585, name: "昨日课程", room: ""))
        let systemItem = SystemAgendaItem(
            id: "zone-system", title: "时区系统", date: laDate(11, 1, 9, 15),
            end: laDate(11, 1, 9, 30), allDay: false, location: "", source: "",
            isReminder: false)

        let aligned = PlannerConflict.matches(
            event, courses: [previousDay, courseOccurrence],
            system: [systemItem], calendar: losAngeles)
        precondition(aligned == [
            "时区系统 · 09:15–09:30",
            "时区课程 · 09:30–09:45",
        ])

        let invalidEventCases = [
            PlannerEvent(id: "bad-date", name: "坏日期", dateIso: "2026-09-31",
                         startMinutes: 600, endMinutes: 660),
            PlannerEvent(id: "short-date", name: "短日期", dateIso: "2026-9-28",
                         startMinutes: 600, endMinutes: 660),
            PlannerEvent(id: "bad-start", name: "坏开始", dateIso: "2026-09-28",
                         startMinutes: 1440, endMinutes: 1500),
            PlannerEvent(id: "bad-end", name: "坏结束", dateIso: "2026-09-28",
                         startMinutes: 600, endMinutes: 600),
            PlannerEvent(id: "overflow-end", name: "超界结束", dateIso: "2026-09-28",
                         startMinutes: 600, endMinutes: 1441),
        ]
        let busySystem = SystemAgendaItem(
            id: "busy", title: "忙", date: laDate(9, 28, 10), end: laDate(9, 28, 11),
            allDay: false, location: "", source: "", isReminder: false)
        for invalid in invalidEventCases {
            precondition(PlannerConflict.matches(
                invalid, courses: [courseOccurrence], system: [busySystem],
                calendar: losAngeles).isEmpty)
        }

        let valid = PlannerEvent(
            id: "valid", name: "有效", dateIso: "2026-09-28",
            startMinutes: 600, endMinutes: 660)
        let invalidCourses = [
            CourseOccurrence(date: laDate(9, 28), slot: CourseSlot(
                weekday: 1, startMinutes: -1, endMinutes: 620, name: "负开始", room: "")),
            CourseOccurrence(date: laDate(9, 28), slot: CourseSlot(
                weekday: 1, startMinutes: 1440, endMinutes: 1500, name: "超界开始", room: "")),
            CourseOccurrence(date: laDate(9, 28), slot: CourseSlot(
                weekday: 1, startMinutes: 600, endMinutes: 600, name: "零长度", room: "")),
            CourseOccurrence(date: laDate(9, 28), slot: CourseSlot(
                weekday: 1, startMinutes: 600, endMinutes: 2101, name: "超过一天", room: "")),
        ]
        let invalidSystem = [
            SystemAgendaItem(id: "zero", title: "零长度系统", date: laDate(9, 28, 10),
                             end: laDate(9, 28, 10), allDay: false, location: "",
                             source: "", isReminder: false),
            SystemAgendaItem(id: "reverse", title: "倒序系统", date: laDate(9, 28, 11),
                             end: laDate(9, 28, 10), allDay: false, location: "",
                             source: "", isReminder: false),
        ]
        precondition(PlannerConflict.matches(
            valid, courses: invalidCourses, system: invalidSystem,
            calendar: losAngeles).isEmpty)
    }

    func testNameNormalization() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!

        func localDate(_ hour: Int, _ minute: Int) -> Date {
            var components = DateComponents()
            components.timeZone = calendar.timeZone
            components.year = 2026
            components.month = 9
            components.day = 28
            components.hour = hour
            components.minute = minute
            return calendar.date(from: components)!
        }

        let event = PlannerEvent(
            id: "names", name: "编辑", dateIso: "2026-09-28",
            startMinutes: 600, endMinutes: 660)
        let courseOccurrence = CourseOccurrence(
            date: localDate(0, 0), slot: CourseSlot(
                weekday: 1, startMinutes: 600, endMinutes: 630,
                name: "  数据\n结构  ", room: ""))
        let unnamedSystem = SystemAgendaItem(
            id: "unnamed", title: " \n ", date: localDate(10, 30),
            end: localDate(11, 0), allDay: false, location: "", source: "",
            isReminder: false)

        let result = PlannerConflict.matches(
            event, courses: [courseOccurrence], system: [unnamedSystem],
            calendar: calendar)
        precondition(result == [
            "数据 结构 · 10:00–10:30",
            "系统日程 · 10:30–11:00",
        ])
    }

    testMixedSourcesAndHalfOpenBoundaries()
    testStableOrderingForEqualStarts()
    testUnpublishedExamStartsOnlyWithinCurrentPeriod()
    testMidnightEndAndCrossDayCourses()
    testCalendarAlignmentAndInvalidInputs()
    testNameNormalization()
    print("PASS: planner conflicts")
}