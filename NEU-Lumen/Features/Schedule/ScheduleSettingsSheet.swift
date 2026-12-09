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
    private var holidays: HolidayStore { environment.repository.holidays }
    private let name = UITextField()
    private let weekStart = UIDatePicker()
    private let teaching = UIStepper()
    private let exams = UIStepper()
    private let currentConfiguration = UILabel()
    private let teachingLabel = UILabel()
    private let examsLabel = UILabel()
    private let message = UILabel()
    private let holidayEnabled = UISwitch()
    private let holidayStatus = UILabel()
    private let overrideDate = UIDatePicker()
    private let sourceDate = UIDatePicker()
    private let dateStatus = UILabel()
    private let entries = UIStackView()
    private var epoch: UUID?
    private var refreshTask: Task<Void, Never>?
    var onClose: () -> Void

    private lazy var saveButton = button("保存学期校准") { [weak self] in self?.saveSemester() }
    private lazy var replacementButton = button("当天改上参照日期的课程") { [weak self] in
        guard let self else { return }
        self.holidays.setReplacement(self.sourceDate.date, on: self.overrideDate.date)
    }
    private lazy var refreshButton = button("更新所选年份节假日") { [weak self] in self?.refreshYear() }

    init(environment: AppEnvironment, onClose: @escaping () -> Void) {
        self.environment = environment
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
    }

    private func buildForm() {
        name.placeholder = "学期名称"
        name.accessibilityLabel = "学期名称"
        name.borderStyle = .roundedRect
        name.font = .preferredFont(forTextStyle: .body)
        name.adjustsFontForContentSizeCategory = true
        name.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        name.addAction(UIAction { [weak self] _ in self?.updateDraftLabels() }, for: .editingChanged)
        configureDate(weekStart, name: "第一教学周中的一天")
        configureDate(overrideDate, name: "调整日期")
        configureDate(sourceDate, name: "补课参照日期")
        configureStepper(teaching, minimum: 1, maximum: 40, name: "教学周数")
        configureStepper(exams, minimum: 0, maximum: 8, name: "考试周数")
        [currentConfiguration, message, holidayStatus, dateStatus].forEach { style($0, font: .footnote, color: .secondaryLabel) }
        style(teachingLabel)
        style(examsLabel)
        holidayEnabled.accessibilityLabel = "中国节假日自动休息"
        holidayEnabled.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.holidays.enabled = self.holidayEnabled.isOn
        }, for: .valueChanged)
        entries.axis = .vertical
        entries.spacing = 10

        let form = stack([
            section("学期与教学周", [
                currentConfiguration, name, row(label("第一教学周中的一天"), weekStart),
                row(teachingLabel, teaching), row(examsLabel, exams), saveButton,
                button("恢复内置学期", destructive: true) { [weak self] in self?.confirmReset() },
                message
            ], footer: "按学校校历选择第一教学周中的任意一天，自动对齐该周周日。仅调整教学周标记，不更改门户课程日期。"),
            section("智能休息", [
                row(label("中国节假日自动休息"), holidayEnabled),
                label("休息日隐藏普通课程，保留考试和本机日程。首页下一节课与系统同步使用同样的安排。", font: .footnote, color: .secondaryLabel),
                holidayStatus, refreshButton,
                link("国家放假安排（2026）", "https://www.gov.cn/zhengce/content/202511/content_7047090.htm"),
                link("年度数据来源：holiday-cn", "https://github.com/NateScarlet/holiday-cn")
            ]),
            section("学校调课覆盖", [
                row(label("调整日期"), overrideDate), dateStatus,
                button("设为停课休息") { [weak self] in self?.setRule(.rest) },
                button("保留当天原课表") { [weak self] in self?.setRule(.normal) },
                row(label("补课参照日期"), sourceDate), replacementButton,
                button("恢复当天自动安排") { [weak self] in self?.setRule(nil) }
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
        let (request, user, configuration, enabled, status, overrides, replacements, _) = withObservationTracking {
            (environment.session.requestEpoch, environment.session.user, SemesterSettings.shared.configuration,
             holidays.enabled, holidays.status, holidays.overrides, holidays.replacementDates, holidays.revision)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeRules() }
        }
        if request != epoch {
            epoch = request
            SemesterSettings.shared.activate(account: user.map { $0.sid.isEmpty ? $0.uid : $0.sid } ?? "")
            loadDraft()
        } else {
            currentConfiguration.text = "当前配置 · " + configuration.name
        }
        holidayEnabled.isOn = enabled
        holidayStatus.text = status
        holidayStatus.isHidden = status.isEmpty
        for view in entries.arrangedSubviews { view.removeFromSuperview() }
        if overrides.isEmpty { entries.addArrangedSubview(label("暂无覆盖", color: .secondaryLabel)) }
        for day in overrides.keys.sorted() {
            let rule = replacements[day].map { "补 \($0) 的课" } ?? (overrides[day]?.title ?? "自动安排")
            entries.addArrangedSubview(label("\(day) · \(rule)"))
        }
        updateOverrideDate()
    }

    private func loadDraft() {
        let configuration = SemesterSettings.shared.configuration
        currentConfiguration.text = "当前配置 · " + configuration.name
        name.text = configuration.name
        weekStart.date = configuration.anchor() ?? Date()
        teaching.value = Double(configuration.teachingWeeks)
        exams.value = Double(configuration.examWeeks)
        updateDraftLabels()
    }

    private func updateDraftLabels() {
        teachingLabel.text = "教学 \(Int(teaching.value)) 周"
        examsLabel.text = "考试 \(Int(exams.value)) 周"
        saveButton.isEnabled = !(name.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
        let configuration = SemesterConfiguration.calibrated(name: name.text ?? "", firstWeekDay: weekStart.date,
            teachingWeeks: Int(teaching.value), examWeeks: Int(exams.value))
        let settings = SemesterSettings.shared
        let changed = configuration != settings.configuration
        if settings.save(configuration) {
            message.text = changed ? "已保存，教学周标记已更新" : "已保存，教学周标记无变化"
            if changed { confirmSemesterSave() }
        } else {
            message.text = "请登录并填写有效的学期名称和日期"
        }
        updateDraftLabels()
    }

    private func confirmReset() {
        let alert = UIAlertController(title: "恢复为内置的 2026-2027 第一学期？", message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel, handler: nil))
        alert.addAction(UIAlertAction(title: "恢复内置学期", style: .destructive) { [weak self] _ in
            SemesterSettings.shared.reset()
            self?.message.text = "已恢复内置学期，可重新校准"
            self?.loadDraft()
        })
        present(alert, animated: true)
    }

    private func setRule(_ rule: SchoolDayOverride?) {
        holidays.setReplacement(nil, on: overrideDate.date)
        holidays.setOverride(rule, on: overrideDate.date)
    }

    private func updateOverrideDate() {
        dateStatus.text = holidays.label(on: overrideDate.date) ?? "按原课表上课"
        replacementButton.isEnabled = !Calendar.current.isDate(overrideDate.date, inSameDayAs: sourceDate.date)
    }

    private func refreshYear() {
        guard refreshTask == nil else { return }
        refreshButton.isEnabled = false
        let year = Calendar.current.component(.year, from: overrideDate.date)
        let holidays = holidays
        refreshTask = Task { [weak self] in
            await holidays.refresh(year: year, force: true)
            self?.refreshTask = nil
            self?.refreshButton.isEnabled = true
        }
    }

    private func configureDate(_ picker: UIDatePicker, name: String) {
        picker.datePickerMode = .date
        picker.preferredDatePickerStyle = .compact
        picker.accessibilityLabel = name
        picker.setContentHuggingPriority(.required, for: .horizontal)
        picker.addAction(UIAction { [weak self] _ in self?.updateOverrideDate() }, for: .valueChanged)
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
