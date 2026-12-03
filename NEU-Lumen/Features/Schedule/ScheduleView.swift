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
        navigationItem.title = "课表"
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
            primaryAction: UIAction { [weak self] _ in
                UISelectionFeedbackGenerator().selectionChanged()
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
        UISelectionFeedbackGenerator().selectionChanged()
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
        let editor = AddEventController(date: Date()) { [repo] in repo.planner.add($0) }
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

    private var scheduleSections: [CampusListSection] {
        let week = displayWeek
        let snapshot = repo.displayWeekSnapshot(starting: weekStartSunday)
        let current = currentWeekNumber

        var notes: [(String, UIColor)] = []
        if week < 1 || week > Semester.totalWeeks {
            notes.append(("假期中（第 \(week) 周）", .systemOrange))
        } else if Semester.isExamWeek(week) {
            notes.append(("考试周", .systemRed))
        }
        for date in weekDates {
            if let label = repo.holidays.label(on: date) {
                notes.append(("\(PortalDate.isoDay(date)) · \(label)", .systemOrange))
            }
        }
        if !repo.holidays.enabled { notes.append(("自动节假日休息已关闭", .secondaryLabel)) }
        if !repo.holidays.status.isEmpty { notes.append((repo.holidays.status, .secondaryLabel)) }

        let headerBar = TimetableWeekHeaderView(
            week: week,
            current: current,
            notes: notes,
            previous: { [weak self] in self?.shiftWeek(-1) },
            next: { [weak self] in self?.shiftWeek(1) },
            today: { [weak self] in self?.shiftWeek(nil) }
        )

        var sections: [CampusListSection] = [
            CampusListSection(rows: [.customView(headerBar, plainBackground: true)]),
            CampusListSection(rows: [.custom { [weak self] in
                TimetableGridView(snapshot: snapshot) { [weak self] in self?.openCourse($0) }
            }])
        ]

        let exams = repo.untimedScheduleExams(starting: weekStartSunday)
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
        if repo.systemCalendar.agenda.isEmpty {
            agenda.append(.text("本周暂无所选系统日程，可在管理中连接并选择来源。"))
        } else {
            agenda += repo.systemCalendar.agenda.map { item in
                let date = PortalDate.isoDay(item.date)
                let time = item.allDay ? "全天" : item.date.formatted(date: .omitted, time: .shortened)
                let detail = [date, time, item.source, item.location].filter { !$0.isEmpty }.joined(separator: " · ")
                return .text(item.title, detail: detail, icon: item.isReminder ? "circle" : "calendar", action: { [weak self] in
                    self?.openAgendaItem(item)
                })
            }
        }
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

private final class TimetableWeekHeaderView: UIView {
    init(week: Int, current: Int, notes: [(String, UIColor)],
         previous: @escaping () -> Void, next: @escaping () -> Void, today: @escaping () -> Void) {
        super.init(frame: .zero)
        backgroundColor = .clear

        let left = navButton("上一周", symbol: "chevron.left", run: previous)
        left.isEnabled = week > 1

        let title = UILabel()
        title.text = "第 \(week) 周"
        title.font = AppTheme.font(.headline, weight: .bold)
        title.adjustsFontForContentSizeCategory = true
        title.textAlignment = .center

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
            centerItems = [title, badge]
        } else {
            centerItems = [title]
        }

        let centerStack = UIStackView(arrangedSubviews: centerItems)
        centerStack.axis = .vertical
        centerStack.alignment = .center
        centerStack.spacing = 3

        let right = navButton("下一周", symbol: "chevron.right", run: next)
        var trailingControls: [UIView] = [right]
        if week != current {
            var pillStyle = UIButton.Configuration.tinted()
            pillStyle.title = "今天"
            pillStyle.cornerStyle = .capsule
            pillStyle.buttonSize = .mini
            let jump = UIButton(configuration: pillStyle, primaryAction: UIAction { _ in today() })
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
            outer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            outer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6)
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
    private let days: [(head: UILabel, bands: [UIView], blocks: [(TimetablePlacement, UIButton)])]

    init(snapshot: ScheduleWeekSnapshot, open: @escaping (CourseOccurrence) -> Void) {
        let calendar = Calendar.current
        let names = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]
        clockLabels = (0..<5).map { pair in
            let start = Semester.hm(Semester.periodStarts[pair * 2])
            let end = Semester.hm(Semester.periodEnds[pair * 2 + 1])
            let label = UILabel()
            label.numberOfLines = 0
            label.textAlignment = .center
            let attr = NSMutableAttributedString(
                string: "\(pair * 2 + 1)–\(pair * 2 + 2)节\n",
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
            let bands = (0..<5).map { _ in
                let view = UIView()
                view.backgroundColor = today ? AppTheme.tintColor.withAlphaComponent(0.06) : .tertiarySystemFill
                view.layer.cornerRadius = 8
                view.layer.cornerCurve = .continuous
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
        heightAnchor.constraint(equalToConstant: Self.headingHeight + 10 * Self.periodHeight + 18).isActive = true
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let left: CGFloat = 42
        let rightPad: CGFloat = 8
        let width = max(1, (bounds.width - left - rightPad) / CGFloat(max(1, days.count)))
        let top = Self.headingHeight + 10
        let row = 2 * Self.periodHeight
        for (pair, label) in clockLabels.enumerated() {
            label.frame = CGRect(x: 4, y: top + CGFloat(pair) * row, width: left - 6, height: row)
        }
        for (column, day) in days.enumerated() {
            let x = left + CGFloat(column) * width
            day.head.frame = CGRect(x: x, y: 6, width: max(1, width - 3.5), height: Self.headingHeight - 4)
            for (pair, band) in day.bands.enumerated() {
                band.frame = CGRect(x: x, y: top + CGFloat(pair) * row, width: max(1, width - 3.5), height: row - 4)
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
    }

    private static func block(_ placement: TimetablePlacement, open: @escaping (CourseOccurrence) -> Void) -> UIButton {
        let occurrence = placement.occurrence
        let exam = occurrence.slot.kind == "exam"
        let button = UIButton(type: .system)
        button.backgroundColor = exam ? .systemRed : UIColor(AppTheme.courseColor(for: occurrence.slot.name))
        button.layer.cornerRadius = 8.5
        button.layer.cornerCurve = .continuous
        button.clipsToBounds = true

        let name = UILabel()
        name.text = occurrence.slot.name
        name.font = .systemFont(ofSize: 10.5, weight: .bold)
        name.textColor = .white
        name.numberOfLines = placement.periodCount > 2 ? 5 : 3

        let room = UILabel()
        room.text = occurrence.slot.hasUnpublishedExamEnd
            ? Semester.hm(occurrence.slot.startMinutes) + " 开考"
            : occurrence.slot.room
        room.font = .systemFont(ofSize: 9, weight: .medium)
        room.textColor = .white.withAlphaComponent(0.90)
        room.numberOfLines = 2
        room.isHidden = room.text?.isEmpty == true

        let period = UILabel()
        period.text = exam ? "考试 · " + occurrence.slot.timeText : "第\(placement.firstPeriod)–\(placement.lastPeriod)节"
        period.font = .systemFont(ofSize: 8.5, weight: .regular)
        period.textColor = .white.withAlphaComponent(0.84)
        period.numberOfLines = 2
        period.isHidden = placement.periodCount < 2

        let stack = UIStackView(arrangedSubviews: [name, room, period])
        stack.axis = .vertical
        stack.spacing = 3
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: button.topAnchor, constant: 6),
            stack.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: 5),
            stack.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -5),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: button.bottomAnchor, constant: -5)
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
            time = Semester.hm(occurrence.slot.startMinutes) + " 至 " + Semester.hm(occurrence.slot.endMinutes)
        }
        button.accessibilityLabel = "\(day)，\(exam ? "考试：" : "")\(occurrence.slot.name)，\(time)，\(occurrence.slot.room)"
        button.accessibilityHint = "打开安排详情"
        button.addAction(UIAction { _ in
            UISelectionFeedbackGenerator().selectionChanged()
            open(occurrence)
        }, for: .primaryActionTriggered)
        return button
    }
}
