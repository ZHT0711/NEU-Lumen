import EventKit
import Observation
import SwiftUI
import UIKit

struct NativeAgendaView: UIViewControllerRepresentable {
    var active = true
    var showCoursesFirst = false
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.scenePhase) private var phase
    @State private var sceneState = CampusSceneState()

    func makeUIViewController(context: Context) -> NativeAgendaController {
        sceneState.phase = phase
        return NativeAgendaController(environment: environment, sceneState: sceneState,
                                      active: active, showCoursesFirst: showCoursesFirst)
    }

    func updateUIViewController(_ controller: NativeAgendaController, context: Context) {
        controller.setActive(active)
        let updatedPhase = phase
        guard sceneState.phase != updatedPhase else { return }
        Task { @MainActor in sceneState.phase = updatedPhase }
    }
}

/// A daily reading of the same adjusted timetable and device planner as the weekly schedule.
final class NativeAgendaController: UIViewController, UIAdaptivePresentationControllerDelegate {
    private enum Source: Int, CaseIterable { case all, courses, personal }

    private let environment: AppEnvironment
    private let sceneState: CampusSceneState
    private let table = CampusListController()
    private let date = UIDatePicker()
    private let filter = CampusSegmentedControl(titles: ["全部", "课程", "日程"], label: "日程来源")
    private var source: Source
    private var isActive: Bool
    private var visible = false
    private var epoch: UUID?
    private var previousNetworkRevision: Int?
    private var previousForeground = false
    private var loadTask: Task<Void, Never>?
    private var systemTask: Task<Void, Never>?
    private var afterDismissal: (() -> Void)?
    private var repo: PortalRepository { environment.repository }
    private var day: Date { date.date }
    private var sunday: Date { Semester.weekStart(of: Semester.displayWeekNumber(containing: day)) }
    var onClose: (() -> Void)?

    init(environment: AppEnvironment, sceneState: CampusSceneState, active: Bool = true, showCoursesFirst: Bool = false) {
        self.environment = environment
        self.sceneState = sceneState
        isActive = active
        source = showCoursesFirst ? .courses : .all
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        loadTask?.cancel()
        systemTask?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        title = onClose == nil ? "校园日程" : "今日课表"
        navigationItem.largeTitleDisplayMode = .never
        if onClose != nil {
            navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done,
                primaryAction: UIAction { [weak self] _ in self?.onClose?() })
        }
        buildContent()
        NotificationCenter.default.addObserver(self, selector: #selector(calendarChanged),
            name: .EKEventStoreChanged, object: nil)
        observe()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        visible = true
        load()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        visible = false
        loadTask?.cancel()
        systemTask?.cancel()
    }

    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        if active { load() }
        else { loadTask?.cancel(); systemTask?.cancel() }
    }

    private func buildContent() {
        filter.selectedSegmentIndex = source.rawValue
        filter.onSelect = { [weak self] index in
            guard let self, let source = Source(rawValue: index) else { return }
            self.source = source
            self.render()
        }
        date.datePickerMode = .date
        date.preferredDatePickerStyle = .compact
        date.accessibilityLabel = "查看日期"
        date.addAction(UIAction { [weak self] _ in self?.dateChanged() }, for: .valueChanged)
        let title = UILabel()
        title.text = "查看日期"
        title.font = .preferredFont(forTextStyle: .body)
        title.adjustsFontForContentSizeCategory = true
        title.isAccessibilityElement = false
        let dateRow = UIStackView(arrangedSubviews: [title, date])
        dateRow.alignment = .center
        dateRow.spacing = 8
        let days = UIStackView(arrangedSubviews: [
            button("前一天", icon: "chevron.left") { [weak self] in self?.move(-1) },
            button("今天") { [weak self] in self?.move(nil) },
            button("后一天", icon: "chevron.right") { [weak self] in self?.move(1) }
        ])
        days.distribution = .fillEqually
        let header = UIStackView(arrangedSubviews: [filter, dateRow, days])
        header.axis = .vertical
        header.spacing = 4
        header.isLayoutMarginsRelativeArrangement = true
        let controls: UIView
        if onClose == nil {
            table.usesServiceCards = true
            header.directionalLayoutMargins = .init(top: 8, leading: 12, bottom: 4, trailing: 12)
            AppTheme.styleSectionCard(header)
            let inset = UIStackView(arrangedSubviews: [header])
            inset.axis = .vertical
            inset.isLayoutMarginsRelativeArrangement = true
            inset.directionalLayoutMargins = .init(top: 4, leading: 0, bottom: 4, trailing: 0)
            controls = inset
        } else {
            header.directionalLayoutMargins = .init(top: 8, leading: 16, bottom: 4, trailing: 16)
            controls = header
        }
        addChild(table)
        let content = UIStackView(arrangedSubviews: [controls, table.view])
        content.axis = .vertical
        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content)
        let safe = view.safeAreaLayoutGuide
        let horizontalInset = onClose == nil ? AppTheme.sectionCardInset : 0
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: horizontalInset),
            content.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -horizontalInset),
            content.topAnchor.constraint(equalTo: safe.topAnchor),
            content.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        table.didMove(toParent: self)
    }

    private func button(_ title: String, icon: String? = nil, action: @escaping () -> Void) -> UIButton {
        var style = UIButton.Configuration.plain()
        style.title = title
        style.image = icon.flatMap { UIImage(systemName: $0) }
        style.imagePadding = 4
        let button = UIButton(configuration: style)
        button.addAction(UIAction { _ in action() }, for: .primaryActionTriggered)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return button
    }

    private func observe() {
        let (account, network, foreground, state, sections) = withObservationTracking {
            (environment.session.requestEpoch, environment.session.networkRevision, sceneState.phase == .active,
             repo.displayWeekState(starting: sunday), makeSections())
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        let accountChanged = epoch != account
        let accountKnown = epoch != nil
        let networkChanged = previousNetworkRevision != network
        let foregroundChanged = previousForeground != foreground
        epoch = account
        previousNetworkRevision = network
        previousForeground = foreground
        if accountChanged && accountKnown {
            source = .all
            filter.selectedSegmentIndex = source.rawValue
            afterDismissal = nil
            presentedViewController?.dismiss(animated: false)
            render()
            load()
        } else {
            apply(sections)
            if networkChanged, case .failed = state { load(force: true) }
            if foregroundChanged && foreground { loadSystem() }
        }
    }

    private func move(_ offset: Int?) {
        let newDate = offset.flatMap { Calendar.current.date(byAdding: .day, value: $0, to: day) } ?? Date()
        date.setDate(newDate, animated: true)
        dateChanged()
    }

    private func dateChanged() {
        render()
        load()
    }

    private func render() { apply(makeSections()) }

    private func apply(_ sections: [CampusListSection]) {
        table.apply(sections: sections, refresh: { [weak self] in await self?.refresh(force: true) }, scrollActivity: nil)
    }

    private func makeSections() -> [CampusListSection] {
        let tools = CampusListSection(footer: "课程采用课表中的节假日与调课规则。本机日程与课表共用；系统日历需授权并选择来源。", rows: [
            .text("添加日程", icon: "plus", action: { [weak self] in self?.addEvent() }),
            .text("日历与提醒", icon: "calendar", action: { [weak self] in self?.manageCalendar() })
        ])
        var sections = [tools, scheduleSection]
        if source != .courses { sections.append(systemSection) }
        sections.append(CampusListSection(rows: [
            .text("学期校历与周次", icon: "calendar", action: { [weak self] in self?.openAcademicCalendar() })
        ]))
        return sections
    }

    private var scheduleSection: CampusListSection {
        let occurrences = repo.displayWeekOccurrences(starting: sunday).filter { item in
            Calendar.current.isDate(item.date, inSameDayAs: day) &&
                (source == .all || (source == .courses ? item.slot.eventID == nil : item.slot.eventID != nil))
        }.sorted { $0.slot.startMinutes < $1.slot.startMinutes }
        let untimed = source == .personal ? [] : repo.untimedScheduleExams(starting: sunday).filter {
            String($0.dateText.prefix(10)) == PortalDate.isoDay(day)
        }

        var rows: [CampusListRow] = []
        switch repo.displayWeekState(starting: sunday) {
        case .loading: rows.append(.text("正在读取课表…", icon: "arrow.clockwise"))
        case .failed(let message):
            rows.append(.text("重新读取课表", detail: message, icon: "exclamationmark.triangle", tint: .systemOrange,
                              action: { [weak self] in self?.load(force: true) }))
        default: break
        }
        if source != .personal, let status = repo.timetableExamStatus(week: Semester.weekNumberOf(sunday)) {
            rows.append(.text(status))
        }
        if occurrences.isEmpty && untimed.isEmpty { rows.append(.text("当天暂无已读取的课表安排")) }
        rows += occurrences.map { item in
            let slot = item.slot
            let time = slot.hasUnpublishedExamEnd ? slot.timeText : TimetableClock.hm(slot.startMinutes) + "–" + TimetableClock.hm(slot.endMinutes)
            let label = slot.kind == "exam" ? "考试" : (slot.eventID != nil ? "本机日程" : "")
            let detail = [time, slot.room, slot.teacher, label].filter { !$0.isEmpty }.joined(separator: " · ")
            return .text(slot.name, detail: detail, icon: slot.kind == "exam" ? "pencil.line" : "clock",
                         action: { [weak self] in self?.openCourse(item) })
        }
        rows += untimed.map { exam in
            .text(exam.title, detail: [exam.dateText, exam.timeText.isEmpty ? "时间待公布" : exam.timeText, exam.place]
                .filter { !$0.isEmpty }.joined(separator: " · "), icon: "pencil.line")
        }
        return CampusListSection(title: "课程、考试与本机日程", rows: rows)
    }

    private var systemSection: CampusListSection {
        let items = repo.systemCalendar.agenda.filter { $0.occurs(on: day) }
        var rows: [CampusListRow] = items.map { item in
            let time = item.allDay ? "全天" : item.date.formatted(date: .omitted, time: .shortened)
            let detail = [time, item.source, item.location].filter { !$0.isEmpty }.joined(separator: " · ")
            return .text(item.title, detail: detail, icon: item.isReminder ? "circle" : "calendar",
                         action: { [weak self] in self?.openSystemItem(item) })
        }
        if rows.isEmpty { rows.append(.text("当天暂无所选来源的日程，可在“日历与提醒”中连接和选择。")) }
        if let message = repo.systemCalendar.message { rows.append(.text(message)) }
        return CampusListSection(title: "系统日历与提醒", rows: rows)
    }

    private func load(force: Bool = false) {
        guard isActive, visible else { return }
        loadTask?.cancel()
        loadTask = Task { [weak self] in await self?.refresh(force: force) }
    }

    private func refresh(force: Bool) async {
        let requestedDay = day
        await repo.loadTimetable(starting: sunday, force: force)
        guard requestedDay == day, !Task.isCancelled else { return }
        await refreshSystem(force: force)
    }

    private func loadSystem(force: Bool = false) {
        guard isActive, visible else { return }
        systemTask?.cancel()
        systemTask = Task { [weak self] in await self?.refreshSystem(force: force) }
    }

    private func refreshSystem(force: Bool) async {
        guard isActive, !Task.isCancelled else { return }
        let start = Calendar.current.startOfDay(for: day)
        guard let end = Calendar.current.date(byAdding: .day, value: 1, to: start) else { return }
        await repo.systemCalendar.refresh(start: start, end: end, force: force)
    }

    @objc private func calendarChanged() {
        repo.systemCalendar.invalidateAgenda()
        loadSystem()
    }

    private func addEvent() {
        guard let writeEvent = repo.plannerEventWriter() else {
            let alert = UIAlertController(title: "账号尚未就绪", message: "请稍后再添加日程。", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .cancel))
            present(alert, animated: true)
            return
        }
        let editor = AddEventController(date: day, conflicts: repo.plannerConflictCheck(), onAdd: writeEvent)
        show(UINavigationController(rootViewController: editor), onDismiss: nil)
    }

    private func openCourse(_ occurrence: CourseOccurrence) {
        let navigation = CourseDetailController.navigation(occurrence: occurrence, environment: environment) {
            [repo] in repo.planner.remove(id: $0)
        }
        show(navigation, onDismiss: nil)
    }

    private func manageCalendar() {
        let controller = SystemCalendarController(repository: repo, sunday: sunday)
        controller.onClose = { [weak self] in self?.closeSheet() }
        show(UINavigationController(rootViewController: controller), onDismiss: { [weak self] in self?.loadSystem() })
    }

    private func openSystemItem(_ item: SystemAgendaItem) {
        if item.isReminder {
            let alert = UIAlertController(title: "将此提醒标记为完成？", message: item.title, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            let expectedEpoch = environment.session.requestEpoch
            alert.addAction(UIAlertAction(title: "标记完成", style: .default) { [weak self] _ in
                guard let self, self.environment.session.requestEpoch == expectedEpoch else { return }
                self.repo.systemCalendar.completeReminder(id: item.id)
            })
            present(alert, animated: true)
        } else if let event = repo.systemCalendar.event(for: item) {
            let editor = SystemEventNavigationController(event: event) { [weak self] in self?.closeSheet() }
            show(editor, onDismiss: { [weak self] in self?.loadSystem(force: true) })
        } else {
            let alert = UIAlertController(title: "日程已更新", message: "关闭后刷新，再查看此日程。", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .cancel))
            present(alert, animated: true)
        }
    }

    private func openAcademicCalendar() {
        let page = AcademicCalendarController(environment: environment) {}
        page.title = "校历与周次"
        page.navigationItem.largeTitleDisplayMode = .never
        page.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done,
            primaryAction: UIAction { [weak self] _ in self?.closeSheet() })
        page.openWeb = { [weak self, weak page] in
            guard let self, let page else { return }
            let browser = PortalBrowserController.navigation(request: .init(url: AcademicWebSyncSheet.entryURL),
                                                            environment: self.environment, sceneState: self.sceneState)
            page.present(browser, animated: true)
        }
        show(UINavigationController(rootViewController: page), onDismiss: nil)
    }

    private func show(_ controller: UIViewController, onDismiss: (() -> Void)?) {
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
}
