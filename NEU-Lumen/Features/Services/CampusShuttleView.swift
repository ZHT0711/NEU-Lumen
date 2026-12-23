import SwiftUI

struct CampusShuttleView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var origin: Campus
    @State private var trip: ShuttleReminderDraft?
    @State private var showTomorrow = false
    private let epoch: UUID
    let open: (URL) -> Void

    init(campus: Campus, epoch: UUID, open: @escaping (URL) -> Void) {
        _origin = State(initialValue: campus)
        self.epoch = epoch
        self.open = open
    }

    private var destination: Campus { origin == .hunnan ? .nanhu : .hunnan }
    private var store: CampusReminderStore { environment.reminders }
    private var current: Bool {
        guard environment.session.requestEpoch == epoch, let account = environment.liveActivityAccount else { return false }
        return store.accountKey == CampusReminderStore.key(account)
    }

    var body: some View {
        TimelineView(.everyMinute) { context in
            timetable(now: context.date)
        }
        .navigationTitle("学生班车")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: environment.session.requestEpoch) { _, _ in trip = nil }
        .sheet(item: $trip) { value in
            ShuttleReminderEditor(trip: value, store: store, isCurrent: { current && trip?.id == value.id })
        }
    }

    private func timetable(now: Date) -> some View {
        let next = CampusShuttle.next(from: origin, after: now)
        let today = CampusShuttle.calendar.isDate(next, inSameDayAs: now)
        let wait = Int(ceil(next.timeIntervalSince(now) / 60))
        return List {
            Section {
                Picker("出发校区", selection: $origin) {
                    ForEach(Campus.allCases) { campus in Text(campus.title).tag(campus) }
                }
                .pickerStyle(.segmented)
                VStack(alignment: .leading, spacing: 10) {
                    Label("前往" + destination.title, systemImage: "bus.fill").font(.headline)
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(CampusShuttle.time(next)).font(.largeTitle.bold().monospacedDigit())
                        Text(today ? "约 \(wait) 分钟后" : "明天首班").font(.subheadline.weight(.medium))
                            .foregroundStyle(AppTheme.accent)
                    }
                    Label(CampusShuttle.stop(from: origin), systemImage: "mappin.and.ellipse")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
                .accessibilityElement(children: .combine)
            } header: {
                Text("从哪里出发")
            } footer: {
                Text("按北京时间和常规时刻推算。寒暑假、停运及临时调班请查学校公告。")
            }
            Section {
                Picker("乘车日期", selection: $showTomorrow) {
                    Text("今天").tag(false)
                    Text("明天").tag(true)
                }.pickerStyle(.segmented)
                let day = CampusShuttle.calendar.date(byAdding: .day, value: showTomorrow ? 1 : 0, to: now) ?? now
                ForEach(CampusShuttle.departures(from: origin, on: day), id: \.self) { date in
                    departureRow(date, now: now, next: next)
                }
            } header: {
                Text("常规时刻")
            } footer: {
                Text(current ? "点选班次，设置一次出发提醒。提醒不会预约座位。" : "账号就绪后可设置出发提醒。")
            }
            Section {
                Button { open(CampusShuttle.source) } label: {
                    Label("查看学校时刻表", systemImage: "doc.text")
                }
                Button { open(URL(string: "https://hnxqgwh.neu.edu.cn/2917/list.htm")!) } label: {
                    Label("校区公告与临时调整", systemImage: "megaphone")
                }
            } footer: {
                Text("来源为东北大学浑南校区管理委员会学生班车表，2026 年 12 月 23 日核对。此处不显示实时余座，乘车前请确认预约和发车安排。")
            }
        }
    }

    private func departureRow(_ date: Date, now: Date, next: Date) -> some View {
        let id = CampusShuttle.reminderID(from: origin, departure: date)
        let previous = current ? store.personal.first { $0.id == id } : nil
        let active = current && date.timeIntervalSince(now) > 300 && (previous?.date ?? date) > now
        return Button {
            guard current else { return }
            trip = ShuttleReminderDraft(origin: origin, departure: date, original: previous)
        } label: {
            HStack(spacing: 12) {
                Text(CampusShuttle.time(date)).font(.body.monospacedDigit().weight(.medium))
                if date == next { Text("下一班").font(.caption.bold()).foregroundStyle(AppTheme.accent) }
                Spacer()
                if let previous, previous.date > now {
                    let confirmed = store.authorized && store.preferences.allows(.custom) &&
                        previous.hasConfirmedSchedule(upcoming: store.upcoming, history: store.history)
                    Label(confirmed ? CampusShuttle.time(previous.date) + " 提醒" : "排期待确认",
                          systemImage: confirmed ? "bell.fill" : "bell.badge")
                        .font(.subheadline).foregroundStyle(AppTheme.accent)
                } else if active {
                    Label("提醒", systemImage: "bell").font(.subheadline).foregroundStyle(AppTheme.accent)
                } else {
                    Text(date <= now ? "时间已过" : (previous != nil ? "已到提醒时间" : "计划发车"))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .frame(minHeight: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!active)
        .accessibilityElement(children: .combine)
    }
}

private struct ShuttleReminderDraft: Identifiable {
    let origin: Campus
    let departure: Date
    let original: CampusPersonalReminder?
    var id: String { CampusShuttle.reminderID(from: origin, departure: departure) }

    func choices(now: Date) -> [Int] {
        CampusShuttle.reminderLeads.filter { departure.addingTimeInterval(-Double($0 * 60)) > now }
    }

    enum Result { case saved, invalid(String), cancelled }

    @MainActor func save(lead: Int, store: CampusReminderStore, permitEnable: Bool, isCurrent: () -> Bool,
                         now: () -> Date = Date.init) async -> Result {
        func valid() -> Bool { !Task.isCancelled && isCurrent() && !store.accountKey.isEmpty }
        func unchanged() -> Bool { store.personal.first { $0.id == id } == original }
        let changed = Result.invalid("这条提醒已有变更，请返回重新选择班次。")
        let expired = Result.invalid("提醒时间已过，请重新选择。")
        guard valid() else { return .cancelled }
        guard unchanged() else { return changed }
        guard let draft = CampusShuttle.reminder(from: origin, departure: departure, leadMinutes: lead, now: now()),
              (original?.date ?? departure) > now() else { return expired }
        if !store.authorized || !store.preferences.allows(.custom) {
            guard permitEnable else { return .invalid("请先确认开启自定义提醒。") }
            if !store.preferences.enabled || !store.authorized { await store.setEnabled(true) }
        }
        guard valid() else { return .cancelled }
        guard unchanged() else { return changed }
        guard store.authorized, store.preferences.enabled else { return .invalid("请在系统设置中允许通知后重试。") }
        guard draft.fireAt > now(), (original?.date ?? departure) > now() else { return expired }
        if !store.preferences.allows(.custom) {
            guard permitEnable else { return .invalid("请先确认开启自定义提醒。") }
            store.preferences.set(.custom, enabled: true)
        }
        let reminder = CampusPersonalReminder(id: draft.id, title: draft.title, body: draft.body, date: draft.fireAt)
        store.add(reminder)
        await store.refreshPersonalSchedule()
        guard valid() else { return .cancelled }
        guard store.personal.contains(reminder) else { return changed }
        return .saved
    }
}

private struct ShuttleReminderEditor: View {
    @Environment(\.dismiss) private var dismiss
    let trip: ShuttleReminderDraft
    let store: CampusReminderStore
    let isCurrent: () -> Bool
    @State private var lead: Int
    @State private var saving = false
    @State private var consent = false
    @State private var removing = false
    @State private var error: String?
    private var needsConsent: Bool { !store.authorized || !store.preferences.allows(.custom) }

    init(trip: ShuttleReminderDraft, store: CampusReminderStore, isCurrent: @escaping () -> Bool) {
        self.trip = trip
        self.store = store
        self.isCurrent = isCurrent
        let choices = trip.choices(now: Date())
        let previous = trip.original.map { Int(trip.departure.timeIntervalSince($0.date) / 60) } ?? 15
        _lead = State(initialValue: choices.contains(previous) ? previous : (choices.last ?? 5))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(trip.origin.title + "出发 · " + CampusShuttle.time(trip.departure))
                    Text(CampusShuttle.stop(from: trip.origin)).foregroundStyle(.secondary)
                    Picker("提前提醒", selection: $lead) {
                        ForEach(CampusShuttle.reminderLeads, id: \.self) { minute in
                            Text("\(minute) 分钟").tag(minute).disabled(!trip.choices(now: Date()).contains(minute))
                        }
                    }
                    let fire = trip.departure.addingTimeInterval(-Double(lead * 60))
                    LabeledContent("北京时间", value: AcademicQueryPolicy.schoolDay(fire) + " " + CampusShuttle.time(fire))
                } footer: {
                    Text("仅提醒这一次。班车临时调整不会自动更改已保存的提醒。")
                }
                if let error { Text(error).foregroundStyle(.red) }
                Section {
                    Button(needsConsent ? "开启通知与自定义提醒并保存" : "保存提醒") {
                        consent = needsConsent
                        saving = true
                    }
                    if trip.original != nil {
                        Button("删除提醒", role: .destructive) { removing = true }
                    }
                }
            }
            .disabled(saving)
            .navigationTitle("班车出发提醒")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(saving) } }
            .confirmationDialog("删除这班车的出发提醒？", isPresented: $removing, titleVisibility: .visible) {
                Button("删除提醒", role: .destructive) {
                    guard isCurrent(), let original = trip.original, store.personal.contains(original) else {
                        error = "这条提醒已有变更，请返回重新选择班次。"
                        return
                    }
                    store.removePersonal(original.id)
                    dismiss()
                }
            }
            .task(id: saving) {
                guard saving else { return }
                let result = await trip.save(lead: lead, store: store, permitEnable: consent, isCurrent: isCurrent)
                guard !Task.isCancelled else { return }
                saving = false
                switch result {
                case .saved, .cancelled: dismiss()
                case .invalid(let reason): error = reason
                }
            }
        }
        .interactiveDismissDisabled(saving)
    }
}
