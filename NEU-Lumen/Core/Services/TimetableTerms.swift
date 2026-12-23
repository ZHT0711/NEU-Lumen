import Foundation

/// Uses the repository's existing authorized terms, per-query coalescing and
/// per-account exam store. Selecting a term never changes the portal week cache.
extension PortalRepository {
    var timetableTimeline: ScheduleTimeline {
        guard let context = academicRequestContext else { return .init(personal: [], school: []) }
        let personal = semesterSettings.isActive(for: context.account) ? semesterSettings.configurations : []
        return .init(personal: personal, school: academicTerms.compactMap { timetablePeriod(for: $0) },
                     saved: savedTimetableCalendars)
    }

    func timetablePeriod(for term: AcademicTerm) -> ScheduleTimeline.Period? {
        guard case .calendar(let calendar)? = academicPayload(for: .calendar(term.code)) else { return nil }
        return .init(term: term, calendar: calendar)
    }

    func timetableWeekLabel(week: Int) -> ScheduleTimeline.WeekLabel {
        let monday = PortalDate.isoDay(Semester.monday(of: week))
        let official: String?
        if case .week(let record)? = academicPayload(for: .week(monday)), record.day == monday {
            official = record.value
        } else { official = nil }
        return timetableTimeline.label(at: week, reportedWeek: official)
    }

    func timetableExamCodes(week: Int, now: Date = Date()) -> [String] {
        let codes = timetableTimeline.schoolTerms(at: week)
        if !codes.isEmpty { return codes }
        // The existing current-term fallback is only valid on this week's screen.
        guard week == Semester.displayWeekNumber(containing: now),
              let current = academicTerms.first(where: \.current) ?? academicTerms.first else { return [] }
        return [current.code]
    }

    private func timetableCalendarCandidates(week: Int) -> [AcademicTerm] {
        ScheduleTimeline.calendarsToRead(terms: academicTerms, week: week,
            today: Semester.displayWeekNumber(containing: Date()), known: Set(timetableTimeline.schoolTerms(at: week)))
    }

    func timetableExamStatus(week: Int) -> String? {
        let codes = timetableExamCodes(week: week)
        if timetableCalendarCandidates(week: week).contains(where: { term in
            let key = AcademicQueryKey.calendar(term.code)
            if case .failed = academicState(for: key) { return true }
            return academicWarning(for: key) != nil
        }) {
            return "部分学期的校历未能更新，考试安排可能不完整。请刷新课表重试。"
        }
        guard !codes.isEmpty else {
            if academicTerms.isEmpty { return timetableExamStatus }
            if academicTerms.contains(where: { academicState(for: .calendar($0.code)) == .loading }) { return nil }
            if timetableTimeline.breakName(at: week) != nil { return nil }
            return "教务校历未匹配到这一周。已显示按日期读取的安排，其他考试请在教务考试安排中按学期查看。"
        }
        if codes.contains(where: { academicExamsError(term: $0) != nil && academicExamsDate(term: $0) == nil }) {
            return "这一周所属学期的考试未能全部同步，请刷新课表重试。"
        }
        if codes.contains(where: { academicExamsError(term: $0) != nil }) {
            return "考试同步失败，显示上次读取的安排。"
        }
        return nil
    }

    func loadTimetableTerms(week: Int, force: Bool) async {
        await ensureLoadedForCurrentUser()
        guard let context = academicRequestContext, !Task.isCancelled else { return }
        await loadAcademicQuery(.terms, force: force)
        guard academicRequestContext == context, !Task.isCancelled, !academicTerms.isEmpty else { return }
        let terms = academicTerms
        let candidates = timetableCalendarCandidates(week: week)
        let day = PortalDate.isoDay(Semester.monday(of: week))
        let personal = timetableTimeline.period(at: week)?.source == .personal
        var keys = candidates.map { AcademicQueryKey.calendar($0.code) }
        if !personal { keys.append(.week(day)) }
        await withTaskGroup(of: Void.self) { group in
            for key in keys {
                group.addTask { [weak self] in
                    guard let self, !Task.isCancelled, await self.academicRequestContext == context else { return }
                    await self.loadAcademicQuery(key, force: force)
                }
            }
        }
        guard academicRequestContext == context, !Task.isCancelled, academicTerms == terms else { return }
        for code in timetableExamCodes(week: week) {
            guard academicRequestContext == context, !Task.isCancelled,
                  academicTerms.contains(where: { $0.code == code }) else { return }
            await loadAcademicExams(term: code, force: force)
        }
    }
}
