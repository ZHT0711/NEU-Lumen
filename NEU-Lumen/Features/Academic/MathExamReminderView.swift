import SwiftUI
import WebKit

struct MathExamReminderView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var viaGateway = true
    @State private var website = WKWebsiteDataStore.nonPersistent()
    @State private var browsing = false
    @State private var events: [MathExamPortal.Event] = []
    @State private var draft: MathReminderDraft?
    @State private var removal: CampusPersonalReminder?
    @State private var message: String?
    @State private var owner = ""
    @State private var epoch: UUID?
    private var store: CampusReminderStore { environment.reminders }
    private var current: Bool {
        !owner.isEmpty && store.accountKey == owner && environment.session.requestEpoch == epoch
    }
    private var saved: [CampusPersonalReminder] {
        store.personal.filter { $0.destination == MathExamPortal.destination }.sorted { $0.date < $1.date }
    }

    var body: some View {
        List {
            Section {
                Picker("连接方式", selection: $viaGateway) {
                    Text("学校 WebVPN").tag(true)
                    Text("校园网 HTTP").tag(false)
                }
                Button { browsing = true } label: {
                    Label("登录学校网站，读取预约日期", systemImage: "calendar.badge.clock")
                }
                Button { draft = .manual() } label: {
                    Label("手动添加提醒", systemImage: "plus")
                }
            } header: {
                Text("mathe.neu.edu.cn:8080").textCase(nil)
            } footer: {
                Text((viaGateway ? "使用学校 WebVPN。请在网页中自行登录。" : "校园网直连使用未加密的 HTTP。请确认网络环境后再登录。") +
                     "在选考页选择科目，或在“我的考试”中展开场次，点“读取本页”。只读取当前页，不会预约或撤销考试。离开此功能后不保留网站会话。")
            }
            if !events.isEmpty {
                Section {
                    ForEach(events) { item in
                        let suggestion = item.suggestedFire(now: Date())
                        Button {
                            if let suggestion { draft = .imported(item, fire: suggestion) }
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(item.title).foregroundStyle(.primary)
                                Text(item.kind.rawValue + " · " + MathReminderDraft.label(item))
                                    .font(.subheadline)
                                if !item.place.isEmpty { Text(item.place).font(.footnote).foregroundStyle(.secondary) }
                                if suggestion == nil { Text("已过可提醒时间").font(.caption) }
                            }
                        }.disabled(suggestion == nil)
                    }
                } header: {
                    Text("从学校网站读取")
                } footer: {
                    Text("可选日期仅表示学校页面给出的日期范围，不代表放号时刻。请核对科目，并选择希望收到通知的北京时间。")
                }
            }
            if let message { Section { Text(message).font(.footnote) } }
            if !saved.isEmpty {
                Section("我的机考提醒") {
                    ForEach(saved) { reminder in
                        Button { draft = .editing(reminder) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(reminder.title).foregroundStyle(.primary)
                                Text(MathReminderDraft.timestamp(reminder.date)).font(.subheadline)
                                if !reminder.body.isEmpty { Text(reminder.body).font(.footnote).foregroundStyle(.secondary) }
                                if reminder.date < Date() {
                                    Text("已过提醒时间").font(.caption).foregroundStyle(.secondary)
                                } else if !store.upcoming.contains(where: { $0.id == reminder.candidate.id }) {
                                    Text("尚未排入近期通知").font(.caption).foregroundStyle(.orange)
                                }
                            }
                        }.swipeActions(allowsFullSwipe: false) {
                            Button("删除", role: .destructive) { removal = reminder }
                        }
                    }
                }
            }
        }
        .navigationTitle("数学机考预约提醒")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(!current)
        .task(id: environment.session.requestEpoch) {
            browsing = false
            draft = nil
            removal = nil
            events = []
            message = nil
            website = .nonPersistent()
            owner = ""
            let request = environment.session.requestEpoch
            guard let account = environment.liveActivityAccount else { return }
            await store.activate(account: account)
            guard !Task.isCancelled, request == environment.session.requestEpoch,
                  store.accountKey == CampusReminderStore.key(account) else { return }
            epoch = request
            owner = store.accountKey
        }
        .onChange(of: viaGateway) { _, _ in website = .nonPersistent() }
        .sheet(isPresented: $browsing) {
            MathExamBrowser(viaGateway: viaGateway, website: website) { rows in
                guard current else { return }
                events = rows
                browsing = false
            }
        }
        .sheet(item: $draft) { value in
            MathReminderEditor(draft: value, store: store, account: owner) { text in
                guard current else { return }
                message = text
                draft = nil
            }
        }
        .confirmationDialog("删除这条机考提醒？", isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
                            titleVisibility: .visible, presenting: removal) { item in
            Button("删除提醒", role: .destructive) {
                guard current else { return }
                store.removePersonal(item.id)
                message = nil
                Task { await store.refreshPersonalSchedule() }
            }
        }
    }
}

private struct MathReminderDraft: Identifiable {
    let id: String
    var title: String
    var note: String
    var fire: Date
    var event: MathExamPortal.Event?

    static func manual() -> Self {
        .init(id: "math." + UUID().uuidString, title: "数学机考预约", note: "", fire: Date().addingTimeInterval(3600))
    }
    static func editing(_ item: CampusPersonalReminder) -> Self {
        .init(id: item.id, title: item.title, note: item.body, fire: item.date)
    }
    @MainActor static func imported(_ item: MathExamPortal.Event, fire: Date) -> Self {
        let note = [label(item), item.place].filter { !$0.isEmpty }.joined(separator: " · ")
        return .init(id: "math." + CampusReminderStore.key(item.id), title: item.title + " · " + item.kind.rawValue,
                     note: note, fire: fire, event: item)
    }
    static func label(_ item: MathExamPortal.Event) -> String { timestamp(item.date, clock: item.kind.includesTime) }
    static func timestamp(_ value: Date, clock: Bool = true) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "zh_CN")
        format.calendar = CampusReminderPolicy.calendar
        format.timeZone = CampusReminderPolicy.calendar.timeZone
        format.dateFormat = clock ? "yyyy年M月d日 HH:mm" : "yyyy年M月d日"
        return format.string(from: value)
    }
}

private struct MathReminderEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var draft: MathReminderDraft
    let store: CampusReminderStore
    let account: String
    let didSave: (String) -> Void
    @State private var saving = false
    @State private var error: String?
    private var needsConsent: Bool { !store.preferences.allows(.custom) || !store.authorized }
    private var cleanedTitle: String { draft.title.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("考试名称", text: $draft.title)
                    TextField("备注或地点", text: $draft.note, axis: .vertical)
                    DatePicker("提醒时间", selection: $draft.fire, displayedComponents: [.date, .hourAndMinute])
                        .environment(\.timeZone, CampusReminderPolicy.calendar.timeZone)
                } footer: {
                    Text("使用北京时间。保存后可在这里修改，同一条学校记录再次保存会更新原提醒。")
                }
                if let event = draft.event {
                    Section("学校页面") {
                        Text(event.kind.rawValue + " · " + MathReminderDraft.label(event))
                        if event.kind.includesTime {
                            ForEach([15, 30, 60], id: \.self) { minutes in
                                Button("提前 \(minutes) 分钟") { draft.fire = event.date.addingTimeInterval(Double(-minutes * 60)) }
                            }
                        } else {
                            Text("网页仅提供日期，提醒时间由你决定。").foregroundStyle(.secondary)
                        }
                    }
                }
                Section {
                    Button(needsConsent ? "开启校园及自定义提醒并保存" : "保存提醒") {
                        Task { await save() }
                    }.disabled(saving || cleanedTitle.isEmpty)
                    if let error { Text(error).foregroundStyle(.orange) }
                } footer: {
                    if needsConsent { Text("将使用系统通知并启用当前账号的校园提醒和自定义提醒。其他通知分类可在“提醒与通知”中管理。") }
                }
            }
            .navigationTitle("确认机考提醒")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(saving) } }
        }
        .interactiveDismissDisabled(saving)
    }

    private func save() async {
        guard !saving, !account.isEmpty, account == store.accountKey, !cleanedTitle.isEmpty else { return }
        let fire = CampusReminderPolicy.calendar.dateInterval(of: .minute, for: draft.fire)?.start ?? draft.fire
        guard fire > Date() else { error = "请选择将来的提醒时间。"; return }
        if let event = draft.event, event.kind.includesTime, fire >= event.date {
            error = "请将提醒安排在开考前。"
            return
        }
        saving = true
        defer { saving = false }
        if !store.preferences.enabled || !store.authorized { await store.setEnabled(true) }
        guard !Task.isCancelled, account == store.accountKey else { return }
        guard store.authorized, store.preferences.enabled else {
            error = "未取得通知权限，请在系统设置中允许通知后重试。"
            return
        }
        guard fire > Date() else { error = "该时间已过，请重新选择。"; return }
        if !store.preferences.allows(.custom) { store.preferences.set(.custom, enabled: true) }
        let item = CampusPersonalReminder(id: draft.id, title: String(cleanedTitle.prefix(120)),
            body: String(draft.note.prefix(300)), date: fire, destination: MathExamPortal.destination)
        store.add(item)
        await store.refreshPersonalSchedule()
        guard account == store.accountKey else { return }
        let queued = store.upcoming.contains { $0.id == item.candidate.id && $0.fireAt == item.date }
        didSave(queued ? "已保存机考提醒 · 北京时间 " + MathReminderDraft.timestamp(fire) : "已保存。请到“提醒与通知”查看排期和系统通知权限。")
    }
}
