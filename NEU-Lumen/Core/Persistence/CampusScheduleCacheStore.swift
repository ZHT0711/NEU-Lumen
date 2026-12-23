import CryptoKit
import Foundation

/// Last successful reads, keyed to the account and the displayed civil date.
struct CampusScheduleCacheStore {
    struct Week: Codable {
        struct Entry: Codable {
            let day: String
            let slot: CourseSlot
        }

        let updatedAt: Date
        let entries: [Entry]

        init(updatedAt: Date, occurrences: [CourseOccurrence]) {
            self.updatedAt = updatedAt
            entries = occurrences.map { Entry(day: PortalDate.isoDay($0.date), slot: $0.slot) }
        }

        var occurrences: [CourseOccurrence] {
            entries.compactMap { entry in
                PortalDate.day(entry.day).map { CourseOccurrence(date: $0, slot: entry.slot) }
            }
        }
    }

    struct Exams: Codable {
        let updatedAt: Date
        let entries: [AcademicExam]
    }

    struct Snapshot: Codable {
        var weeks: [String: Week] = [:]
        var exams: [String: Exams] = [:]
        // Optional so snapshots written before multi-semester navigation still decode.
        var calendars: [String: ScheduleTimeline.SavedCalendar]?
    }

    private let url: URL

    init(account: String) {
        let key = SHA256.hash(data: Data(account.utf8)).map { String(format: "%02x", $0) }.joined()
        url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Timetable", isDirectory: true).appendingPathComponent(key + ".json")
    }

    func load() -> Snapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Snapshot.self, from: data)
    }

    func save(_ snapshot: Snapshot) throws {
        var directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        try JSONEncoder().encode(snapshot).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
