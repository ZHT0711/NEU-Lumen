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
    private let list = CampusListController()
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
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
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

struct AcademicExamsView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var term = ""
    @State private var query = ""
    private var repo: PortalRepository { environment.repository }
    private var exams: [AcademicExam] {
        repo.academicExams(term: term).filter {
            query.isEmpty || [$0.title, $0.place, $0.type].contains { $0.localizedCaseInsensitiveContains(query) }
        }.sorted { ($0.start ?? .distantFuture) < ($1.start ?? .distantFuture) }
    }
    var body: some View {
        List {
            Section {
                Picker("考试学期", selection: $term) { ForEach(repo.academicTerms) { Text($0.name).tag($0.code) } }
                    .onChange(of: term) { old, new in if old != new, !new.isEmpty { Task { await repo.loadAcademicExams(term: new) } } }
                NavigationLink("查询其他考试与报名业务") { AcademicServicesView() }
            }
            if case .failed(let message) = repo.academicState(for: .terms) {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                Button("重新读取学校学期") {
                    Task {
                        await repo.loadAcademicQuery(.terms, force: true)
                        term = (repo.academicTerms.first { $0.current } ?? repo.academicTerms.first)?.code ?? ""
                    }
                }
            }
            if repo.academicExamsState(term: term) == .loading { ProgressView("读取学校考试安排…") }
            if let error = repo.academicExamsError(term: term) {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                Button("重新读取考试安排") { Task { await repo.loadAcademicExams(term: term, force: true) } }
            }
            if let date = repo.academicExamsDate(term: term) {
                Text("学校考试安排 · " + date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
            }
            if exams.isEmpty, repo.academicExamsState(term: term) == .loaded {
                ContentUnavailableView("暂无已发布的考试安排", systemImage: "calendar.badge.checkmark", description: Text("学校未提供具体时间的考试不会安排定时通知。"))
            }
            ForEach(exams) { exam in
                Section {
                    Text(exam.title).font(.headline)
                    if !exam.type.isEmpty { LabeledContent("考试类型", value: exam.type) }
                    LabeledContent("日期", value: exam.dateText.isEmpty ? "学校未提供" : exam.dateText)
                    LabeledContent("时间", value: exam.timeText.isEmpty ? "学校未提供" : exam.timeText)
                    LabeledContent("地点", value: exam.place.isEmpty ? "学校未提供" : exam.place)
                    if !exam.seat.isEmpty { LabeledContent("座位号", value: exam.seat) }
                    if !exam.teachers.isEmpty { LabeledContent("监考教师", value: exam.teachers) }
                    if let date = exam.start {
                        Text(date > Date() ? "可在“提醒与通知”中开启考试提醒" : "此考试时间已过")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if #available(iOS 26.0, *) {
                        AcademicExamAlarmRow(exam: exam, term: term)
                        ScheduledLiveActivityButton(exam: exam, term: term)
                    }
                }.textSelection(.enabled)
            }
        }
        .navigationTitle("考试安排").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "搜索课程、地点或考试类型")
        .task(id: environment.session.requestEpoch) {
            await repo.loadAcademicQuery(.terms)
            term = (repo.academicTerms.first { $0.current } ?? repo.academicTerms.first)?.code ?? ""
            if !term.isEmpty { await repo.loadAcademicExams(term: term) }
        }
        .refreshable { await repo.loadAcademicExams(term: term, force: true) }
        .onChange(of: environment.session.networkRevision) { _, _ in
            if repo.academicExamsError(term: term) != nil || repo.academicExamsState(term: term) == .loading {
                Task { await repo.loadAcademicExams(term: term, force: true) }
            }
        }
    }
}
