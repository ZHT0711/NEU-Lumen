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
        let eventCalendars = bridge.eventCalendars
        let reminderCalendars = bridge.reminderCalendars
        let eventIDs = bridge.eventCalendarIDs
        let reminderIDs = bridge.reminderCalendarIDs
        let access = CampusListSection(title: "系统授权",
            footer: "连接时申请完全访问，用于读取所选日历和更新应用专用清单。只有点击同步才会写入。", rows: [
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
                return toggleRow(calendar.title, isOn: eventIDs.contains(id)) { [weak self] enabled in
                    guard let self, self.bridge.eventsAllowed else { return }
                    if enabled { self.bridge.eventCalendarIDs.insert(id) }
                    else { self.bridge.eventCalendarIDs.remove(id) }
                }
            })
        let reminders = CampusListSection(title: "在课表下显示提醒事项",
            footer: "显示本周有截止日期的未完成事项；可在课表中勾选完成。无截止日期的事项请在系统提醒事项中查看。",
            rows: reminderCalendars.isEmpty ? [.text("连接提醒事项后选择来源")] : reminderCalendars.map { calendar in
                let id = calendar.calendarIdentifier
                return toggleRow(calendar.title, isOn: reminderIDs.contains(id)) { [weak self] enabled in
                    guard let self, self.bridge.remindersAllowed else { return }
                    if enabled { self.bridge.reminderCalendarIDs.insert(id) }
                    else { self.bridge.reminderCalendarIDs.remove(id) }
                }
            })

        let loaded = repository.displayWeekIsLoaded(starting: sunday)
        let count = repository.displayWeekOccurrences(starting: sunday).count
        let canSync = !bridge.busy && !bridge.accountKey.isEmpty && loaded && (exportEvents || exportReminders)
        var rows: [CampusListRow] = [
            .text("\(PortalDate.isoDay(start)) 至 \(PortalDate.isoDay(end.addingTimeInterval(-1))) · \(count) 项"),
            toggleRow("同步到系统日历", isOn: exportEvents) { [weak self] value in
                self?.exportEvents = value
                self?.render()
            },
            toggleRow("同步到系统提醒事项", isOn: exportReminders) { [weak self] value in
                self?.exportReminders = value
                self?.render()
            },
            .custom { [weak self] in self?.alarmMenu() ?? UIView() },
            .text(bridge.busy ? "正在同步…" : "同步当前周课表", icon: "arrow.triangle.2.circlepath",
                  action: canSync ? { [weak self] in self?.sync() } : nil)
        ]
        if bridge.accountKey.isEmpty {
            rows.append(.text("请先在「我的」刷新个人资料，确认账号后重新进入课表。", tint: .systemOrange))
        }
        if !loaded {
            rows.append(.text("请先成功加载完整周课表后再同步。", tint: .systemOrange))
        }
        if let message = bridge.message { rows.append(.text(message)) }
        return [access, events, reminders, CampusListSection(title: "写入当前周",
            footer: "写入专用的「NEU-Lumen 课表」日历/清单；重复同步更新本周并清理已停课条目，保留提醒事项的完成状态。课表、调课或提醒时间变化后请重新同步。系统日程可在应用内编辑，修改不会回写学校教务。",
            rows: rows)]
    }

    private func requestAccess(events: Bool) {
        Task { [weak self, bridge] in
            await bridge.requestAccess(events: events)
            self?.render()
        }
    }

    private func sync() {
        guard repository.displayWeekIsLoaded(starting: sunday) else { return }
        let occurrences = repository.displayWeekOccurrences(starting: sunday)
        let start = self.start, end = self.end, events = exportEvents, reminders = exportReminders, minutes = alarmMinutes
        Task { [bridge] in
            await bridge.sync(occurrences, start: start, end: end, events: events, reminders: reminders, alarmMinutes: minutes)
        }
    }

    private func toggleRow(_ title: String, isOn: Bool, onChange: @escaping (Bool) -> Void) -> CampusListRow {
        .custom {
            let label = UILabel()
            label.text = title
            label.font = .preferredFont(forTextStyle: .body)
            label.adjustsFontForContentSizeCategory = true
            label.numberOfLines = 0
            label.isAccessibilityElement = false
            let toggle = UISwitch()
            toggle.isOn = isOn
            toggle.accessibilityLabel = title
            toggle.setContentCompressionResistancePriority(.required, for: .horizontal)
            toggle.addAction(UIAction { [weak toggle] _ in
                if let toggle { onChange(toggle.isOn) }
            }, for: .valueChanged)
            let row = UIStackView(arrangedSubviews: [label, toggle])
            row.alignment = .center
            row.spacing = 12
            row.isLayoutMarginsRelativeArrangement = true
            row.directionalLayoutMargins = .init(top: 8, leading: 16, bottom: 8, trailing: 16)
            return row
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

struct SystemEventEditor: UIViewControllerRepresentable {
    let event: EKEvent
    let store: EKEventStore
    var onDismiss: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator(onDismiss: onDismiss) }
    func makeUIViewController(context: Context) -> UINavigationController {
        let controller = EKEventViewController()
        controller.event = event
        controller.allowsEditing = event.calendar.allowsContentModifications
        controller.delegate = context.coordinator
        return UINavigationController(rootViewController: controller)
    }
    func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {}
    final class Coordinator: NSObject, EKEventViewDelegate {
        let onDismiss: () -> Void
        init(onDismiss: @escaping () -> Void) { self.onDismiss = onDismiss }
        func eventViewController(_ controller: EKEventViewController, didCompleteWith action: EKEventViewAction) { onDismiss() }
    }
}
