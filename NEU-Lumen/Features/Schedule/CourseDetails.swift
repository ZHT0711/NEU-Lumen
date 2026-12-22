import Observation
import UIKit

final class CourseDetailController: CampusListController {
    private let occurrence: CourseOccurrence
    private let environment: AppEnvironment
    private let onDelete: (String) -> Void
    private let epoch: UUID
    var onClose: (() -> Void)?

    static func navigation(occurrence: CourseOccurrence, environment: AppEnvironment,
                           onDelete: @escaping (String) -> Void) -> UINavigationController {
        let detail = CourseDetailController(occurrence: occurrence, environment: environment, onDelete: onDelete)
        let navigation = CampusNavigationController(rootViewController: detail)
        navigation.modalPresentationStyle = .pageSheet
        navigation.sheetPresentationController?.detents = [.medium(), .large()]
        detail.onClose = { [weak navigation] in navigation?.dismiss(animated: true) }
        return navigation
    }

    private init(occurrence: CourseOccurrence, environment: AppEnvironment,
                 onDelete: @escaping (String) -> Void) {
        self.occurrence = occurrence
        self.environment = environment
        self.onDelete = onDelete
        epoch = environment.session.requestEpoch
        super.init()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "详情"
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done,
            primaryAction: UIAction { [weak self] _ in self?.onClose?() })
        observe()
    }

    private func observe() {
        let sections = withObservationTracking { makeSections() } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        apply(sections: sections, refresh: nil, scrollActivity: nil)
    }

    private func makeSections() -> [CampusListSection] {
        let slot = occurrence.slot
        var rows: [CampusListRow] = [
            .text("名称", detail: slot.name),
            .text("日期", detail: PortalDate.isoDay(occurrence.date)),
            .text("时间", detail: slot.hasUnpublishedExamEnd ? slot.timeText : "\(TimetableClock.hm(slot.startMinutes)) – \(TimetableClock.hm(slot.endMinutes))"),
            .text("地点", detail: slot.room)
        ]
        let selection: ScheduledLiveActivitySelection?
        if let scheduled = environment.repository.scheduleExam(for: occurrence) {
            if !scheduled.exam.seat.isEmpty { rows.append(.text("座位号", detail: scheduled.exam.seat)) }
            if !scheduled.exam.teachers.isEmpty { rows.append(.text("监考教师", detail: scheduled.exam.teachers)) }
            selection = .exam(scheduled.exam, term: scheduled.term)
        } else {
            selection = .course(occurrence)
        }
        if #available(iOS 26.0, *), let selection, let row = selection.listRow(environment: environment, presenter: self) { rows.append(row) }
        if !slot.room.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            rows.append(.text("楼内导航 · Pathly", icon: "figure.walk", action: { [weak self] in self?.openNavigation() }))
        }
        let kind = slot.kind == "custom" ? "本机日程" : (slot.kind == "exam" ? "考试" : "课程")
        rows.append(.text("类型", detail: kind))
        var sections: [CampusListSection] = []
        if let id = slot.eventID {
            if let event = environment.repository.planner.events.first(where: { $0.id == id }), !event.note.isEmpty {
                rows.append(.text("备注", detail: event.note))
            }
            sections.append(CampusListSection(rows: [
                .text("删除此日程", icon: "trash", tint: .systemRed, action: { [weak self] in self?.confirmDeletion(id) })
            ]))
        }
        return [CampusListSection(rows: rows)] + sections
    }

    private func openNavigation() {
        guard let navigation = navigationController as? CampusNavigationController else { return }
        navigation.sheetPresentationController?.animateChanges {
            navigation.sheetPresentationController?.selectedDetentIdentifier = .large
        }
        let location = occurrence.slot.room
        let directions = IndoorNavigationController(environment: environment, destination: location) { [weak self] in
            guard let self, let navigation = self.navigationController as? CampusNavigationController else { return }
            navigation.pushViewController(CampusJourneyController(environment: self.environment, destination: location), animated: true)
        }
        directions.hidesBottomBarWhenPushed = true
        navigation.pushViewController(directions, animated: true)
    }

    private func confirmDeletion(_ id: String) {
        let alert = UIAlertController(title: "删除此本机日程？", message: occurrence.slot.name, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "删除日程", style: .destructive) { [weak self] _ in
            guard let self, self.environment.session.requestEpoch == self.epoch else { return }
            self.onDelete(id)
            self.onClose?()
        })
        present(alert, animated: true)
    }
}

final class AddEventController: UIViewController, UITextFieldDelegate {
    private let onAdd: (PlannerEvent) -> PlannerEventStore.SaveResult
    private let initialDate: Date
    private let date = UIDatePicker()
    private let nameField = UITextField()
    private let locationField = UITextField()
    private let noteField = UITextField()
    private let startButton = UIButton(type: .system)
    private let endButton = UIButton(type: .system)
    private var startPeriod = 1
    private var endPeriod = 2
    private lazy var save = UIBarButtonItem(systemItem: .save, primaryAction: UIAction { [weak self] _ in self?.saveEvent() })
    var onClose: (() -> Void)?

    init(date: Date, onAdd: @escaping (PlannerEvent) -> PlannerEventStore.SaveResult) {
        self.initialDate = date
        self.onAdd = onAdd
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "添加日程"
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel,
            primaryAction: UIAction { [weak self] _ in self?.close() })
        navigationItem.rightBarButtonItem = save
        view.backgroundColor = .systemGroupedBackground
        configure(nameField, title: "名称（如：高数期中考试）", returnKey: .next)
        configure(locationField, title: "地点（可选）", returnKey: .next)
        configure(noteField, title: "备注（可选）", returnKey: .done)
        nameField.addAction(UIAction { [weak self] _ in self?.updateSave() }, for: .editingChanged)

        date.datePickerMode = .date
        date.preferredDatePickerStyle = .compact
        date.date = initialDate
        date.accessibilityLabel = "日期"
        let label = UILabel()
        label.text = "日期"
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        label.isAccessibilityElement = false
        let dateRow = UIStackView(arrangedSubviews: [label, date])
        dateRow.alignment = .center
        dateRow.spacing = 12
        date.setContentCompressionResistancePriority(.required, for: .horizontal)

        for button in [startButton, endButton] {
            button.showsMenuAsPrimaryAction = true
            button.contentHorizontalAlignment = .leading
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        }
        configurePeriods()
        let form = UIStackView(arrangedSubviews: [nameField, dateRow, startButton, endButton, locationField, noteField])
        form.axis = .vertical
        form.spacing = 12
        form.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .interactive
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

    private func configure(_ field: UITextField, title: String, returnKey: UIReturnKeyType) {
        field.placeholder = title
        field.accessibilityLabel = title
        field.returnKeyType = returnKey
        field.borderStyle = .roundedRect
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        field.delegate = self
    }

    func textFieldShouldReturn(_ field: UITextField) -> Bool {
        if field === nameField { locationField.becomeFirstResponder() }
        else if field === locationField { noteField.becomeFirstResponder() }
        else { field.resignFirstResponder() }
        return true
    }

    private func configurePeriods() {
        configure(startButton, title: "开始节次", selected: startPeriod, range: 1...10, minutes: TimetableClock.periodStarts) { [weak self] period in
            guard let self else { return }
            self.startPeriod = period
            self.endPeriod = max(period, self.endPeriod)
            self.configurePeriods()
        }
        configure(endButton, title: "结束节次", selected: endPeriod, range: startPeriod...10, minutes: TimetableClock.periodEnds) { [weak self] period in
            self?.endPeriod = period
            self?.configurePeriods()
        }
    }

    private func configure(_ button: UIButton, title: String, selected: Int, range: ClosedRange<Int>,
                           minutes: [Int], action: @escaping (Int) -> Void) {
        var style = UIButton.Configuration.tinted()
        style.title = title + " · " + periodTitle(selected, minutes: minutes)
        style.image = UIImage(systemName: "chevron.down")
        style.imagePlacement = .trailing
        style.imagePadding = 8
        button.configuration = style
        button.accessibilityLabel = title
        button.accessibilityValue = periodTitle(selected, minutes: minutes)
        button.menu = UIMenu(options: .singleSelection, children: range.map { period in
            UIAction(title: periodTitle(period, minutes: minutes), state: period == selected ? .on : .off) { _ in
                action(period)
            }
        })
    }

    private func periodTitle(_ period: Int, minutes: [Int]) -> String { "第\(period)节 \(TimetableClock.hm(minutes[period - 1]))" }
    private var eventName: String { (nameField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    private func updateSave() { save.isEnabled = !eventName.isEmpty }

    private func saveEvent() {
        guard save.isEnabled, !eventName.isEmpty else { return }
        let result = onAdd(PlannerEvent(name: eventName, dateIso: PortalDate.isoDay(date.date),
            startMinutes: TimetableClock.periodStarts[startPeriod - 1], endMinutes: TimetableClock.periodEnds[endPeriod - 1],
            room: locationField.text ?? "", note: noteField.text ?? ""))
        switch result {
        case .saved:
            save.isEnabled = false
            close()
        case .sessionChanged:
            nameField.text = nil
            locationField.text = nil
            noteField.text = nil
            save.isEnabled = false
            close()
        case .storageUnavailable:
            let alert = UIAlertController(title: "日程未保存", message: "已保留填写内容，请稍后重试。", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default))
            present(alert, animated: true)
        }
    }

    private func close() {
        if let onClose { onClose() }
        else { dismiss(animated: true) }
    }
}
