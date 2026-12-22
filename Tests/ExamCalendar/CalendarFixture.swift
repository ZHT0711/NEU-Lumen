import Foundation

// Test-only replacements for preferences, marker labels and the EventKit store.
// No real calendar access or changes to system preferences.
final class IsolatedPreferences {
    static let standard = IsolatedPreferences()
    private var data = [String: Any]()
    func set(_ value: Any, forKey key: String) { data[key] = value }
    func bool(forKey key: String) -> Bool { data[key] as? Bool ?? false }
    func string(forKey key: String) -> String? { data[key] as? String }
    func stringArray(forKey key: String) -> [String]? { data[key] as? [String] }
    func dictionaryRepresentation() -> [String: Any] { data }
}

enum TestLabels {
    private static var labels = [Data: UInt8]()
    static func hash(data: Data) -> [UInt8] {
        if labels[data] == nil { labels[data] = UInt8(labels.count + 1) }
        return [UInt8](repeating: labels[data]!, count: 32)
    }
}

enum SystemAgendaReader { static func read(_ query: SystemAgendaQuery) async -> SystemAgendaReadResult { .init() } }
enum EKEntityType { case event, reminder }
enum EKAuth { case fullAccess, denied }
enum EKSpan { case thisEvent }
enum SourceType { case local }
final class Source { let sourceType = SourceType.local }
final class EKCalendar {
    var title = "", calendarIdentifier = UUID().uuidString, allowsContentModifications = true
    var source: Source! = Source()
    init(for type: EKEntityType, eventStore: EKEventStore) {}
}

class EKCalendarItem {
    var calendar: EKCalendar!, url: URL?, title: String!, location: String?, notes: String?, alarms: [EKAlarm]?, timeZone: TimeZone?
    init(eventStore: EKEventStore) {}
}
final class EKEvent: EKCalendarItem { var eventIdentifier: String! = UUID().uuidString, startDate: Date!, endDate: Date! }
final class EKReminder: EKCalendarItem { var isCompleted = false, dueDateComponents: DateComponents? }
final class EKAlarm {
    init(relativeOffset: Double) {}
    init(absoluteDate: Date) {}
}

final class EKEventStore {
    struct Query {
        let start: Date
        let end: Date
        let calendars: [EKCalendar]
    }
    static var auth = EKAuth.fullAccess
    static func authorizationStatus(for type: EKEntityType) -> EKAuth { auth }
    var calls = [String]()
    var saved = [EKCalendar](), eventsList = [EKEvent](), remindersList = [EKReminder]()
    var sources = [Source()]
    var defaultCalendarForNewEvents: EKCalendar? { nil }
    var duringFetch: (() -> Void)?
    func defaultCalendarForNewReminders() -> EKCalendar? { nil }
    var duringAccess: (() async -> Void)?
    func requestFullAccessToEvents() async throws -> Bool {
        await duringAccess?()
        return Self.auth == .fullAccess
    }
    func requestFullAccessToReminders() async throws -> Bool { true }
    func predicateForEvents(withStart start: Date, end: Date, calendars: [EKCalendar]) -> Query {
        .init(start: start, end: end, calendars: calendars)
    }
    func events(matching query: Query) -> [EKEvent] {
        eventsList.filter { event in
            event.endDate > query.start && event.startDate < query.end && query.calendars.contains { $0 === event.calendar }
        }
    }
    func save(_ event: EKEvent, span: EKSpan, commit: Bool) throws {
        calls.append("event")
        if !eventsList.contains(where: { $0 === event }) { eventsList.append(event) }
    }
    func save(_ reminder: EKReminder, commit: Bool) throws {
        calls.append("reminder")
        if !remindersList.contains(where: { $0 === reminder }) { remindersList.append(reminder) }
    }
    func saveCalendar(_ calendar: EKCalendar, commit: Bool) throws { saved.append(calendar) }
    func remove(_ event: EKEvent, span: EKSpan, commit: Bool) throws {
        calls.append("removeEvent")
        eventsList.removeAll { $0 === event }
    }
    func remove(_ reminder: EKReminder, commit: Bool) throws {
        calls.append("removeReminder")
        remindersList.removeAll { $0 === reminder }
    }
    func commit() throws { calls.append("commit") }
    func reset() { calls.append("reset") }
    func calendarItem(withIdentifier id: String) -> EKCalendarItem? { nil }
    func calendars(for type: EKEntityType) -> [EKCalendar] { saved }
    func calendar(withIdentifier id: String) -> EKCalendar? { saved.first { $0.calendarIdentifier == id } }
    func predicateForReminders(in calendars: [EKCalendar]) -> [EKCalendar] { calendars }
    func fetchReminders(matching calendars: [EKCalendar], completion: ([EKReminder]?) -> Void) {
        calls.append("fetch")
        duringFetch?()
        completion(remindersList.filter { item in calendars.contains { $0 === item.calendar } })
    }
}

// The test runner appends the two production settings paths from PortalRepository.
// Only term/network responses and the logged-in account are substituted here.
@MainActor final class ExamSettingsFixture {
    final class Session { var requestEpoch = UUID() }
    let session = Session()
    let systemCalendar = SystemCalendarBridge()
    private var examCalendarRequest = UUID()
    var requestContext: UUID? { session.requestEpoch }
    func isCurrent(_ context: UUID) -> Bool { context == session.requestEpoch }
    var academicTerms: [AcademicTerm] = []
    var academicExamCache: [String: [AcademicExam]] = [:]
    var hasCurrentLiveActivityAccount = true
    var termsState: LoadState = .loaded
    var reads: [String] = []
    func academicState(for key: AcademicQueryKey) -> LoadState { termsState }
    func academicExamsError(term: String) -> String? { nil }
    func academicExamsDate(term: String) -> Date? { nil }
    func loadAcademicQuery(_ key: AcademicQueryKey, force: Bool) async { reads.append("terms") }
    func loadAcademicExams(term: String, force: Bool) async { reads.append(term) }
    // Exam settings methods
}
