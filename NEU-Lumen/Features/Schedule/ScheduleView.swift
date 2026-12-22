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
        let navigation = UINavigationController(rootViewController: CampusScheduleController(environment: environment, sceneState: sceneState))
        navigation.navigationBar.tintColor = AppTheme.interactiveTint
        return navigation
    }

    func updateUIViewController(_ controller: UINavigationController, context: Context) {
        let newPhase = phase
        guard sceneState.phase != newPhase else { return }
        Task { @MainActor in self.sceneState.phase = newPhase }
    }
}

final class CampusScheduleController: CampusListController, UIAdaptivePresentationControllerDelegate {
    override var playsGenericActionSelectionFeedback: Bool { false }

    private let environment: AppEnvironment
    private let sceneState: CampusSceneState
    private let tabScrollActivity: TabBarScrollActivity?
    private var active = false
    private var weekOffset = 0
    private let mode = UISegmentedControl(items: ["周课表", "日课表"])
    private var isDaily: Bool { mode.selectedSegmentIndex == 1 }
    private var focusedDay: Date?
    private var scrollToTodayOnAppearance = false
    private var daySwipes: [UISwipeGestureRecognizer] = []
    private var account: UUID?
    private var observedSunday: Date?
    private var sceneActive = false
    private var weekTask: Task<Void, Never>?
    private var calendarChangeTask: Task<Void, Never>?
    private var afterDismissal: (() -> Void)?
    private var repo: PortalRepository { environment.repository }
    private var currentWeekNumber: Int { Semester.displayWeekNumber(containing: Date()) }
    private var displayWeek: Int { currentWeekNumber + weekOffset }
    private var selectedDate: Date { Semester.displayDate(in: displayWeek, matching: focusedDay ?? Date()) }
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
        navigationItem.title = "课表"
        navigationItem.largeTitleDisplayMode = .never
        mode.selectedSegmentIndex = 0
        mode.accessibilityIdentifier = "schedule.mode"
        mode.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.daySwipes.forEach { $0.isEnabled = self.isDaily }
            self.render()
            self.scrollToSchedule()
        }, for: .valueChanged)
        navigationItem.titleView = mode
        for direction in [UISwipeGestureRecognizer.Direction.left, .right] {
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(swipeDay(_:)))
            swipe.direction = direction
            swipe.isEnabled = false
            tableView.addGestureRecognizer(swipe)
            daySwipes.append(swipe)
        }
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
            primaryAction: UIAction { [weak self] _ in
                self?.startWeekLoad(force: true)
            })
        refresh.accessibilityLabel = "刷新课表"
        navigationItem.rightBarButtonItems = [add, refresh]
        tableView.contentInset.bottom = 16
        NotificationCenter.default.addObserver(self, selector: #selector(calendarChanged), name: .EKEventStoreChanged, object: nil)
        observe()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        active = true
        render()
        if scrollToTodayOnAppearance {
            scrollToTodayOnAppearance = false
            scrollToSchedule()
        }
        startWeekLoad()
    }

    /// Only an explicit request from Home resets the retained tab's position.
    func showToday() {
        weekOffset = 0
        focusedDay = nil
        mode.selectedSegmentIndex = 0
        daySwipes.forEach { $0.isEnabled = false }
        observedSunday = weekStartSunday
        guard active else {
            scrollToTodayOnAppearance = true
            return
        }
        render()
        scrollToSchedule()
        startWeekLoad()
    }

    private func scrollToSchedule() {
        tableView.setContentOffset(CGPoint(x: 0, y: -tableView.adjustedContentInset.top), animated: false)
        tabScrollActivity?.restore()
    }

    @objc private func swipeDay(_ gesture: UISwipeGestureRecognizer) {
        guard isDaily, gesture.state == .ended else { return }
        let offset = gesture.direction == .left ? 1 : -1
        if let date = Calendar.current.date(byAdding: .day, value: offset, to: selectedDate) {
            selectDay(date)
        }
    }

    private func selectDay(_ date: Date) {
        let target = Semester.displayWeekNumber(containing: date)
        guard !Calendar.current.isDate(date, inSameDayAs: selectedDate) else { return }
        focusedDay = date
        if target != displayWeek {
            changeWeek(.select(target))
        } else {
            render()
        }
        scrollToSchedule()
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

    private func changeWeek(_ action: TimetableWeekAction) {
        if case .today = action {
            focusedDay = nil
            if weekOffset == 0 {
                render()
                scrollToSchedule()
                return
            }
        }
        let newOffset: Int = switch action {
        case .previous: weekOffset - 1
        case .next: weekOffset + 1
        case .today: 0
        case .select(let target): target - currentWeekNumber
        }
        guard newOffset != weekOffset else { return }
        weekOffset = newOffset
        UISelectionFeedbackGenerator().selectionChanged()
        observedSunday = weekStartSunday
        render()
        if active { startWeekLoad() }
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
            showSheet(editor, onDismiss: { [weak self] in Task { await self?.refreshSystemAgenda(force: true) } })
        } else {
            let alert = UIAlertController(title: "此日程已更新，请刷新课表。", message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .cancel))
            present(alert, animated: true)
        }
    }

    private func openCourse(_ occurrence: CourseOccurrence) {
        let navigation = CourseDetailController.navigation(occurrence: occurrence, environment: environment) {
            [repo] id in repo.planner.remove(id: id)
        }
        showSheet(navigation, onDismiss: nil)
    }

    private func addEvent() {
        guard let writeEvent = repo.plannerEventWriter() else {
            let alert = UIAlertController(title: "账号尚未就绪", message: "请稍后再添加日程。", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .cancel))
            present(alert, animated: true)
            return
        }
        let editor = AddEventController(date: selectedDate) { [weak self] event in
            let result = writeEvent(event)
            if case .saved = result, let date = PortalDate.day(event.dateIso) {
                self?.selectDay(date)
            }
            return result
        }
        showSheet(UINavigationController(rootViewController: editor), onDismiss: nil)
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

    private func dayPicker(dates: [Date], selected: Date) -> UIView {
        let strip = UIStackView()
        strip.distribution = .fillEqually
        strip.spacing = 2
        let calendar = Calendar.current
        let weekdays = ["一", "二", "三", "四", "五", "六", "日"]
        for (index, date) in dates.enumerated() {
            let current = calendar.isDate(date, inSameDayAs: selected)
            let today = calendar.isDateInToday(date)
            var config = current ? UIButton.Configuration.filled() : UIButton.Configuration.plain()
            config.title = today ? "今" : weekdays[index]
            config.subtitle = String(calendar.component(.day, from: date))
            config.titleAlignment = .center
            config.cornerStyle = .medium
            config.baseBackgroundColor = AppTheme.tintColor
            config.baseForegroundColor = current ? .white : (today ? AppTheme.interactiveTint : .label)
            config.contentInsets = .init(top: 5, leading: 0, bottom: 5, trailing: 0)
            let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in self?.selectDay(date) })
            button.accessibilityLabel = date.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).month().day().weekday(.wide))
            if current { button.accessibilityTraits.insert(.selected) }
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
            strip.addArrangedSubview(button)
        }
        return strip
    }

    private func dailySection(_ snapshot: ScheduleWeekSnapshot, date: Date, hasUntimedExams: Bool) -> CampusListSection {
        let items = snapshot.occurrences.filter { Calendar.current.isDate($0.date, inSameDayAs: date) }
        var rows: [CampusListRow] = items.map { item in
            let slot = item.slot
            let exam = slot.kind == "exam"
            let type = exam ? "考试" : (slot.eventID != nil ? "本机日程" : "")
            let detail = [slot.timeText, slot.room, slot.teacher, type, item.isOngoing ? "进行中" : ""]
                .filter { !$0.isEmpty }.joined(separator: " · ")
            return .text(slot.name, detail: detail, icon: exam ? "pencil.line" : "clock",
                         iconTint: exam ? .systemRed : AppTheme.courseUIColor(for: slot.name),
                         action: { [weak self] in self?.openCourse(item) })
        }
        if let state = syncStatusRow {
            rows.insert(state, at: 0)
        } else if rows.isEmpty {
            let loaded = repo.displayWeekState(starting: weekStartSunday) == .loaded
            let emptyText = loaded ? "当天暂无课表安排" : "当天课表尚未读取"
            rows.append(.text(hasUntimedExams ? "当天有时间待定的考试，详见下方。" : emptyText, icon: "calendar"))
        }
        let title = date.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).month().day().weekday(.wide))
        return CampusListSection(title: title, icon: "calendar", rows: rows)
    }

    private var syncStatusRow: CampusListRow? {
        switch repo.displayWeekState(starting: weekStartSunday) {
        case .loading: return .text("正在同步课表…", icon: "arrow.clockwise")
        case .failed(let message):
            return .text("重新同步课表", detail: message, icon: "arrow.clockwise",
                         action: { [weak self] in self?.startWeekLoad(force: true) })
        default: return nil
        }
    }

    private var scheduleSections: [CampusListSection] {
        let week = displayWeek
        let snapshot = repo.displayWeekSnapshot(starting: weekStartSunday)
        let current = currentWeekNumber
        let selectedDate = self.selectedDate
        let daily = isDaily

        var notes: [(String, UIColor)] = []
        if week < 1 || week > Semester.totalWeeks {
            notes.append(("假期中（第 \(week) 周）", .systemOrange))
        } else if Semester.isExamWeek(week) {
            notes.append(("考试周", .systemRed))
        }
        for date in daily ? [selectedDate] : weekDates {
            if let label = repo.holidays.label(on: date) {
                notes.append(("\(PortalDate.isoDay(date)) · \(label)", .systemOrange))
            }
        }
        if !repo.holidays.enabled { notes.append(("自动节假日休息已关闭", .secondaryLabel)) }
        if !repo.holidays.status.isEmpty { notes.append((repo.holidays.status, .secondaryLabel)) }

        let headerBar = TimetableWeekHeaderView(
            week: week,
            current: current,
            showToday: week != current || (daily && !Calendar.current.isDateInToday(selectedDate)),
            notes: notes,
            changeWeek: { [weak self] in self?.changeWeek($0) }
        )

        let exams = repo.untimedScheduleExams(starting: weekStartSunday).filter {
            !daily || String($0.dateText.prefix(10)) == PortalDate.isoDay(selectedDate)
        }
        var sections = [CampusListSection(rows: [.customView(headerBar, plainBackground: true)])]
        if daily {
            sections.append(CampusListSection(rows: [.customView(dayPicker(dates: weekDates, selected: selectedDate))]))
            sections.append(dailySection(snapshot, date: selectedDate, hasUntimedExams: !exams.isEmpty))
        } else {
            sections.append(CampusListSection(rows: [.custom { [weak self] in
                TimetableGridView(snapshot: snapshot) { [weak self] in self?.openCourse($0) }
            }]))
        }

        if !exams.isEmpty {
            sections.append(CampusListSection(title: "时间尚未完整公布的考试", icon: "pencil.line", rows: exams.map { exam in
                let detail = [exam.dateText, exam.timeText.isEmpty ? "时间待公布" : exam.timeText, exam.place]
                    .filter { !$0.isEmpty }.joined(separator: " · ")
                return .text(exam.title, detail: detail, icon: "pencil.line")
            }))
        }

        sections.append(CampusListSection(rows: [.text("教务考试安排", detail: "查看本学期全部考试、待定安排和其他学期", icon: "list.clipboard",
            action: { [weak self] in
                guard let self else { return }
                let controller = AcademicExamsController(environment: self.environment, sceneState: self.sceneState)
                controller.onClose = { [weak self] in self?.closeSheet() }
                self.showSheet(UINavigationController(rootViewController: controller), onDismiss: nil)
            })]))

        var agenda: [CampusListRow] = []
        let systemItems = repo.systemCalendar.agenda.filter { !daily || $0.occurs(on: selectedDate) }
        if systemItems.isEmpty {
            agenda.append(.text((daily ? "当天" : "本周") + "暂无所选系统日程，可在管理中连接并选择来源。"))
        } else {
            agenda += systemItems.map { item in
                let date = PortalDate.isoDay(item.date)
                let time = item.allDay ? "全天" : item.date.formatted(date: .omitted, time: .shortened)
                let detail = [date, time, item.source, item.location].filter { !$0.isEmpty }.joined(separator: " · ")
                return .text(item.title, detail: detail, icon: item.isReminder ? "circle" : "calendar", action: { [weak self] in
                    self?.openAgendaItem(item)
                })
            }
        }
        if let message = repo.systemCalendar.message { agenda.append(.text(message)) }
        sections.append(CampusListSection(
            title: "系统日历与提醒",
            icon: "calendar.badge.clock",
            headerActionTitle: "管理",
            headerAction: { [weak self] in self?.openSystemCalendar() },
            rows: agenda
        ))

        var status: [CampusListRow] = []
        if let text = repo.timetableExamStatus { status.append(.text(text, icon: "exclamationmark.triangle", tint: .systemOrange)) }
        if let text = repo.scheduleCacheWarning { status.append(.text(text)) }
        if !daily, let state = syncStatusRow { status.append(state) }
        if !status.isEmpty { sections.append(CampusListSection(rows: status)) }
        return sections
    }
}

private enum TimetableWeekAction {
    case previous, next, today
    case select(Int)
}

private final class TimetableWeekHeaderView: UIView {
    init(week: Int, current: Int, showToday: Bool, notes: [(String, UIColor)],
         changeWeek: @escaping (TimetableWeekAction) -> Void) {
        super.init(frame: .zero)
        backgroundColor = .clear

        let left = navButton("上一周", symbol: "chevron.left") { changeWeek(.previous) }
        left.isEnabled = week > 1

        var titleConfig = UIButton.Configuration.plain()
        titleConfig.title = "第 \(week) 周"
        titleConfig.image = UIImage(systemName: "chevron.down",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .bold))
        titleConfig.imagePlacement = .trailing
        titleConfig.imagePadding = 4
        titleConfig.baseForegroundColor = .label
        titleConfig.contentInsets = .init(top: 2, leading: 8, bottom: 2, trailing: 6)
        titleConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = AppTheme.font(.headline, weight: .bold)
            return out
        }
        let titleButton = UIButton(configuration: titleConfig)
        titleButton.showsMenuAsPrimaryAction = true
        titleButton.accessibilityLabel = "第 \(week) 周，快速切换周次"
        let weeks = Set(1...max(1, Semester.totalWeeks)).union([week, current])
        let weekActions = weeks.sorted().map { target in
            var suffix = ""
            if target == current { suffix += " · 本周" }
            if Semester.isExamWeek(target) { suffix += " · 考试周" }
            return UIAction(title: "第 \(target) 周\(suffix)", state: target == week ? .on : .off) { _ in
                changeWeek(.select(target))
            }
        }
        titleButton.menu = UIMenu(title: "跳转教学周", options: .singleSelection, children: weekActions)

        let centerItems: [UIView]
        if week == current {
            let badge = UILabel()
            badge.text = "  本周  "
            badge.font = .systemFont(ofSize: 9.5, weight: .bold)
            badge.textColor = .white
            badge.backgroundColor = AppTheme.tintColor
            badge.layer.cornerRadius = 8
            badge.layer.cornerCurve = .continuous
            badge.clipsToBounds = true
            badge.heightAnchor.constraint(equalToConstant: 16).isActive = true
            centerItems = [titleButton, badge]
        } else {
            centerItems = [titleButton]
        }

        let centerStack = UIStackView(arrangedSubviews: centerItems)
        centerStack.axis = .vertical
        centerStack.alignment = .center
        centerStack.spacing = 2

        let right = navButton("下一周", symbol: "chevron.right") { changeWeek(.next) }
        var trailingControls: [UIView] = [right]
        if showToday {
            var pillStyle = UIButton.Configuration.tinted()
            pillStyle.title = "今天"
            pillStyle.cornerStyle = .capsule
            pillStyle.buttonSize = .mini
            let jump = UIButton(configuration: pillStyle, primaryAction: UIAction { _ in changeWeek(.today) })
            jump.heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
            trailingControls.append(jump)
        }
        let trailing = UIStackView(arrangedSubviews: trailingControls)
        trailing.alignment = .center
        trailing.spacing = 4

        let topBar = UIView()
        left.translatesAutoresizingMaskIntoConstraints = false
        centerStack.translatesAutoresizingMaskIntoConstraints = false
        trailing.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(left)
        topBar.addSubview(centerStack)
        topBar.addSubview(trailing)
        NSLayoutConstraint.activate([
            topBar.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            left.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            left.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            centerStack.centerXAnchor.constraint(equalTo: topBar.centerXAnchor),
            centerStack.topAnchor.constraint(equalTo: topBar.topAnchor, constant: 2),
            centerStack.bottomAnchor.constraint(equalTo: topBar.bottomAnchor, constant: -2),
            trailing.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
            trailing.centerYAnchor.constraint(equalTo: topBar.centerYAnchor)
        ])

        var outerItems: [UIView] = [topBar]
        for (text, color) in notes {
            let note = UILabel()
            note.text = text
            note.font = AppTheme.font(.caption2, weight: color == .secondaryLabel ? .regular : .medium)
            note.adjustsFontForContentSizeCategory = true
            note.textColor = color
            note.numberOfLines = 0
            outerItems.append(note)
        }

        let outer = UIStackView(arrangedSubviews: outerItems)
        outer.axis = .vertical
        outer.spacing = 4
        outer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(outer)
        NSLayoutConstraint.activate([
            outer.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            outer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            outer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            outer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12)
        ])
    }

    required init?(coder: NSCoder) { nil }

    private func navButton(_ title: String, symbol: String, run: @escaping () -> Void) -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: symbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)), for: .normal)
        button.accessibilityLabel = title
        button.widthAnchor.constraint(equalToConstant: 44).isActive = true
        button.heightAnchor.constraint(equalToConstant: 44).isActive = true
        button.addAction(UIAction { _ in run() }, for: .primaryActionTriggered)
        return button
    }
}

private final class TimetableGridView: UIView {
    private static let periodHeight: CGFloat = 53
    private static let headingHeight: CGFloat = 44
    private let clockLabels: [UILabel]
    private let days: [(date: Date, head: UILabel, bands: [UIView], blocks: [(TimetablePlacement, TimetableBlockButton)])]
    private let nowLine = UIView()
    private let nowDot = UIView()

    init(snapshot: ScheduleWeekSnapshot, open: @escaping (CourseOccurrence) -> Void) {
        let calendar = Calendar.current
        let names = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]
        clockLabels = TimetableClock.timetableBands.map { band in
            let start = TimetableClock.hm(TimetableClock.periodStarts[band.lowerBound])
            let end = TimetableClock.hm(TimetableClock.periodEnds[band.upperBound])
            let title = band.lowerBound >= TimetableClock.teachingPeriodCount
                ? "晚间" : "\(band.lowerBound + 1)–\(band.upperBound + 1)节"
            let label = UILabel()
            label.numberOfLines = 0
            label.textAlignment = .center
            let attr = NSMutableAttributedString(
                string: title + "\n",
                attributes: [
                    .font: UIFont.systemFont(ofSize: 9.5, weight: .semibold),
                    .foregroundColor: UIColor.label
                ]
            )
            attr.append(NSAttributedString(
                string: "\(start)\n\(end)",
                attributes: [
                    .font: UIFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .regular),
                    .foregroundColor: UIColor.secondaryLabel
                ]
            ))
            label.attributedText = attr
            return label
        }
        days = snapshot.days.map { day in
            let date = day.date
            let today = calendar.isDateInToday(date)
            let name = names[PlannerEvent.mondayBasedWeekday(date) - 1]
            let head = UILabel()
            head.numberOfLines = 0
            head.textAlignment = .center
            let tint = AppTheme.interactiveTint
            let titleAttr = NSMutableAttributedString(
                string: "\(name)\n",
                attributes: [
                    .font: UIFont.systemFont(ofSize: 11, weight: today ? .bold : .semibold),
                    .foregroundColor: today ? tint : UIColor.label
                ]
            )
            titleAttr.append(NSAttributedString(
                string: "\(calendar.component(.month, from: date))/\(calendar.component(.day, from: date))",
                attributes: [
                    .font: UIFont.monospacedDigitSystemFont(ofSize: 9.5, weight: today ? .medium : .regular),
                    .foregroundColor: today ? tint : UIColor.secondaryLabel
                ]
            ))
            head.attributedText = titleAttr
            if today {
                head.backgroundColor = AppTheme.tintColor.withAlphaComponent(0.13)
                head.layer.cornerRadius = 9
                head.layer.cornerCurve = .continuous
                head.clipsToBounds = true
            }
            let bands = TimetableClock.timetableBands.map { _ in
                let view = UIView()
                view.backgroundColor = today ? AppTheme.tintColor.withAlphaComponent(0.055) : .tertiarySystemFill
                view.layer.cornerRadius = 8
                view.layer.cornerCurve = .continuous
                return view
            }
            let blocks = day.placements.map { ($0, TimetableBlockButton(placement: $0, open: open)) }
            return (date, head, bands, blocks)
        }
        super.init(frame: .zero)
        clockLabels.forEach(addSubview)
        for day in days {
            addSubview(day.head)
            day.bands.forEach(addSubview)
        }
        nowLine.backgroundColor = AppTheme.interactiveTint
        nowLine.layer.cornerRadius = 0.75
        nowLine.isUserInteractionEnabled = false
        nowDot.backgroundColor = AppTheme.interactiveTint
        nowDot.layer.cornerRadius = 3
        nowDot.isUserInteractionEnabled = false
        addSubview(nowLine)
        for day in days {
            day.blocks.forEach { addSubview($0.1) }
        }
        addSubview(nowDot)
        heightAnchor.constraint(equalToConstant: Self.headingHeight + CGFloat(TimetableClock.periodStarts.count) * Self.periodHeight + 18).isActive = true
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let left: CGFloat = 42
        let rightPad: CGFloat = 8
        let width = max(1, (bounds.width - left - rightPad) / CGFloat(max(1, days.count)))
        let top = Self.headingHeight + 10
        func bandFrame(_ index: Int, x: CGFloat, width: CGFloat, gap: CGFloat = 0) -> CGRect {
            let band = TimetableClock.timetableBands[index]
            return CGRect(x: x, y: top + CGFloat(band.lowerBound) * Self.periodHeight, width: width,
                          height: CGFloat(band.count) * Self.periodHeight - gap)
        }
        for (pair, label) in clockLabels.enumerated() {
            label.frame = bandFrame(pair, x: 4, width: left - 6)
        }
        var todayColumn: Int?
        let calendar = Calendar.current
        for (column, day) in days.enumerated() {
            if calendar.isDateInToday(day.date) { todayColumn = column }
            let x = left + CGFloat(column) * width
            day.head.frame = CGRect(x: x, y: 6, width: max(1, width - 3.5), height: Self.headingHeight - 4)
            for (pair, band) in day.bands.enumerated() {
                band.frame = bandFrame(pair, x: x, width: max(1, width - 3.5), gap: 4)
            }
            for (placement, button) in day.blocks {
                let lane = width / CGFloat(max(1, placement.laneCount))
                button.frame = CGRect(
                    x: x + CGFloat(placement.lane) * lane,
                    y: top + CGFloat(placement.firstPeriod - 1) * Self.periodHeight,
                    width: max(1, lane - 3.5),
                    height: CGFloat(placement.periodCount) * Self.periodHeight - 4
                )
            }
        }
        if let column = todayColumn, let progress = Self.currentPeriodOffset(at: Date()) {
            let x = left + CGFloat(column) * width
            let y = top + progress * Self.periodHeight
            nowDot.isHidden = false
            nowLine.isHidden = false
            nowDot.frame = CGRect(x: x - 2.5, y: y - 3, width: 6, height: 6)
            nowLine.frame = CGRect(x: x + 1, y: y - 0.75, width: max(1, width - 4.5), height: 1.5)
        } else {
            nowDot.isHidden = true
            nowLine.isHidden = true
        }
    }

    private static func currentPeriodOffset(at date: Date) -> CGFloat? {
        let components = Calendar.current.dateComponents([.hour, .minute], from: date)
        guard let hour = components.hour, let minute = components.minute else { return nil }
        let now = hour * 60 + minute
        guard let first = TimetableClock.periodStarts.first, let last = TimetableClock.periodEnds.last,
              now >= first - 15 && now <= last + 15 else { return nil }
        if now <= first { return 0 }
        if now >= last { return CGFloat(TimetableClock.periodStarts.count) }
        for index in TimetableClock.periodStarts.indices {
            let start = TimetableClock.periodStarts[index]
            let end = TimetableClock.periodEnds[index]
            if now <= end {
                let span = max(1, end - start)
                return CGFloat(index) + CGFloat(max(0, now - start)) / CGFloat(span)
            }
            if index + 1 < TimetableClock.periodStarts.count, now < TimetableClock.periodStarts[index + 1] {
                return CGFloat(index + 1)
            }
        }
        return nil
    }
}

private final class TimetableBlockButton: UIButton {
    private let accentColor: UIColor
    private let isExam: Bool
    private let accentBar = UIView()
    private let borderLayer = CALayer()
    private let nameLabel = UILabel()
    private let roomLabel = UILabel()
    private let periodLabel = UILabel()

    init(placement: TimetablePlacement, open: @escaping (CourseOccurrence) -> Void) {
        let occurrence = placement.occurrence
        let exam = occurrence.slot.kind == "exam"
        self.isExam = exam
        self.accentColor = exam ? .systemRed : AppTheme.courseUIColor(for: occurrence.slot.name)
        super.init(frame: .zero)

        layer.cornerRadius = 8.5
        layer.cornerCurve = .continuous
        clipsToBounds = true

        borderLayer.cornerRadius = 8.5
        borderLayer.cornerCurve = .continuous
        borderLayer.borderWidth = 0.6
        layer.addSublayer(borderLayer)

        accentBar.isUserInteractionEnabled = false
        accentBar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(accentBar)

        let periodText = placement.periodText
        let compactTime = placement.periodCount == 1 && periodText != nil
        nameLabel.text = occurrence.slot.name
        nameLabel.font = .systemFont(ofSize: 10.5, weight: .bold)
        nameLabel.numberOfLines = compactTime ? 1 : (placement.periodCount > 2 ? 5 : 3)

        roomLabel.text = occurrence.slot.hasUnpublishedExamEnd
            ? TimetableClock.hm(occurrence.slot.startMinutes) + " 开考"
            : occurrence.slot.room
        roomLabel.font = .systemFont(ofSize: 9, weight: .medium)
        roomLabel.numberOfLines = compactTime ? 1 : 2
        roomLabel.isHidden = roomLabel.text?.isEmpty == true

        periodLabel.text = compactTime ? periodText?.replacingOccurrences(of: "-", with: "\n") : periodText
        periodLabel.font = .systemFont(ofSize: compactTime ? 8 : 8.5, weight: .regular)
        periodLabel.numberOfLines = 2
        periodLabel.isHidden = periodText == nil

        let stack = UIStackView(arrangedSubviews: [nameLabel, roomLabel, periodLabel])
        stack.axis = .vertical
        stack.spacing = compactTime ? 0 : 2.5
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            accentBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            accentBar.topAnchor.constraint(equalTo: topAnchor),
            accentBar.bottomAnchor.constraint(equalTo: bottomAnchor),
            accentBar.widthAnchor.constraint(equalToConstant: 3),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: compactTime ? 2 : 5.5),
            stack.leadingAnchor.constraint(equalTo: accentBar.trailingAnchor, constant: 4.5),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: compactTime ? -2 : -4.5)
        ])

        let day = occurrence.date.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).year().month().day().weekday(.wide))
        let time: String
        if occurrence.slot.hasUnpublishedExamEnd {
            time = occurrence.slot.timeText
        } else if let interval = LiveActivitySchedule.interval(for: occurrence) {
            let endDate: Date.FormatStyle.DateStyle = Calendar.current.isDate(interval.start, inSameDayAs: interval.end) ? .omitted : .abbreviated
            time = interval.start.formatted(date: .omitted, time: .shortened) + " 至 " +
                interval.end.formatted(date: endDate, time: .shortened)
        } else {
            time = TimetableClock.hm(occurrence.slot.startMinutes) + " 至 " + TimetableClock.hm(occurrence.slot.endMinutes)
        }
        accessibilityLabel = "\(day)，\(exam ? "考试：" : "")\(occurrence.slot.name)，\(time)，\(occurrence.slot.room)"
        accessibilityHint = "打开安排详情"
        addAction(UIAction { _ in open(occurrence) }, for: .primaryActionTriggered)

        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (button: TimetableBlockButton, _) in
            button.updateAppearance()
        }
        updateAppearance()
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        borderLayer.frame = bounds
        CATransaction.commit()
    }

    override var isHighlighted: Bool {
        didSet {
            let alpha: CGFloat = isHighlighted ? 0.78 : 1
            let scale: CGFloat = isHighlighted ? 0.97 : 1
            if UIAccessibility.isReduceMotionEnabled {
                self.alpha = alpha
            } else {
                UIView.animate(withDuration: 0.13, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                    self.alpha = alpha
                    self.transform = CGAffineTransform(scaleX: scale, y: scale)
                }
            }
        }
    }

    private func updateAppearance() {
        let dark = traitCollection.userInterfaceStyle == .dark
        let resolvedAccent = accentColor.resolvedColor(with: traitCollection)
        let ink = AppTheme.courseInk(for: accentColor, traits: traitCollection)
        backgroundColor = AppTheme.courseSurface(for: accentColor, traits: traitCollection)
        accentBar.backgroundColor = isExam ? UIColor.systemRed : resolvedAccent
        borderLayer.borderColor = resolvedAccent.withAlphaComponent(dark ? 0.36 : 0.22).cgColor
        nameLabel.textColor = ink
        roomLabel.textColor = ink.withAlphaComponent(0.84)
        periodLabel.textColor = ink.withAlphaComponent(0.70)
    }
}
