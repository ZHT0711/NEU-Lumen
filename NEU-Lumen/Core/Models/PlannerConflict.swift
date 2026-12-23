import Foundation

/// 本机日程编辑器使用的非阻塞冲突提示；只计算可展示文本，不读写或缓存状态。
enum PlannerConflict {
    static func matches(
        _ event: PlannerEvent,
        courses: [CourseOccurrence],
        system: [SystemAgendaItem],
        calendar: Calendar = .current
    ) -> [String] {
        guard let eventDay = parseDay(event.dateIso, calendar: calendar),
              (0..<1440).contains(event.startMinutes),
              event.endMinutes > event.startMinutes,
              event.endMinutes <= 1440,
              let rangeStart = date(on: eventDay, minutes: event.startMinutes, calendar: calendar),
              let rangeEnd = date(on: eventDay, minutes: event.endMinutes, calendar: calendar),
              rangeStart < rangeEnd else { return [] }

        var candidates: [(start: Date, text: String)] = []
        func append(start: Date, text: String) {
            candidates.append((start, text))
        }

        for occurrence in courses {
            if !event.id.isEmpty, occurrence.slot.eventID == event.id { continue }
            let slot = occurrence.slot
            let itemDay = calendar.startOfDay(for: occurrence.date)
            guard (0..<1440).contains(slot.startMinutes),
                  let itemStart = date(on: itemDay, minutes: slot.startMinutes, calendar: calendar)
            else { continue }

            let name = displayName(
                slot.name,
                fallback: slot.kind == "exam" ? "考试" : slot.kind == "custom" ? "本机日程" : "课程"
            )

            // 结束未公布的考试只在其开考时间落入当前时段时提示，不推测会持续多久。
            if slot.hasUnpublishedExamEnd {
                if itemStart >= rangeStart && itemStart < rangeEnd {
                    let startText = clockText(itemStart, calendar: calendar)
                    append(start: itemStart, text: "\(name) · \(startText) 开始 · 结束待公布")
                }
                continue
            }

            guard let normalizedEnd = slot.resolvedEndMinutes,
                  let itemEnd = date(on: itemDay, minutes: normalizedEnd, calendar: calendar),
                  itemStart < itemEnd,
                  itemStart < rangeEnd && rangeStart < itemEnd
            else { continue }
            append(
                start: itemStart,
                text: "\(name) · \(rangeText(itemStart, itemEnd, calendar: calendar))"
            )
        }

        for item in system {
            guard !item.allDay, !item.isReminder, let end = item.end, item.date < end,
                  item.date < rangeEnd && rangeStart < end else { continue }
            let name = displayName(item.title, fallback: "系统日程")
            append(
                start: item.date,
                text: "\(name) · \(rangeText(item.date, end, calendar: calendar))"
            )
        }

        return candidates.sorted { $0.start < $1.start }.map(\.text)
    }

    /// 以传入日历解释 `yyyy-MM-dd`，避免依赖进程当前时区的静态日期格式器。
    private static func parseDay(_ raw: String, calendar: Calendar) -> Date? {
        guard raw.utf8.count == 10 else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        guard let day = formatter.date(from: raw), formatter.string(from: day) == raw else { return nil }
        return calendar.startOfDay(for: day)
    }

    private static func date(on day: Date, minutes: Int, calendar: Calendar) -> Date? {
        let dayOffset = minutes / 1440
        let minuteOfDay = minutes % 1440
        guard let shiftedDay = calendar.date(byAdding: .day, value: dayOffset, to: day) else {
            return nil
        }
        return calendar.date(
            bySettingHour: minuteOfDay / 60,
            minute: minuteOfDay % 60,
            second: 0,
            of: shiftedDay
        )
    }

    private static func displayName(_ raw: String, fallback: String) -> String {
        let compact = raw.split(whereSeparator: \.isWhitespace).map(String.init).joined(separator: " ")
        return compact.isEmpty ? fallback : compact
    }

    private static func rangeText(_ start: Date, _ end: Date, calendar: Calendar) -> String {
        if calendar.isDate(start, inSameDayAs: end) {
            return clockText(start, calendar: calendar) + "–" + clockText(end, calendar: calendar)
        }
        return monthDayClockText(start, calendar: calendar)
            + "–" + monthDayClockText(end, calendar: calendar)
    }

    private static func clockText(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    private static func monthDayClockText(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.month, .day, .hour, .minute], from: date)
        return String(
            format: "%02d-%02d %02d:%02d",
            parts.month ?? 0,
            parts.day ?? 0,
            parts.hour ?? 0,
            parts.minute ?? 0
        )
    }
}
