import Foundation
private func course(_ day: String, name: String, start: Int = 510, end: Int = 555,
                    room: String = "", teacher: String = "", kind: String = "course",
                    eventID: String? = nil, examID: String? = nil) -> CourseOccurrence {
    CourseOccurrence(date: PortalDate.day(day)!, slot: CourseSlot(
        weekday: 1, startMinutes: start, endMinutes: end, name: name, room: room,
        teacher: teacher, kind: kind, eventID: eventID, examID: examID))
}
private func unfolded(_ text: String) -> [String] {
    var result: [String] = []
    for line in text.components(separatedBy: "\r\n").dropLast() {
        if line.hasPrefix(" ") { result[result.count - 1].append(contentsOf: line.dropFirst()) }
        else { result.append(line) }
    }
    return result
}
private func events(_ text: String) -> [[String]] {
    var result: [[String]] = []
    var current: [String]?
    for line in unfolded(text) {
        if line == "BEGIN:VEVENT" { current = [] }
        else if line == "END:VEVENT", let block = current { result.append(block); current = nil }
        else if current != nil { current?.append(line) }
    }
    return result
}
private func prop(_ name: String, _ event: [String]) -> String? {
    event.first { $0.hasPrefix(name + ":") }.map { String($0.dropFirst(name.count + 1)) }
}
private func assertAllowedProperties(_ text: String) {
    let allowed: Set<String> = ["BEGIN", "END", "VERSION", "PRODID", "UID", "DTSTAMP", "DTSTART", "DTEND", "SUMMARY", "LOCATION", "DESCRIPTION"]
    for line in unfolded(text) {
        guard let colon = line.firstIndex(of: ":") else { preconditionFailure("Malformed line: \(line)") }
        let name = String(line[..<colon])
        precondition(allowed.contains(name), "Unexpected property: \(name)")
    }
}
func runCourseCalendarFileTests() {
    let generatedAt = ISO8601DateFormatter().date(from: "2026-09-28T12:34:56Z")!
    let longName = "高数 Advanced 🧪👩‍👩‍👧‍👦 课程" + String(repeating: "长名字😀", count: 12)
    let special = course("2026-09-28", name: "数学, 物理; A\\B", room: " A101\n东区, 一楼;西\\侧 ",
                         teacher: " 张  老师\r\n\u{0001}数学,组 ")
    let injected = course("2026-09-28", name: "数学\r\n实验\u{0000}\u{0007}",
                          room: "B202\r\nURL:https://evil.example")
    let long = course("2026-09-28", name: longName, start: 630, end: 675)
    guard let firstData = CourseCalendarFile.data(for: [special, injected, long], includeTeacher: true, generatedAt: generatedAt),
          let firstText = String(data: firstData, encoding: .utf8) else { preconditionFailure("Expected calendar data") }
    precondition(firstText.hasSuffix("\r\n"))
    let physical = firstText.components(separatedBy: "\r\n").dropLast()
    precondition(physical.allSatisfy { $0.utf8.count <= 75 }, "Every physical line must fit 75 octets")
    precondition(physical.contains { $0.hasPrefix(" ") }, "Long content must fold with a leading space")
    let bare = firstText.replacingOccurrences(of: "\r\n", with: "")
    precondition(!bare.contains("\r") && !bare.contains("\n"), "Calendar must use CRLF only")
    assertAllowedProperties(firstText)
    let lines = unfolded(firstText)
    precondition(lines.contains("VERSION:2.0") && lines.contains { $0.hasPrefix("PRODID:-//") })
    let firstEvents = events(firstText)
    precondition(firstEvents.count == 3)
    precondition(prop("SUMMARY", firstEvents[0]) == "数学\\, 物理\\; A\\\\B")
    precondition(prop("LOCATION", firstEvents[0]) == "A101 东区\\, 一楼\\;西\\\\侧")
    precondition(prop("DESCRIPTION", firstEvents[0]) == "教师：张 老师 数学\\,组")
    precondition(prop("SUMMARY", firstEvents[1]) == "数学 实验")
    precondition(prop("LOCATION", firstEvents[1]) == "B202 URL:https://evil.example")
    precondition(prop("DESCRIPTION", firstEvents[1]) == nil)
    precondition(prop("SUMMARY", firstEvents[2]) == longName && prop("LOCATION", firstEvents[2]) == nil && prop("DESCRIPTION", firstEvents[2]) == nil)
    let uids = firstEvents.compactMap { prop("UID", $0) }
    precondition(uids.count == 3 && Set(uids).count == 3)
    let timed = [course("2026-09-28", name: "午夜", start: 0, end: 60), course("2026-09-28", name: "常规", start: 510, end: 555),
                 course("2026-09-28", name: "跨午夜", start: 1380, end: 30), course("2026-09-28", name: "到零点", start: 1380, end: 1440)]
    guard let timeData = CourseCalendarFile.data(for: timed, generatedAt: generatedAt),
          let timeText = String(data: timeData, encoding: .utf8) else { preconditionFailure("Expected timed calendar") }
    let timedEvents = events(timeText)
    precondition(timedEvents.count == 4)
    precondition(timedEvents.allSatisfy { prop("DTSTAMP", $0) == "20260928T123456Z" })
    precondition(prop("DTSTART", timedEvents[0]) == "20260927T160000Z" && prop("DTEND", timedEvents[0]) == "20260927T170000Z")
    precondition(prop("DTSTART", timedEvents[1]) == "20260928T003000Z" && prop("DTEND", timedEvents[1]) == "20260928T011500Z")
    precondition(prop("DTSTART", timedEvents[2]) == "20260928T150000Z" && prop("DTEND", timedEvents[2]) == "20260928T163000Z")
    precondition(prop("DTSTART", timedEvents[3]) == "20260928T150000Z" && prop("DTEND", timedEvents[3]) == "20260928T160000Z")
    for block in timedEvents {
        guard let uid = prop("UID", block) else { preconditionFailure("UID is required") }
        precondition(uid.range(of: "^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$",
                               options: .regularExpression) != nil)
        precondition(prop("DTSTART", block) != nil && prop("DTEND", block) != nil && prop("SUMMARY", block) != nil)
    }
    let privateCourse = course("2026-09-28", name: "隐私课程", room: "A101", teacher: "张老师 13800000123")
    guard let privateData = CourseCalendarFile.data(for: [privateCourse], generatedAt: generatedAt),
          let privateText = String(data: privateData, encoding: .utf8) else { preconditionFailure("Expected private calendar") }
    precondition(!privateText.contains("张老师") && !privateText.contains("13800000123") && prop("DESCRIPTION", events(privateText)[0]) == nil)
    precondition(!privateText.contains(privateCourse.id))
    assertAllowedProperties(privateText)
    let valid = course("2026-09-28", name: "有效课程")
    let invalidBatches: [[CourseOccurrence]] = [
        [], [course("2026-09-28", name: "考试", kind: "exam")],
        [course("2026-09-28", name: "伪装考试", examID: "exam-1")],
        [course("2026-09-28", name: "本机", eventID: "local-1")],
        [course("2026-09-28", name: "本机", kind: "custom", eventID: "local-1")],
        [course("2026-09-28", name: "未知", kind: "Course")],
        [course("2026-09-28", name: " \n\t")], [course("2026-09-28", name: "\u{0000}\u{0007}")],
        [course("2026-09-28", name: "早", start: -1)], [course("2026-09-28", name: "晚", start: 1440)],
        [course("2026-09-28", name: "相等", start: 600, end: 600)],
        [course("2026-09-28", name: "过长", start: 0, end: 1500)],
        [valid, course("2026-09-28", name: "伪装", examID: "exam-2")],
        [course("2026-09-28", name: "非法", start: 1380, end: 2880), valid],
    ]
    for batch in invalidBatches {
        precondition(CourseCalendarFile.data(for: batch) == nil)
        precondition(batch.isEmpty || batch.contains { $0.shareContent == nil })
    }
    precondition(timed[2].shareText?.contains("23:00-次日 00:30") == true)
    precondition(timed[3].shareText?.contains("23:00-次日 00:00") == true)
    precondition(course("2026-09-28", name: "方\u{0000}法\t 测试").shareText?.hasPrefix("方法 测试\n") == true)
    print("PASS: course calendar export")
}
