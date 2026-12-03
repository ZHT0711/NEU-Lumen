import SwiftUI
import Observation
import UIKit

@MainActor @Observable
final class NativeVPNDirectoryStore {
    private(set) var directory: WebVPNDirectory?
    private(set) var loading = false
    private(set) var error: String?
    private(set) var updatedAt: Date?
    private(set) var favorites: Set<String> = []
    private(set) var opened: [String] = []
    private var account = ""
    private var epoch: UUID?
    private var request = UUID()
    private let defaults = UserDefaults.standard
    private var key: String { "lumen.webvpn.resources." + account }

    func bind(account: String, epoch: UUID) {
        guard self.account != account || self.epoch != epoch else { return }
        self.account = account; self.epoch = epoch; request = UUID()
        directory = nil; error = nil; updatedAt = nil; loading = false
        favorites = account.isEmpty ? [] : Set(defaults.stringArray(forKey: key + ".favorites") ?? [])
        opened = account.isEmpty ? [] : defaults.stringArray(forKey: key + ".recent") ?? []
    }

    func load(client: PortalClient, force: Bool = false) async {
        guard !account.isEmpty, (!loading || force), directory == nil || force else { return }
        let token = UUID(); request = token
        let owner = account
        loading = true; error = nil
        defer { if request == token { loading = false } }
        do {
            let value = try await client.loadWebVPNDirectory(expectedAccount: owner)
            guard request == token, owner == account, !Task.isCancelled else { return }
            directory = value; updatedAt = Date()
        } catch {
            guard request == token, owner == account, !Task.isCancelled else { return }
            if error as? WebVPNDirectoryError == .accountMismatch { directory = nil; updatedAt = nil }
            self.error = (error as? WebVPNDirectoryError)?.localizedDescription ?? NetworkError.from(error).message
        }
    }

    func toggle(_ item: WebVPNResource) {
        guard !account.isEmpty else { return }
        if !favorites.insert(item.id).inserted { favorites.remove(item.id) }
        defaults.set(favorites.sorted(), forKey: key + ".favorites")
    }

    func visit(_ item: WebVPNResource) {
        guard !account.isEmpty else { return }
        opened = Array(([item.id] + opened.filter { $0 != item.id }).prefix(20))
        defaults.set(opened, forKey: key + ".recent")
    }

    var recent: [WebVPNResource] {
        guard let directory else { return [] }
        let resources = directory.resources
        var seen = Set<String>()
        return (opened.compactMap { id in resources.first(where: { $0.id == id }) } + directory.recent)
            .filter { seen.insert($0.originalURL.absoluteString).inserted }
    }
}

struct NativeVPNView: UIViewControllerRepresentable {
    var active = true
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.scenePhase) private var phase
    @State private var sceneState = CampusSceneState()

    func makeUIViewController(context: Context) -> NativeVPNController {
        sceneState.phase = phase
        return NativeVPNController(environment: environment, sceneState: sceneState, active: active)
    }

    func updateUIViewController(_ controller: NativeVPNController, context: Context) {
        controller.setActive(active)
        let next = phase
        guard next != sceneState.phase else { return }
        Task { @MainActor in sceneState.phase = next }
    }
}

final class NativeVPNController: CampusListController, UISearchBarDelegate, UIAdaptivePresentationControllerDelegate {
    private let environment: AppEnvironment
    private let sceneState: CampusSceneState
    private let store = NativeVPNDirectoryStore()
    private let search = UISearchBar()
    private let filter = UIButton(type: .system)
    private var active: Bool
    private var visible = false
    private var busy = false
    private var campus: Bool?
    private var ticket = false
    private var checkedAt: Date?
    private var expanded = false
    private var category = "all"
    private var owner: UUID?
    private var networkRevision: Int?
    private var checkRequest = UUID()
    private var refreshTask: Task<Void, Never>?

    init(environment: AppEnvironment, sceneState: CampusSceneState, active: Bool) {
        self.environment = environment
        self.sceneState = sceneState
        self.active = active
        super.init()
        usesServiceCards = true
    }

    required init?(coder: NSCoder) { nil }

    deinit { refreshTask?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        search.placeholder = "搜索站点、数据库或地址"
        search.searchBarStyle = .minimal
        search.autocorrectionType = .no
        search.delegate = self
        filter.showsMenuAsPrimaryAction = true
        filter.contentHorizontalAlignment = .leading
        filter.accessibilityLabel = "资源分类"
        filter.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        let header = UIStackView(arrangedSubviews: [search, filter])
        header.axis = .vertical
        header.isLayoutMarginsRelativeArrangement = true
        header.directionalLayoutMargins = .init(top: 4, leading: 12, bottom: 4, trailing: 12)
        setHeader(AppTheme.serviceHeader(header, horizontalInset: 0))
        observe()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        visible = true
        load(force: false)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        visible = false
        refreshTask?.cancel()
    }

    func setActive(_ value: Bool) {
        guard active != value else { return }
        active = value
        if active { load(force: false) }
        else { search.resignFirstResponder(); refreshTask?.cancel() }
    }

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) { render() }
    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) { searchBar.resignFirstResponder() }

    private func observe() {
        let (epoch, revision, sections) = withObservationTracking {
            (environment.session.requestEpoch, environment.session.networkRevision, makeSections())
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        let oldRevision = networkRevision
        networkRevision = revision
        if owner != epoch {
            if owner != nil { presentedViewController?.dismiss(animated: false) }
            owner = epoch
            checkRequest = UUID()
            campus = nil
            ticket = false
            checkedAt = nil
            search.text = nil
            category = "all"
            busy = false
            expanded = false
            store.bind(account: account, epoch: epoch)
            load(force: false)
            render()
        } else {
            if let oldRevision, oldRevision != revision { load(force: true) }
            applySections(sections)
        }
    }

    private func load(force: Bool) {
        guard active, visible else { return }
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in await self?.refresh(force: force) }
    }

    private func render() { applySections(makeSections()) }

    private func applySections(_ sections: [CampusListSection]) {
        updateFilter()
        apply(sections: sections, refresh: { [weak self] in await self?.refresh(force: true) }, scrollActivity: nil)
    }

    private func makeSections() -> [CampusListSection] {
        let connected = environment.session.networkAvailable
        let source = connected ? (campus.map { $0 ? "校园网络可达" : "校外 WebVPN 访问" } ?? "尚未检测") : "网络已断开"
        var status: [CampusListRow] = [
            .value("网络", value: source, monospaced: false),
            .value("资源站点", value: store.directory.map { "\($0.resources.count) 项" } ?? "等待同步"),
            .text("连接详情", icon: expanded ? "chevron.down" : "chevron.right", action: { [weak self] in
                self?.expanded.toggle()
                self?.render()
            })
        ]
        if expanded {
            let authorization = store.directory != nil && store.error == nil && ticket ? "当前账号已核对" :
                (ticket ? "会话待核对" : "需要学校认证")
            status.append(.value("WebVPN 认证", value: authorization, monospaced: false))
            if let updated = store.updatedAt { status.append(.value("目录更新", value: updated.formatted(date: .omitted, time: .shortened))) }
            if let checkedAt { status.append(.value("网络检测", value: checkedAt.formatted(date: .omitted, time: .shortened))) }
        }
        let refresh: (() -> Void)? = busy || store.loading ? nil : { [weak self] in self?.load(force: true) }
        let authenticate: () -> Void = { [weak self] in self?.openAuthentication() }
        status += [.text("刷新状态与目录", icon: "arrow.clockwise", action: refresh),
                   .text("学校认证与原站", icon: "person.badge.key", action: authenticate)]
        var sections = [CampusListSection(title: "访问状态", rows: status)]

        let groups = resourceGroups
        var entries: [CampusListRow] = []
        if busy || store.loading { entries.append(.text("正在读取学校资源站点…", icon: "arrow.clockwise")) }
        if let error = store.error {
            entries.append(.text("在学校页面完成认证", detail: error, icon: "exclamationmark.triangle", tint: .systemOrange, action: authenticate))
        }
        if !store.loading, store.directory != nil, groups.isEmpty {
            entries.append(.text(category == "favorites" ? "还没有收藏资源" : "没有匹配的资源站点",
                detail: category == "favorites" ? "点站点右侧的星标，常用资源就会出现在这里。" : "试试其他关键词或分类。",
                icon: category == "favorites" ? "star" : "magnifyingglass"))
        }
        if entries.isEmpty { entries.append(.text("目录来自学校 WebVPN，包含校内网站和图书馆数据库。")) }
        sections.append(CampusListSection(title: "资源目录", footer: "收藏按账号保存在本机；访问站点使用学校提供的网关链接。", rows: entries))
        sections += groups.map { group in
            CampusListSection(title: group.name, rows: group.resources.map(resourceRow))
        }
        return sections
    }

    private func resourceRow(_ item: WebVPNResource) -> CampusListRow {
        let favorite = store.favorites.contains(item.id)
        let epoch = owner
        return .custom { [weak self] in
            let open = UIButton(type: .system)
            var configuration = UIButton.Configuration.plain()
            configuration.title = item.name
            configuration.subtitle = item.detail
            configuration.baseForegroundColor = .label
            configuration.titleLineBreakMode = .byWordWrapping
            configuration.subtitleLineBreakMode = .byWordWrapping
            configuration.image = CampusSymbolBadge.image(symbol: "globe", tint: nil, traits: UITraitCollection.current)
            configuration.imagePadding = 12
            configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = AppTheme.font(.subheadline, weight: .semibold)
                return out
            }
            configuration.subtitleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = AppTheme.font(.caption1, weight: .regular)
                out.foregroundColor = .secondaryLabel
                return out
            }
            open.configuration = configuration
            open.contentHorizontalAlignment = .leading
            open.addAction(UIAction { [weak self] _ in
                guard let self, self.environment.session.requestEpoch == epoch else { return }
                self.store.visit(item)
                self.open(item.gatewayURL)
            }, for: .primaryActionTriggered)
            let star = UIButton(type: .system)
            star.setImage(UIImage(systemName: favorite ? "star.fill" : "star"), for: .normal)
            star.accessibilityLabel = (favorite ? "取消收藏 " : "收藏 ") + item.name
            star.widthAnchor.constraint(equalToConstant: 44).isActive = true
            star.heightAnchor.constraint(equalToConstant: 44).isActive = true
            star.addAction(UIAction { [weak self] _ in
                guard let self, self.environment.session.requestEpoch == epoch else { return }
                self.store.toggle(item)
            }, for: .primaryActionTriggered)
            let row = UIStackView(arrangedSubviews: [open, star])
            row.alignment = .center
            row.spacing = 6
            row.isLayoutMarginsRelativeArrangement = true
            row.directionalLayoutMargins = .init(top: 4, leading: 4, bottom: 4, trailing: 8)
            return row
        }
    }

    private func updateFilter() {
        let options = [("all", "全部资源"), ("favorites", "本机收藏"), ("recent", "最近访问")] +
            (store.directory?.groups ?? []).map { ($0.id, $0.name) }
        if !options.contains(where: { $0.0 == category }) { category = "all" }
        let name = options.first { $0.0 == category }?.1 ?? "全部资源"
        var style = UIButton.Configuration.tinted()
        style.title = "资源分类 · " + name
        style.image = UIImage(systemName: "chevron.up.chevron.down",
                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
        style.imagePlacement = .trailing
        style.imagePadding = 6
        style.cornerStyle = .capsule
        style.buttonSize = .small
        style.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = AppTheme.font(.footnote, weight: .semibold)
            return out
        }
        filter.configuration = style
        filter.accessibilityValue = name
        filter.menu = UIMenu(options: .singleSelection, children: options.map { id, title in
            UIAction(title: title, state: category == id ? .on : .off) { [weak self] _ in
                self?.category = id
                self?.render()
            }
        })
    }

    private func openAuthentication() {
        if let url = URL(string: WebVPN.casService) { open(url) }
    }

    private func open(_ url: URL) {
        search.resignFirstResponder()
        let browser = PortalBrowserController.navigation(request: .init(url: url), environment: environment, sceneState: sceneState)
        browser.modalPresentationStyle = .pageSheet
        browser.presentationController?.delegate = self
        if let page = browser.viewControllers.first as? PortalBrowserController {
            page.onClose = { [weak self, weak page] in
                page?.dismiss(animated: true) { self?.load(force: true) }
            }
        }
        present(browser, animated: true)
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { load(force: true) }

    private var account: String {
        guard let user = environment.session.user else { return "" }
        return user.sid.isEmpty ? user.uid : user.sid
    }
    private var resourceGroups: [WebVPNResourceGroup] {
        guard let directory = store.directory else { return [] }
        let groups: [WebVPNResourceGroup]
        switch category {
        case "favorites": groups = [WebVPNResourceGroup(id: "favorites", name: "本机收藏", resources: directory.resources.filter { store.favorites.contains($0.id) })]
        case "recent": groups = [WebVPNResourceGroup(id: "recent", name: "最近访问", resources: store.recent)]
        case "all": groups = directory.groups
        default:
            let matches = directory.groups.filter { $0.id == category }
            groups = matches.isEmpty ? directory.groups : matches
        }
        let term = (search.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return groups.map { group in WebVPNResourceGroup(id: group.id, name: group.name, resources: group.resources.filter {
            term.isEmpty || [$0.name, $0.detail, $0.originalURL.host ?? ""].contains { $0.localizedCaseInsensitiveContains(term) }
        }) }.filter { !$0.resources.isEmpty }
    }

    private func refresh(force: Bool) async {
        let epoch = environment.session.requestEpoch
        await check(force: force)
        guard active, visible, environment.session.phase == .loggedIn, epoch == environment.session.requestEpoch, !Task.isCancelled else { return }
        await store.load(client: environment.session.client, force: force)
        guard epoch == environment.session.requestEpoch, !Task.isCancelled else { return }
        ticket = environment.session.client.hasWebVPNTicket
        environment.session.persistWebSession()
        render()
    }

    private func check(force: Bool) async {
        guard !busy || force, environment.session.phase == .loggedIn else { return }
        let request = UUID(); checkRequest = request
        busy = true
        render()
        defer {
            if checkRequest == request { busy = false; render() }
        }
        let epoch = environment.session.requestEpoch
        let client = environment.session.client
        if force { client.invalidateAccessRoute() }
        await client.prepareAccess()
        let reachable = await client.isCampusNet()
        guard epoch == environment.session.requestEpoch, checkRequest == request, !Task.isCancelled else { return }
        campus = reachable; ticket = client.hasWebVPNTicket; checkedAt = Date()
    }
}
