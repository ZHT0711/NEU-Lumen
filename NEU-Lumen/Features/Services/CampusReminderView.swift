import Observation
import SwiftUI
import UserNotifications
import UIKit

struct CampusReminderCoordinator: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.scenePhase) private var scenePhase
    private struct Identity: Equatable { let account: String?; let epoch: UUID; let booting: Bool }
    private struct Plan: Equatable {
        let identity: Identity
        let preferences: CampusReminderPreferences
        let personal: [CampusPersonalReminder]
        let snapshot: CampusReminderSnapshot
        let minute: Int
    }
    private struct Load: Equatable {
        let identity: Identity
        let preferences: CampusReminderPreferences
        let foreground: Bool
        let day: String
        let network: Int
    }
    private struct LearningLoad: Equatable {
        let identity: Identity
        let backgroundLearning: Bool
        let foreground: Bool
        let day: String
        let network: Int
    }
    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let session = environment.session, store = environment.reminders
            let user = session.phase == .loggedIn ? session.user : nil
            let account = user.map { $0.sid.isEmpty ? $0.uid : $0.sid }
            let identity = Identity(account: account, epoch: session.requestEpoch, booting: session.phase == .booting)
            let plan = Plan(identity: identity, preferences: store.preferences, personal: store.personal,
                snapshot: environment.repository.reminderSnapshot(preferences: store.preferences, now: context.date),
                minute: Int(context.date.timeIntervalSince1970 / 60))
            let load = Load(identity: identity, preferences: store.preferences, foreground: scenePhase == .active,
                day: AcademicQueryPolicy.schoolDay(context.date), network: session.networkRevision)
            let learning = LearningLoad(identity: identity,
                backgroundLearning: store.preferences.background && store.preferences.backgroundLearning,
                foreground: load.foreground, day: load.day, network: load.network)
            Color.clear
                .task(id: identity) {
                    guard !identity.booting else { return }
                    await store.activate(account: account)
                    if !Task.isCancelled { environment.backgroundRefresh.schedule() }
                    if account != nil { await environment.repository.ensureLoadedForCurrentUser() }
                }
                .task(id: load) {
                    guard !identity.booting, account != nil, load.foreground, load.preferences.enabled else { return }
                    await environment.repository.prepareReminderData(preferences: load.preferences)
                }
                .task(id: learning) {
                    guard !identity.booting, account != nil, learning.foreground, learning.backgroundLearning else { return }
                    _ = await environment.backgroundRefresh.run(foreground: true)
                }
                .task(id: plan) {
                    guard !identity.booting, let account, store.accountKey == CampusReminderStore.key(account),
                          environment.repository.hasCurrentReminderAccount else { return }
                    await store.apply(plan.snapshot)
                }
                .onChange(of: store.openRequest?.id, initial: true) { _, _ in
                    if let request = store.openRequest { environment.pendingActivityURL = request.url; store.clearOpenRequest() }
                }
                .onChange(of: store.preferences) { _, _ in environment.backgroundRefresh.schedule() }
                .onChange(of: store.authorization) { _, _ in environment.backgroundRefresh.schedule() }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { Task { await store.refreshAuthorization() } }
                }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct CampusReminderView: UIViewControllerRepresentable {
    @Environment(AppEnvironment.self) private var environment

    func makeUIViewController(context: Context) -> UINavigationController {
        UINavigationController(rootViewController: CampusReminderController(environment: environment))
    }

    func updateUIViewController(_ navigation: UINavigationController, context: Context) {}
}

final class CampusReminderController: CampusListController {
    private let environment: AppEnvironment
    private var store: CampusReminderStore { environment.reminders }
    private var expanded = false
    private var personalSection: Int?
    private var personalIDs: [String] = []
    var onClose: (() -> Void)?

    init(environment: AppEnvironment) {
        self.environment = environment
        super.init()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "提醒与通知"
        navigationItem.largeTitleDisplayMode = .never
        let add = UIBarButtonItem(image: UIImage(systemName: "plus"),
            primaryAction: UIAction { [weak self] _ in self?.openEditor() })
        add.accessibilityLabel = "新增提醒"
        navigationItem.rightBarButtonItem = add
        if onClose != nil {
            navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .done,
                primaryAction: UIAction { [weak self] _ in self?.onClose?() })
        }
        NotificationCenter.default.addObserver(self, selector: #selector(enteredForeground),
            name: UIApplication.didBecomeActiveNotification, object: nil)
        observe()
        enteredForeground()
    }

    @objc private func enteredForeground() {
        render(makeSections())
        Task { [store] in await store.refreshAuthorization() }
    }

    private func observe() {
        let sections = withObservationTracking { makeSections() } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        render(sections)
    }

    private func render(_ sections: [CampusListSection]) {
        apply(sections: sections, refresh: { [refresh = environment.backgroundRefresh] in
            _ = await refresh.run(manual: true)
        }, scrollActivity: nil)
    }

    private func makeSections() -> [CampusListSection] {
        let epoch = environment.session.requestEpoch
        var sections = assignmentIntelligenceSections(environment.repository) { [weak self] task in
            guard let self, self.environment.session.requestEpoch == epoch else { return }
            self.environment.pendingActivityURL = task.url
        }
        var access: [CampusListRow] = [
            .text("系统通知权限", detail: permission),
            .toggle("启用校园提醒", isOn: store.preferences.enabled) { [store] enabled in
                Task { await store.setEnabled(enabled) }
            }
        ]
        if !store.authorized {
            access.append(.text("打开系统通知设置", icon: "gear", action: {
                if let settings = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(settings) }
            }))
        }
        if let message = store.message { access.append(.text(message, tint: .systemOrange)) }
        sections.append(CampusListSection(footer: "已有课程、日程和截止时间提前安排为系统通知。后台自动读取新数据并更新提醒；首次读取作为成绩、邮件和办事变化的基准。",
                                          rows: access))
        let category = CampusListRow.text("提醒分类与时间", icon: expanded ? "chevron.down" : "chevron.right",
                                          action: { [weak self] in self?.toggleCategories() })
        sections.append(CampusListSection(rows: [category] + (expanded ? categoryRows : [])))
        sections.append(backgroundSection)
        sections.append(quietSection)

        let upcoming = store.upcoming
        sections.append(CampusListSection(title: "即将提醒 · \(upcoming.count)",
            footer: "优先安排最近的 \(CampusReminderPolicy.maximumPending) 条，随同步与后台刷新补充后续事项。",
            rows: upcoming.isEmpty ? [.text("开启提醒并同步来源后，将在这里显示最近的提醒。")] : upcoming.map(reminderRow)))
        let personal = store.personal
        personalSection = personal.isEmpty ? nil : sections.count
        personalIDs = personal.map(\.id)
        if !personal.isEmpty {
            sections.append(CampusListSection(title: "自定义与稍后提醒", rows: personal.map { item in
                .text(item.title, detail: item.date.formatted(date: .abbreviated, time: .shortened))
            }))
        }
        let history = store.history
        let now = Date()
        var records = history.filter { !$0.cancelled && $0.fireAt <= now }.prefix(50).map(reminderRow)
        if records.isEmpty { records.append(.text("暂无记录")) }
        if !history.isEmpty { records.append(.text("全部标为已读", action: { [store] in store.markAllRead() })) }
        sections.append(CampusListSection(title: "本机提醒记录", rows: records))
        return sections
    }

    private func toggleCategories() {
        expanded.toggle()
        render(makeSections())
    }

    private var categoryRows: [CampusListRow] {
        let preferences = store.preferences
        var rows: [CampusListRow] = CampusReminderKind.allCases.map { kind in
            .toggle(kind.title, icon: kind.symbol, isOn: preferences.kinds.contains(kind.rawValue)) { [store] enabled in
                store.preferences.set(kind, enabled: enabled)
            }
        }
        rows += [
            lead("课程", key: \.courseLead, maximum: 120, step: 5),
            lead("考试", key: \.examLead, maximum: 1440, step: 15),
            lead("日程", key: \.plannerLead, maximum: 1440, step: 5),
            lead("作业", key: \.assignmentLead, maximum: 2880, step: 30),
            toggle("作业另加前一天提醒", key: \.assignmentDayBefore),
            toggle("包含已选择的系统日历与提醒", key: \.systemEvents),
            threshold("校园卡低于", key: \.cardThreshold, unit: "元"),
            threshold("网费低于", key: \.netThreshold, unit: "元"),
            threshold("宿舍电量低于", key: \.electricityThreshold, unit: "度")
        ]
        if preferences.kinds.contains(CampusReminderKind.daily.rawValue) {
            let minute = String(format: "%02d", preferences.dailyMinute)
            rows.append(stepper("每日提醒：\(preferences.dailyHour):\(minute)（北京时间）", key: \.dailyHour, range: 0...23))
            rows.append(.custom { [weak self] in self?.minuteMenu(selected: preferences.dailyMinute) ?? UIView() })
        }
        return rows
    }

    private var backgroundSection: CampusListSection {
        var rows: [CampusListRow] = [
            toggle("允许后台自动加载", key: \.background),
            toggle("自动刷新作业", key: \.backgroundLearning),
            toggle("复用已登录学校邮箱会话", key: \.backgroundMail),
            .text("系统后台刷新", detail: backgroundStatus)
        ]
        if let trigger = store.lastTrigger { rows.append(.text("最近触发方式", detail: trigger)) }
        if let date = store.lastBackgroundAttempt { rows.append(.text("最近执行", detail: date.formatted(date: .abbreviated, time: .shortened))) }
        if let date = store.lastBackgroundSuccess { rows.append(.text("最近取得新数据", detail: date.formatted(date: .abbreviated, time: .shortened))) }
        if let message = store.backgroundMessage { rows.append(.text(message)) }
        if store.syncing {
            rows.append(.text("正在同步来源与安排提醒…", icon: "arrow.clockwise"))
        } else {
            let sync: (() -> Void)? = store.preferences.enabled || store.preferences.backgroundLearning ? { [refresh = environment.backgroundRefresh] in
                Task { _ = await refresh.run(manual: true) }
            } : nil
            rows.append(.text(store.preferences.enabled ? "立即同步并更新提醒" : "立即同步作业",
                              icon: "arrow.triangle.2.circlepath", action: sync))
        }
        return CampusListSection(title: "后台自动刷新",
            footer: "自动刷新作业会复用当前账号已登录的 CG、慕课与学习通会话，无需开启通知。后台执行时间由 iOS 决定。返回前台时会补刷超过 30 分钟的数据。会话失效后，请在学习页重新登录。",
            rows: rows)
    }

    private var quietSection: CampusListSection {
        let preferences = store.preferences
        var rows = [
            toggle("通知中显示具体内容", key: \.detailsOnLockScreen),
            toggle("提示音", key: \.sound),
            toggle("变化通知使用静默时段", key: \.quiet)
        ]
        if preferences.quiet {
            rows += [
                stepper("静默开始：\(preferences.quietStart):00", key: \.quietStart, range: 0...23),
                stepper("静默结束：\(preferences.quietEnd):00", key: \.quietEnd, range: 0...23),
                .text("成绩、邮件、进度、余额和每日提醒延后到静默结束；课程、考试、日程与截止提醒保留设定时间。时间均为北京时间。")
            ]
        }
        let test: (() -> Void)? = preferences.allows(.custom) && store.authorized ? { [store] in
            Task { await store.test() }
        } : nil
        rows.append(.text("发送一条测试提醒", icon: "bell.badge", action: test))
        return CampusListSection(title: "通知外观与静默", rows: rows)
    }

    private func toggle(_ title: String, key: WritableKeyPath<CampusReminderPreferences, Bool>) -> CampusListRow {
        .toggle(title, isOn: store.preferences[keyPath: key]) { [store] in store.preferences[keyPath: key] = $0 }
    }

    private func lead(_ title: String, key: WritableKeyPath<CampusReminderPreferences, Int>, maximum: Int, step: Int) -> CampusListRow {
        stepper("\(title)提前 \(store.preferences[keyPath: key]) 分钟", key: key, range: 0...maximum, step: step)
    }

    private func stepper(_ title: String, key: WritableKeyPath<CampusReminderPreferences, Int>,
                         range: ClosedRange<Int>, step: Int = 1) -> CampusListRow {
        .stepper(title, value: store.preferences[keyPath: key], range: range, step: step) { [store] in
            store.preferences[keyPath: key] = $0
        }
    }

    private func threshold(_ title: String, key: WritableKeyPath<CampusReminderPreferences, Double>, unit: String) -> CampusListRow {
        let value = store.preferences[keyPath: key]
        return .text(title, detail: value.formatted(.number) + " " + unit, action: { [weak self] in
            self?.editThreshold(title, unit: unit, key: key)
        })
    }

    private func editThreshold(_ title: String, unit: String, key: WritableKeyPath<CampusReminderPreferences, Double>) {
        let alert = UIAlertController(title: title, message: "单位：\(unit)", preferredStyle: .alert)
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 8
        formatter.usesGroupingSeparator = false
        let account = store.accountKey
        alert.addTextField { [store] field in
            field.keyboardType = .decimalPad
            field.text = formatter.string(from: NSNumber(value: store.preferences[keyPath: key]))
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "保存", style: .default) { [weak alert, store] _ in
            guard store.accountKey == account, let text = alert?.textFields?.first?.text,
                  let value = Double(text.replacingOccurrences(of: formatter.decimalSeparator ?? ".", with: ".")),
                  value.isFinite, value >= 0 else { return }
            store.preferences[keyPath: key] = value
        })
        present(alert, animated: true)
    }

    private func minuteMenu(selected: Int) -> UIButton {
        var style = UIButton.Configuration.plain()
        style.title = "分钟 · " + String(format: "%02d", selected)
        style.image = UIImage(systemName: "chevron.down")
        style.imagePlacement = .trailing
        style.imagePadding = 8
        let button = UIButton(configuration: style)
        button.contentHorizontalAlignment = .leading
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.showsMenuAsPrimaryAction = true
        button.menu = UIMenu(options: .singleSelection, children: [0, 15, 30, 45].map { minute in
            UIAction(title: String(format: "%02d", minute), state: minute == selected ? .on : .off) { [store] _ in
                store.preferences.dailyMinute = minute
            }
        })
        return button
    }

    private func reminderRow(_ item: CampusReminderCandidate) -> CampusListRow {
        let detail = [item.body, item.fireAt.formatted(date: .abbreviated, time: .shortened)]
            .filter { !$0.isEmpty }.joined(separator: "\n")
        return .text(item.title, detail: detail, icon: item.kind.symbol, action: { [store] in store.open(item) })
    }

    override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath)
        -> UISwipeActionsConfiguration? {
        guard indexPath.section == personalSection, personalIDs.indices.contains(indexPath.row) else { return nil }
        let id = personalIDs[indexPath.row]
        let account = store.accountKey
        let action = UIContextualAction(style: .destructive, title: "删除") { [store] _, _, completion in
            Task { @MainActor in
                guard store.accountKey == account else { completion(false); return }
                store.removePersonal(id)
                completion(true)
            }
        }
        return UISwipeActionsConfiguration(actions: [action])
    }

    private func openEditor() {
        present(UINavigationController(rootViewController: AddCampusReminderController(store: store)), animated: true)
    }

    private var permission: String {
        switch store.authorization {
        case .authorized: "已允许"
        case .provisional, .ephemeral: "临时允许"
        case .denied: "系统已关闭"
        case .notDetermined: "尚未授权"
        @unknown default: "请检查系统设置"
        }
    }

    private var backgroundStatus: String {
        switch UIApplication.shared.backgroundRefreshStatus {
        case .available: "系统允许调度"
        case .denied: "系统已关闭，可在设置中开启"
        case .restricted: "受系统限制"
        @unknown default: "请检查系统设置"
        }
    }
}

private final class AddCampusReminderController: UIViewController, UITextFieldDelegate {
    private let store: CampusReminderStore
    private let account: String
    private let titleField = UITextField()
    private let note = UITextView()
    private let date = UIDatePicker()
    private lazy var save = UIBarButtonItem(systemItem: .save, primaryAction: UIAction { [weak self] _ in self?.saveReminder() })

    init(store: CampusReminderStore) {
        self.store = store
        self.account = store.accountKey
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "新增提醒"
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel,
            primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        navigationItem.rightBarButtonItem = save
        view.backgroundColor = .systemGroupedBackground

        titleField.placeholder = "提醒标题"
        titleField.accessibilityLabel = "提醒标题"
        titleField.returnKeyType = .next
        titleField.delegate = self
        titleField.borderStyle = .roundedRect
        titleField.font = .preferredFont(forTextStyle: .body)
        titleField.adjustsFontForContentSizeCategory = true
        titleField.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        let noteLabel = UILabel()
        noteLabel.text = "备注（可选）"
        noteLabel.font = .preferredFont(forTextStyle: .subheadline)
        noteLabel.adjustsFontForContentSizeCategory = true
        noteLabel.numberOfLines = 0
        noteLabel.isAccessibilityElement = false
        note.accessibilityLabel = "备注（可选）"
        note.backgroundColor = .secondarySystemGroupedBackground
        note.layer.cornerRadius = 8
        note.font = .preferredFont(forTextStyle: .body)
        note.adjustsFontForContentSizeCategory = true
        note.heightAnchor.constraint(equalToConstant: 92).isActive = true
        titleField.addAction(UIAction { [weak self] _ in self?.updateSave() }, for: .editingChanged)
        date.datePickerMode = .dateAndTime
        date.preferredDatePickerStyle = .compact
        date.minimumDate = Date()
        date.date = Date().addingTimeInterval(3600)
        date.accessibilityLabel = "提醒时间"
        date.addAction(UIAction { [weak self] _ in self?.updateSave() }, for: .valueChanged)
        let dateLabel = UILabel()
        dateLabel.text = "提醒时间"
        dateLabel.font = .preferredFont(forTextStyle: .body)
        dateLabel.adjustsFontForContentSizeCategory = true
        dateLabel.numberOfLines = 0
        dateLabel.isAccessibilityElement = false
        let dateRow = UIStackView(arrangedSubviews: [dateLabel, date])
        dateRow.alignment = .center
        dateRow.spacing = 8

        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .interactive
        let form = UIStackView(arrangedSubviews: [titleField, noteLabel, note, dateRow])
        form.axis = .vertical
        form.spacing = 14
        form.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(form)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            form.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 20),
            form.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            form.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 20),
            form.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -20),
            form.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40)
        ])
        updateSave()
    }

    func textFieldShouldReturn(_ field: UITextField) -> Bool {
        note.becomeFirstResponder()
        return true
    }

    private var reminderTitle: String { (titleField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

    private func updateSave() {
        save.isEnabled = !reminderTitle.isEmpty && date.date > Date() && account == store.accountKey
    }

    private func saveReminder() {
        updateSave()
        guard save.isEnabled else { return }
        store.add(.init(title: String(reminderTitle.prefix(100)), body: String((note.text ?? "").prefix(500)), date: date.date))
        Task { [store] in await store.refreshPersonalSchedule() }
        dismiss(animated: true)
    }
}
