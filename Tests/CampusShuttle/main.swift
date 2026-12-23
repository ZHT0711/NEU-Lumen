import Foundation

let utc = TimeZone(secondsFromGMT: 0)!
let beijing = TimeZone(identifier: "Asia/Shanghai")!

func instant(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int,
             _ second: Int = 0, in timeZone: TimeZone) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    return calendar.date(from: DateComponents(year: year, month: month, day: day,
                                               hour: hour, minute: minute, second: second))!
}

func utcDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int,
             _ second: Int = 0) -> Date {
    instant(year, month, day, hour, minute, second, in: utc)
}

func beijingDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int,
                 _ second: Int = 0) -> Date {
    instant(year, month, day, hour, minute, second, in: beijing)
}

func expectedTimes(for campus: Campus) -> [(hour: Int, minute: Int)] {
    switch campus {
    case .hunnan:
        return [(8, 0), (13, 30), (17, 30)]
    case .nanhu:
        return [(11, 30), (16, 30), (21, 10)]
    }
}

precondition(CampusShuttle.source.absoluteString == "https://hnxqgwh.neu.edu.cn/xsbc/list.htm")
precondition(CampusShuttle.calendar.identifier == .gregorian)
precondition(CampusShuttle.calendar.timeZone.identifier == "Asia/Shanghai")
precondition(CampusShuttle.stop(from: .hunnan) == "学生第一宿舍东侧学生班车站点")
precondition(CampusShuttle.stop(from: .nanhu) == "图书馆北广场")
precondition(CampusShuttle.origin(in: "浑南校车") == .hunnan)
precondition(CampusShuttle.origin(in: "南湖 校车") == .nanhu)
precondition(CampusShuttle.origin(in: "南湖到浑南班车") == .nanhu)
precondition(CampusShuttle.origin(in: "浑南到南湖 校车") == .hunnan)
precondition(CampusShuttle.origin(in: "学生班车") == nil)

let sampleDay = beijingDate(2026, 1, 15, 12, 0)
let expectedHunnan = [beijingDate(2026, 1, 15, 8, 0),
                      beijingDate(2026, 1, 15, 13, 30),
                      beijingDate(2026, 1, 15, 17, 30)]
let expectedNanhu = [beijingDate(2026, 1, 15, 11, 30),
                     beijingDate(2026, 1, 15, 16, 30),
                     beijingDate(2026, 1, 15, 21, 10)]
precondition(CampusShuttle.departures(from: .hunnan, on: sampleDay) == expectedHunnan)
precondition(CampusShuttle.departures(from: .nanhu, on: sampleDay) == expectedNanhu)
precondition(expectedHunnan.map(CampusShuttle.time) == ["08:00", "13:30", "17:30"])
precondition(expectedNanhu.map(CampusShuttle.time) == ["11:30", "16:30", "21:10"])
precondition(CampusShuttle.time(utcDate(2026, 12, 31, 16, 5)) == "00:05")
precondition(CampusShuttle.time(utcDate(2026, 1, 1, 15, 59)) == "23:59")

for campus in Campus.allCases {
    let day = beijingDate(2026, 4, 10, 12, 0)
    let times = expectedTimes(for: campus)
    let actual = CampusShuttle.departures(from: campus, on: day)
    precondition(actual.count == times.count)
    precondition(actual == times.map { beijingDate(2026, 4, 10, $0.hour, $0.minute) })

    for (index, time) in times.enumerated() {
        let departure = beijingDate(2026, 4, 10, time.hour, time.minute)
        let expectedNext: Date
        if index + 1 < times.count {
            let following = times[index + 1]
            expectedNext = beijingDate(2026, 4, 10, following.hour, following.minute)
        } else {
            let first = times[0]
            expectedNext = beijingDate(2026, 4, 11, first.hour, first.minute)
        }
        precondition(CampusShuttle.next(from: campus, after: departure.addingTimeInterval(-1)) == departure)
        precondition(CampusShuttle.next(from: campus, after: departure) == expectedNext)
        precondition(CampusShuttle.next(from: campus, after: departure.addingTimeInterval(1)) == expectedNext)
    }

    let first = times[0]
    precondition(CampusShuttle.next(from: campus, after: beijingDate(2026, 4, 10, 0, 0)) ==
                 beijingDate(2026, 4, 10, first.hour, first.minute))
}

precondition(CampusShuttle.next(from: .hunnan, after: beijingDate(2026, 1, 31, 18, 0)) ==
             beijingDate(2026, 2, 1, 8, 0))
precondition(CampusShuttle.next(from: .nanhu, after: beijingDate(2026, 1, 31, 21, 11)) ==
             beijingDate(2026, 2, 1, 11, 30))
precondition(CampusShuttle.next(from: .hunnan, after: beijingDate(2028, 2, 29, 17, 31)) ==
             beijingDate(2028, 3, 1, 8, 0))
precondition(CampusShuttle.next(from: .hunnan, after: beijingDate(2026, 12, 31, 17, 30)) ==
             beijingDate(2027, 1, 1, 8, 0))
precondition(CampusShuttle.next(from: .nanhu, after: beijingDate(2026, 12, 31, 21, 10, 1)) ==
             beijingDate(2027, 1, 1, 11, 30))
precondition(CampusShuttle.next(from: .hunnan, after: utcDate(2026, 12, 31, 20, 0)) ==
             beijingDate(2027, 1, 1, 8, 0))
precondition(CampusShuttle.departures(from: .nanhu, on: utcDate(2026, 12, 31, 20, 0)) ==
             [beijingDate(2027, 1, 1, 11, 30),
              beijingDate(2027, 1, 1, 16, 30),
              beijingDate(2027, 1, 1, 21, 10)])

let supportedReminderLeads = [5, 10, 15, 20, 30, 45, 60]
precondition(CampusShuttle.reminderLeads == supportedReminderLeads)
let unsupportedReminderLeads = [Int.min, -60, -5, 0, 1, 4, 6, 9, 11, 14, 16, 19, 21,
                                29, 31, 44, 46, 59, 61, 120, Int.max]
let reminderNow = beijingDate(2026, 4, 10, 6, 0)

for campus in Campus.allCases {
    let times = expectedTimes(for: campus)
    let destination: Campus = campus == .hunnan ? .nanhu : .hunnan
    let firstDeparture = beijingDate(2026, 4, 10, times[0].hour, times[0].minute)
    var stableID: String?

    for lead in supportedReminderLeads {
        let optionalReminder = CampusShuttle.reminder(from: campus, departure: firstDeparture,
                                                      leadMinutes: lead, now: reminderNow)
        precondition(optionalReminder != nil)
        let reminder = optionalReminder!
        let expectedFireAt = firstDeparture.addingTimeInterval(-Double(lead * 60))
        precondition(reminder.fireAt == expectedFireAt)
        precondition(reminder.id.hasPrefix("shuttle."))
        precondition(reminder.id == CampusShuttle.reminderID(from: campus, departure: firstDeparture))
        precondition(reminder.id.contains(campus.rawValue))
        precondition(reminder.title == "班车出发提醒")
        precondition(reminder.body.contains(campus.title))
        precondition(reminder.body.contains(destination.title))
        precondition(reminder.body.contains("北京时间 \(CampusShuttle.time(firstDeparture))"))
        precondition(reminder.body.contains(CampusShuttle.stop(from: campus)))
        precondition(reminder.body.contains("以校方公告为准"))

        if let stableID {
            precondition(reminder.id == stableID)
        } else {
            stableID = reminder.id
        }
    }

    for lead in unsupportedReminderLeads {
        precondition(CampusShuttle.reminder(from: campus, departure: firstDeparture,
                                            leadMinutes: lead, now: reminderNow) == nil)
    }

    for time in times {
        let departure = beijingDate(2026, 4, 10, time.hour, time.minute)
        let reminder = CampusShuttle.reminder(from: campus, departure: departure,
                                              leadMinutes: 15,
                                              now: departure.addingTimeInterval(-3600))
        precondition(reminder != nil)
        precondition(reminder?.body.contains("北京时间 \(CampusShuttle.time(departure))") == true)

        precondition(CampusShuttle.reminder(from: campus, departure: departure.addingTimeInterval(1),
                                            leadMinutes: 15, now: reminderNow) == nil)
        precondition(CampusShuttle.reminder(from: campus, departure: departure.addingTimeInterval(-1),
                                            leadMinutes: 15, now: reminderNow) == nil)
        precondition(CampusShuttle.reminder(from: campus, departure: departure.addingTimeInterval(0.001),
                                            leadMinutes: 15, now: reminderNow) == nil)
        precondition(CampusShuttle.reminder(from: campus, departure: departure.addingTimeInterval(60),
                                            leadMinutes: 15, now: reminderNow) == nil)
    }
}

let hunnanMorning = beijingDate(2026, 4, 10, 8, 0)
let hunnanThirty = CampusShuttle.reminder(from: .hunnan, departure: hunnanMorning,
                                          leadMinutes: 30, now: reminderNow)!
let hunnanFive = CampusShuttle.reminder(from: .hunnan, departure: hunnanMorning,
                                        leadMinutes: 5, now: reminderNow)!
precondition(hunnanThirty.id == hunnanFive.id)
precondition(hunnanThirty.fireAt != hunnanFive.fireAt)
precondition(hunnanThirty.id == "shuttle.hunnan.20260410.0800")
precondition(hunnanThirty.body.contains("浑南校区"))
precondition(hunnanThirty.body.range(of: "浑南校区")!.lowerBound <
             hunnanThirty.body.range(of: "南湖校区")!.lowerBound)

let sameScheduleNextDay = beijingDate(2026, 4, 11, 8, 0)
let hunnanNextDay = CampusShuttle.reminder(from: .hunnan, departure: sameScheduleNextDay,
                                           leadMinutes: 30, now: reminderNow)!
precondition(hunnanNextDay.id != hunnanThirty.id)
precondition(hunnanNextDay.id == "shuttle.hunnan.20260411.0800")
precondition(hunnanNextDay.body.contains("北京时间 08:00"))

let nanhuMorning = beijingDate(2026, 4, 10, 11, 30)
let nanhuReminder = CampusShuttle.reminder(from: .nanhu, departure: nanhuMorning,
                                           leadMinutes: 30, now: reminderNow)!
precondition(nanhuReminder.id == "shuttle.nanhu.20260410.1130")
precondition(nanhuReminder.id != hunnanThirty.id)
precondition(nanhuReminder.body.contains("南湖校区"))
precondition(nanhuReminder.body.range(of: "南湖校区")!.lowerBound <
             nanhuReminder.body.range(of: "浑南校区")!.lowerBound)
precondition(nanhuReminder.body.contains("图书馆北广场"))
precondition(CampusShuttle.reminder(from: .nanhu, departure: hunnanMorning,
                                    leadMinutes: 30, now: reminderNow) == nil)

let reminderFireAt = hunnanMorning.addingTimeInterval(-15 * 60)
precondition(CampusShuttle.reminder(from: .hunnan, departure: hunnanMorning,
                                    leadMinutes: 15,
                                    now: reminderFireAt.addingTimeInterval(-1)) != nil)
precondition(CampusShuttle.reminder(from: .hunnan, departure: hunnanMorning,
                                    leadMinutes: 15, now: reminderFireAt) == nil)
precondition(CampusShuttle.reminder(from: .hunnan, departure: hunnanMorning,
                                    leadMinutes: 15,
                                    now: reminderFireAt.addingTimeInterval(1)) == nil)
precondition(CampusShuttle.reminder(from: .hunnan, departure: hunnanMorning,
                                    leadMinutes: 15,
                                    now: hunnanMorning.addingTimeInterval(-1)) == nil)
precondition(CampusShuttle.reminder(from: .hunnan, departure: hunnanMorning,
                                    leadMinutes: 15, now: hunnanMorning) == nil)
precondition(CampusShuttle.reminder(from: .hunnan, departure: hunnanMorning,
                                    leadMinutes: 15,
                                    now: hunnanMorning.addingTimeInterval(1)) == nil)

let originalDefaultTimeZone = NSTimeZone.default
NSTimeZone.default = TimeZone(identifier: "America/Los_Angeles")!
let losAngelesReminder = CampusShuttle.reminder(from: .hunnan, departure: hunnanMorning,
                                               leadMinutes: 30, now: reminderNow)
NSTimeZone.default = TimeZone(identifier: "Pacific/Kiritimati")!
let kiritimatiReminder = CampusShuttle.reminder(from: .hunnan, departure: hunnanMorning,
                                               leadMinutes: 30, now: reminderNow)
NSTimeZone.default = originalDefaultTimeZone
precondition(losAngelesReminder == hunnanThirty)
precondition(kiritimatiReminder == hunnanThirty)
precondition(CampusShuttle.reminderID(from: .hunnan, departure: hunnanMorning) == hunnanThirty.id)

print("CampusShuttle: both directions, all departures, exact-time rollover, month/year boundaries, and fixed-offset display passed")
print("CampusShuttle reminders: exact departures, lead windows, stable IDs, fixed Beijing time, and notification copy passed")
