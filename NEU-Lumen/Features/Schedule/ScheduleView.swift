import EventKit
import Observation
import SwiftUI
import UIKit

struct ScheduleView: UIViewControllerRepresentable {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.scenePhase) private var phase
    @State private var sceneState = CampusSceneState()

    func makeUIViewController(context: Context) -> UINavigationController {
        sceneState.phase = phase
        return UINavigationController(rootViewController: CampusScheduleController(environment: environment, sceneState: sceneState))
    }

    func updateUIViewController(_ controller: UINavigationController, context: Context) {
        let newPhase = phase
        guard sceneState.phase != newPhase else { return }
        Task { @MainActor in self.sceneState.phase = newPhase }
    }
}

final class CampusScheduleController: CampusListController, UIAdaptivePresentationControllerDelegate {
    private let environment: AppEnvironment
    private let sceneState: CampusSceneState
    private let tabScrollActivity: TabBarScrollActivity?
    private var active = false
    private var weekOffset = 0
    private var account: UUID?
    private var observedSunday: Date?
    private var sceneActive = false
    private var weekTask: Task<Void, Never>?
    private var calendarChangeTask: Task<Void, Never>?
    private var afterDismissal: (() -> Void)?
    private var repo: PortalRepository { environment.repository }
    private var currentWeekNumber: Int { Semester.weekNumberOf(Date()) }
    private var displayWeek: Int { currentWeekNumber + weekOffset }
    private var weekStartSunday: Date { Semester.weekStart(of: displayWeek) }
    private var weekDates: [Date] {
        (1...7).compactMap { Calendar.current.date(byAdding: .day, value: $0, to: weekStartSunday) }
    }

    init(environment: AppEnvironment, sceneState: CampusSceneState, scrollActivity: TabBarScrollActivity? = nil) {
        self.environment = environment
        self.sceneState = sceneState
        self.tabScrollActivity = scrollActivity
        super.init()
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        weekTask?.cancel()
        calendarChangeTask?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "课表"
        navigationItem.largeTitleDisplayMode = .never
        let settings = UIBarButtonItem(image: UIImage(systemName: "slider.horizontal.3"), menu: UIMenu(children: [
            UIAction(title: "学期、节假日与调课", image: UIImage(systemName: "sun.max")) { [weak self] _ in
                self?.openScheduleSettings()
            },
            UIAction(title: "日历与提醒事项", image: UIImage(systemName: "calendar.badge.clock")) { [weak self] _ in
                self?.openSystemCalendar()
            }
        ]))
        settings.accessibilityLabel = "课表设置"
        navigationItem.leftBarButtonItem = settings
        let add = UIBarButtonItem(image: UIImage(systemName: "plus"),
            primaryAction: UIAction { [weak self] _ in self?.addEvent() })
        add.accessibilityLabel = "添加日程"
        let refresh = UIBarButtonItem(image: UIImage(systemName: "arrow.clockwise"),
            primaryAction: UIAction { [weak self] _ in self?.startWeekLoad(force: true) })
        refresh.accessibilityLabel = "刷新课表"
        navigationItem.rightBarButtonItems = [add, refresh]
        NotificationCenter.default.addObserver(self, selector: #selector(calendarChanged), name: .EKEventStoreChanged, object: nil)
        observe()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        active = true
        render()
        startWeekLoad()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        active = false
        weekTask?.cancel()
        calendarChangeTask?.cancel()
        tabScrollActivity?.restore()
    }

    private func observe() {
        let (epoch, sunday, foreground, sections) = withObservationTracking {
            (environment.session.requestEpoch, weekStartSunday, sceneState.phase == .active, scheduleSections)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        let accountChanged = account != epoch
        let weekChanged = observedSunday != sunday
        let foregroundChanged = sceneActive != foreground
        let hadAccount = account != nil
        account = epoch
        observedSunday = sunday
        sceneActive = foreground
        if accountChanged, hadAccount {
            presentedViewController?.dismiss(animated: false)
            afterDismissal = nil
        }
        if active && (accountChanged || weekChanged || foregroundChanged && foreground) { startWeekLoad() }
        apply(sections: sections, refresh: { [weak self] in await self?.loadWeek(force: true) },
              scrollActivity: tabScrollActivity)
    }

    private func render() {
        apply(sections: scheduleSections, refresh: { [weak self] in await self?.loadWeek(force: true) },
              scrollActivity: tabScrollActivity)
    }

    private func shiftWeek(_ offset: Int?) {
        weekOffset = offset.map { weekOffset + $0 } ?? 0
        observedSunday = weekStartSunday
        render()
        startWeekLoad()
    }

    private func startWeekLoad(force: Bool = false) {
        weekTask?.cancel()
        weekTask = Task { [weak self] in await self?.loadWeek(force: force) }
    }

    @objc private func calendarChanged() {
        repo.systemCalendar.invalidateAgenda()
        calendarChangeTask?.cancel()
        guard active else { return }
        calendarChangeTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            await self?.refreshSystemAgenda()
        }
    }

    private func openScheduleSettings() {
        let form = ScheduleSettingsController(environment: environment, onClose: { [weak self] in self?.closeSheet() })
        showSheet(UINavigationController(rootViewController: form), onDismiss: { [weak self] in self?.startWeekLoad() })
    }

    private func openSystemCalendar() {
        let form = SystemCalendarController(repository: repo, sunday: weekStartSunday)
        form.onClose = { [weak self] in self?.closeSheet() }
        showSheet(UINavigationController(rootViewController: form), onDismiss: { [weak self] in
            Task { await self?.refreshSystemAgenda() }
        })
    }

    private func openAgendaItem(_ item: SystemAgendaItem) {
        if item.isReminder {
            repo.systemCalendar.completeReminder(id: item.id)
        } else if let event = repo.systemCalendar.event(for: item) {
            let editor = SystemEventEditor(event: event, store: repo.systemCalendar.store) { [weak self] in self?.closeSheet() }
            showHosted(editor, onDismiss: { [weak self] in Task { await self?.refreshSystemAgenda(force: true) } })
        } else {
            let alert = UIAlertController(title: "此日程已更新，请刷新课表。", message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .cancel))
            present(alert, animated: true)
        }
    }

    private func openCourse(_ occurrence: CourseOccurrence) {
        showHosted(CourseDetailSheet(occurrence: occurrence) { [repo] id in repo.planner.remove(id: id) })
    }

    private func addEvent() {
        showHosted(AddEventSheet { [repo] event in repo.planner.add(event) })
    }

    private func showHosted<Content: View>(_ content: Content, onDismiss: (() -> Void)? = nil) {
        let host = UIHostingController(rootView: CampusHostedContent(environment: environment, sceneState: sceneState, content: content))
        showSheet(host, onDismiss: onDismiss)
    }

    private func showSheet(_ controller: UIViewController, onDismiss: (() -> Void)?) {
        guard presentedViewController == nil else { return }
        controller.modalPresentationStyle = .pageSheet
        controller.presentationController?.delegate = self
        afterDismissal = onDismiss
        present(controller, animated: true)
    }

    private func closeSheet() {
        presentedViewController?.dismiss(animated: true) { [weak self] in self?.didCloseSheet() }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { didCloseSheet() }

    private func didCloseSheet() {
        let action = afterDismissal
        afterDismissal = nil
        action?()
    }

    private func loadWeek(force: Bool = false) async {
        let sunday = weekStartSunday
        await repo.ensureLoadedForCurrentUser()
        guard !Task.isCancelled else { return }
        async let portal: Void = repo.loadTimetable(starting: sunday, force: force)
        if sunday == weekStartSunday { await refreshSystemAgenda(force: force) }
        await portal
    }

    private func refreshSystemAgenda(force: Bool = false) async {
        guard active, !Task.isCancelled, let first = weekDates.first else { return }
        await repo.systemCalendar.refresh(start: first, end: Calendar.current.date(byAdding: .day, value: 7, to: first)!, force: force)
    }

    private var scheduleSections: [CampusListSection] {
        let week = displayWeek
        let snapshot = repo.displayWeekSnapshot(starting: weekStartSunday)
        let current = currentWeekNumber
        var overview: [CampusListRow] = [.custom { [weak self] in
            TimetableWeekBar(week: week, current: current,
                             previous: { [weak self] in self?.shiftWeek(-1) },
                             next: { [weak self] in self?.shiftWeek(1) },
                             today: { [weak self] in self?.shiftWeek(nil) })
        }]
        if week < 1 || week > Semester.totalWeeks {
            overview.append(.text("假期中（第 \(week) 周）", icon: "sun.max.fill", tint: .systemOrange))
        } else if Semester.isExamWeek(week) {
            overview.append(.text("考试周", icon: "pencil.line", tint: .systemRed))
        }
        overview += weekDates.compactMap { date in
            repo.holidays.label(on: date).map { .text(PortalDate.isoDay(date), detail: $0, tint: .systemOrange) }
        }
        if !repo.holidays.enabled { overview.append(.text("自动节假日休息已关闭")) }
        if !repo.holidays.status.isEmpty { overview.append(.text(repo.holidays.status)) }

        var sections = [CampusListSection(rows: overview + [.custom { [weak self] in
            TimetableGridView(snapshot: snapshot) { [weak self] in self?.openCourse($0) }
        }])]
        let exams = repo.untimedScheduleExams(starting: weekStartSunday)
        if !exams.isEmpty {
            sections.append(CampusListSection(title: "时间尚未完整公布的考试", rows: exams.map { exam in
                let detail = [exam.dateText, exam.timeText.isEmpty ? "时间待公布" : exam.timeText, exam.place]
                    .filter { !$0.isEmpty }.joined(separator: " · ")
                return .text(exam.title, detail: detail, icon: "pencil.line")
            }))
        }

        var agenda: [CampusListRow] = [.text("管理日历与提醒事项", icon: "calendar.badge.clock", action: { [weak self] in self?.openSystemCalendar() })]
        if repo.systemCalendar.agenda.isEmpty { agenda.append(.text("本周暂无所选系统日程，可在管理中连接并选择来源。")) }
        agenda += repo.systemCalendar.agenda.map { item in
            let date = PortalDate.isoDay(item.date)
            let time = item.allDay ? "全天" : item.date.formatted(date: .omitted, time: .shortened)
            let detail = [date, time, item.source, item.location].filter { !$0.isEmpty }.joined(separator: " · ")
            return .text(item.title, detail: detail, icon: item.isReminder ? "circle" : "calendar", action: { [weak self] in
                self?.openAgendaItem(item)
            })
        }
        sections.append(CampusListSection(title: "系统日历与提醒", rows: agenda))
        var status: [CampusListRow] = []
        if let text = repo.timetableExamStatus { status.append(.text(text, icon: "exclamationmark.triangle")) }
        if let text = repo.scheduleCacheWarning { status.append(.text(text)) }
        switch repo.displayWeekState(starting: weekStartSunday) {
        case .loading: status.append(.text("正在同步课表…", icon: "arrow.clockwise"))
        case .failed(let message):
            status.append(.text("重新同步课表", detail: message, icon: "arrow.clockwise", action: { [weak self] in
                self?.startWeekLoad(force: true)
            }))
        default: break
        }
        if !status.isEmpty { sections.append(CampusListSection(rows: status)) }
        return sections
    }
}

private final class TimetableWeekBar: UIStackView {
    init(week: Int, current: Int, previous: @escaping () -> Void, next: @escaping () -> Void, today: @escaping () -> Void) {
        super.init(frame: .zero)
        alignment = .center
        spacing = 8
        isLayoutMarginsRelativeArrangement = true
        directionalLayoutMargins = .init(top: 5, leading: 8, bottom: 5, trailing: 8)
        let label = UILabel()
        label.text = week == current ? "第 \(week) 周 · 本周" : "第 \(week) 周"
        label.textAlignment = .center
        label.font = .preferredFont(forTextStyle: .headline)
        label.adjustsFontForContentSizeCategory = true
        let left = button("上一周", symbol: "chevron.left", run: previous)
        left.isEnabled = week > 1
        addArrangedSubview(left)
        addArrangedSubview(label)
        addArrangedSubview(button("下一周", symbol: "chevron.right", run: next))
        if week != current { addArrangedSubview(button("今天", run: today)) }
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func button(_ title: String, symbol: String? = nil, run: @escaping () -> Void) -> UIButton {
        let button = UIButton(type: .system)
        if let symbol { button.setImage(UIImage(systemName: symbol), for: .normal) }
        else { button.setTitle(title, for: .normal) }
        button.accessibilityLabel = title
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.addAction(UIAction { _ in run() }, for: .primaryActionTriggered)
        return button
    }
}

private final class TimetableGridView: UIView {
    private static let periodHeight: CGFloat = 52
    private static let headingHeight: CGFloat = 42
    private let clockLabels: [UILabel]
    private let days: [(head: UILabel, bands: [UIView], blocks: [(TimetablePlacement, UIButton)])]

    init(snapshot: ScheduleWeekSnapshot, open: @escaping (CourseOccurrence) -> Void) {
        let calendar = Calendar.current
        let names = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]
        clockLabels = (0..<5).map { pair in
            let start = Semester.hm(Semester.periodStarts[pair * 2])
            let end = Semester.hm(Semester.periodEnds[pair * 2 + 1])
            return Self.label("\(pair * 2 + 1)–\(pair * 2 + 2)节\n\(start)\n\(end)", size: 8)
        }
        days = snapshot.days.map { day in
            let date = day.date
            let today = calendar.isDateInToday(date)
            let name = names[PlannerEvent.mondayBasedWeekday(date) - 1]
            let head = Self.label("\(name)\n\(calendar.component(.month, from: date))/\(calendar.component(.day, from: date))", size: 10)
            if today {
                head.backgroundColor = AppTheme.tintColor.withAlphaComponent(0.14)
                head.textColor = AppTheme.tintColor
                head.layer.cornerRadius = 8
                head.clipsToBounds = true
            }
            let bands = (0..<5).map { _ in
                let view = UIView()
                view.backgroundColor = today ? AppTheme.tintColor.withAlphaComponent(0.07) : .tertiarySystemFill
                view.layer.cornerRadius = 7
                return view
            }
            let blocks = day.placements.map { ($0, Self.block($0, open: open)) }
            return (head, bands, blocks)
        }
        super.init(frame: .zero)
        clockLabels.forEach(addSubview)
        for day in days {
            addSubview(day.head)
            day.bands.forEach(addSubview)
            day.blocks.forEach { addSubview($0.1) }
        }
        heightAnchor.constraint(equalToConstant: Self.headingHeight + 10 * Self.periodHeight + 12).isActive = true
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let left: CGFloat = 38
        let width = max(1, (bounds.width - left - 14) / CGFloat(max(1, days.count)))
        let top = Self.headingHeight + 6
        let row = 2 * Self.periodHeight
        for (pair, label) in clockLabels.enumerated() {
            label.frame = CGRect(x: 2, y: top + CGFloat(pair) * row, width: left - 4, height: row)
        }
        for (column, day) in days.enumerated() {
            let x = left + CGFloat(column) * width
            day.head.frame = CGRect(x: x, y: 4, width: max(1, width - 3), height: Self.headingHeight - 4)
            for (pair, band) in day.bands.enumerated() {
                band.frame = CGRect(x: x, y: top + CGFloat(pair) * row, width: max(1, width - 3), height: row - 4)
            }
            for (placement, button) in day.blocks {
                let lane = width / CGFloat(max(1, placement.laneCount))
                button.frame = CGRect(x: x + CGFloat(placement.lane) * lane,
                    y: top + CGFloat(placement.firstPeriod - 1) * Self.periodHeight,
                    width: max(1, lane - 3), height: CGFloat(placement.periodCount) * Self.periodHeight - 4)
            }
        }
    }

    private static func label(_ text: String, size: CGFloat) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .systemFont(ofSize: size, weight: .medium)
        label.textAlignment = .center
        label.numberOfLines = 0
        return label
    }

    private static func block(_ placement: TimetablePlacement, open: @escaping (CourseOccurrence) -> Void) -> UIButton {
        let occurrence = placement.occurrence
        let exam = occurrence.slot.kind == "exam"
        let button = UIButton(type: .system)
        button.backgroundColor = exam ? .systemRed : UIColor(AppTheme.courseColor(for: occurrence.slot.name))
        button.layer.cornerRadius = 7
        button.clipsToBounds = true
        let name = label(occurrence.slot.name, size: 10)
        name.font = .boldSystemFont(ofSize: 10)
        name.numberOfLines = placement.periodCount > 2 ? 6 : 3
        let room = label(occurrence.slot.room, size: 8)
        room.numberOfLines = 2
        var labels = [name, room]
        if exam { labels.append(label("考试", size: 8)) }
        else if placement.periodCount > 2 { labels.append(label("第 \(placement.firstPeriod)–\(placement.lastPeriod) 节", size: 8)) }
        for label in labels { label.textColor = .white; label.textAlignment = .natural }
        let stack = UIStackView(arrangedSubviews: labels)
        stack.axis = .vertical
        stack.spacing = 2
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: button.topAnchor, constant: 3),
            stack.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: 3),
            stack.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -3)
        ])
        let day = occurrence.date.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).year().month().day().weekday(.wide))
        let time: String
        if let interval = LiveActivitySchedule.interval(for: occurrence) {
            let endDate: Date.FormatStyle.DateStyle = Calendar.current.isDate(interval.start, inSameDayAs: interval.end) ? .omitted : .abbreviated
            time = interval.start.formatted(date: .omitted, time: .shortened) + " 至 " +
                interval.end.formatted(date: endDate, time: .shortened)
        } else {
            time = Semester.hm(occurrence.slot.startMinutes) + " 至 " + Semester.hm(occurrence.slot.endMinutes)
        }
        button.accessibilityLabel = "\(day)，\(exam ? "考试：" : "")\(occurrence.slot.name)，\(time)，\(occurrence.slot.room)"
        button.accessibilityHint = "打开安排详情"
        button.addAction(UIAction { _ in open(occurrence) }, for: .primaryActionTriggered)
        return button
    }
}

struct TimetableExamSummary: View {
    let exam: AcademicExam

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(exam.title, systemImage: "pencil.line").font(.subheadline)
            Text([exam.dateText, exam.timeText.isEmpty ? "时间待公布" : exam.timeText, exam.place]
                .filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// 事件详情。
struct CourseDetailSheet: View {
    let occurrence: CourseOccurrence
    let onDelete: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(AppEnvironment.self) private var environment
    @State private var deleting = false
    @State private var detailDetent = PresentationDetent.medium

    var body: some View {
        NavigationStack {
            List {
                LabeledContent("名称", value: occurrence.slot.name)
                LabeledContent("日期", value: PortalDate.isoDay(occurrence.date))
                LabeledContent("时间", value: "\(Semester.hm(occurrence.slot.startMinutes)) – \(Semester.hm(occurrence.slot.endMinutes))")
                LabeledContent("地点", value: occurrence.slot.room)
                if let scheduled = environment.repository.scheduleExam(for: occurrence) {
                    if !scheduled.exam.seat.isEmpty {
                        LabeledContent("座位号", value: scheduled.exam.seat)
                    }
                    if !scheduled.exam.teachers.isEmpty {
                        LabeledContent("监考教师", value: scheduled.exam.teachers)
                    }
                    ScheduledLiveActivityButton(exam: scheduled.exam, term: scheduled.term)
                } else {
                    ScheduledLiveActivityButton(course: occurrence)
                }
                if !occurrence.slot.room.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    NavigationLink {
                        IndoorNavigationView(destination: occurrence.slot.room)
                            .onAppear { detailDetent = .large }
                    } label: {
                        Label("楼内导航 · Pathly", systemImage: "figure.walk")
                    }
                }
                LabeledContent("类型", value: occurrence.slot.kind == "custom" ? "本机日程" : occurrence.slot.kind == "exam" ? "考试" : "课程")
                if let eventID = occurrence.slot.eventID,
                   let event = environment.repository.planner.events.first(where: { $0.id == eventID }), !event.note.isEmpty {
                    LabeledContent("备注", value: event.note)
                }
            }
            .navigationTitle("详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let eventID = occurrence.slot.eventID {
                    Button(role: .destructive) {
                        deleting = true
                    } label: {
                        Text("删除此日程")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .padding()
                    .confirmationDialog("删除此本机日程？", isPresented: $deleting, titleVisibility: .visible) {
                        Button("删除日程", role: .destructive) { onDelete(eventID); dismiss() }
                        Button("取消", role: .cancel) {}
                    } message: { Text(occurrence.slot.name) }
                }
            }
        }
        .presentationDetents([.medium, .large], selection: $detailDetent)
    }
}

/// 添加本机日程。
struct AddEventSheet: View {
    var onAdd: (PlannerEvent) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var date = Date()
    @State private var startPeriod = 1
    @State private var endPeriod = 2
    @State private var room = ""
    @State private var note = ""

    init(date: Date = Date(), onAdd: @escaping (PlannerEvent) -> Void) {
        self.onAdd = onAdd
        _date = State(initialValue: date)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("日程") {
                    TextField("名称（如：高数期中考试）", text: $name)
                }
                Section("时间") {
                    DatePicker("日期", selection: $date, displayedComponents: .date)
                    Picker("开始节次", selection: $startPeriod) {
                        ForEach(1...10, id: \.self) { p in
                            Text("第\(p)节 \(Semester.hm(Semester.periodStarts[p - 1]))").tag(p)
                        }
                    }
                    Picker("结束节次", selection: $endPeriod) {
                        ForEach(startPeriod...10, id: \.self) { p in
                            Text("第\(p)节 \(Semester.hm(Semester.periodEnds[p - 1]))").tag(p)
                        }
                    }
                }
                Section("地点与备注") {
                    TextField("地点（可选）", text: $room)
                    TextField("备注（可选）", text: $note)
                }
            }
            .navigationTitle("添加日程")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let event = PlannerEvent(
                            name: name.trimmingCharacters(in: .whitespaces),
                            dateIso: PortalDate.isoDay(date),
                            startMinutes: Semester.periodStarts[startPeriod - 1],
                            endMinutes: Semester.periodEnds[endPeriod - 1],
                            room: room,
                            note: note
                        )
                        onAdd(event)
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onChange(of: startPeriod) { _, newValue in
                if endPeriod < newValue {
                    endPeriod = newValue
                }
            }
        }
    }
}
