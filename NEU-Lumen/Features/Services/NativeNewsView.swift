import SwiftUI
import Observation
#if canImport(UIKit)
import UIKit
#endif

@MainActor @Observable
final class NativeNewsStore {
    private(set) var channels: [NewsChannel] = []
    private(set) var items: [NewsItem] = []
    private(set) var busy = false
    private(set) var error: String?
    private(set) var hasMore = false
    var channelID = ""
    var keyword = ""
    private var page = 0
    private var request = UUID()
    private var ownerEpoch: UUID?
    private var loadedQuery: Query?
    private var retryFromFirstPage = true

    private struct Query: Equatable {
        let channel: String
        let keyword: String
    }

    var hasLoaded: Bool { loadedQuery != nil }

    /// Keep a search while switching services, but never carry it across account sessions.
    @discardableResult
    func bind(to epoch: UUID) -> Bool {
        guard ownerEpoch != epoch else { return false }
        clear()
        ownerEpoch = epoch
        return true
    }

    func load(session: SessionStore, reset: Bool) async {
        guard session.phase == .loggedIn else { return }
        bind(to: session.requestEpoch)
        let epoch = session.requestEpoch, token = UUID()
        request = token
        busy = true; error = nil
        let query = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        let requestedQuery = Query(channel: channelID, keyword: query)
        // A failed refresh keeps the current list; a different search must not show old matches.
        if let loadedQuery, loadedQuery != requestedQuery {
            items = []; page = 0; hasMore = false; self.loadedQuery = nil
        }
        retryFromFirstPage = reset || loadedQuery == nil
        defer { if request == token { busy = false } }
        do {
            let options = channels.isEmpty ? try await session.client.fetchNewsChannels() : channels
            guard session.requestEpoch == epoch, request == token, !Task.isCancelled else { return }
            channels = options
            let channel = options.first { $0.id == channelID } ?? options.first { $0.name == "东大要闻" } ?? options.first
            guard let channel else { throw NetworkError(message: "学校暂未返回可用的资讯频道") }
            channelID = channel.id
            let selectedQuery = Query(channel: channel.id, keyword: query)
            let replacing = reset || loadedQuery != selectedQuery
            retryFromFirstPage = replacing
            let target = replacing ? 1 : page + 1
            let result = try await session.client.fetchNews(pageSize: 30, channel: channel, page: target, keyword: query)
            guard session.requestEpoch == epoch, session.phase == .loggedIn, request == token, !Task.isCancelled else { return }
            var seen = Set(replacing ? [] : items.map(\.id))
            let unique = result.filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
            items = replacing ? unique : items + unique
            loadedQuery = selectedQuery
            page = target; hasMore = result.count == 30
        } catch {
            guard session.requestEpoch == epoch, request == token, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    func retry(session: SessionStore) async {
        await load(session: session, reset: retryFromFirstPage)
    }

    private func clear() {
        request = UUID(); channels = []; items = []; page = 0
        channelID = ""; keyword = ""; error = nil; busy = false; hasMore = false
        loadedQuery = nil; retryFromFirstPage = true
    }
}

struct NativeNewsView: UIViewControllerRepresentable {
    var active = true
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.scenePhase) private var phase
    @State private var sceneState = CampusSceneState()

    func makeUIViewController(context: Context) -> NativeNewsController {
        sceneState.phase = phase
        return NativeNewsController(environment: environment, sceneState: sceneState, active: active)
    }

    func updateUIViewController(_ controller: NativeNewsController, context: Context) {
        controller.setActive(active)
        let next = phase
        guard next != sceneState.phase else { return }
        Task { @MainActor in sceneState.phase = next }
    }
}

final class NativeNewsController: CampusListController, UISearchBarDelegate {
    private let environment: AppEnvironment
    private let sceneState: CampusSceneState
    private let store = NativeNewsStore()
    private let saved = SavedCampusNews()
    private let scope = CampusSegmentedControl(titles: ["最新资讯", "我的收藏"], label: "资讯范围")
    private let search = UISearchBar()
    private let channelMenu = UIButton(type: .system)
    private var active: Bool
    private var visible = false
    private var savedOnly = false
    private var owner: UUID?
    private var networkRevision: Int?
    private var loadTask: Task<Void, Never>?
    private var resultSection = 0
    private var displayed: [NewsItem] = []

    init(environment: AppEnvironment, sceneState: CampusSceneState, active: Bool) {
        self.environment = environment
        self.sceneState = sceneState
        self.active = active
        super.init()
        usesServiceCards = true
    }

    required init?(coder: NSCoder) { nil }

    deinit { loadTask?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        scope.selectedSegmentIndex = 0
        scope.onSelect = { [weak self] index in
            guard let self else { return }
            self.savedOnly = index == 1
            if !self.savedOnly { self.submitSearch() }
            self.render()
        }
        search.placeholder = "搜索学校资讯"
        search.searchBarStyle = .minimal
        search.autocorrectionType = .no
        search.delegate = self
        channelMenu.contentHorizontalAlignment = .leading
        channelMenu.showsMenuAsPrimaryAction = true
        channelMenu.accessibilityLabel = "资讯频道"
        let minimum = channelMenu.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        minimum.priority = .defaultHigh
        minimum.isActive = true

        let header = UIStackView(arrangedSubviews: [scope, search, channelMenu])
        header.axis = .vertical
        header.spacing = 4
        header.isLayoutMarginsRelativeArrangement = true
        header.directionalLayoutMargins = .init(top: 8, leading: 12, bottom: 4, trailing: 12)
        setHeader(AppTheme.serviceHeader(header, horizontalInset: 0))
        observe()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        visible = true
        if !store.hasLoaded { load(reset: true) }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        visible = false
        search.resignFirstResponder()
        loadTask?.cancel()
    }

    func setActive(_ value: Bool) {
        guard active != value else { return }
        active = value
        if active {
            if !store.hasLoaded { load(reset: true) }
        } else {
            search.resignFirstResponder()
            loadTask?.cancel()
        }
    }

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        if savedOnly { render() }
        else if searchText.isEmpty && !store.keyword.isEmpty { submitSearch() }
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) { submitSearch() }

    private func submitSearch() {
        search.resignFirstResponder()
        guard !savedOnly else { return }
        store.keyword = search.text ?? ""
        load(reset: true)
    }

    private func load(reset: Bool) {
        guard active, visible, !savedOnly else { return }
        loadTask?.cancel()
        loadTask = Task { [store, session = environment.session] in await store.load(session: session, reset: reset) }
    }

    private func retry() {
        guard active, visible, !savedOnly else { return }
        loadTask?.cancel()
        loadTask = Task { [store, session = environment.session] in await store.retry(session: session) }
    }

    private func observe() {
        let (epoch, revision, sections) = withObservationTracking {
            (environment.session.requestEpoch, environment.session.networkRevision, makeSections())
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        let previous = networkRevision
        networkRevision = revision
        if owner != epoch {
            if owner != nil { presentedViewController?.dismiss(animated: false) }
            owner = epoch
            store.bind(to: epoch)
            saved.bind(account: environment.liveActivityAccount)
            search.text = nil
            savedOnly = false
            scope.selectedSegmentIndex = 0
            load(reset: true)
            render()
        } else {
            if let previous, previous != revision, store.error != nil || store.busy { retry() }
            applySections(sections)
        }
    }

    private func render() { applySections(makeSections()) }

    private func applySections(_ sections: [CampusListSection]) {
        updateChannels()
        apply(sections: sections, refresh: { [weak self] in
            guard let self, self.active, !self.savedOnly else { return }
            await self.store.load(session: self.environment.session, reset: true)
        }, scrollActivity: nil)
    }

    private func makeSections() -> [CampusListSection] {
        _ = store.channelID
        _ = store.channels
        _ = store.keyword
        let query = (search.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let items = savedOnly ? saved.items.filter {
            query.isEmpty || ($0.title + $0.category + $0.date).localizedCaseInsensitiveContains(query)
        } : store.items
        let busy = store.busy
        let error = store.error
        let hasMore = store.hasMore
        let savedItems = Set(saved.items.map(\.id))
        var sections: [CampusListSection] = []
        if !savedOnly, let error {
            let action: (() -> Void)? = busy ? nil : { [weak self] in self?.retry() }
            var rows: [CampusListRow] = [
                .text("重试读取校园资讯", detail: error, icon: "exclamationmark.triangle",
                      tint: .systemOrange, action: action)
            ]
            if !items.isEmpty { rows.append(.text("已保留上次读取的资讯，重试将继续刚才的查询。")) }
            sections.append(CampusListSection(rows: rows))
        }
        if items.isEmpty {
            var status: [CampusListRow] = []
            if !savedOnly && busy {
                status.append(.unavailable("正在读取校园资讯…", symbol: "newspaper", spinning: true))
            } else if savedOnly || error == nil {
                status.append(.unavailable(savedOnly ? "暂无收藏资讯" : "暂无匹配资讯", detail: "试试其他关键词或频道。", symbol: "newspaper"))
            }
            if !status.isEmpty { sections.append(CampusListSection(rows: status)) }
        }
        resultSection = sections.count
        displayed = items
        let epoch = environment.session.requestEpoch
        var rows: [CampusListRow] = items.map { item in
            let detail = [item.category, item.date].filter { !$0.isEmpty }.joined(separator: " · ")
            let open: (() -> Void)? = PortalLink.resolve(item.url).map { url in
                { [weak self] in
                    guard let self, self.environment.session.requestEpoch == epoch else { return }
                    self.openArticle(url)
                }
            }
            return .text(item.title, detail: detail, icon: savedItems.contains(item.id) ? "bookmark.fill" : nil, action: open)
        }
        if !savedOnly, hasMore {
            let more: (() -> Void)? = busy ? nil : { [weak self] in self?.load(reset: false) }
            rows.append(.text(busy ? "正在加载更多资讯…" : "加载更多资讯", icon: "plus.circle", action: more))
        }
        sections.append(CampusListSection(footer: "新闻列表来自学校门户。点开资讯可查看学校发布的完整图文与附件。", rows: rows))
        return sections
    }

    private func updateChannels() {
        let channels = store.channels
        let current = store.channelID
        let title = channels.first { $0.id == current }?.name
        channelMenu.isHidden = savedOnly || channels.isEmpty
        var style = UIButton.Configuration.tinted()
        style.title = "资讯频道 · " + (title ?? "选择频道")
        style.image = UIImage(systemName: "chevron.up.chevron.down",
                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
        style.imagePadding = 6
        style.imagePlacement = .trailing
        style.cornerStyle = .capsule
        style.buttonSize = .small
        style.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = AppTheme.font(.footnote, weight: .semibold)
            return out
        }
        channelMenu.configuration = style
        channelMenu.accessibilityValue = title
        channelMenu.menu = UIMenu(options: .singleSelection, children: channels.map { channel in
            UIAction(title: channel.name, state: channel.id == current ? .on : .off) { [weak self] _ in
                guard let self, self.store.channelID != channel.id else { return }
                self.store.channelID = channel.id
                self.load(reset: true)
            }
        })
    }

    private func item(at indexPath: IndexPath) -> NewsItem? {
        guard indexPath.section == resultSection, displayed.indices.contains(indexPath.row) else { return nil }
        return displayed[indexPath.row]
    }

    override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath)
        -> UISwipeActionsConfiguration? {
        guard let item = item(at: indexPath) else { return nil }
        let epoch = owner
        let existing = saved.contains(item)
        let action = UIContextualAction(style: .normal, title: existing ? "取消收藏" : "收藏") { [weak self] _, _, finish in
            Task { @MainActor in
                guard let self, self.environment.session.requestEpoch == epoch else { finish(false); return }
                self.saved.toggle(item)
                finish(true)
            }
        }
        action.backgroundColor = .systemBlue
        action.image = UIImage(systemName: existing ? "bookmark.slash" : "bookmark")
        return UISwipeActionsConfiguration(actions: [action])
    }

    override func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath,
                            point: CGPoint) -> UIContextMenuConfiguration? {
        guard let item = item(at: indexPath) else { return nil }
        let epoch = owner
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self, self.environment.session.requestEpoch == epoch else { return nil }
            let favorite = self.saved.contains(item)
            let bookmark = UIAction(title: favorite ? "取消收藏" : "收藏资讯",
                image: UIImage(systemName: favorite ? "bookmark.slash" : "bookmark")) { [weak self] _ in
                    guard let self, self.environment.session.requestEpoch == epoch else { return }
                    self.saved.toggle(item)
                }
            var actions = [bookmark]
            if let url = PortalLink.resolve(item.url) {
                actions.append(UIAction(title: "分享", image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
                    guard let self, self.environment.session.requestEpoch == epoch else { return }
                    self.share(url, at: indexPath)
                })
            }
            return UIMenu(children: actions)
        }
    }

    private func openArticle(_ url: URL) {
        search.resignFirstResponder()
        let browser = PortalBrowserController.navigation(request: .init(url: url), environment: environment, sceneState: sceneState)
        present(browser, animated: true)
    }

    private func share(_ url: URL, at indexPath: IndexPath) {
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        let source: UIView = tableView.cellForRow(at: indexPath) ?? view
        sheet.popoverPresentationController?.sourceView = source
        sheet.popoverPresentationController?.sourceRect = source.bounds
        present(sheet, animated: true)
    }
}
