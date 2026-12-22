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
        let account: String?
        let section: Section
        let platform: LearningPlatform?
    }

    private let environment: AppEnvironment
    private let sceneState: CampusSceneState
    private let scrollActivity: TabBarScrollActivity?
    private let list = CampusListController(serviceCards: true)
    private let sectionPicker = CampusSegmentedControl(titles: ["作业", "成绩"], label: "学习内容")
    private let platformBar = UIStackView()
    private let platformScroll = UIScrollView()
    private var platformButtons: [(LearningPlatform?, UIButton)] = []
    private var section = Section.assignments
    private var platform: LearningPlatform? // nil shows tasks across all synced platforms
    private var focus: String?
    private var needsFocusScroll = false
    private var clockTask: Task<Void, Never>?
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

    deinit {
        loadTask?.cancel()
        clockTask?.cancel()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        render(revealPlatform: true)
        clockTask?.cancel()
        clockTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                guard let self, self.section == .assignments, self.platform == nil,
                      self.sceneState.phase == .active else { continue }
                self.render()
            }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        clockTask?.cancel()
    }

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
        let choices: [LearningPlatform?] = [nil] + LearningPlatform.allCases.map { $0 }
        for item in choices {
            let button = UIButton(type: .system)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 34).isActive = true
            button.addAction(UIAction { [weak self] _ in
                UISelectionFeedbackGenerator().selectionChanged()
                self?.select(section: .assignments, platform: item)
            }, for: .primaryActionTriggered)
            platformButtons.append((item, button))
            platformBar.addArrangedSubview(button)
        }
        platformScroll.showsHorizontalScrollIndicator = false
        platformScroll.alwaysBounceHorizontal = true
        platformScroll.clipsToBounds = true
        platformScroll.addSubview(platformBar)
        // The chips supply the minimum height. Hiding the arranged scroll view
        // on Grades must be able to collapse its frame without shrinking them.
        let platformHeight = platformScroll.frameLayoutGuide.heightAnchor.constraint(equalTo: platformBar.heightAnchor, constant: 8)
        platformHeight.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            platformBar.topAnchor.constraint(equalTo: platformScroll.contentLayoutGuide.topAnchor, constant: 4),
            platformBar.bottomAnchor.constraint(equalTo: platformScroll.contentLayoutGuide.bottomAnchor, constant: -4),
            platformBar.leadingAnchor.constraint(equalTo: platformScroll.contentLayoutGuide.leadingAnchor),
            platformBar.trailingAnchor.constraint(equalTo: platformScroll.contentLayoutGuide.trailingAnchor),
            platformHeight
        ])

        let filters = UIStackView(arrangedSubviews: [sectionPicker, platformScroll])
        filters.axis = .vertical
        filters.spacing = 6
        filters.isLayoutMarginsRelativeArrangement = true
        filters.directionalLayoutMargins = .init(top: 6, leading: AppTheme.sectionCardInset,
                                                  bottom: 4, trailing: AppTheme.sectionCardInset)

        addChild(list)
        list.tableView.contentInset.bottom = 16
        let stack = UIStackView(arrangedSubviews: [filters, list.view])
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        list.didMove(toParent: self)
        observe()
    }

    private func observe() {
        let (epoch, account, target, targetPlatform, request) = withObservationTracking {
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
            _ = repo.hasCurrentLiveActivityAccount
            _ = sceneState.phase
            // Web login advances the epoch before the new profile is known.
            return (environment.session.requestEpoch, environment.liveActivityAccount,
                    environment.pendingLearningSection, environment.pendingLearningPlatform, environment.pendingAssignment)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        if loadKey?.epoch != epoch || (loadKey?.account != nil && loadKey?.account != account) {
            selectedSemesterID = nil
            expanded = []
            platform = nil
            focus = nil
            needsFocusScroll = false
            if loadKey != nil {
                presentedViewController?.dismiss(animated: false)
                navigationController?.popToRootViewController(animated: false)
            }
        }
        if target != nil || targetPlatform != nil || request != nil {
            let task = request?.epoch == epoch ? request?.target : nil
            environment.pendingAssignment = nil
            environment.pendingLearningPlatform = nil
            environment.pendingLearningSection = nil
            navigationController?.popToRootViewController(animated: false)
            select(section: target == "成绩" ? .grades : .assignments,
                   platform: task?.platform ?? targetPlatform, itemID: task?.itemID, repeatSelection: true)
            return
        }
        loadIfNeeded(epoch: epoch)
        render()
    }

    private func select(section: Section, platform: LearningPlatform?, itemID: String? = nil, repeatSelection: Bool = false) {
        guard repeatSelection || self.section != section || self.platform != platform || focus != itemID else { return }
        self.section = section
        self.platform = platform
        focus = itemID
        needsFocusScroll = itemID != nil
        expanded = []
        if platform == .cg, let itemID { expanded.insert(itemID) }
        loadIfNeeded(epoch: environment.session.requestEpoch)
        scrollToTop()
        render(revealPlatform: true)
    }

    private func revealSelectedPlatform() {
        guard section == .assignments, let button = platformButtons.first(where: { $0.0 == platform })?.1 else { return }
        view.layoutIfNeeded()
        platformScroll.scrollRectToVisible(button.convert(button.bounds, to: platformScroll).insetBy(dx: -4, dy: 0),
                                           animated: false)
    }

    private func scrollToTop() {
        let table = list.tableView!
        table.setContentOffset(CGPoint(x: 0, y: -table.adjustedContentInset.top), animated: false)
    }

    private func loadIfNeeded(epoch: UUID) {
        let key = LoadKey(epoch: epoch, account: environment.liveActivityAccount,
                          section: section, platform: section == .assignments ? platform : nil)
        guard loadKey != key else { return }
        loadKey = key
        loadTask?.cancel()
        loadTask = Task { [repo, environment] in
            await repo.ensureLoadedForCurrentUser()
            guard !Task.isCancelled, environment.session.requestEpoch == epoch,
                  let account = key.account, environment.liveActivityAccount == account else { return }
            if key.section == .grades { await repo.loadGrades() }
            else if let platform = key.platform { await repo.loadAssignments(platform) }
        }
    }

    private func refresh() async {
        if section == .grades { await repo.loadGrades(force: true); return }
        if let platform { await repo.loadAssignments(platform, force: true); return }
        let epoch = environment.session.requestEpoch
        let sources = LiveActivityAssignments(cg: repo.cgReport, reports: repo.assignmentReports).loadedPlatforms
        for source in LearningPlatform.allCases where sources.contains(source) {
            guard !Task.isCancelled, environment.session.requestEpoch == epoch, repo.hasCurrentLiveActivityAccount else { return }
            await repo.loadAssignments(source, force: true)
        }
    }

    private func updatePlatformChips(_ source: LiveActivityAssignments) {
        let pendingCounts = source.pendingCounts
        let total = pendingCounts.values.reduce(0, +)
        for (item, button) in platformButtons {
            let selected = item == platform
            var style = selected ? UIButton.Configuration.filled() : UIButton.Configuration.tinted()
            let title = item?.title ?? "待办"
            let pending = item == nil ? (total > 0 ? total : nil) : item.flatMap { pendingCounts[$0] }
            style.title = pending.map { "\(title) · \($0) 项" } ?? title
            style.cornerStyle = .capsule
            style.buttonSize = .small
            style.contentInsets = .init(top: 7, leading: 13, bottom: 7, trailing: 13)
            style.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = AppTheme.font(.subheadline, weight: selected ? .semibold : .medium, monospacedDigits: true)
                return out
            }
            button.configuration = style
            button.accessibilityLabel = title
            button.accessibilityValue = pending.map { "待完成 \($0) 项" }
            button.accessibilityTraits = selected ? [.button, .selected] : .button
        }
    }

    private func render(revealPlatform: Bool = false) {
        let ready = repo.hasCurrentLiveActivityAccount
        let wasHidden = platformScroll.isHidden
        sectionPicker.selectedSegmentIndex = section.rawValue
        platformScroll.isHidden = section == .grades || !ready
        webButton.isHidden = section == .assignments && (!ready || platform == nil)
        var sections: [CampusListSection]
        var targetRow: IndexPath?
        if section == .grades {
            // The previous account's grades may still be cached while identity is loading.
            sections = ready ? gradeSections : [.init(rows: [.unavailable("正在读取成绩…", symbol: "arrow.clockwise", spinning: true)])]
            refreshButton.isEnabled = repo.gradesState != .loading
            refreshButton.accessibilityLabel = "刷新成绩"
            webButton.accessibilityLabel = "教务网页"
        } else if !ready {
            sections = [.init(rows: [.unavailable("正在读取作业…", symbol: "arrow.clockwise", spinning: true)])]
            refreshButton.isEnabled = false
            refreshButton.accessibilityLabel = "刷新作业"
        } else {
            let epoch = environment.session.requestEpoch
            let openTask: (AssignmentTarget) -> Void = { [weak self] target in
                guard let self, self.environment.session.requestEpoch == epoch else { return }
                self.select(section: .assignments, platform: target.platform, itemID: target.itemID, repeatSelection: true)
            }
            let rows = repo.assignmentOverview(at: Date())
            updatePlatformChips(rows.source)
            if let platform {
                let state = platform == .cg ? repo.cgState : (repo.assignmentStates[platform] ?? .idle)
                refreshButton.isEnabled = state != .loading
                refreshButton.accessibilityLabel = "刷新\(platform.title)作业"
                webButton.accessibilityLabel = platform.title
                sections = assignmentIntelligenceSections(repo, select: openTask) + platformSections(platform)
                if focus != nil {
                    targetRow = focusedRow(in: sections)
                    if targetRow == nil && state != .loading && state != .idle {
                        sections.insert(.init(rows: [.text("这份作业未在当前列表中找到",
                            detail: "请刷新\(platform.title)或到平台核对。", icon: "questionmark.circle")]), at: 0)
                    }
                }
            } else {
                refreshButton.isEnabled = rows.source.hasLoadedData && repo.cgState != .loading &&
                    !repo.assignmentStates.values.contains(.loading)
                refreshButton.accessibilityLabel = "刷新已有数据的作业平台"
                sections = overviewSections(rows, openTask: openTask)
            }
        }
        list.apply(sections: sections, refresh: { [weak self] in await self?.refresh() }, scrollActivity: scrollActivity)
        if !platformScroll.isHidden && (wasHidden || revealPlatform) { revealSelectedPlatform() }
        if needsFocusScroll, let targetRow, viewIfLoaded?.window != nil {
            list.tableView.layoutIfNeeded()
            list.tableView.scrollToRow(at: targetRow, at: .middle, animated: false)
            needsFocusScroll = false
        }
    }

    private func focusedRow(in sections: [CampusListSection]) -> IndexPath? {
        for (index, section) in sections.enumerated() {
            for (row, model) in section.rows.enumerated() {
                if case .text(_, _, _, "learning.focusedAssignment", _, _, _, _) = model {
                    return IndexPath(row: row, section: index)
                }
            }
        }
        return nil
    }

    private func overviewSections(_ rows: AssignmentOverview,
                                  openTask: @escaping (AssignmentTarget) -> Void) -> [CampusListSection] {
        let grouped = rows.source.groups(at: rows.now)
        var result: [CampusListSection] = []
        func add(_ title: String, _ items: [LiveActivityAssignments.Item]) {
            guard !items.isEmpty else { return }
            let tasks: [CampusListRow] = items.map { item in
                let overdue = item.deadline.map { $0 <= rows.now } ?? false
                return .text(item.title, detail: rows.detail(item), icon: overdue ? "clock.badge.exclamationmark" : "checklist",
                             hint: "定位到\(item.platform)作业", iconTint: overdue ? .systemOrange : nil,
                             action: { openTask(item.target) })
            }
            result.append(.init(title: "\(title) · \(items.count) 项", rows: tasks))
        }
        add("72 小时内截止", grouped.soon)
        add("稍后截止", grouped.later)
        add("截止时间未知", grouped.undated)
        add("已截止未完成", grouped.overdue)
        let epoch = environment.session.requestEpoch
        var platforms: [CampusListRow] = LearningPlatform.allCases.map { platform in
            let icon: String
            switch rows.coverage(platform) {
            case .synced: icon = "checkmark.circle"
            case .syncing: icon = "arrow.triangle.2.circlepath"
            case .missing: icon = "plus.circle"
            case .failed, .partial, .cached: icon = "exclamationmark.circle"
            }
            return .text(platform.title, detail: rows.platformDetail(platform), icon: icon,
                         iconTint: icon == "exclamationmark.circle" ? .systemOrange : nil, action: { [weak self] in
                guard let self, self.environment.session.requestEpoch == epoch else { return }
                self.select(section: .assignments, platform: platform)
            })
        }
        if let warning = repo.assignmentCacheWarning {
            platforms.append(.text(warning, icon: "exclamationmark.triangle", tint: .systemOrange))
        }
        let caption: String
        if !rows.source.hasLoadedData { caption = "选择平台登录并同步作业" }
        else if result.isEmpty { caption = "已读取的作业中暂无待办" }
        else { caption = rows.caption }
        let sync = CampusListSection(title: caption, footer: "下拉刷新已有数据的平台。点选平台可登录或单独同步。", rows: platforms)
        result.insert(sync, at: grouped.soon.isEmpty ? 0 : 1)
        return result
    }

    private func platformSections(_ platform: LearningPlatform) -> [CampusListSection] {
        let openPlatform: () -> Void = { [weak self] in self?.openPlatform() }
        let openItem: (URL) -> Void = { [weak self] url in self?.openAssignment(url, fullScreen: true) }
        if platform == .cg {
            return CGAssignmentRows(repo: repo, expanded: expanded, focus: focus, openPlatform: openPlatform,
                toggleAssignment: { [weak self] id in
                    guard let self else { return }
                    if !self.expanded.insert(id).inserted { self.expanded.remove(id) }
                    self.render()
                }, openProblem: openItem).sections
        }
        return PlatformAssignmentRows(repo: repo, platform: platform, focus: focus,
            openPlatform: openPlatform, openItem: openItem).sections
    }

    private func openPlatform() {
        if section == .grades {
            presentBrowser(.init(url: URL(string: PortalClient.jwxtBase + "/jwapp/sys/homeapp/index.do")!,
                                              academicMode: true))
        } else if let platform {
            openAssignment(platform == .cg ? repo.cgEntryURL : platform.entryURL)
        }
    }

    private func openAssignment(_ url: URL, fullScreen: Bool = false) {
        guard let platform else { return }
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
            number.adjustsFontSizeToFitWidth = true
            number.minimumScaleFactor = 0.7

            let caption = UILabel()
            caption.text = labelText
            caption.font = AppTheme.font(.caption1, weight: .regular)
            caption.adjustsFontForContentSizeCategory = true
            caption.textColor = .secondaryLabel
            caption.textAlignment = .center
            caption.numberOfLines = 0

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
