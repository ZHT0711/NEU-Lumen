import Observation
import SwiftUI
import UIKit

@available(iOS 26.0, *)
struct AcademicExamAlarmCoordinator: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.scenePhase) private var scenePhase

    private struct Access: Equatable {
        let phase: SessionStore.Phase
        let owner: String?
        let foreground: Bool
    }

    var body: some View {
        let access = Access(phase: environment.session.phase, owner: environment.session.examAlarmOwner,
                            foreground: scenePhase == .active)
        Color.clear
            .task(id: access) {
                if access.phase == .loggedOut || access.owner != nil {
                    AcademicExamAlarmStore.shared.activate(owner: access.owner)
                }
            }
            .task { await AcademicExamAlarmStore.shared.watchSystemState() }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

@available(iOS 26.0, *)
final class AcademicExamAlarmController: CampusListController {
    private let environment: AppEnvironment
    private let exam: AcademicExam
    private let target: AcademicExamAlarmTarget
    private let epoch: UUID
    private var selectedLead: Int?
    private var working = false
    private var errorMessage: String?
    private var store: AcademicExamAlarmStore { .shared }

    static func listRow(exam: AcademicExam, term: String, environment: AppEnvironment, presenter: UIViewController) -> CampusListRow? {
        guard let owner = environment.session.examAlarmOwner else { return nil }
        let target = AcademicExamAlarmTarget(owner: owner, term: term, examID: exam.id)
        let alarm = AcademicExamAlarmStore.shared.alarm(for: target)
        guard alarm != nil || exam.start.map({ $0 > Date() }) == true else { return nil }
        let published: String? = alarm.flatMap { $0.needsCancellation ? nil : $0.fireAt.formatted(.dateTime.month().day().hour().minute()) }
        let epoch = environment.session.requestEpoch
        return .text("考试闹钟", detail: published, icon: published == nil ? "alarm" : "alarm.fill", action: { [weak presenter] in
            guard let presenter, epoch == environment.session.requestEpoch else { return }
            let controller = AcademicExamAlarmController(environment: environment, exam: exam, target: target, epoch: epoch)
            let navigation = UINavigationController(rootViewController: controller)
            navigation.modalPresentationStyle = .pageSheet
            navigation.sheetPresentationController?.detents = [.medium(), .large()]
            presenter.present(navigation, animated: true)
        })
    }

    private init(environment: AppEnvironment, exam: AcademicExam, target: AcademicExamAlarmTarget, epoch: UUID) {
        self.environment = environment
        self.exam = exam
        self.target = target
        self.epoch = epoch
        super.init()
        usesServiceCards = true
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "考试闹钟"
        navigationItem.largeTitleDisplayMode = .never
        NotificationCenter.default.addObserver(self, selector: #selector(refreshSystemState),
            name: UIApplication.didBecomeActiveNotification, object: nil)
        observe()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshSystemState()
    }

    @objc private func refreshSystemState() { store.refreshSystemState() }

    private func observe() {
        let (currentEpoch, sections) = withObservationTracking { (environment.session.requestEpoch, makeSections()) } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        guard currentEpoch == epoch else { dismiss(animated: false); return }
        render(sections)
    }

    private func render(_ sections: [CampusListSection]) {
        let close = UIBarButtonItem(title: store.alarm(for: target) == nil ? "取消" : "关闭",
            primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        close.isEnabled = !working
        navigationItem.leftBarButtonItem = close
        navigationController?.isModalInPresentation = working
        apply(sections: sections, refresh: nil, scrollActivity: nil)
    }

    private func makeSections() -> [CampusListSection] {
        var facts: [CampusListRow] = [.text(exam.title)]
        if let start = exam.start { facts.append(.text("考试开始", detail: format(start))) }
        var sections = [CampusListSection(rows: facts), alarmSection(now: Date())]
        if let errorMessage { sections.append(CampusListSection(rows: [.text(errorMessage, icon: "exclamationmark.circle", tint: .systemOrange)])) }
        if store.permissionDenied {
            sections.append(CampusListSection(footer: "允许 NEU-Lumen 设置闹钟后，可回到这里选择响铃时间。", rows: [
                .text("打开系统设置", icon: "gear", action: {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                })
            ]))
        }
        return sections
    }

    private func alarmSection(now: Date) -> CampusListSection {
        if let alarm = store.alarm(for: target) {
            let status = alarm.needsCancellation ? CampusListRow.text("原闹钟等待取消") : .text("已设响铃时间", detail: format(alarm.fireAt))
            return CampusListSection(rows: [status, .text("取消考试闹钟", icon: "alarm", tint: .systemRed,
                                                        action: { [weak self] in self?.cancelAlarm() })])
        }
        guard let start = exam.start else { return CampusListSection(rows: [.text("此考试的响铃时间已过。")]) }
        let leads = AcademicExamAlarmPolicy.leadOptions.filter {
            AcademicExamAlarmPolicy.fireDate(examStart: start, leadMinutes: $0, now: now) != nil
        }
        guard let fallback = leads.first(where: { $0 <= 15 }) else {
            return CampusListSection(rows: [.text("此考试的响铃时间已过。")])
        }
        let lead = selectedLead.flatMap { leads.contains($0) ? $0 : nil } ?? fallback
        var rows: [CampusListRow] = []
        if store.changedExams.contains(target) { rows.append(.text("学校更新了考试安排，原闹钟已取消。")) }
        rows.append(.custom { [weak self] in self?.leadMenu(leads, selected: lead) ?? UIView() })
        if let fireAt = AcademicExamAlarmPolicy.fireDate(examStart: start, leadMinutes: lead, now: now) {
            rows.append(.text("响铃时间", detail: format(fireAt)))
        }
        let action: (() -> Void)? = working || store.permissionDenied ? nil : { [weak self] in self?.schedule(start: start, lead: lead) }
        rows.append(.text(working ? "正在设置闹钟" : "设置闹钟", icon: "alarm", action: action))
        return CampusListSection(footer: "系统闹钟可以在静音和专注模式下响铃。锁屏显示「考试闹钟」，时间按设备时区显示。", rows: rows)
    }

    private func leadMenu(_ leads: [Int], selected: Int) -> UIButton {
        var style = UIButton.Configuration.plain()
        style.title = "提前响铃 · " + leadTitle(selected)
        style.image = UIImage(systemName: "chevron.down")
        style.imagePlacement = .trailing
        style.imagePadding = 8
        let button = UIButton(configuration: style)
        button.contentHorizontalAlignment = .leading
        button.isEnabled = !working
        button.showsMenuAsPrimaryAction = true
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.menu = UIMenu(options: .singleSelection, children: leads.map { lead in
            UIAction(title: leadTitle(lead), state: selected == lead ? .on : .off) { [weak self] _ in
                guard let self else { return }
                self.selectedLead = lead
                self.render(self.makeSections())
            }
        })
        return button
    }

    private func leadTitle(_ lead: Int) -> String { lead == 0 ? "考试开始时" : "提前 \(lead) 分钟" }
    private func format(_ date: Date) -> String { date.formatted(.dateTime.month().day().hour().minute()) }

    private var isCurrent: Bool {
        environment.session.requestEpoch == epoch && environment.session.examAlarmOwner == target.owner &&
            environment.repository.hasCurrentLiveActivityAccount &&
            environment.repository.academicExams(term: target.term).contains { $0.id == exam.id && $0.start == exam.start }
    }

    private func schedule(start: Date, lead: Int) {
        guard !working, isCurrent else { return }
        errorMessage = nil
        working = true
        render(makeSections())
        Task { [self] in
            defer { working = false; if viewIfLoaded?.window != nil { render(makeSections()) } }
            do {
                try await store.schedule(target: target, examStart: start, leadMinutes: lead) { isCurrent }
            } catch let error as AcademicExamAlarmStore.AlarmIssue {
                errorMessage = error.localizedDescription
            } catch {
                errorMessage = "暂时无法设置闹钟，请稍后重试。"
            }
        }
    }

    private func cancelAlarm() {
        guard environment.session.requestEpoch == epoch else { return }
        errorMessage = nil
        do { try store.cancel(target) }
        catch { errorMessage = error.localizedDescription }
        render(makeSections())
    }
}
