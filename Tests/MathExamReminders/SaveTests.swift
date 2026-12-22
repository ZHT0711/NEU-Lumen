import Foundation

private final class WKNavigation {}
private enum WebVPN { static func unwrap(_ url: URL) -> URL? { url } }
@MainActor private final class WKWebView {
    enum World { case defaultClient }
    var url: URL? = MathExamPortal.home.appendingPathComponent("main/xkxt/ViewExam")
    var isLoading = false
    var rows: [[String: String]] = []
    var duringRead: (() -> Void)?
    func callAsyncJavaScript(_ script: String, arguments: [String: String], in frame: Any?, contentWorld: World) async throws -> Any? {
        precondition(script == MathExamPortal.readVisible && arguments["mode"] == "booked")
        duringRead?()
        return rows
    }
}
@MainActor private final class NavigationProbe {
    private final class Button { var isEnabled = true }
    private final class NavigationItem {
        var prompt = ""
        var rightBarButtonItem: Button? = Button()
    }
    private let navigationItem = NavigationItem()
    private struct View { let window = true }
    private let viewIfLoaded: View? = View()
    private let viaGateway = false
    private let webView = WKWebView()
    private var lastRead: [MathExamPortal.Event]?
    private func allows(_ url: URL) -> Bool { MathExamPortal.isSchoolSite(url) }
    private func onRead(_ events: [MathExamPortal.Event]) { lastRead = events }
    private var revision = 0
    private var activeNavigation: WKNavigation?
    private var reading: Task<Void, Never>?
    private var messages = [String]()
    private func explain(_ text: String) { messages.append(text) }
    // Browser callbacks

    func run() async {
        let view = webView, first = WKNavigation(), next = WKNavigation()
        let button = navigationItem.rightBarButtonItem!
        let inFlight = Task<Void, Never> {}
        reading = inFlight
        webView(view, didStartProvisionalNavigation: first)
        precondition(inFlight.isCancelled && !button.isEnabled)
        webView(view, didStartProvisionalNavigation: next)
        webView(view, didFinish: first)
        webView(view, didFailProvisionalNavigation: first, withError: URLError(.timedOut))
        precondition(!button.isEnabled && messages.isEmpty)
        webView(view, didFail: next, withError: URLError(.timedOut))
        precondition(!button.isEnabled && messages.count == 1)
        webView(view, didStartProvisionalNavigation: first)
        webView(view, didFinish: first)
        precondition(button.isEnabled)
        webViewWebContentProcessDidTerminate(view)
        precondition(!button.isEnabled && messages.count == 2)
        webView(view, didStartProvisionalNavigation: next)
        webView(view, didFailProvisionalNavigation: next, withError: URLError(.cancelled))
        precondition(!button.isEnabled && messages.count == 2)
        webView(view, didStartProvisionalNavigation: first)
        webView(view, didFinish: first)
        let booking = ["title": "合成场次", "day": "2028-02-29", "start": "09:00", "end": "10:00"]
        view.rows = [booking]
        read()
        await reading?.value
        precondition(lastRead?.count == 1 && button.isEnabled)
        view.rows = []
        read()
        await reading?.value
        precondition(lastRead?.isEmpty == true && messages.count == 3 && button.isEnabled,
                     "Rereading an empty page after cancellation must clear the previous import choices")
        view.rows = [booking]
        view.duringRead = { [weak self] in self?.webView(view, didStartProvisionalNavigation: next) }
        read()
        await reading?.value
        view.duringRead = nil
        precondition(lastRead?.isEmpty == true && !button.isEnabled, "A late result crossed a navigation")
    }
}

// The Python runner appends the actual MathReminderDraft from the SwiftUI page.
@MainActor private final class CampusReminderStore {
    var preferences = CampusReminderPreferences()
    var authorized = false
    var grant = true
    var submit = true
    var current = true
    var afterAuthorization: (() -> Void)?
    var actions: [String] = []
    var personal: [CampusPersonalReminder] = []
    var upcoming: [CampusReminderCandidate] = []
    var history: [CampusReminderCandidate] = []
    var now = ISO8601DateFormatter().date(from: "2027-02-28T23:00:28Z")!

    static func key(_ id: String) -> String { id }
    func setEnabled(_ enabled: Bool) async {
        actions.append("authorize")
        authorized = grant
        preferences.enabled = enabled && grant
        afterAuthorization?()
    }
    func add(_ item: CampusPersonalReminder) {
        precondition(preferences.allows(.custom) && authorized)
        actions.append("add")
        personal.removeAll { $0.id == item.id }
        personal.append(item)
    }
    func refreshPersonalSchedule() async {
        actions.append("plan")
        upcoming = CampusReminderPolicy.planned(personal.map(\.candidate), preferences: preferences, now: now)
        if submit { actions.append("accepted"); history = upcoming }
    }
    func check(_ draft: MathReminderDraft, _ expected: [String], _ detail: String = "") async {
        actions = []
        let result = await draft.save(in: self, isCurrent: { self.current }, now: { self.now })
        switch result {
        case .cancelled: actions.append("cancelled")
        case .invalid(let error): actions.append("invalid"); precondition(error.contains(detail))
        case .saved(let text): actions.append("saved"); precondition(text.contains(detail))
        }
        precondition(actions == expected, "Expected \(expected), saw \(actions)")
    }
}

@main private enum SaveTests {
    @MainActor static func main() async {
        let navigation = NavigationProbe()
        await navigation.run()
        let store = CampusReminderStore()
        let range = ["title": "线代/第一单元", "first": "2027-03-01", "last": "2027-03-04"]
        let dates = MathExamPortal.events([range, range], on: .selection)
        precondition(dates.map(\.kind) == [.first, .last])
        let sameDay = MathExamPortal.events([["title": "闰日", "first": "2028-02-29", "last": "2028-02-29"]], on: .selection)
        precondition(sameDay.map(\.kind) == [.first, .last] && sameDay[0].id != sameDay[1].id)
        for event in sameDay {
            precondition(event.source.reminderDeadline == ISO8601DateFormatter().date(from: "2028-02-29T16:00:00Z"))
            precondition(event.suggestedFire(now: event.source.reminderDeadline.addingTimeInterval(-61)) ==
                         event.source.reminderDeadline.addingTimeInterval(-60))
        }
        for title in ["", "暂无数据", "请选择科目"] {
            var placeholder = range
            placeholder["title"] = title
            precondition(MathExamPortal.events([placeholder], on: .selection).isEmpty)
        }
        precondition(MathExamPortal.events([["title": "线代", "first": "2027-02-29", "last": "2027-03-01"]],
                                           on: .selection).isEmpty)
        let last = dates[1]
        precondition(last.suggestedFire(now: last.source.reminderDeadline.addingTimeInterval(-60)) == nil)
        var day = MathReminderDraft.imported(last, fire: last.suggestedFire(now: store.now)!)
        await store.check(day, ["invalid"], "确认")
        day.timeConfirmed = true
        day.fire = last.source.reminderDeadline
        await store.check(day, ["invalid"], "所选日期")
        day.fire = last.source.reminderDeadline.addingTimeInterval(-60)
        store.preferences.set(.custom, enabled: false)
        await store.check(day, ["authorize", "add", "plan", "accepted", "saved"], "2027年3月4日 23:59")
        precondition(store.personal[0].candidate.url == MathExamPortal.route)
        let encodedDay = try! JSONEncoder().encode(store.personal[0])
        let reopenedDay = try! JSONDecoder().decode(CampusPersonalReminder.self, from: encodedDay)
        var editedDay = MathReminderDraft.editing(reopenedDay, events: [])
        editedDay.fire = last.source.reminderDeadline
        await store.check(editedDay, ["invalid"], "所选日期")

        let session = MathExamPortal.events([["title": "高数 · 试卷甲", "day": "2027-03-01", "start": "09:00", "end": "11:00"]],
                                            on: .booked)[0]
        let exact = MathExamPortal.events([["day": "2027-03-01", "start": "09:00:30", "end": "09:00:31"]], on: .booked)[0]
        precondition(exact.source.reminderDeadline == session.date.addingTimeInterval(30))
        precondition(exact.suggestedFire(now: session.date.addingTimeInterval(-1)) == session.date)
        precondition(exact.suggestedFire(now: session.date) == nil)
        for invalid in ["24:00", "09:60", "09:00:60", "11:00", "12:00"] {
            precondition(MathExamPortal.events([["day": "2027-03-01", "start": invalid, "end": "11:00"]], on: .booked).isEmpty)
        }
        var booked = MathReminderDraft.imported(session, fire: session.date)
        await store.check(booked, ["invalid"], "开考前")
        booked.fire = session.suggestedFire(now: store.now)!
        await store.check(booked, ["add", "plan", "accepted", "saved"], "08:00")
        var edit = MathReminderDraft.editing(store.personal.last!, events: dates + [session])
        edit.fire = session.date
        await store.check(edit, ["invalid"], "开考前")
        let encodedBooking = try! JSONEncoder().encode(store.personal.last!)
        let reopenedBooking = try! JSONDecoder().decode(CampusPersonalReminder.self, from: encodedBooking)
        var reopened = MathReminderDraft.editing(reopenedBooking, events: [])
        reopened.fire = session.date
        await store.check(reopened, ["invalid"], "开考前")
        // Old records have only an import ID and editable fields. A matching
        // fresh page can restore the cutoff even if the user changed both fields.
        let legacyStore = CampusReminderStore()
        var old = reopenedBooking
        old.title = "改过的名称"
        old.body = "2029年12月31日 20:00"
        old.mathExam = nil
        let oldData = try! JSONEncoder().encode(old)
        precondition(!String(decoding: oldData, as: UTF8.self).contains("mathExam"))
        let legacy = try! JSONDecoder().decode(CampusPersonalReminder.self, from: oldData)
        legacyStore.personal = [legacy]
        precondition(MathReminderDraft.editing(legacy, events: dates).event == nil)
        var recovered = MathReminderDraft.editing(legacy, events: dates + [session])
        recovered.fire = session.date
        await legacyStore.check(recovered, ["invalid"], "开考前")
        recovered.fire = session.date.addingTimeInterval(-1800)
        await legacyStore.check(recovered, ["authorize", "add", "plan", "accepted", "saved"], "08:30")
        precondition(legacyStore.personal.count == 1 && legacyStore.personal[0].mathExam == session.source)
        let deleted = CampusReminderStore()
        deleted.personal = [reopenedBooking]
        deleted.afterAuthorization = { [weak deleted] in deleted?.personal.removeAll() }
        reopened.fire = session.date.addingTimeInterval(-1800)
        await deleted.check(reopened, ["authorize", "invalid"], "已更改或删除")
        precondition(deleted.personal.isEmpty)
        booked.fire = session.date.addingTimeInterval(-900)
        store.submit = false
        await store.check(booked, ["add", "plan", "saved"], "尚未确认")
        precondition(store.personal.count == 2 && !MathReminderDraft.scheduled(store.personal.last!, in: store))

        var manual = MathReminderDraft.manual()
        precondition(manual.id != MathReminderDraft.manual().id)
        manual.fire = store.now.addingTimeInterval(10)
        await store.check(manual, ["invalid"], "将来")
        manual.fire = store.now.addingTimeInterval(3600)
        let denied = CampusReminderStore()
        denied.grant = false
        await denied.check(manual, ["authorize", "invalid"], "通知权限")
        let stale = CampusReminderStore()
        stale.afterAuthorization = { [weak stale] in stale?.current = false }
        await stale.check(manual, ["authorize", "cancelled"])
        await stale.check(manual, ["cancelled"])
        let elapsed = CampusReminderStore()
        elapsed.afterAuthorization = { [weak elapsed] in elapsed?.now = manual.fire }
        await elapsed.check(manual, ["authorize", "invalid"], "已过")
        let good = CampusReminderStore()
        manual.title = "  自定科目  "
        await good.check(manual, ["authorize", "add", "plan", "accepted", "saved"], "08:00")
        precondition(good.personal[0].title == "自定科目")
        print("Math reminder dates, manual edits, authorization, session cancellation and notification handoff passed")
    }
}
