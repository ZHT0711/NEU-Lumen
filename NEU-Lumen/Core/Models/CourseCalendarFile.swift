import Foundation

enum CourseCalendarFile {
    static func data(for courses: [CourseOccurrence], includeTeacher: Bool = false,
                     generatedAt: Date = Date()) -> Data? {
        guard !courses.isEmpty, let stamp = utcStamp(generatedAt) else { return nil }
        var lines = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//NEU-Lumen//Course Calendar//ZH-CN"]
        for course in courses {
            guard course.shareContent != nil, let period = utcPeriod(for: course) else { return nil }
            let name = CourseOccurrence.shareLine(course.slot.name)
            guard !name.isEmpty else { return nil }
            var event = ["BEGIN:VEVENT", "UID:\(UUID().uuidString)", "DTSTAMP:\(stamp)",
                         "DTSTART:\(period.start)", "DTEND:\(period.end)", "SUMMARY:\(escaped(name))"]
            let room = CourseOccurrence.shareLine(course.slot.room)
            if !room.isEmpty { event.append("LOCATION:\(escaped(room))") }
            let teacher = CourseOccurrence.shareLine(course.slot.teacher)
            if includeTeacher, !teacher.isEmpty { event.append("DESCRIPTION:\(escaped("教师：" + teacher))") }
            event.append("END:VEVENT")
            lines.append(contentsOf: event)
        }
        lines.append("END:VCALENDAR")
        return (lines.flatMap(fold).joined(separator: "\r\n") + "\r\n").data(using: .utf8)
    }

    private static func utcPeriod(for course: CourseOccurrence) -> (start: String, end: String)? {
        let dayText = PortalDate.isoDay(course.date)
        guard let parsed = PortalDate.day(dayText), PortalDate.isoDay(parsed) == dayText,
              let endMinutes = course.slot.resolvedEndMinutes else { return nil }
        let parts = dayText.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let components = DateComponents(year: parts[0], month: parts[1], day: parts[2])
        guard let midnight = calendar.date(from: components) else { return nil }
        let startDate = midnight.addingTimeInterval(TimeInterval(course.slot.startMinutes * 60))
        let endDate = midnight.addingTimeInterval(TimeInterval(endMinutes * 60))
        guard let start = utcStamp(startDate), let end = utcStamp(endDate) else { return nil }
        return (start, end)
    }

    private static func utcStamp(_ date: Date) -> String? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let value = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        guard let year = value.year, (0...9999).contains(year), let month = value.month,
              (1...12).contains(month), let day = value.day, (1...31).contains(day),
              let hour = value.hour, (0...23).contains(hour), let minute = value.minute,
              (0...59).contains(minute), let second = value.second, (0...59).contains(second) else { return nil }
        return String(format: "%04d%02d%02dT%02d%02d%02dZ", year, month, day, hour, minute, second)
    }

    private static func escaped(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\")
             .replacingOccurrences(of: ";", with: "\\;")
             .replacingOccurrences(of: ",", with: "\\,")
    }

    private static func fold(_ line: String) -> [String] {
        var result: [String] = []
        var current = ""
        var bytes = 0
        for scalar in line.unicodeScalars {
            let width = scalar.value < 0x80 ? 1 : scalar.value < 0x800 ? 2 : scalar.value < 0x10000 ? 3 : 4
            let limit = result.isEmpty ? 75 : 74
            if bytes + width > limit {
                result.append((result.isEmpty ? "" : " ") + current)
                current = ""
                bytes = 0
            }
            current.unicodeScalars.append(scalar)
            bytes += width
        }
        result.append((result.isEmpty ? "" : " ") + current)
        return result
    }
}
