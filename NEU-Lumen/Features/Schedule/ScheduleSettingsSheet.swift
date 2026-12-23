import Observation
import SwiftUI
import UIKit

struct ScheduleSettingsSheet: UIViewControllerRepresentable {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UINavigationController {
        let controller = ScheduleSettingsController(environment: environment, onClose: { dismiss() })
        return UINavigationController(rootViewController: controller)
    }

    func updateUIViewController(_ navigation: UINavigationController, context: Context) {
        (navigation.viewControllers.first as? ScheduleSettingsController)?.onClose = { dismiss() }
    }
}

final class ScheduleSettingsController: UIViewController {
    private let environment: AppEnvironment
    private let referenceDate: Date
    private var holidays: HolidayStore { environment.repository.holidays }
    private let name = UITextField()
    private let weekStart = UIDatePicker()
    private let teaching = UIStepper()
    private let exams = UIStepper()
    private let browsingStatus = UILabel()
    private let editingStatus = UILabel()
    private let savedList = UIStackView()
    private let firstUseNote = UILabel()
    private let weekPreview = UILabel()
    private let teachingLabel = UILabel()
    private let examsLabel = UILabel()
    private let message = UILabel()
    private let holidayEnabled = UISwitch()
    private let holidayStatus = UILabel()
    private let overrideDate = UIDatePicker()
    private let sourceDate = UIDatePicker()
    private let dateStatus = UILabel()
    private let entries = UIStackView()
    private var ruleButtons: [UIButton] = []
    private var editingOriginal: SemesterConfiguration?
    private var editingEpoch: UUID?
    private var activeAccount: String?
    private var settingsActive = false
    private var lastKnownConfigurations: [SemesterConfiguration]?
    private var epoch: UUID?
    private var refreshTask: Task<Void, Never>?
    var onClose: () -> Void

    private lazy var saveButton = button("保存学期校准") { [weak self] in self?.saveSemester() }
    private lazy var addButton = button("新增学期") { [weak self] in self?.newDraft() }
    private lazy var deleteButton = button("删除所选学期", destructive: true) { [weak self] in self?.confirmDeleteSelected() }
    private lazy var replacementButton = button("当天改上参照日期的课程") { [weak self] in
        guard let self, self.isCurrentAccountActive else { return }
        self.holidays.setReplacement(self.sourceDate.date, on: self.overrideDate.date)
    }
    private lazy var refreshButton = button("更新所选年份节假日") { [weak self] in self?.refreshYear() }

    init(environment: AppEnvironment, referenceDate: Date = Date(), onClose: @escaping () -> Void) {
        self.environment = environment
        self.referenceDate = referenceDate
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    deinit { refreshTask?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "学期、节假日与调课"
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.onClose() })
        view.backgroundColor = .systemGroupedBackground
        view.tintColor = AppTheme.tintColor
        buildForm()
        observeRules()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: ScheduleSettingsController, _) in
            controller.refreshSemesterList()
            controller.updateDraftLabels()
        }
    }

    private func buildForm() {
        name.placeholder = "学期名称"
        name.accessibilityLabel = "学期名称"
        name.borderStyle = .roundedRect
        name.font = .preferredFont(forTextStyle: .body)
        name.adjustsFontForContentSizeCategory = true
        name.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        name.addAction(UIAction { [weak self] _ in self?.updateDraftLabels() }, for: .editingChanged)
        configureDate(weekStart, name: "第一教学周中的一天") { [weak self] in self?.updateDraftLabels() }
        configureDate(overrideDate, name: "调整日期") { [weak self] in self?.updateOverrideDate() }
        configureDate(sourceDate, name: "补课参照日期") { [weak self] in self?.updateOverrideDate() }
        configureStepper(teaching, minimum: 1, maximum: 40, name: "教学周数")
        configureStepper(exams, minimum: 0, maximum: 8, name: "考试周数")
        [browsingStatus, editingStatus, message, holidayStatus, dateStatus, weekPreview, firstUseNote].forEach {
            style($0, font: .footnote, color: .secondaryLabel)
        }
        style(teachingLabel)
        style(examsLabel)
        savedList.axis = .vertical
        savedList.spacing = 8
        deleteButton.isHidden = true
        holidayEnabled.accessibilityLabel = "中国节假日自动休息"
        holidayEnabled.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            guard self.isCurrentAccountActive else {
                self.holidayEnabled.isOn = self.holidays.enabled
                return
            }
            self.holidays.enabled = self.holidayEnabled.isOn
        }, for: .valueChanged)
        entries.axis = .vertical
        entries.spacing = 10
        let restButton = button("设为停课休息") { [weak self] in self?.setRule(.rest) }
        let normalButton = button("保留当天原课表") { [weak self] in self?.setRule(.normal) }
        let clearRuleButton = button("恢复当天自动安排") { [weak self] in self?.setRule(nil) }
        ruleButtons = [restButton, normalButton, clearRuleButton]

        let form = stack([
            section("学期与教学周", [
                browsingStatus, editingStatus, firstUseNote, savedList, addButton,
                name, row(label("第一教学周中的一天"), weekStart), weekPreview,
                row(teachingLabel, teaching), row(examsLabel, exams),
                saveButton, deleteButton, message
            ], footer: "课表从周一排到周日。每个学期的校准按日期自动生效，只改变周次标记。门户课程日期保持不变。"),
            section("智能休息", [
                row(label("中国节假日自动休息"), holidayEnabled),
                label("休息日隐藏普通课程，保留考试和本机日程。首页下一节课与系统同步使用同样的安排。", font: .footnote, color: .secondaryLabel),
                holidayStatus, refreshButton,
                link("国家放假安排（2026）", "https://www.gov.cn/zhengce/content/202511/content_7047090.htm"),
                link("年度数据来源：holiday-cn", "https://github.com/NateScarlet/holiday-cn")
            ]),
            section("学校调课覆盖", [
                row(label("调整日期"), overrideDate), dateStatus,
                restButton, normalButton,
                row(label("补课参照日期"), sourceDate), replacementButton,
                clearRuleButton
            ], footer: "补课复制参照日的门户课程，保留考试和本机日程。"),
            section("已设置的日期", [entries])
        ], spacing: 24)
        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .interactive
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        form.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(form)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            form.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            form.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            form.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            form.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            form.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
        ])
    }

    private func observeRules() {
        let settings = environment.repository.semesterSettings
        let (request, phase, user, context, configurations, enabled, status, overrides, replacements, _) = withObservationTracking {
            (environment.session.requestEpoch, environment.session.phase, environment.session.user,
             environment.repository.academicRequestContext,
             settings.configurations,
             holidays.enabled, holidays.status, holidays.overrides, holidays.replacementDates, holidays.revision)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeRules() }
        }
        let account = phase == .loggedIn ? (user.map { $0.sid.isEmpty ? $0.uid : $0.sid } ?? "") : ""
        let active = !account.isEmpty && settings.isActive(for: account)
            && context?.account == account && context?.epoch == request
        if request != epoch || account != activeAccount {
            epoch = request
            activeAccount = account
            settingsActive = active
            lastKnownConfigurations = active ? configurations : nil
            editingOriginal = nil
            editingEpoch = nil
            message.text = nil
            if active {
                loadSelectionForReferenceWeek()
            } else {
                loadDraftUntilSettingsActivate()
            }
        } else if active != settingsActive {
            settingsActive = active
            lastKnownConfigurations = active ? configurations : nil
            editingOriginal = nil
            editingEpoch = nil
            if active {
                loadSelectionForReferenceWeek()
            } else {
                loadDraftUntilSettingsActivate()
            }
        } else if active {
            let previousConfigurations = lastKnownConfigurations ?? []
            if configurations != previousConfigurations {
                lastKnownConfigurations = configurations
                if let original = editingOriginal, !configurations.contains(original) {
                    editingOriginal = nil
                    editingEpoch = nil
                    loadSelectionForReferenceWeek()
                    message.text = "所选学期已被修改或删除，已更新列表"
                } else {
                    refreshSemesterList()
                    updateStatusLabels()
                }
            }
        }
        holidayEnabled.isOn = active && enabled
        holidayStatus.text = active ? status : ""
        holidayStatus.isHidden = !active || status.isEmpty
        for view in entries.arrangedSubviews { view.removeFromSuperview() }
        if !active {
            entries.addArrangedSubview(label("当前账号载入后可查看和设置调课。", font: .footnote, color: .secondaryLabel))
        } else {
            if overrides.isEmpty { entries.addArrangedSubview(label("暂无覆盖", color: .secondaryLabel)) }
            for day in overrides.keys.sorted() {
                let rule = replacements[day].map { "补 \($0) 的课" } ?? (overrides[day]?.title ?? "自动安排")
                entries.addArrangedSubview(label("\(day) · \(rule)"))
            }
        }
        updateOverrideDate()
        updateDraftLabels()
    }

    private var referenceWeekNumber: Int {
        Semester.displayWeekNumber(containing: referenceDate)
    }

    private var referenceWeekSunday: Date {
        Semester.weekStart(of: referenceWeekNumber)
    }

    private var currentAccount: String {
        guard environment.session.phase == .loggedIn, let user = environment.session.user else { return "" }
        return user.sid.isEmpty ? user.uid : user.sid
    }

    private var isCurrentAccountActive: Bool {
        guard let activeAccount, activeAccount == currentAccount,
              let context = environment.repository.academicRequestContext,
              context.account == activeAccount,
              context.epoch == environment.session.requestEpoch else { return false }
        return environment.repository.semesterSettings.isActive(for: activeAccount)
    }

    private func availableConfigurations() -> [SemesterConfiguration] {
        guard isCurrentAccountActive else { return [] }
        return environment.repository.semesterSettings.configurations
    }

    private func loadDraftUntilSettingsActivate() {
        resetDraft()
        refreshSemesterList()
        updateStatusLabels()
        updateDraftLabels()
    }

    private func resetDraft() {
        name.text = ""
        weekStart.date = firstMonday(after: referenceWeekSunday)
        teaching.value = Double(SemesterConfiguration.bundled.teachingWeeks)
        exams.value = 0
        editingOriginal = nil
        editingEpoch = nil
    }

    private func loadSelectionForReferenceWeek() {
        guard isCurrentAccountActive else {
            loadDraftUntilSettingsActivate()
            return
        }
        let configurations = availableConfigurations()
        if let saved = configurations.first(where: { covers($0, sunday: referenceWeekSunday) }) {
            editingOriginal = saved
            editingEpoch = environment.session.requestEpoch
            fillForm(with: saved)
        } else {
            prefillDraftForReferenceWeek()
        }
        refreshSemesterList()
        updateStatusLabels()
    }

    private func prefillDraftForReferenceWeek() {
        guard isCurrentAccountActive else {
            resetDraft()
            return
        }
        let period = environment.repository.timetableTimeline.period(at: referenceWeekNumber)
        let firstSunday = period.map { Semester.weekStart(of: $0.weeks.lowerBound) } ?? referenceWeekSunday
        let teachingWeeks = min(max(period?.weeks.count ?? SemesterConfiguration.bundled.teachingWeeks, 1), 40)
        let draft = SemesterConfiguration.calibrated(
            name: period?.name ?? "",
            firstWeekDay: firstMonday(after: firstSunday),
            teachingWeeks: teachingWeeks,
            examWeeks: 0
        )
        editingOriginal = nil
        editingEpoch = environment.session.requestEpoch
        fillForm(with: draft)
    }

    private func newDraft() {
        guard isCurrentAccountActive else { return }
        view.endEditing(true)
        let configurations = availableConfigurations()
        if configurations.contains(where: { covers($0, sunday: referenceWeekSunday) }) {
            let latestEnd = configurations.compactMap { configuration -> Date? in
                guard let anchor = configuration.anchor() else { return nil }
                return Semester.calendar.date(byAdding: .day, value: configuration.totalWeeks * 7, to: anchor)
            }.max()
            let firstSunday = latestEnd ?? Semester.calendar.date(byAdding: .day, value: 7, to: referenceWeekSunday) ?? referenceWeekSunday
            let draft = SemesterConfiguration.calibrated(
                name: "",
                firstWeekDay: firstMonday(after: firstSunday),
                teachingWeeks: SemesterConfiguration.bundled.teachingWeeks,
                examWeeks: 0
            )
            editingOriginal = nil
            editingEpoch = environment.session.requestEpoch
            fillForm(with: draft)
        } else {
            prefillDraftForReferenceWeek()
        }
        message.text = nil
        refreshSemesterList()
        updateStatusLabels()
        updateDraftLabels()
    }

    private func select(_ configuration: SemesterConfiguration) {
        guard isCurrentAccountActive else { return }
        view.endEditing(true)
        guard availableConfigurations().contains(configuration) else {
            editingOriginal = nil
            editingEpoch = nil
            loadSelectionForReferenceWeek()
            message.text = "该学期已被修改或删除，已更新列表"
            updateDraftLabels()
            return
        }
        editingOriginal = configuration
        editingEpoch = environment.session.requestEpoch
        fillForm(with: configuration)
        message.text = nil
        refreshSemesterList()
        updateStatusLabels()
        updateDraftLabels()
    }

    private func fillForm(with configuration: SemesterConfiguration) {
        name.text = configuration.name
        let firstSunday = configuration.anchor() ?? referenceWeekSunday
        weekStart.date = firstMonday(after: firstSunday)
        teaching.value = Double(configuration.teachingWeeks)
        exams.value = Double(configuration.examWeeks)
        updateDraftLabels()
    }

    private func refreshSemesterList() {
        for view in savedList.arrangedSubviews {
            savedList.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let configurations = availableConfigurations()
        updateFirstUseNote(configurations: configurations)
        for configuration in configurations {
            let selected = editingOriginal == configuration
            let browsed = covers(configuration, sunday: referenceWeekSunday)
            savedList.addArrangedSubview(semesterRow(configuration, selected: selected, browsed: browsed))
        }
        let hasSelectedSaved = editingOriginal.map { configurations.contains($0) } ?? false
        deleteButton.isHidden = !hasSelectedSaved
        updateStatusLabels()
    }

    private func updateFirstUseNote(configurations: [SemesterConfiguration]) {
        if !isCurrentAccountActive {
            firstUseNote.isHidden = false
            firstUseNote.text = activeAccount?.isEmpty == false
                ? "正在等待当前账号载入个人学期。"
                : "登录后会在这里管理个人学期。"
        } else if configurations.isEmpty {
            firstUseNote.isHidden = false
            firstUseNote.text = "还没有个人学期。下方已按正在浏览的周预填草稿，填写名称并保存后会成为你的第一个个人学期。"
        } else {
            firstUseNote.isHidden = true
        }
    }

    private func semesterRow(_ configuration: SemesterConfiguration, selected: Bool, browsed: Bool) -> UIButton {
        let subtitle = subtitleText(for: configuration, isBrowsed: browsed, isSelected: selected)
        var options = UIButton.Configuration.tinted()
        options.title = configuration.name
        options.subtitle = subtitle
        options.titleAlignment = .leading
        options.titleLineBreakMode = .byWordWrapping
        options.subtitleLineBreakMode = .byWordWrapping
        options.titlePadding = 3
        options.image = UIImage(systemName: selected ? "checkmark.circle.fill" : "circle")
        options.imagePadding = 10
        options.contentInsets = .init(top: 10, leading: 12, bottom: 10, trailing: 12)
        options.baseForegroundColor = selected ? AppTheme.interactiveTint : .label
        options.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var result = attributes
            result.font = AppTheme.font(.body, weight: .semibold)
            return result
        }
        options.subtitleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var result = attributes
            result.font = AppTheme.font(.footnote)
            result.foregroundColor = .secondaryLabel
            return result
        }
        let button = UIButton(configuration: options, primaryAction: UIAction { [weak self] _ in
            self?.select(configuration)
        })
        button.contentHorizontalAlignment = .leading
        button.accessibilityLabel = "\(configuration.name)，\(subtitle)"
        if selected { button.accessibilityTraits.insert(.selected) }
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return button
    }

    private func subtitleText(for configuration: SemesterConfiguration, isBrowsed: Bool, isSelected: Bool) -> String {
        var parts: [String] = []
        if isBrowsed { parts.append("正在浏览") }
        if isSelected { parts.append("正在编辑") }
        parts.append("教学 \(configuration.teachingWeeks) 周")
        if configuration.examWeeks > 0 { parts.append("考试 \(configuration.examWeeks) 周") }
        if let sunday = configuration.anchor() {
            let monday = firstMonday(after: sunday)
            let lastSunday = Semester.calendar.date(byAdding: .day, value: configuration.totalWeeks * 7 - 1, to: monday) ?? monday
            parts.append(rangeText(from: monday, to: lastSunday, startLabel: "第一周周一", endLabel: "最后一周周日",
                                   includeYears: true))
        }
        return parts.joined(separator: " · ")
    }

    private func updateStatusLabels() {
        let range = rangeText(from: Semester.monday(of: referenceWeekNumber), to: Semester.weekStart(of: referenceWeekNumber + 1),
                              startLabel: "周一", endLabel: "周日")
        let configurations = availableConfigurations()
        if !isCurrentAccountActive {
            let waiting = activeAccount?.isEmpty == false
                ? "正在等待当前账号载入个人学期。"
                : "登录后会匹配这一周对应的个人学期。"
            browsingStatus.text = "正在浏览：\(range)。\(waiting)"
        } else if let matched = configurations.first(where: { covers($0, sunday: referenceWeekSunday) }) {
            browsingStatus.text = "正在浏览：\(range)。这一周按个人学期「\(matched.name)」校准。"
        } else {
            browsingStatus.text = "正在浏览：\(range)。这一周不在已保存的个人学期内。"
        }
        if !isCurrentAccountActive {
            editingStatus.text = "当前账号载入后方可新建或编辑个人学期。"
        } else if let original = editingOriginal, configurations.contains(original) {
            editingStatus.text = "正在编辑：个人学期「\(original.name)」"
        } else {
            editingStatus.text = "正在编辑：新草稿（尚未保存）"
        }
    }

    private func previewText() -> String {
        let sunday = Semester.weekStart(of: Semester.displayWeekNumber(containing: weekStart.date))
        let monday = firstMonday(after: sunday)
        let calendar = Semester.calendar
        let firstWeekSunday = calendar.date(byAdding: .day, value: 6, to: monday) ?? monday
        let totalWeeks = max(1, Int(teaching.value) + Int(exams.value))
        let lastSunday = calendar.date(byAdding: .day, value: totalWeeks * 7 - 1, to: monday) ?? firstWeekSunday
        let composition = Int(exams.value) > 0
            ? "教学 \(Int(teaching.value)) 周，考试 \(Int(exams.value)) 周"
            : "教学 \(Int(teaching.value)) 周"
        let lastSundayText = dayText(lastSunday, includeYear: calendar.component(.year, from: lastSunday) != calendar.component(.year, from: monday))
        return "第一周：\(rangeText(from: monday, to: firstWeekSunday, startLabel: "周一", endLabel: "周日"))。共 \(totalWeeks) 周（\(composition)）。最后一周周日为 \(lastSundayText)。"
    }

    private func rangeText(from start: Date, to end: Date, startLabel: String, endLabel: String,
                           includeYears: Bool = false) -> String {
        let calendar = Semester.calendar
        let crossYear = includeYears || calendar.component(.year, from: start) != calendar.component(.year, from: end)
        return "\(startLabel) \(dayText(start, includeYear: crossYear)) 至 \(endLabel) \(dayText(end, includeYear: crossYear))"
    }

    private func dayText(_ date: Date, includeYear: Bool = false) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Semester.calendar
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = Semester.calendar.timeZone
        formatter.dateFormat = includeYear ? "yyyy年M月d日" : "M月d日"
        return formatter.string(from: date)
    }

    private func firstMonday(after sunday: Date) -> Date {
        Semester.calendar.date(byAdding: .day, value: 1, to: sunday) ?? sunday
    }

    private func covers(_ configuration: SemesterConfiguration, sunday: Date) -> Bool {
        guard let start = configuration.anchor(),
              let end = Semester.calendar.date(byAdding: .day, value: configuration.totalWeeks * 7, to: start) else { return false }
        return start <= sunday && sunday < end
    }

    private func overlaps(_ lhs: SemesterConfiguration, _ rhs: SemesterConfiguration) -> Bool {
        guard let leftStart = lhs.anchor(), let rightStart = rhs.anchor() else { return false }
        let calendar = Semester.calendar
        guard let leftEnd = calendar.date(byAdding: .day, value: lhs.totalWeeks * 7, to: leftStart),
              let rightEnd = calendar.date(byAdding: .day, value: rhs.totalWeeks * 7, to: rightStart) else { return false }
        return leftStart < rightEnd && rightStart < leftEnd
    }

    private func updateDraftLabels() {
        let active = isCurrentAccountActive
        name.isEnabled = active
        weekStart.isEnabled = active
        teaching.isEnabled = active
        exams.isEnabled = active
        holidayEnabled.isEnabled = active
        overrideDate.isEnabled = active
        sourceDate.isEnabled = active
        ruleButtons.forEach { $0.isEnabled = active }
        if !active { replacementButton.isEnabled = false }
        teachingLabel.text = "教学 \(Int(teaching.value)) 周"
        examsLabel.text = "考试 \(Int(exams.value)) 周"
        weekPreview.text = active ? previewText() : "当前账号载入后可编辑个人学期。"
        saveButton.isEnabled = active && !(name.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        addButton.isEnabled = active
        refreshButton.isEnabled = active && refreshTask == nil
        let hasSelectedSaved = editingOriginal.map { availableConfigurations().contains($0) } ?? false
        deleteButton.isHidden = !hasSelectedSaved
        message.isHidden = message.text?.isEmpty ?? true
    }

    private func confirmSemesterSave() {
        let feedback: UINotificationFeedbackGenerator
        if #available(iOS 17.5, *) {
            feedback = UINotificationFeedbackGenerator(view: view)
        } else {
            feedback = UINotificationFeedbackGenerator()
        }
        feedback.notificationOccurred(.success)
    }

    private func saveSemester() {
        view.endEditing(true)
        guard isCurrentAccountActive else {
            message.text = "请先等待当前账号载入完成后再保存"
            updateDraftLabels()
            return
        }
        let settings = environment.repository.semesterSettings
        let original = editingOriginal
        let trimmedName = (name.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            message.text = "请填写学期名称"
            updateDraftLabels()
            return
        }
        let sunday = Semester.weekStart(of: Semester.displayWeekNumber(containing: weekStart.date))
        let configuration = SemesterConfiguration.calibrated(name: trimmedName, firstWeekDay: sunday,
            teachingWeeks: Int(teaching.value), examWeeks: Int(exams.value))
        guard configuration.isValid else {
            message.text = "请检查教学周数（1–40 周）和考试周数（0–8 周）"
            updateDraftLabels()
            return
        }
        let account = environment.liveActivityAccount ?? ""
        guard !account.isEmpty, settings.isActive(for: account) else {
            message.text = "请先登录当前账号后再保存"
            updateDraftLabels()
            return
        }
        guard editingEpoch == environment.session.requestEpoch else {
            message.text = "账号或登录状态已变化，请重新选择学期后再保存"
            updateDraftLabels()
            return
        }
        if let original, !settings.configurations.contains(original) {
            message.text = "正在编辑的学期已被修改或删除，请从列表重新选择后再保存"
            updateDraftLabels()
            return
        }
        if let conflict = settings.configurations.first(where: { candidate in
            if let original, original == candidate { return false }
            return overlaps(configuration, candidate)
        }) {
            message.text = "与已保存的「\(conflict.name)」周次重叠，请调整第一教学周或周数"
            updateDraftLabels()
            return
        }
        let changed = original != configuration
        let applied = settings.save(configuration, replacing: original)
        if applied {
            editingOriginal = configuration
            editingEpoch = environment.session.requestEpoch
            message.text = changed ? "已保存，教学周标记已更新" : "已保存，教学周标记无变化"
            if changed { confirmSemesterSave() }
        } else {
            message.text = "保存失败：账号或学期列表已变化，或与其他学期周次重叠，请重新选择后再试"
        }
        refreshSemesterList()
        updateDraftLabels()
    }

    private func confirmDeleteSelected() {
        view.endEditing(true)
        guard isCurrentAccountActive else { return }
        let settings = environment.repository.semesterSettings
        guard let original = editingOriginal, settings.configurations.contains(original) else {
            editingOriginal = nil
            editingEpoch = nil
            loadSelectionForReferenceWeek()
            message.text = "所选学期已被修改或删除，请重新选择"
            updateDraftLabels()
            return
        }
        let expectedEpoch = environment.session.requestEpoch
        let expectedAccount = environment.liveActivityAccount ?? ""
        let alert = UIAlertController(
            title: "删除个人学期「\(original.name)」？",
            message: "只会删除这个个人学期。内置学期、教务校历、节假日和调课设置不受影响。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel, handler: nil))
        alert.addAction(UIAlertAction(title: "删除所选学期", style: .destructive) { [weak self] _ in
            guard let self else { return }
            guard !expectedAccount.isEmpty,
                  self.environment.session.requestEpoch == expectedEpoch,
                  self.environment.liveActivityAccount == expectedAccount,
                  self.environment.repository.academicRequestContext?.account == expectedAccount,
                  settings.isActive(for: expectedAccount) else {
                self.message.text = "账号已切换或登录状态已变化，未删除任何学期"
                self.updateDraftLabels()
                return
            }
            guard settings.configurations.contains(original) else {
                self.editingOriginal = nil
                self.editingEpoch = nil
                self.loadSelectionForReferenceWeek()
                self.message.text = "删除失败：该学期已被修改或删除，请重新选择"
                self.updateDraftLabels()
                return
            }
            if settings.remove(original) {
                self.editingOriginal = nil
                self.editingEpoch = nil
                self.loadSelectionForReferenceWeek()
                self.message.text = "已删除个人学期「\(original.name)」"
            } else {
                self.message.text = "删除失败：该学期已被修改或删除，请重新选择"
                self.refreshSemesterList()
            }
            self.updateDraftLabels()
        })
        present(alert, animated: true)
    }

    private func setRule(_ rule: SchoolDayOverride?) {
        guard isCurrentAccountActive else { return }
        holidays.setReplacement(nil, on: overrideDate.date)
        holidays.setOverride(rule, on: overrideDate.date)
    }

    private func updateOverrideDate() {
        guard isCurrentAccountActive else {
            dateStatus.text = "当前账号载入后可查看和设置调课。"
            replacementButton.isEnabled = false
            return
        }
        dateStatus.text = holidays.label(on: overrideDate.date) ?? "按原课表上课"
        replacementButton.isEnabled = !Calendar.current.isDate(overrideDate.date, inSameDayAs: sourceDate.date)
    }

    private func refreshYear() {
        guard isCurrentAccountActive, refreshTask == nil else { return }
        refreshButton.isEnabled = false
        let year = Calendar.current.component(.year, from: overrideDate.date)
        let holidays = holidays
        refreshTask = Task { [weak self] in
            await holidays.refresh(year: year, force: true)
            self?.refreshTask = nil
            self?.updateDraftLabels()
        }
    }

    private func configureDate(_ picker: UIDatePicker, name: String, onChange: @escaping () -> Void) {
        picker.datePickerMode = .date
        picker.preferredDatePickerStyle = .compact
        picker.accessibilityLabel = name
        picker.setContentHuggingPriority(.required, for: .horizontal)
        picker.addAction(UIAction { _ in onChange() }, for: .valueChanged)
    }

    private func configureStepper(_ stepper: UIStepper, minimum: Double, maximum: Double, name: String) {
        stepper.minimumValue = minimum
        stepper.maximumValue = maximum
        stepper.accessibilityLabel = name
        stepper.setContentHuggingPriority(.required, for: .horizontal)
        stepper.addAction(UIAction { [weak self] _ in self?.updateDraftLabels() }, for: .valueChanged)
    }

    private func button(_ title: String, destructive: Bool = false, action: @escaping () -> Void) -> UIButton {
        var options = UIButton.Configuration.tinted()
        options.title = title
        options.titleAlignment = .leading
        options.titleLineBreakMode = .byWordWrapping
        if destructive { options.baseForegroundColor = .systemRed }
        let button = UIButton(configuration: options, primaryAction: UIAction { _ in action() })
        button.contentHorizontalAlignment = .leading
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return button
    }

    private func link(_ title: String, _ address: String) -> UIButton {
        button(title) {
            if let url = URL(string: address) { UIApplication.shared.open(url, options: [:], completionHandler: nil) }
        }
    }

    private func style(_ label: UILabel, font: UIFont.TextStyle = .body, color: UIColor = .label) {
        label.font = .preferredFont(forTextStyle: font)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.textColor = color
    }

    private func label(_ text: String, font: UIFont.TextStyle = .body, color: UIColor = .label) -> UILabel {
        let label = UILabel()
        label.text = text
        style(label, font: font, color: color)
        return label
    }

    private func stack(_ children: [UIView], spacing: CGFloat) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: children)
        stack.axis = .vertical
        stack.spacing = spacing
        return stack
    }

    private func row(_ title: UILabel, _ control: UIControl) -> UIView {
        let row = UIStackView(arrangedSubviews: [title, control])
        row.alignment = .center
        row.spacing = 12
        return row
    }

    private func section(_ title: String, _ children: [UIView], footer: String? = nil) -> UIView {
        let heading = label(title, font: .headline)
        heading.accessibilityTraits.insert(.header)
        let card = stack(children, spacing: 10)
        card.isLayoutMarginsRelativeArrangement = true
        card.directionalLayoutMargins = .init(top: 12, leading: 14, bottom: 12, trailing: 14)
        card.backgroundColor = .secondarySystemGroupedBackground
        card.layer.cornerRadius = 14
        let body = stack([heading, card], spacing: 8)
        if let footer { body.addArrangedSubview(label(footer, font: .footnote, color: .secondaryLabel)) }
        return body
    }
}
