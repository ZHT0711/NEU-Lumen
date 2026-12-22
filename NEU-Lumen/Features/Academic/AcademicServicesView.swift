import Observation
import SwiftUI
import UIKit

struct AcademicServicesView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var page: NativeServiceWebLink?

    var body: some View {
        AcademicDirectoryPage(environment: environment) { page = NativeServiceWebLink(url: $0) }
            .navigationTitle("全部教务功能")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: environment.session.requestEpoch) { _, _ in page = nil }
            .sheet(item: $page) { link in
                NavigationStack { PortalWebViewScreen(url: link.url, nativeService: .academic) }
            }
    }
}

private struct AcademicDirectoryPage: UIViewControllerRepresentable {
    let environment: AppEnvironment
    let open: (URL) -> Void

    func makeUIViewController(context: Context) -> AcademicDirectoryController {
        AcademicDirectoryController(environment: environment, open: open)
    }

    func updateUIViewController(_ controller: AcademicDirectoryController, context: Context) {
        controller.open = open
    }
}

final class AcademicDirectoryController: UIViewController, UISearchBarDelegate {
    private let environment: AppEnvironment
    private let list = CampusListController(serviceCards: true)
    private let search = UISearchBar()
    private let filter = UIButton(type: .system)
    private var category: String?
    private var epoch: UUID?
    private var networkRevision: Int?
    private var loadTask: Task<Void, Never>?
    private var repository: PortalRepository { environment.repository }
    var open: (URL) -> Void

    init(environment: AppEnvironment, open: @escaping (URL) -> Void) {
        self.environment = environment
        self.open = open
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    deinit { loadTask?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        search.placeholder = "搜索学校功能、栏目或办理事项"
        search.autocorrectionType = .no
        search.searchBarStyle = .minimal
        search.delegate = self
        filter.showsMenuAsPrimaryAction = true
        filter.accessibilityLabel = "功能分类"
        filter.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        filter.contentHorizontalAlignment = .leading

        addChild(list)
        let stack = UIStackView(arrangedSubviews: [search, filter, list.view])
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: AppTheme.sectionCardInset),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -AppTheme.sectionCardInset),
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
        ])
        list.didMove(toParent: self)
        observe()
    }

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) { render() }
    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) { searchBar.resignFirstResponder() }

    private func observe() {
        let (account, network, services, state, error) = withObservationTracking {
            (environment.session.requestEpoch, environment.session.networkRevision, repository.academicServices,
             repository.academicServicesState, repository.academicServicesError)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        let previousNetwork = networkRevision
        networkRevision = network
        if epoch != account {
            epoch = account
            search.text = nil
            category = nil
            load(force: false)
        } else if previousNetwork != network, error != nil || state == .loading {
            load(force: true)
        }
        render(services: services, state: state, error: error)
    }

    private func load(force: Bool) {
        loadTask?.cancel()
        loadTask = Task { [repository] in await repository.loadAcademicServices(force: force) }
    }

    private func render() {
        render(services: repository.academicServices, state: repository.academicServicesState,
               error: repository.academicServicesError)
    }

    private func render(services: [AcademicServiceItem], state: LoadState, error: String?) {
        let categories = Set(services.map(\.category)).sorted()
        if let category, !categories.contains(category) { self.category = nil }
        updateFilter(categories)
        let query = (search.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = services.filter { item in
            (category == nil || category == item.category) &&
                (query.isEmpty || item.path.localizedCaseInsensitiveContains(query))
        }

        var rows: [CampusListRow] = [
            .text("当前账号可见的 \(services.count) 项功能，来自学校实时授权目录。")
        ]
        if state == .loading { rows.append(.text("读取学校全部功能…", icon: "arrow.clockwise")) }
        if let error {
            rows += [
                .text("重新读取目录", detail: error, icon: "exclamationmark.triangle", tint: .systemOrange,
                      action: { [weak self] in self?.load(force: true) }),
                .text("打开教务原站", icon: "globe", action: { [weak self] in self?.open(NativeCampusService.academic.fallbackURL) })
            ]
        }
        if filtered.isEmpty, state == .loaded {
            rows.append(.text(query.isEmpty ? "暂无可用功能" : "没有匹配「\(query)」的教务功能", icon: "magnifyingglass"))
        }
        let grouped = Dictionary(grouping: filtered, by: \.category)
        let sections = [CampusListSection(
            footer: "查询、选课、考试、学籍、培养、评教及其他功能按学校当前权限显示。进入后原生呈现可识别的查询条件、表格和表单；操作先核对再交由学校处理，复杂控件可切回原页面。",
            rows: rows)] + grouped.keys.sorted().map { name in
                CampusListSection(title: name, rows: (grouped[name] ?? []).map(serviceRow))
            }
        list.apply(sections: sections, refresh: { [weak self] in
            guard let self else { return }
            self.load(force: true)
            await self.loadTask?.value
        }, scrollActivity: nil)
    }

    private func serviceRow(_ item: AcademicServiceItem) -> CampusListRow {
        guard let url = item.url else {
            return .text(item.title, detail: item.path + "\n学校暂未提供可解析入口，请在原站查看",
                         icon: "exclamationmark.circle", tint: .systemOrange)
        }
        let account = epoch
        return .text(item.title, detail: item.path,
                     icon: item.isSchoolAcademicPage ? "rectangle.grid.1x2" : "arrow.up.right.square", action: { [weak self] in
            guard let self, self.environment.session.requestEpoch == account else { return }
            self.search.resignFirstResponder()
            self.open(url)
        })
    }

    private func updateFilter(_ categories: [String]) {
        var style = UIButton.Configuration.plain()
        style.title = "功能分类 · " + (category ?? "全部")
        style.image = UIImage(systemName: "line.3.horizontal.decrease.circle")
        style.imagePadding = 8
        filter.configuration = style
        filter.accessibilityValue = category ?? "全部"
        filter.menu = UIMenu(options: .singleSelection, children: ([nil] + categories.map(Optional.some)).map { name in
            UIAction(title: name ?? "全部", state: name == category ? .on : .off) { [weak self] _ in
                self?.category = name
                self?.render()
            }
        })
    }
}

struct AcademicExamsView: UIViewControllerRepresentable {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.scenePhase) private var phase
    @State private var sceneState = CampusSceneState()

    func makeUIViewController(context: Context) -> AcademicExamsController {
        sceneState.phase = phase
        return AcademicExamsController(environment: environment, sceneState: sceneState)
    }

    func updateUIViewController(_ controller: AcademicExamsController, context: Context) {
        let next = phase
        guard sceneState.phase != next else { return }
        Task { @MainActor in sceneState.phase = next }
    }
}

final class AcademicExamsController: UIViewController, UISearchBarDelegate {
    private let environment: AppEnvironment
    private let sceneState: CampusSceneState
    private let list = CampusListController(serviceCards: true)
    private let termMenu = UIButton(type: .system)
    private let search = UISearchBar()
    private var selectedTerm: String?
    private var requestedTerm: String?
    private var accountEpoch: UUID?
    private var networkRevision: Int?
    private var termsTask: Task<Void, Never>?
    private var examTask: Task<Void, Never>?
    private var repo: PortalRepository { environment.repository }
    private var term: AcademicTerm? {
        repo.academicTerms.first { $0.code == selectedTerm } ??
            repo.academicTerms.first { $0.current } ?? repo.academicTerms.first
    }
    var onClose: (() -> Void)?

    init(environment: AppEnvironment, sceneState: CampusSceneState) {
        self.environment = environment
        self.sceneState = sceneState
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        termsTask?.cancel()
        examTask?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "考试安排"
        view.backgroundColor = .systemGroupedBackground
        navigationItem.largeTitleDisplayMode = .never
        if onClose != nil {
            navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done,
                primaryAction: UIAction { [weak self] _ in self?.onClose?() })
        }
        search.placeholder = "搜索课程、地点或考试类型"
        search.autocorrectionType = .no
        search.searchBarStyle = .minimal
        search.delegate = self
        termMenu.contentHorizontalAlignment = .leading
        termMenu.showsMenuAsPrimaryAction = true
        termMenu.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true

        addChild(list)
        let filters = UIStackView(arrangedSubviews: [search, termMenu])
        filters.axis = .vertical
        filters.isLayoutMarginsRelativeArrangement = true
        filters.directionalLayoutMargins = .init(top: 8, leading: 12, bottom: 8, trailing: 12)
        let elements = UIStackView(arrangedSubviews: [AppTheme.serviceHeader(filters, horizontalInset: 0), list.view])
        elements.axis = .vertical
        elements.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(elements)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            elements.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: AppTheme.sectionCardInset),
            elements.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -AppTheme.sectionCardInset),
            elements.topAnchor.constraint(equalTo: safe.topAnchor),
            elements.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
        ])
        list.didMove(toParent: self)
        observe()
    }

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) { render() }
    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) { searchBar.resignFirstResponder() }

    private func observe() {
        let (epoch, network, code, state, error, sections) = withObservationTracking {
            let code = term?.code ?? ""
            return (environment.session.requestEpoch, environment.session.networkRevision, code,
                    repo.academicExamsState(term: code), repo.academicExamsError(term: code), makeSections())
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        let previousNetwork = networkRevision
        networkRevision = network
        if accountEpoch != epoch {
            if accountEpoch != nil { presentedViewController?.dismiss(animated: false) }
            accountEpoch = epoch
            selectedTerm = nil
            requestedTerm = nil
            search.text = nil
            loadTerms(force: false)
            loadExams(term?.code ?? "")
            render()
        } else {
            if previousNetwork != network, error != nil || state == .loading { loadExams(code, force: true) }
            else { loadExams(code) }
            apply(sections)
        }
    }

    private func loadTerms(force: Bool) {
        termsTask?.cancel()
        termsTask = Task { [weak self, repo] in
            await repo.loadAcademicQuery(.terms, force: force)
            guard let self, !Task.isCancelled else { return }
            if force { self.selectedTerm = nil }
            self.loadExams(self.term?.code ?? "")
            self.render()
        }
    }

    private func loadExams(_ code: String, force: Bool = false) {
        guard requestedTerm != code || force else { return }
        requestedTerm = code
        examTask?.cancel()
        guard !code.isEmpty else { return }
        examTask = Task { [repo] in await repo.loadAcademicExams(term: code, force: force) }
    }

    private func render() { apply(makeSections()) }

    private func apply(_ sections: [CampusListSection]) {
        updateTermMenu()
        list.apply(sections: sections, refresh: { [weak self] in
            guard let self else { return }
            if let code = self.term?.code { await self.repo.loadAcademicExams(term: code, force: true) }
            else { await self.repo.loadAcademicQuery(.terms, force: true) }
        }, scrollActivity: nil)
    }

    private func makeSections() -> [CampusListSection] {
        let code = term?.code ?? ""
        let query = (search.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let allExams = repo.academicExams(term: code)
        let conflicts = AcademicExamAlarmPolicy.conflictingIDs(allExams.map { ($0.id, $0.start) })
        let exams = allExams.filter {
            query.isEmpty || [$0.title, $0.place, $0.type].contains { $0.localizedCaseInsensitiveContains(query) }
        }.sorted { ($0.start ?? .distantFuture) < ($1.start ?? .distantFuture) }
        var rows: [CampusListRow] = [
            .text("查询其他考试与报名业务", icon: "square.grid.2x2", action: { [weak self] in self?.openDirectory() }),
            .text("数学机考预约提醒", icon: "calendar.badge.clock", action: { [weak self] in
                self?.environment.pendingActivityURL = MathExamPortal.route
            })
        ]
        if repo.hasCurrentLiveActivityAccount {
            let epoch = environment.session.requestEpoch
            rows.append(.toggle("自动写入系统日历", isOn: repo.systemCalendar.automaticExams) { [weak self] enabled in
                Task { @MainActor [weak self] in
                    guard let self, self.environment.session.requestEpoch == epoch else { return }
                    await self.repo.setAutomaticExamCalendar(enabled, term: code)
                    self.render()
                }
            })
            rows.append(.text(repo.systemCalendar.examMessage ?? "完整考试自动进入课表。开启后，刷新时将未来考试写入专用日历，同一场改期会更新。"))
        }
        if case .failed(let message) = repo.academicState(for: .terms) {
            rows.append(.text("重新读取学校学期", detail: message, icon: "exclamationmark.triangle", tint: .systemOrange,
                              action: { [weak self] in self?.loadTerms(force: true) }))
        }
        let state = repo.academicExamsState(term: code)
        if state == .loading { rows.append(.text("读取学校考试安排…", icon: "arrow.clockwise")) }
        if let error = repo.academicExamsError(term: code) {
            rows.append(.text("重新读取考试安排", detail: error, icon: "exclamationmark.triangle", tint: .systemOrange,
                              action: { [weak self] in self?.loadExams(code, force: true) }))
        }
        if let date = repo.academicExamsDate(term: code) {
            rows.append(.text("学校考试安排", detail: date.formatted(date: .abbreviated, time: .shortened)))
        }
        if exams.isEmpty, state == .loaded {
            rows.append(.text("暂无已发布的考试安排", detail: "学校未提供具体时间的考试不会安排定时通知。",
                              icon: "calendar.badge.checkmark"))
        }
        return [CampusListSection(rows: rows)] + exams.map {
            examSection($0, term: code, conflicting: conflicts.contains($0.id))
        }
    }

    private func examSection(_ exam: AcademicExam, term: String, conflicting: Bool) -> CampusListSection {
        var rows: [CampusListRow] = []
        if !exam.type.isEmpty { rows.append(.text("考试类型", detail: exam.type)) }
        rows += [
            .text("日期", detail: exam.dateText.isEmpty ? "学校未提供" : exam.dateText),
            .text("时间", detail: exam.timeText.isEmpty ? "学校未提供" : exam.timeText),
            .text("地点", detail: exam.place.isEmpty ? "学校未提供" : exam.place)
        ]
        if !exam.seat.isEmpty { rows.append(.text("座位号", detail: exam.seat)) }
        if !exam.teachers.isEmpty { rows.append(.text("监考教师", detail: exam.teachers)) }
        if exam.timetableClock?.end != nil {
            rows.append(.text("已加入课表", icon: "calendar.badge.checkmark"))
        } else if exam.start != nil {
            rows.append(.text("课表仅显示开考时间，结束时间公布后可写入日历。"))
        }
        if let date = exam.start {
            rows.append(.text(date > Date() ? "可在“提醒与通知”中开启考试提醒" : "此考试时间已过"))
        }
        if #available(iOS 26.0, *) {
            let alarmStart = environment.session.examAlarmStart(term: term, examID: exam.id)
            let canManage = alarmStart.map { $0 == exam.start } ?? !conflicting
            if canManage,
               let alarm = AcademicExamAlarmController.listRow(exam: exam, term: term, environment: environment, presenter: self) {
                rows.append(alarm)
            } else if conflicting, let start = exam.start, start > Date() {
                rows.append(.text("同一考试编号有多个场次，暂不能新增闹钟。"))
            }
            if let activity = ScheduledLiveActivitySelection.exam(exam, term: term)?.listRow(environment: environment, presenter: self) {
                rows.append(activity)
            }
        }
        return CampusListSection(title: exam.title, rows: rows)
    }

    private func updateTermMenu() {
        let current = term
        var style = UIButton.Configuration.plain()
        style.title = "考试学期 · " + (current?.name ?? "尚未读取")
        style.image = UIImage(systemName: "chevron.up.chevron.down")
        style.imagePadding = 8
        termMenu.configuration = style
        termMenu.accessibilityLabel = "考试学期"
        termMenu.accessibilityValue = current?.name
        let terms = repo.academicTerms
        termMenu.isEnabled = !terms.isEmpty
        termMenu.menu = UIMenu(options: .singleSelection, children: terms.map { item in
            UIAction(title: item.name, state: item.code == current?.code ? .on : .off) { [weak self] _ in
                guard let self else { return }
                self.selectedTerm = item.code
                self.loadExams(item.code)
                self.render()
            }
        })
    }

    private func openDirectory() {
        let page = AcademicDirectoryController(environment: environment) { _ in }
        page.title = "全部教务功能"
        page.navigationItem.largeTitleDisplayMode = .never
        page.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done,
            primaryAction: UIAction { [weak page] _ in page?.dismiss(animated: true) })
        page.open = { [weak self, weak page] url in
            guard let self, let page else { return }
            let browser = PortalBrowserController.navigation(request: .init(url: url, nativeService: .academic),
                                                            environment: self.environment, sceneState: self.sceneState)
            page.present(browser, animated: true)
        }
        present(UINavigationController(rootViewController: page), animated: true)
    }
}
