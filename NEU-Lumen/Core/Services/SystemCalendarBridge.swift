import Foundation
import EventKit
import CryptoKit
import Observation

/// Explicit week sync and opt-in exam sync, scoped to our dedicated calendars and account marker.
/// Reading the system never changes the academic portal's source of truth.
@MainActor @Observable
final class SystemCalendarBridge {
    @ObservationIgnored let store = EKEventStore()
    private(set) var agenda: [SystemAgendaItem] = []
    private(set) var busy = false
    private(set) var message: String?
    private(set) var updatedAt: Date?
    private(set) var accountKey = ""
    private(set) var activationID = UUID()
    private(set) var automaticExams = false
    private(set) var examMessage: String?
    var eventCalendarIDs: Set<String> = [] { didSet { if eventCalendarIDs != oldValue { invalidateAgenda() }; saveSelections() } }
    var reminderCalendarIDs: Set<String> = [] { didSet { if reminderCalendarIDs != oldValue { invalidateAgenda() }; saveSelections() } }
    private let defaults = UserDefaults.standard
    private var refreshID = UUID()
    @ObservationIgnored private var cachedExportIDs: Set<String>?
    @ObservationIgnored private let loader = SystemAgendaLoader { await SystemAgendaReader.read($0) }

    var eventsAllowed: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }
    var remindersAllowed: Bool { EKEventStore.authorizationStatus(for: .reminder) == .fullAccess }
    var eventCalendars: [EKCalendar] { availableCalendars(for: .event, allowed: eventsAllowed) }
    var reminderCalendars: [EKCalendar] { availableCalendars(for: .reminder, allowed: remindersAllowed) }

    func activate(account: String) {
        invalidateAgenda()
        activationID = UUID()
        busy = false
        accountKey = account.isEmpty ? "" : SHA256.hash(data: Data(account.utf8)).map { String(format: "%02x", $0) }.joined()
        automaticExams = !accountKey.isEmpty && defaults.bool(forKey: selectionKey("automaticExams"))
        examMessage = nil
        let savedEvents = Set(defaults.stringArray(forKey: selectionKey("events")) ?? [])
        let savedReminders = Set(defaults.stringArray(forKey: selectionKey("reminders")) ?? [])
        eventCalendarIDs = savedEvents
        reminderCalendarIDs = savedReminders
        agenda = []
        updatedAt = nil
        message = nil
    }

    func requestAccess(events: Bool) async {
        let activation = activationID
        do {
            let granted: Bool
            if events { granted = try await store.requestFullAccessToEvents() }
            else { granted = try await store.requestFullAccessToReminders() }
            guard activation == activationID, !Task.isCancelled else { return }
            message = granted ? "已连接，请选择要显示的日历或清单" : "未获授权，可在系统设置中开启访问权限"
        } catch { if activation == activationID, !Task.isCancelled { message = error.localizedDescription } }
    }

    func setAutomaticExams(_ enabled: Bool) {
        guard !accountKey.isEmpty else { return }
        automaticExams = enabled && eventsAllowed
        defaults.set(automaticExams, forKey: selectionKey("automaticExams"))
        if !enabled { examMessage = "已停止自动写入，保留系统日历中的已有安排。" }
        else if !eventsAllowed { examMessage = "未获日历完全访问权限，请在系统设置中允许后再开启。" }
        else { examMessage = "将在成功读取考试安排后自动写入。" }
    }

    func examReadFailed() {
        if automaticExams { examMessage = "教务考试读取失败，日历保留上次安排。下拉刷新可重试。" }
    }

    /// No permission prompts, network requests or suspension points in this transaction.
    /// A week export commits its events before it can suspend to fetch reminders.
    func syncExams(_ batch: ExamCalendarBatch) {
        guard automaticExams, !accountKey.isEmpty, !Task.isCancelled else { return }
        guard eventsAllowed else { examMessage = "日历权限已关闭，自动写入暂停。"; return }
        let pending = batch.unresolved > 0 ? "另有 \(batch.unresolved) 场时间或编号待确认。" : ""
        let now = Date()
        let end = now.addingTimeInterval(2 * 366 * 86400)
        let scheduled = batch.scheduled.filter { $0.start < end && $0.end > now }
        guard !scheduled.isEmpty else {
            examMessage = pending.isEmpty ? "暂无需要写入的考试。" : "\(batch.unresolved) 场考试时间或编号待确认，暂未写入。"
            return
        }
        do {
            let calendar = try exportCalendar(for: .event)
            let predicate = store.predicateForEvents(withStart: now, end: end, calendars: [calendar])
            let existing = store.events(matching: predicate).filter { isCurrentAccountItem($0) }
            var count = 0
            var changed = false
            for item in scheduled {
                let key = marker(for: item.occurrence)
                let previous = batch.previousEntries[item.exam.id]
                var keys = Set([key, legacyMarker(for: item.occurrence)])
                if let previous { keys.insert(legacyMarker(for: previous.occurrence)) }
                let matches = existing.filter { event in event.url.map { keys.contains($0) } == true }
                let event = matches.first { $0.url == key } ?? matches.first ?? EKEvent(eventStore: store)
                let managedNotes = event.notes == nil || event.notes == Self.weekNotes ||
                    event.notes == previous.map { examNotes($0.exam) }
                let notes = managedNotes ? examNotes(item.exam) : event.notes
                if event.url != key || event.startDate != item.start || event.endDate != item.end ||
                    event.title != item.exam.title || (event.location ?? "") != item.exam.place || event.notes != notes {
                    event.calendar = calendar
                    event.url = key
                    event.title = item.exam.title
                    event.location = item.exam.place
                    event.timeZone = TimeZone(identifier: "Asia/Shanghai")
                    event.startDate = item.start
                    event.endDate = item.end
                    event.notes = notes
                    try store.save(event, span: .thisEvent, commit: false)
                    changed = true
                }
                for duplicate in matches where duplicate !== event {
                    guard unchanged(duplicate, from: item) || previous.map({ unchanged(duplicate, from: $0) }) == true else { continue }
                    try store.remove(duplicate, span: .thisEvent, commit: false)
                    changed = true
                }
                count += 1
            }
            for removed in batch.withdrawn {
                let key = marker(for: removed.occurrence)
                for event in existing where event.url == key && unchanged(event, from: removed) {
                    try store.remove(event, span: .thisEvent, commit: false)
                    changed = true
                }
            }
            if changed { try store.commit(); invalidateAgenda() }
            examMessage = "已同步 \(count) 场考试到「NEU-Lumen 课表」。" + pending
        } catch {
            store.reset()
            examMessage = "考试日历写入失败，下拉刷新可重试。" + error.localizedDescription
        }
    }

    private static let weekNotes = "由 NEU-Lumen 同步。学校调课后请重新同步此周。"

    private func examNotes(_ exam: AcademicExam) -> String {
        ["NEU-Lumen · 教务考试", exam.seat.isEmpty ? "" : "座位号 \(exam.seat)"]
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private func unchanged(_ event: EKEvent, from item: ExamCalendarBatch.Entry) -> Bool {
        event.startDate == item.start && event.endDate == item.end && event.title == item.exam.title &&
            (event.location ?? "") == item.exam.place && event.notes == examNotes(item.exam) &&
            event.alarms?.isEmpty != false
    }

    func invalidateAgenda() {
        refreshID = UUID()
        cachedExportIDs = nil
        loader.invalidate()
    }

    func refresh(start: Date, end: Date, force: Bool = false) async {
        let account = accountKey
        let requestID = UUID()
        refreshID = requestID
        let query = SystemAgendaQuery(account: account, start: start, end: end,
            events: eventsAllowed ? eventCalendarIDs : [], reminders: remindersAllowed ? reminderCalendarIDs : [],
            excluded: eventCalendarIDs.isEmpty && reminderCalendarIDs.isEmpty ? [] : exportCalendarIDs,
            timeZone: TimeZone.current.identifier)
        guard let result = await loader.load(query, force: force),
              account == accountKey, requestID == refreshID, !Task.isCancelled else { return }
        agenda = result.items
        message = result.message
        updatedAt = Date()
    }

    func event(for item: SystemAgendaItem) -> EKEvent? {
        guard eventsAllowed, let id = item.eventID else { return nil }
        let calendars = eventCalendars.filter { eventCalendarIDs.contains($0.calendarIdentifier) }
        guard !calendars.isEmpty else { return nil }
        let predicate = store.predicateForEvents(withStart: item.date.addingTimeInterval(-1),
            end: (item.end ?? item.date).addingTimeInterval(1), calendars: calendars)
        return store.events(matching: predicate).first { $0.eventIdentifier == id && $0.startDate == item.date }
    }

    func completeReminder(id: String) {
        guard remindersAllowed, let reminder = store.calendarItem(withIdentifier: id) as? EKReminder,
              !isOwned(reminder) else { return }
        do {
            reminder.isCompleted = true
            try store.save(reminder, commit: true)
            invalidateAgenda()
            agenda.removeAll { $0.id == id }
        } catch { message = error.localizedDescription }
    }

    /// Repeated sync updates by marker and removes only stale entries owned by us in this week.
    func sync(_ week: CalendarWeekExport, events: Bool, reminders: Bool, alarmMinutes: Int,
              isCurrent: () -> Bool) async {
        guard !busy, !accountKey.isEmpty, !Task.isCancelled else { return }
        guard events || reminders else { message = "请选择日历或提醒事项"; return }
        let activation = activationID
        busy = true
        defer { if activation == activationID { busy = false; invalidateAgenda() } }
        do {
            if events && !eventsAllowed { throw BridgeError.permission("日历") }
            if reminders && !remindersAllowed { throw BridgeError.permission("提醒事项") }
            let desired = Set(week.items.map { marker(for: $0.occurrence).absoluteString })
            if events {
                let calendar = try exportCalendar(for: .event)
                let existing = store.events(matching: store.predicateForEvents(withStart: week.lookup.start, end: week.lookup.end, calendars: [calendar]))
                    .filter { isCurrentAccountItem($0) }
                for item in week.items {
                    let occurrence = item.occurrence
                    let marker = marker(for: occurrence)
                    let event = existingItem(for: occurrence, marker: marker, in: existing) ?? EKEvent(eventStore: store)
                    event.calendar = calendar
                    event.url = marker
                    event.title = occurrence.slot.name
                    event.location = occurrence.slot.room
                    let official = occurrence.slot.examID != nil
                    event.startDate = item.start
                    event.endDate = item.end
                    event.timeZone = official ? TimeZone(identifier: "Asia/Shanghai") : Calendar.current.timeZone
                    if !official || event.notes == nil { event.notes = Self.weekNotes }
                    event.alarms = alarmMinutes < 0 ? [] : [EKAlarm(relativeOffset: -Double(alarmMinutes * 60))]
                    try store.save(event, span: .thisEvent, commit: false)
                }
                for event in existing where !desired.contains(event.url?.absoluteString ?? "") {
                    guard week.permitsRemoval(event.url, account: accountKey, at: event.startDate) else { continue }
                    try store.remove(event, span: .thisEvent, commit: false)
                }
                try store.commit()
            }
            if reminders {
                let calendar = try exportCalendar(for: .reminder)
                let fetched = try await fetchReminders(in: [calendar])
                guard activation == activationID, !Task.isCancelled else { return }
                // A successful academic refresh can reschedule an exam while EventKit is reading.
                guard isCurrent() else {
                    message = "课表已更新，未写入旧的提醒事项。请重新同步。"
                    return
                }
                let existing = fetched.filter { isCurrentAccountItem($0) }
                for item in week.items {
                    let occurrence = item.occurrence
                    let marker = marker(for: occurrence)
                    let reminder = existingItem(for: occurrence, marker: marker, in: existing) ?? EKReminder(eventStore: store)
                    reminder.calendar = calendar
                    reminder.url = marker
                    reminder.title = occurrence.slot.name
                    reminder.location = occurrence.slot.room
                    let date = item.start
                    reminder.dueDateComponents = Calendar.current.dateComponents([.calendar, .timeZone, .year, .month, .day, .hour, .minute, .second], from: date)
                    reminder.notes = "由 NEU-Lumen 同步。完成状态在重复同步时保留。"
                    reminder.alarms = alarmMinutes < 0 ? [] : [EKAlarm(absoluteDate: date.addingTimeInterval(-Double(alarmMinutes * 60)))]
                    try store.save(reminder, commit: false)
                }
                for reminder in existing {
                    guard let components = reminder.dueDateComponents,
                          let date = components.date ?? Calendar.current.date(from: components),
                          week.permitsRemoval(reminder.url, account: accountKey, at: date),
                          !desired.contains(reminder.url?.absoluteString ?? "") else { continue }
                    try store.remove(reminder, commit: false)
                }
                try store.commit()
            }
            message = "已同步 \(week.items.count) 项；重复同步会更新本周内容。"
        } catch {
            guard activation == activationID else { return }
            store.reset()
            message = "同步未全部完成，可重试：" + error.localizedDescription
        }
    }

    private func existingItem<Item: EKCalendarItem>(for occurrence: CourseOccurrence, marker: URL, in items: [Item]) -> Item? {
        if let current = items.first(where: { $0.url == marker }) { return current }
        guard occurrence.slot.examID != nil else { return nil }
        let previous = legacyMarker(for: occurrence)
        return items.first { $0.url == previous }
    }

    private func fetchReminders(in calendars: [EKCalendar]) async throws -> [EKReminder] {
        try await withCheckedThrowingContinuation { continuation in
            store.fetchReminders(matching: store.predicateForReminders(in: calendars)) { reminders in
                if let reminders { continuation.resume(returning: reminders) }
                else { continuation.resume(throwing: BridgeError.read) }
            }
        }
    }

    private func marker(for occurrence: CourseOccurrence) -> URL {
        guard let id = occurrence.slot.examID else { return legacyMarker(for: occurrence) }
        let hash = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        return URL(string: "lumen-course://\(accountKey)/exam/\(hash)")!
    }

    private func legacyMarker(for occurrence: CourseOccurrence) -> URL {
        let hash = SHA256.hash(data: Data(occurrence.id.utf8)).map { String(format: "%02x", $0) }.joined()
        return URL(string: "lumen-course://\(accountKey)/\(hash)")!
    }

    private func isOwned(_ item: EKCalendarItem) -> Bool { item.url?.scheme == "lumen-course" }
    private func isCurrentAccountItem(_ item: EKCalendarItem) -> Bool { isOwned(item) && item.url?.host == accountKey }
    private func selectionKey(_ name: String) -> String { "lumen.system.\(accountKey).\(name)" }
    private func saveSelections() {
        guard !accountKey.isEmpty else { return }
        defaults.set(Array(eventCalendarIDs), forKey: selectionKey("events"))
        defaults.set(Array(reminderCalendarIDs), forKey: selectionKey("reminders"))
    }

    private var exportCalendarIDs: Set<String> {
        if let cachedExportIDs { return cachedExportIDs }
        let ids = Set(defaults.dictionaryRepresentation().filter { $0.key.hasPrefix("lumen.system.export.") }.values.compactMap { $0 as? String })
        cachedExportIDs = ids
        return ids
    }

    private func availableCalendars(for type: EKEntityType, allowed: Bool) -> [EKCalendar] {
        guard allowed else { return [] }
        let excluded = exportCalendarIDs
        return store.calendars(for: type).filter { !excluded.contains($0.calendarIdentifier) }
    }

    private func exportCalendar(for type: EKEntityType) throws -> EKCalendar {
        let key = "lumen.system.export.\(accountKey).\(type == .event ? "events" : "reminders")"
        if let id = defaults.string(forKey: key), let calendar = store.calendar(withIdentifier: id), calendar.allowsContentModifications { return calendar }
        let calendar = EKCalendar(for: type, eventStore: store)
        calendar.title = "NEU-Lumen 课表"
        let source = type == .event ? store.defaultCalendarForNewEvents?.source : store.defaultCalendarForNewReminders()?.source
        guard let source = source ?? store.sources.first(where: { $0.sourceType == .local }) else { throw BridgeError.source }
        calendar.source = source
        try store.saveCalendar(calendar, commit: true)
        defaults.set(calendar.calendarIdentifier, forKey: key)
        cachedExportIDs = nil
        return calendar
    }

    private enum BridgeError: LocalizedError {
        case permission(String), source, read
        var errorDescription: String? {
            switch self {
            case .permission(let name): return "请先连接系统\(name)，允许完全访问"
            case .source: return "系统没有可写入的日历账户，请先在日历或提醒事项中添加账户"
            case .read: return "系统未返回提醒事项"
            }
        }
    }
}
