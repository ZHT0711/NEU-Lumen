import Foundation

/// 可供学习的课表空档；只表示个人课表/日程可用时间，不表示空教室。
struct StudyTimeWindow: Equatable {
    let startMinutes: Int
    let endMinutes: Int

    private static let minimumDuration = 30

    /// Truncate to a whole minute at or before the deadline on this civil day.
    func before(_ deadline: Date, on date: Date, calendar: Calendar = .current) -> StudyTimeWindow? {
        let limit: Int
        switch calendar.compare(deadline, to: date, toGranularity: .day) {
        case .orderedAscending: return nil
        case .orderedSame: limit = min(endMinutes, Self.localMinute(of: deadline, calendar: calendar, roundedUp: false))
        case .orderedDescending: limit = endMinutes
        }
        guard limit - startMinutes >= Self.minimumDuration else { return nil }
        return StudyTimeWindow(startMinutes: startMinutes, endMinutes: limit)
    }

    static func available(
        on date: Date,
        courses: [CourseOccurrence],
        system: [SystemAgendaItem],
        now: Date,
        calendar: Calendar = .current
    ) -> [StudyTimeWindow] {
        guard let dayStart = TimetableClock.periodStarts.first,
              let dayEnd = TimetableClock.periodEnds.last,
              dayStart < dayEnd else { return [] }

        let dayOrder = calendar.compare(date, to: now, toGranularity: .day)
        if dayOrder == .orderedAscending { return [] }

        let rangeStart = dayOrder == .orderedSame
            ? max(dayStart, localMinute(of: now, calendar: calendar, roundedUp: true))
            : dayStart
        guard rangeStart < dayEnd else { return [] }

        let targetDay = calendar.startOfDay(for: date)
        var blocked: [Range<Int>] = []

        func appendBlocked(_ start: Int, _ end: Int) {
            let clippedStart = max(dayStart, start)
            let clippedEnd = min(dayEnd, end)
            if clippedStart < clippedEnd {
                blocked.append(clippedStart..<clippedEnd)
            }
        }

        for occurrence in courses {
            let occurrenceDay = calendar.startOfDay(for: occurrence.date)
            guard let dayOffset = calendar.dateComponents([.day], from: targetDay, to: occurrenceDay).day else {
                continue
            }
            let slot = occurrence.slot
            guard (0..<1440).contains(slot.startMinutes) else { continue }
            let base = dayOffset * 1440

            if slot.hasUnpublishedExamEnd {
                appendBlocked(base + slot.startMinutes, base + 1440)
                continue
            }
            if let end = slot.resolvedEndMinutes { appendBlocked(base + slot.startMinutes, base + end) }
        }

        if let scheduleStart = calendar.date(
                bySettingHour: dayStart / 60, minute: dayStart % 60, second: 0, of: targetDay),
           let scheduleEnd = calendar.date(
                bySettingHour: dayEnd / 60, minute: dayEnd % 60, second: 0, of: targetDay) {
            for item in system {
                guard !item.allDay, !item.isReminder, let end = item.end, item.date < end else { continue }
                let overlapStart = max(item.date, scheduleStart)
                let overlapEnd = min(end, scheduleEnd)
                guard overlapStart < overlapEnd else { continue }
                appendBlocked(
                    localMinute(of: overlapStart, calendar: calendar, roundedUp: false),
                    localMinute(of: overlapEnd, calendar: calendar, roundedUp: true)
                )
            }
        }

        let ordered = blocked.sorted {
            $0.lowerBound == $1.lowerBound
                ? $0.upperBound < $1.upperBound
                : $0.lowerBound < $1.lowerBound
        }
        var result: [StudyTimeWindow] = []
        var cursor = rangeStart
        for interval in ordered {
            guard interval.upperBound > cursor else { continue }
            let busyStart = max(interval.lowerBound, cursor)
            if busyStart - cursor >= minimumDuration {
                result.append(StudyTimeWindow(startMinutes: cursor, endMinutes: busyStart))
            }
            cursor = interval.upperBound
            if cursor >= dayEnd { break }
        }
        if dayEnd - cursor >= minimumDuration {
            result.append(StudyTimeWindow(startMinutes: cursor, endMinutes: dayEnd))
        }
        return result
    }

    private static func localMinute(of date: Date, calendar: Calendar, roundedUp: Bool) -> Int {
        let parts = calendar.dateComponents([.hour, .minute, .second, .nanosecond], from: date)
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        let hasSubminute = (parts.second ?? 0) != 0 || (parts.nanosecond ?? 0) != 0
        return minute + (roundedUp && hasSubminute ? 1 : 0)
    }
}
