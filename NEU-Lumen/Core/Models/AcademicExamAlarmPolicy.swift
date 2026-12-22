import Foundation

struct AcademicExamAlarmTarget: Equatable, Codable, Hashable {
    let owner: String
    let term: String
    let examID: String
}

struct AcademicExamAlarmRecord: Identifiable, Equatable, Codable {
    let id: UUID
    let target: AcademicExamAlarmTarget
    let examStart: Date
    let fireAt: Date
    var needsCancellation = false
}

enum AcademicExamAlarmPolicy {
    static let leadOptions = [60, 30, 15, 5, 0]

    /// A target has just one alarm. Repeated rows with the same start describe
    /// the same clock, but another start or an unpublished sitting is ambiguous.
    static func conflictingIDs(_ sittings: [(id: String, start: Date?)]) -> Set<String> {
        var starts: [String: Set<Date?>] = [:]
        for sitting in sittings { starts[sitting.id, default: []].insert(sitting.start) }
        return Set(starts.compactMap { $0.value.count > 1 ? $0.key : nil })
    }

    static func fireDate(examStart: Date, leadMinutes: Int, now: Date) -> Date? {
        guard leadOptions.contains(leadMinutes) else { return nil }
        let date = examStart.addingTimeInterval(-Double(leadMinutes * 60))
        return date > now ? date : nil
    }

    static func invalidates(_ record: AcademicExamAlarmRecord, owner: String, term: String, examStart: Date?) -> Bool {
        record.target.owner == owner && record.target.term == term && record.examStart != examStart
    }
}
