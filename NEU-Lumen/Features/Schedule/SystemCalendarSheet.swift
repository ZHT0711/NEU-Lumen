import EventKit
import EventKitUI
import Observation
import SwiftUI
import UIKit

struct SystemCalendarSheet: UIViewControllerRepresentable {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss
    let sunday: Date

    func makeUIViewController(context: Context) -> UINavigationController {
        let controller = SystemCalendarController(repository: environment.repository, sunday: sunday)
        controller.onClose = { dismiss() }
        return UINavigationController(rootViewController: controller)
    }

    func updateUIViewController(_ navigation: UINavigationController, context: Context) {
        (navigation.viewControllers.first as? SystemCalendarController)?.onClose = { dismiss() }
    }
}

final class SystemCalendarController: UIViewController {
    private let repository: PortalRepository
    private let sunday: Date
    private let list = CampusListController()
    private var exportEvents = true
    private var exportReminders = false
    private var alarmMinutes = 10
    private var examToggleTask: Task<Void, Never>?
    var onClose: (() -> Void)?

    private var bridge: SystemCalendarBridge { repository.systemCalendar }
    private var start: Date { Calendar.current.date(byAdding: .day, value: 1, to: sunday)! }
    private var end: Date { Calendar.current.date(byAdding: .day, value: 8, to: sunday)! }

    init(repository: PortalRepository, sunday: Date) {
        self.repository = repository
        self.sunday = sunday
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "日历与提醒事项"
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done,
            primaryAction: UIAction { [weak self] _ in self?.onClose?() })
        view.backgroundColor = .systemGroupedBackground

        addChild(list)
        let child = list.view!
        child.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(child)
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            child.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            child.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        list.didMove(toParent: self)
        NotificationCenter.default.addObserver(self, selector: #selector(render),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(render),
                                               name: .EKEventStoreChanged, object: nil)
        observe()
    }

    private func observe() {
        let sections = withObservationTracking { makeSections() } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        list.apply(sections: sections, refresh: nil, scrollActivity: nil)
    }

    @objc private func render() {
        list.apply(sections: makeSections(), refresh: nil, scrollActivity: nil)
    }

    private func makeSections() -> [CampusListSection] {
        let activation = bridge.activationID
        let connected = repository.hasCurrentLiveActivityAccount && !bridge.accountKey.isEmpty
        let eventCalendars = bridge.eventCalendars
        let reminderCalendars = bridge.reminderCalendars
        let eventIDs = bridge.eventCalendarIDs
        let reminderIDs = bridge.reminderCalendarIDs
        let access = CampusListSection(title: "系统授权",
            footer: "连接时申请完全访问，用于读取所选日历和更新应用专用清单。手动同步或开启考试自动写入后才会写入。", rows: [
                .text(bridge.eventsAllowed ? "日历已连接" : "连接系统日历", icon: "calendar", action: { [weak self] in
                    self?.requestAccess(events: true)
                }),
                .text(bridge.remindersAllowed ? "提醒事项已连接" : "连接系统提醒事项", icon: "checklist", action: { [weak self] in
                    self?.requestAccess(events: false)
                }),
                .text("打开系统权限设置", icon: "gear", action: {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                })
            ])

        let events = CampusListSection(title: "在课表下显示系统日历",
            rows: eventCalendars.isEmpty ? [.text("连接日历后选择来源")] : eventCalendars.map { calendar in
                let id = calendar.calendarIdentifier
                return .toggle(calendar.title, isOn: eventIDs.contains(id)) { [weak self] enabled in
                    guard let self, self.bridge.activationID == activation, self.bridge.eventsAllowed else { return }
                    if enabled { self.bridge.eventCalendarIDs.insert(id) }
                    else { self.bridge.eventCalendarIDs.remove(id) }
                }
            })
        let reminders = CampusListSection(title: "在课表下显示提醒事项",
            footer: "显示本周有截止日期的未完成事项；可在课表中勾选完成。无截止日期的事项请在系统提醒事项中查看。",
            rows: reminderCalendars.isEmpty ? [.text("连接提醒事项后选择来源")] : reminderCalendars.map { calendar in
                let id = calendar.calendarIdentifier
                return .toggle(calendar.title, isOn: reminderIDs.contains(id)) { [weak self] enabled in
                    guard let self, self.bridge.activationID == activation, self.bridge.remindersAllowed else { return }
                    if enabled { self.bridge.reminderCalendarIDs.insert(id) }
                    else { self.bridge.reminderCalendarIDs.remove(id) }
                }
            })

        let loaded = repository.displayWeekIsLoaded(starting: sunday)
        let count = weekExport.items.count
        let canSync = !bridge.busy && connected && loaded && (exportEvents || exportReminders)
        var rows: [CampusListRow] = [
            .text("\(PortalDate.isoDay(start)) 至 \(PortalDate.isoDay(end.addingTimeInterval(-1))) · \(count) 项"),
            .toggle("同步到系统日历", isOn: exportEvents) { [weak self] value in
                self?.exportEvents = value
                self?.render()
            },
            .toggle("同步到系统提醒事项", isOn: exportReminders) { [weak self] value in
                self?.exportReminders = value
                self?.render()
            },
            .custom { [weak self] in self?.alarmMenu() ?? UIView() },
            .text(bridge.busy ? "正在同步…" : "同步当前周课表", icon: "arrow.triangle.2.circlepath",
                  action: canSync ? { [weak self] in self?.sync(activation: activation) } : nil)
        ]
        if !connected {
            rows.append(.text("请先在「我的」刷新个人资料，确认账号后重新进入课表。", tint: .systemOrange))
        }
        if !loaded {
            rows.append(.text("请先成功加载完整周课表后再同步。", tint: .systemOrange))
        }
        if let message = bridge.message { rows.append(.text(message)) }
        let examToggle = CampusListRow.toggle("自动写入系统日历", isOn: bridge.automaticExams) { [weak self] enabled in
            guard let self, self.bridge.activationID == activation else { return }
            self.examToggleTask?.cancel()
            self.examToggleTask = Task { @MainActor [weak self] in
                guard let self, self.bridge.activationID == activation, self.repository.hasCurrentLiveActivityAccount,
                      !Task.isCancelled else { return }
                await self.repository.setAutomaticExamCalendar(enabled)
                guard self.bridge.activationID == activation, !Task.isCancelled else { return }
                self.render()
            }
        }
        let examSync = CampusListSection(title: "教务考试", footer: bridge.examMessage ??
            "只同步起止时间已公布的未来考试。改期会更新同一条日历，不影响其他日程。",
            rows: connected ? [examToggle] : [.text("确认校园账号后可开启自动写入。")])
        return [access, examSync, events, reminders, CampusListSection(title: "写入当前周",
            footer: "写入专用的「NEU-Lumen 课表」日历/清单；重复同步更新本周并清理已停课条目，保留提醒事项的完成状态。课表、调课或提醒时间变化后请重新同步。系统日程可在应用内编辑，修改不会回写学校教务。",
            rows: rows)]
    }

    private func requestAccess(events: Bool) {
        Task { [weak self, bridge] in
            await bridge.requestAccess(events: events)
            self?.render()
        }
    }

    private var weekExport: CalendarWeekExport {
        let occurrences = repository.displayWeekOccurrences(starting: sunday)
        let terms = Set(occurrences.compactMap { repository.scheduleExam(for: $0)?.term })
        return CalendarWeekExport(occurrences, start: start, end: end,
            exams: terms.flatMap { repository.academicExams(term: $0) })
    }

    private func sync(activation: UUID) {
        let events = exportEvents, reminders = exportReminders, minutes = alarmMinutes
        Task { @MainActor [weak self] in
            guard let self, self.bridge.activationID == activation, self.repository.hasCurrentLiveActivityAccount,
                  self.repository.displayWeekIsLoaded(starting: self.sunday), !Task.isCancelled else { return }
            let week = self.weekExport
            await self.bridge.sync(week, events: events, reminders: reminders, alarmMinutes: minutes) {
                self.repository.hasCurrentLiveActivityAccount && self.repository.displayWeekIsLoaded(starting: self.sunday)
                    && self.weekExport.items == week.items
            }
        }
    }

    private func alarmMenu() -> UIView {
        let options = [(-1, "不提醒"), (0, "开始时"), (5, "提前 5 分钟"), (10, "提前 10 分钟"), (30, "提前 30 分钟")]
        var style = UIButton.Configuration.plain()
        style.title = "课前提醒 · " + (options.first { $0.0 == alarmMinutes }?.1 ?? "")
        style.image = UIImage(systemName: "chevron.down")
        style.imagePlacement = .trailing
        style.imagePadding = 8
        let button = UIButton(configuration: style)
        button.contentHorizontalAlignment = .leading
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.showsMenuAsPrimaryAction = true
        button.menu = UIMenu(options: .singleSelection, children: options.map { minutes, title in
            UIAction(title: title, state: minutes == alarmMinutes ? .on : .off) { [weak self] _ in
                self?.alarmMinutes = minutes
                self?.render()
            }
        })
        return button
    }
}

final class SystemEventNavigationController: UINavigationController, EKEventViewDelegate {
    var onDismiss: () -> Void

    init(event: EKEvent, onDismiss: @escaping () -> Void) {
        self.onDismiss = onDismiss
        let controller = EKEventViewController()
        controller.event = event
        controller.allowsEditing = event.calendar.allowsContentModifications
        super.init(nibName: nil, bundle: nil)
        setViewControllers([controller], animated: false)
        controller.delegate = self
    }

    required init?(coder: NSCoder) { nil }

    func eventViewController(_ controller: EKEventViewController, didCompleteWith action: EKEventViewAction) {
        onDismiss()
    }
}
