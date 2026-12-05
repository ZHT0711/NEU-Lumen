import Observation
import SwiftUI
import UIKit

struct GradesView: UIViewControllerRepresentable {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.scenePhase) private var phase
    @State private var sceneState = CampusSceneState()

    func makeUIViewController(context: Context) -> UINavigationController {
        sceneState.phase = phase
        return CampusLearningController.navigation(environment: environment, sceneState: sceneState)
    }

    func updateUIViewController(_ controller: UINavigationController, context: Context) {
        let newPhase = phase
        guard sceneState.phase != newPhase else { return }
        Task { @MainActor in self.sceneState.phase = newPhase }
    }
}

final class CampusLearningController: UIViewController {
    private enum Section: Int { case assignments, grades }

    private struct LoadKey: Equatable {
        let epoch: UUID
        let platform: LearningPlatform?
    }

    private let environment: AppEnvironment
    private let sceneState: CampusSceneState
    private let scrollActivity: TabBarScrollActivity?
    private let list = CampusListController(serviceCards: true)
    private let sectionPicker = CampusSegmentedControl(titles: ["作业", "成绩"], label: "学习内容")
    private let platformBar = UIStackView()
    private let platformScroll = UIScrollView()
    private var platformButtons: [LearningPlatform: UIButton] = [:]
    private var section = Section.assignments
    private var platform = LearningPlatform.cg
    private var selectedSemesterID: String?
    private var expanded: Set<CGAssignment.ID> = []
    private var loadKey: LoadKey?
    private var loadTask: Task<Void, Never>?
    private var repo: PortalRepository { environment.repository }

    private lazy var webButton = UIBarButtonItem(image: UIImage(systemName: "globe"),
        primaryAction: UIAction { [weak self] _ in self?.openPlatform() })
    private lazy var refreshButton: UIBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "arrow.clockwise"),
        primaryAction: UIAction { [weak self] _ in
            UISelectionFeedbackGenerator().selectionChanged()
            Task { await self?.refresh() }
        })

    static func navigation(environment: AppEnvironment, sceneState: CampusSceneState,
                           scrollActivity: TabBarScrollActivity? = nil) -> UINavigationController {
        let root = CampusLearningController(environment: environment, sceneState: sceneState, scrollActivity: scrollActivity)
        let navigation = UINavigationController(rootViewController: root)
        navigation.navigationBar.prefersLargeTitles = false
        navigation.navigationBar.tintColor = AppTheme.interactiveTint
        return navigation
    }

    private init(environment: AppEnvironment, sceneState: CampusSceneState, scrollActivity: TabBarScrollActivity?) {
        self.environment = environment
        self.sceneState = sceneState
        self.scrollActivity = scrollActivity
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    deinit { loadTask?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.title = "学习"
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = .systemGroupedBackground
        view.tintColor = AppTheme.interactiveTint
        navigationItem.rightBarButtonItems = [refreshButton, webButton]
        refreshButton.accessibilityLabel = "刷新学习数据"

        sectionPicker.onSelect = { [weak self] index in
            guard let self, let section = Section(rawValue: index) else { return }
            self.select(section: section, platform: self.platform)
        }
        let pickerHeight = sectionPicker.heightAnchor.constraint(greaterThanOrEqualToConstant: 32)
        pickerHeight.priority = .defaultHigh
        pickerHeight.isActive = true

        platformBar.axis = .horizontal
        platformBar.alignment = .center
        platformBar.spacing = 8
        platformBar.translatesAutoresizingMaskIntoConstraints = false
        for item in LearningPlatform.allCases {
            let button = UIButton(type: .system)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 34).isActive = true
            button.addAction(UIAction { [weak self] _ in
                UISelectionFeedbackGenerator().selectionChanged()
                self?.select(section: .assignments, platform: item)
            }, for: .primaryActionTriggered)
            platformButtons[item] = button
            platformBar.addArrangedSubview(button)
        }
        platformScroll.showsHorizontalScrollIndicator = false
        platformScroll.alwaysBounceHorizontal = true
        platformScroll.clipsToBounds = false
        platformScroll.addSubview(platformBar)
        NSLayoutConstraint.activate([
            platformBar.topAnchor.constraint(equalTo: platformScroll.contentLayoutGuide.topAnchor, constant: 4),
            platformBar.bottomAnchor.constraint(equalTo: platformScroll.contentLayoutGuide.bottomAnchor, constant: -4),
            platformBar.leadingAnchor.constraint(equalTo: platformScroll.contentLayoutGuide.leadingAnchor),
            platformBar.trailingAnchor.constraint(equalTo: platformScroll.contentLayoutGuide.trailingAnchor),
            platformBar.heightAnchor.constraint(equalTo: platformScroll.frameLayoutGuide.heightAnchor, constant: -8),
            platformScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 42)
        ])

        let filters = UIStackView(arrangedSubviews: [sectionPicker, platformScroll])
        filters.axis = .vertical
        filters.spacing = 6
        filters.isLayoutMarginsRelativeArrangement = true
        filters.directionalLayoutMargins = .init(top: 6, leading: 0, bottom: 4, trailing: 0)

        addChild(list)
        list.tableView.contentInset.bottom = 16
        let stack = UIStackView(arrangedSubviews: [filters, list.view])
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: AppTheme.sectionCardInset),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -AppTheme.sectionCardInset),
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        list.didMove(toParent: self)
        observe()
    }

    private func observe() {
        let (epoch, target, targetPlatform) = withObservationTracking {
            // Observe both sections so switching the selection never leaves an obsolete observation.
            _ = repo.grades
            _ = repo.gradesState
            _ = repo.gradesWarning
            _ = repo.cgState
            _ = repo.cgReport
            _ = repo.cgUpdatedAt
            _ = repo.assignmentCacheWarning
            _ = repo.assignmentStates
            _ = repo.assignmentSections
            _ = repo.assignmentReports
            _ = repo.assignmentUpdatedAt
            _ = repo.intelligenceDigest(for: .assignments)
            _ = repo.intelligenceAssignments
            return (environment.session.requestEpoch, environment.pendingLearningSection, environment.pendingLearningPlatform)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        if loadKey?.epoch != epoch {
            selectedSemesterID = nil
            expanded = []
            if loadKey != nil {
                presentedViewController?.dismiss(animated: false)
                navigationController?.popToRootViewController(animated: false)
            }
        }
        let previousSection = section, previousPlatform = platform
        if let targetPlatform {
            section = .assignments
            platform = targetPlatform
            expanded = []
            environment.pendingLearningPlatform = nil
        } else if let target {
            section = target == "成绩" ? .grades : .assignments
            expanded = []
        }
        if target != nil { environment.pendingLearningSection = nil }
        loadIfNeeded(epoch: epoch)
        render()
        if section != previousSection || platform != previousPlatform { scrollToTop() }
    }

    private func select(section: Section, platform: LearningPlatform) {
        guard self.section != section || self.platform != platform else { return }
        self.section = section
        self.platform = platform
        expanded = []
        loadIfNeeded(epoch: environment.session.requestEpoch)
        render()
        scrollToTop()
    }

    private func scrollToTop() {
        let table = list.tableView!
        table.setContentOffset(CGPoint(x: 0, y: -table.adjustedContentInset.top), animated: false)
    }

    private func loadIfNeeded(epoch: UUID) {
        let key = LoadKey(epoch: epoch, platform: section == .assignments ? platform : nil)
        guard loadKey != key else { return }
        loadKey = key
        loadTask?.cancel()
        loadTask = Task { [repo] in
            await repo.ensureLoadedForCurrentUser()
            guard !Task.isCancelled else { return }
            if let platform = key.platform { await repo.loadAssignments(platform) }
            else { await repo.loadGrades() }
        }
    }

    private func refresh() async {
        if section == .assignments { await repo.loadAssignments(platform, force: true) }
        else { await repo.loadGrades(force: true) }
    }

    private func pendingCount(for item: LearningPlatform) -> Int? {
        if item == .cg {
            guard let report = repo.cgReport else { return nil }
            let pending = report.assignments.reduce(0) { $0 + max(0, $1.problemCount - $1.completedCount) }
            return pending > 0 ? pending : nil
        }
        guard repo.assignmentReports[item] != nil, let courses = repo.assignmentSections[item] else { return nil }
        let pending = courses.reduce(0) { $0 + max(0, $1.items.count - $1.completedCount) }
        return pending > 0 ? pending : nil
    }

    private func updatePlatformChips() {
        for item in LearningPlatform.allCases {
            guard let button = platformButtons[item] else { continue }
            let selected = item == platform
            var style = selected ? UIButton.Configuration.filled() : UIButton.Configuration.tinted()
            if let pending = pendingCount(for: item) {
                style.title = "\(item.title) · \(pending)"
            } else {
                style.title = item.title
            }
            style.cornerStyle = .capsule
            style.buttonSize = .small
            style.contentInsets = .init(top: 7, leading: 13, bottom: 7, trailing: 13)
            style.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = AppTheme.font(.subheadline, weight: selected ? .semibold : .medium, monospacedDigits: true)
                return out
            }
            button.configuration = style
            button.accessibilityLabel = item.title
            button.accessibilityTraits = selected ? [.button, .selected] : .button
        }
    }

    private func render() {
        sectionPicker.selectedSegmentIndex = section.rawValue
        platformScroll.isHidden = section == .grades
        updatePlatformChips()
        let sections: [CampusListSection]
        if section == .grades {
            sections = gradeSections
            refreshButton.isEnabled = repo.gradesState != .loading
            webButton.accessibilityLabel = "教务网页"
        } else {
            refreshButton.isEnabled = (platform == .cg ? repo.cgState : repo.assignmentStates[platform]) != .loading
            webButton.accessibilityLabel = platform.title
            let openPlatform: () -> Void = { [weak self] in self?.openPlatform() }
            let openItem: (URL) -> Void = { [weak self] url in self?.openAssignment(url, fullScreen: true) }
            if platform == .cg {
                sections = CGAssignmentRows(repo: repo, expanded: expanded, openPlatform: openPlatform,
                    toggleAssignment: { [weak self] id in
                        guard let self else { return }
                        if !self.expanded.insert(id).inserted { self.expanded.remove(id) }
                        self.render()
                    }, openProblem: openItem).sections
            } else {
                sections = PlatformAssignmentRows(repo: repo, platform: platform,
                    openPlatform: openPlatform, openItem: openItem).sections
            }
        }
        list.apply(sections: sections, refresh: { [weak self] in await self?.refresh() }, scrollActivity: scrollActivity)
    }

    private func openPlatform() {
        if section == .grades {
            presentBrowser(.init(url: URL(string: PortalClient.jwxtBase + "/jwapp/sys/homeapp/index.do")!,
                                              academicMode: true))
        } else {
            openAssignment(platform == .cg ? repo.cgEntryURL : platform.entryURL)
        }
    }

    private func openAssignment(_ url: URL, fullScreen: Bool = false) {
        presentBrowser(.init(url: url, cgMode: platform == .cg,
                       learningPlatform: platform == .cg ? nil : platform), fullScreen: fullScreen)
    }

    private func presentBrowser(_ request: PortalBrowserRequest, fullScreen: Bool = false) {
        let controller = PortalBrowserController.navigation(request: request, environment: environment, sceneState: sceneState)
        if fullScreen { controller.modalPresentationStyle = .fullScreen }
        present(controller, animated: true)
    }

    private func openAnalysis() {
        let controller = GradeAnalysisController(environment: environment) { [weak self] in self?.openAcademicPlan() }
        controller.title = "成绩分析"
        controller.navigationItem.largeTitleDisplayMode = .never
        navigationController?.pushViewController(controller, animated: true)
    }

    private func openAcademicPlan() {
        let controller = UIHostingController(rootView: CampusHostedContent(
            environment: environment, sceneState: sceneState, content: CampusLearningPlanSheet()))
        present(controller, animated: true)
    }

    private var currentSemester: GradeSemester? {
        repo.grades.first { $0.id == selectedSemesterID }
            ?? repo.grades.first { $0.current && !$0.courses.isEmpty }
            ?? repo.grades.first { !$0.courses.isEmpty }
            ?? repo.grades.first { $0.current }
            ?? repo.grades.first
    }

    private var gradeSections: [CampusListSection] {
        switch repo.gradesState {
        case .idle, .loading:
            return [CampusListSection(rows: [.unavailable("正在从教务系统同步成绩…", symbol: "arrow.clockwise", spinning: true)])]
        case .failed(let message):
            return [CampusListSection(footer: "网页内完成认证后，点击“同步成绩到应用”。", rows: [
                .text("重试同步成绩", detail: message, icon: "arrow.clockwise", action: { [repo] in
                    Task { await repo.loadGrades(force: true) }
                }),
                .text("打开教务网页并同步成绩", icon: "globe", action: { [weak self] in self?.openPlatform() })
            ])]
        case .loaded:
            guard let semester = currentSemester else {
                return [CampusListSection(rows: [.text("暂无成绩数据", icon: "doc.text", action: { [repo] in
                    Task { await repo.loadGrades(force: true) }
                })])]
            }
            return gradeSections(for: semester)
        }
    }

    private func gradeSections(for semester: GradeSemester) -> [CampusListSection] {
        let semesters = repo.grades
        let metrics = LiveActivityAcademic(semesters: [semester])
        var overview: [CampusListRow] = [
            .menu("选择学期", icon: "calendar", value: semester.name,
                  options: semesters.map { ($0.id, $0.name) }, selectedID: semester.id) { [weak self] id in
                self?.selectedSemesterID = id
                self?.render()
            },
            .custom {
                GradeStatStripView(items: [
                    ("GPA", metrics.gpa.map { String(format: "%.2f", $0) } ?? "—"),
                    ("加权平均分", metrics.weightedAverage.map { String(format: "%.1f", $0) } ?? "—"),
                    ("成绩学分", metrics.credits.map { String(format: "%.1f", $0) } ?? "—")
                ])
            },
            .text("成绩分析与学期统计", icon: "chart.bar.xaxis", action: { [weak self] in self?.openAnalysis() })
        ]
        if let warning = repo.gradesWarning {
            overview.insert(.text(warning, icon: "exclamationmark.circle", tint: .systemOrange), at: 1)
        }
        var courses: [CampusListRow] = semester.courses.map { course in
            let details = [course.category, String(format: "%.1f 学分", course.credit)]
                .filter { !$0.isEmpty }.joined(separator: " · ")
            let scoreColor: UIColor?
            let badgeIcon: String?
            let badgeTint: UIColor?
            if let score = course.normalizedScore {
                if score >= 90 {
                    scoreColor = AppTheme.interactiveTint
                    badgeIcon = "star.fill"
                    badgeTint = AppTheme.interactiveTint
                } else if score >= 80 {
                    scoreColor = .systemTeal
                    badgeIcon = "checkmark.circle.fill"
                    badgeTint = .systemTeal
                } else if score < 60 {
                    scoreColor = .systemRed
                    badgeIcon = "exclamationmark.circle.fill"
                    badgeTint = .systemRed
                } else {
                    scoreColor = .label
                    badgeIcon = "book.closed"
                    badgeTint = .secondaryLabel
                }
            } else {
                scoreColor = .secondaryLabel
                badgeIcon = "doc.text"
                badgeTint = .secondaryLabel
            }
            return .value(course.name, value: course.scoreText, detail: details, icon: badgeIcon, monospaced: true, iconTint: badgeTint, valueColor: scoreColor)
        }
        if courses.isEmpty {
            courses.append(.unavailable("本学期暂无成绩", detail: "可以切换到其他学期查看已公布的成绩。", symbol: "doc.text"))
        }
        return [
            CampusListSection(title: "学期统计", icon: "graduationcap", rows: overview),
            CampusListSection(title: "课程成绩", icon: "list.bullet.clipboard", rows: courses)
        ]
    }
}

private final class GradeStatStripView: UIView {
    init(items: [(String, String)]) {
        super.init(frame: .zero)
        var arranged: [UIView] = []
        for (index, item) in items.enumerated() {
            if index > 0 {
                let sep = UIView()
                sep.backgroundColor = .separator.withAlphaComponent(0.35)
                sep.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    sep.widthAnchor.constraint(equalToConstant: 0.5),
                    sep.heightAnchor.constraint(equalToConstant: 28)
                ])
                arranged.append(sep)
            }
            let (labelText, valueText) = item
            let number = UILabel()
            number.text = valueText
            number.font = AppTheme.font(.title2, weight: .bold, design: .rounded, monospacedDigits: true)
            number.adjustsFontForContentSizeCategory = true
            number.textColor = index == 0 ? AppTheme.interactiveTint : .label
            number.textAlignment = .center

            let caption = UILabel()
            caption.text = labelText
            caption.font = AppTheme.font(.caption1, weight: .regular)
            caption.adjustsFontForContentSizeCategory = true
            caption.textColor = .secondaryLabel
            caption.textAlignment = .center

            let box = UIStackView(arrangedSubviews: [number, caption])
            box.axis = .vertical
            box.alignment = .center
            box.spacing = 4
            box.isAccessibilityElement = true
            box.accessibilityLabel = labelText
            box.accessibilityValue = valueText
            arranged.append(box)
        }
        let row = UIStackView(arrangedSubviews: arranged)
        row.distribution = .fill
        row.alignment = .center
        row.spacing = 4
        let boxes = arranged.filter { $0 is UIStackView }
        for box in boxes.dropFirst() {
            box.widthAnchor.constraint(equalTo: boxes[0].widthAnchor).isActive = true
        }
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12)
        ])
    }

    required init?(coder: NSCoder) { nil }
}

private struct CampusLearningPlanSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            AcademicPlanView()
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                    }
                }
        }
    }
}
