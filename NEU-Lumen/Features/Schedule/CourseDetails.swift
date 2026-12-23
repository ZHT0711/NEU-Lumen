import Observation
import UIKit

final class CourseDetailController: CampusListController {
    private let occurrence: CourseOccurrence
    private let environment: AppEnvironment
    private let onDelete: (String) -> Bool
    private let epoch: UUID
    var onClose: (() -> Void)?

    static func navigation(occurrence: CourseOccurrence, environment: AppEnvironment,
                           onDelete: @escaping (String) -> Bool) -> UINavigationController {
        let detail = CourseDetailController(occurrence: occurrence, environment: environment, onDelete: onDelete)
        let navigation = CampusNavigationController(rootViewController: detail)
        navigation.modalPresentationStyle = .pageSheet
        navigation.sheetPresentationController?.detents = [.medium(), .large()]
        detail.onClose = { [weak navigation] in navigation?.dismiss(animated: true) }
        return navigation
    }

    private init(occurrence: CourseOccurrence, environment: AppEnvironment,
                 onDelete: @escaping (String) -> Bool) {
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
        if !slot.room.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, slot.room != "待定" {
            rows.append(.text("楼内导航 · Pathly", icon: "figure.walk", action: { [weak self] in self?.openNavigation() }))
        }
        if occurrence.shareContent != nil {
            rows.append(.text("分享课程", icon: "square.and.arrow.up", identifier: "course.share",
                hint: "预览课程名称、时间和地点，可选包含教师姓名",
                action: { [weak self] in self?.shareCourse() }))
        }
        let kind = slot.kind == "custom" ? "本机日程" : (slot.kind == "exam" ? "考试" : "课程")
        rows.append(.text("类型", detail: kind))
        var sections: [CampusListSection] = []
        if let id = slot.eventID, let event = currentEvent(id) {
            if !event.note.isEmpty { rows.append(.text("备注", detail: event.note)) }
            if event.kind == "custom", event.deletable {
                sections.append(CampusListSection(rows: [
                    .text("编辑此日程", icon: "pencil", identifier: "course.edit", action: { [weak self] in self?.edit(event) }),
                    .text("删除此日程", icon: "trash", tint: .systemRed, action: { [weak self] in self?.confirmDeletion(event) })
                ]))
            }
        }
        return [CampusListSection(rows: rows)] + sections
    }

    private func shareCourse() {
        guard let account = environment.liveActivityAccount, environment.session.requestEpoch == epoch,
              environment.repository.hasCurrentLiveActivityAccount, navigationController?.topViewController === self,
              presentedViewController == nil, occurrence.shareContent != nil else { return }
        let preview = CourseShareConfirmationController(courses: [occurrence]) { [weak self] in
            guard let self else { return false }
            let sunday = Semester.weekStart(of: Semester.displayWeekNumber(containing: self.occurrence.date))
            return self.environment.session.requestEpoch == self.epoch && self.environment.liveActivityAccount == account
                && self.environment.repository.hasCurrentLiveActivityAccount
                && self.environment.repository.displayWeekOccurrences(starting: sunday).contains(self.occurrence)
        }
        navigationController?.pushViewController(preview, animated: true)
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

    private func currentEvent(_ id: String) -> PlannerEvent? {
        guard environment.session.requestEpoch == epoch, environment.repository.hasCurrentLiveActivityAccount else { return nil }
        let matches = environment.repository.planner.events.filter { $0.id == id }
        guard matches.count == 1, let event = matches.first,
              event.dateIso == PortalDate.isoDay(occurrence.date), event.toSlot(on: occurrence.date) == occurrence.slot else { return nil }
        return event
    }

    private func edit(_ event: PlannerEvent) {
        guard currentEvent(event.id) == event, let save = environment.repository.plannerWriter(replacing: event) else { return }
        let editor = AddEventController(date: occurrence.date, mode: .edit(event),
                                        conflicts: environment.repository.plannerConflictCheck(), onAdd: save)
        editor.onClose = onClose
        navigationController?.sheetPresentationController?.animateChanges { [weak self] in
            self?.navigationController?.sheetPresentationController?.selectedDetentIdentifier = .large
        }
        navigationController?.pushViewController(editor, animated: true)
    }

    private func confirmDeletion(_ event: PlannerEvent) {
        let id = event.id
        let alert = UIAlertController(title: "删除此本机日程？", message: occurrence.slot.name, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "删除日程", style: .destructive) { [weak self] _ in
            guard let self, self.environment.session.requestEpoch == self.epoch, self.currentEvent(id) == event else { return }
            if self.onDelete(id) {
                self.onClose?()
            } else {
                let failure = UIAlertController(title: "未能删除日程", message: "原日程已保留，请稍后重试。", preferredStyle: .alert)
                failure.addAction(UIAlertAction(title: "好", style: .cancel))
                self.present(failure, animated: true)
            }
        })
        present(alert, animated: true)
    }
}

final class AddEventController: UIViewController, UITextFieldDelegate {
    enum Mode { case new, study(StudyTimeWindow, title: String = "自习"), edit(PlannerEvent) }
    private let onAdd: (PlannerEvent) -> PlannerEventStore.SaveResult
    private let conflicts: (PlannerEvent) -> [String]
    private let initialDate: Date
    private let mode: Mode
    private var original: PlannerEvent? {
        if case .edit(let event) = mode { return event }
        return nil
    }
    private let date = UIDatePicker()
    private let nameField = UITextField()
    private let locationField = UITextField()
    private let noteField = UITextField()
    private let startButton = UIButton(type: .system)
    private let endButton = UIButton(type: .system)
    private let timeMode = UISegmentedControl(items: ["按节次", "按时间"])
    private let startTime = UIDatePicker()
    private let endTime = UIDatePicker()
    private let timeFields = UIStackView()
    private let timeWarning = UILabel()
    private var startPeriod = 1
    private var endPeriod = 2
    private lazy var save = UIBarButtonItem(systemItem: .save, primaryAction: UIAction { [weak self] _ in self?.saveEvent() })
    var onClose: (() -> Void)?

    init(date: Date, mode: Mode = .new, conflicts: @escaping (PlannerEvent) -> [String],
         onAdd: @escaping (PlannerEvent) -> PlannerEventStore.SaveResult) {
        self.initialDate = date
        self.mode = mode
        self.conflicts = conflicts
        self.onAdd = onAdd
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = original == nil ? "添加日程" : "编辑日程"
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel,
            primaryAction: UIAction { [weak self] _ in
                guard let self else { return }
                if self.original != nil { self.navigationController?.popViewController(animated: true) }
                else { self.close() }
            })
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
        configureTimeFields()
        configurePeriods()
        let form = UIStackView(arrangedSubviews: [nameField, dateRow, timeMode, startButton, endButton,
                                                   timeFields, timeWarning, locationField, noteField])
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

    private func configureTimeFields() {
        timeMode.accessibilityLabel = "日程时间选择方式"
        let start: Int
        let end: Int
        switch mode {
        case .new:
            timeMode.selectedSegmentIndex = 0
            start = TimetableClock.periodStarts[startPeriod - 1]
            end = TimetableClock.periodEnds[endPeriod - 1]
        case .study(let window, let title):
            timeMode.selectedSegmentIndex = 1
            nameField.text = title
            start = window.startMinutes
            end = min(start + 60, window.endMinutes)
        case .edit(let event):
            timeMode.selectedSegmentIndex = 1
            nameField.text = event.name
            locationField.text = event.room
            noteField.text = event.note
            start = event.startMinutes
            end = event.endMinutes
        }
        let lastPeriod = TimetableClock.teachingPeriodCount
        startPeriod = min(TimetableClock.periodOf(startMinutes: start), lastPeriod)
        endPeriod = min(max(startPeriod, TimetableClock.endPeriod(of: end)), lastPeriod)
        timeMode.addAction(UIAction { [weak self] _ in self?.updateSave() }, for: .valueChanged)
        timeFields.axis = .vertical
        timeFields.spacing = 8
        for (picker, title, minute) in [(startTime, "开始时间", start), (endTime, "结束时间", end)] {
            picker.datePickerMode = .time
            picker.preferredDatePickerStyle = .compact
            picker.accessibilityLabel = title
            picker.date = Calendar.current.date(bySettingHour: minute / 60 % 24, minute: minute % 60, second: 0, of: initialDate) ?? initialDate
            picker.addAction(UIAction { [weak self] _ in self?.updateSave() }, for: .valueChanged)
            let label = UILabel()
            label.font = .preferredFont(forTextStyle: .body)
            label.adjustsFontForContentSizeCategory = true
            label.isAccessibilityElement = false
            label.text = title
            label.numberOfLines = 0
            let line = UIStackView(arrangedSubviews: [label, picker])
            line.alignment = .center
            line.spacing = 12
            timeFields.addArrangedSubview(line)
        }
        timeWarning.text = "请选择同一天内晚于开始时间的结束时间。"
        timeWarning.numberOfLines = 0
        timeWarning.font = .preferredFont(forTextStyle: .footnote)
        timeWarning.adjustsFontForContentSizeCategory = true
        timeWarning.textColor = .systemRed
    }

    private var selectedMinutes: (start: Int, end: Int) {
        guard timeMode.selectedSegmentIndex == 1 else {
            return (TimetableClock.periodStarts[startPeriod - 1], TimetableClock.periodEnds[endPeriod - 1])
        }
        func minute(_ picker: UIDatePicker) -> Int {
            let calendar = Calendar.current
            return calendar.component(.hour, from: picker.date) * 60 + calendar.component(.minute, from: picker.date)
        }
        let start = minute(startTime), end = minute(endTime)
        let fullDay = original?.startMinutes == 0 && original?.endMinutes == 1440
        return (start, end == 0 && (start > 0 || fullDay) ? 1440 : end)
    }

    private func selectPeriods() {
        for (picker, minute) in [(startTime, TimetableClock.periodStarts[startPeriod - 1]),
                                 (endTime, TimetableClock.periodEnds[endPeriod - 1])] {
            if let time = Calendar.current.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: initialDate) {
                picker.date = time
            }
        }
        configurePeriods()
    }

    private func configurePeriods() {
        let last = TimetableClock.teachingPeriodCount
        configure(startButton, title: "开始节次", selected: startPeriod, range: 1...last, minutes: TimetableClock.periodStarts) { [weak self] period in
            guard let self else { return }
            self.startPeriod = period
            self.endPeriod = max(period, self.endPeriod)
            self.selectPeriods()
        }
        configure(endButton, title: "结束节次", selected: endPeriod, range: startPeriod...last, minutes: TimetableClock.periodEnds) { [weak self] period in
            self?.endPeriod = period
            self?.selectPeriods()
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
    private func updateSave() {
        let custom = timeMode.selectedSegmentIndex == 1
        startButton.isHidden = custom
        endButton.isHidden = custom
        timeFields.isHidden = !custom
        let time = selectedMinutes
        timeWarning.isHidden = time.start < time.end && time.end != 1440
        timeWarning.text = time.end == 1440 ? "日程将在次日零点结束。" : "请选择同一天内晚于开始时间的结束时间。"
        timeWarning.textColor = time.end == 1440 ? .secondaryLabel : .systemRed
        save.isEnabled = !eventName.isEmpty && time.start < time.end
    }

    private func saveEvent() {
        let time = selectedMinutes
        guard save.isEnabled, !eventName.isEmpty, time.start < time.end, presentedViewController == nil else { return }
        let event = PlannerEvent(id: original?.id ?? UUID().uuidString, name: eventName, dateIso: PortalDate.isoDay(date.date),
            startMinutes: time.start, endMinutes: time.end,
            room: locationField.text ?? "", note: noteField.text ?? "")
        guard let alert = conflictAlert(for: event) else { commit(event); return }
        present(alert, animated: true)
    }

    private func conflictAlert(for event: PlannerEvent) -> UIAlertController? {
        let overlaps = conflicts(event)
        guard !overlaps.isEmpty else { return nil }
        var message = overlaps.prefix(3).joined(separator: "\n")
        if overlaps.count > 3 { message += "\n另有 \(overlaps.count - 3) 项" }
        let alert = UIAlertController(title: "与已读取的安排重叠", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "调整时间", style: .cancel))
        alert.addAction(UIAlertAction(title: "仍然保存", style: .default) { [weak self] _ in self?.commit(event) })
        return alert
    }

    private func commit(_ event: PlannerEvent) {
        guard save.isEnabled else { return }
        switch onAdd(event) {
        case .saved:
            save.isEnabled = false
            close()
        case .eventChanged:
            let alert = UIAlertController(title: "日程已变更", message: "此日程已被修改或移除。请关闭后重新打开，已有内容未被覆盖。", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "继续查看", style: .cancel))
            alert.addAction(UIAlertAction(title: "关闭", style: .default) { [weak self] _ in self?.close() })
            present(alert, animated: true)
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
