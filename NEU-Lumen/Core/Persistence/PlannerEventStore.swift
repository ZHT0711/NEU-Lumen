import CryptoKit
import Foundation
import Observation

/// 本机自定义日程持久化（Application Support 下 JSON 文件，写入原子化）。
@MainActor
@Observable
final class PlannerEventStore {
    enum SaveResult { case saved, storageUnavailable, sessionChanged }

    private let root: URL?
    private var owner: String?
    private var isReadable = false

    private(set) var revision = 0
    private(set) var events: [PlannerEvent] = [] { didSet { if events != oldValue { revision &+= 1 } } }

    private var fileURL: URL? {
        guard let owner else { return nil }
        return root?.appendingPathComponent("planner-v2", isDirectory: true)
            .appendingPathComponent(owner, isDirectory: true).appendingPathComponent("events.json")
    }

    init(root: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first) {
        self.root = root
    }

    private static func key(_ account: String) -> String {
        SHA256.hash(data: Data(("NEU-Lumen.planner.v2\u{0}" + account).utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    func isActive(for account: String) -> Bool {
        !account.isEmpty && isReadable && owner == Self.key(account)
    }

    func activate(account: String?) {
        let next = account.flatMap { $0.isEmpty ? nil : Self.key($0) }
        guard next != owner || (next != nil && !isReadable) else { return }
        owner = next
        events = []
        isReadable = false
        guard let url = fileURL else { return }
        // Unowned pre-v2 planner-events.json stays untouched, never shown or exported as this account's.
        do {
            events = try JSONDecoder().decode([PlannerEvent].self, from: Data(contentsOf: url))
            isReadable = true
        } catch let error as CocoaError where [.fileNoSuchFile, .fileReadNoSuchFile].contains(error.code) {
            isReadable = true
        } catch {
            // Locked/unreadable data must not be replaced by an empty/default list.
        }
    }

    @discardableResult
    func add(_ event: PlannerEvent) -> Bool {
        do { try restore(events + [event]); return true }
        catch { return false }
    }

    func remove(id: String) {
        try? restore(events.filter { $0.id != id })
    }

    func restore(_ updated: [PlannerEvent]) throws {
        guard owner != nil, isReadable else { throw CocoaError(.fileWriteNoPermission) }
        guard events != updated else { return }
        try write(updated)
        events = updated
    }

    /// 展开某一周（周日起 7 天）内的日程。
    func occurrences(inWeekStarting weekStart: Date) -> [CourseOccurrence] {
        let end = weekStart.addingTimeInterval(7 * 86400)
        return events.compactMap { event in
            guard let date = PortalDate.day(event.dateIso),
                  date >= weekStart && date < end else { return nil }
            return CourseOccurrence(date: date, slot: event.toSlot())
        }
    }

    func occurrences(onDay day: Date) -> [CourseOccurrence] {
        let cal = Calendar.current
        return events.compactMap { event in
            guard let date = PortalDate.day(event.dateIso),
                  cal.isDate(date, inSameDayAs: day) else { return nil }
            return CourseOccurrence(date: date, slot: event.toSlot())
        }
    }

    private func write(_ events: [PlannerEvent]) throws {
        guard let url = fileURL else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = try JSONEncoder().encode(events)
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }
}
