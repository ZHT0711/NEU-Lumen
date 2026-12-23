import Observation
import SwiftUI
import UIKit

struct ServicesView: UIViewControllerRepresentable {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.scenePhase) private var phase
    @State private var sceneState = CampusSceneState()

    func makeUIViewController(context: Context) -> CampusNavigationController {
        sceneState.phase = phase
        return ServiceDirectoryController.navigation(environment: environment, sceneState: sceneState)
    }

    func updateUIViewController(_ controller: CampusNavigationController, context: Context) {
        let newPhase = phase
        guard sceneState.phase != newPhase else { return }
        Task { @MainActor in self.sceneState.phase = newPhase }
    }
}

final class ServiceDirectoryController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate, UISearchBarDelegate, UISearchResultsUpdating {
    private enum Command {
        case favorites, directory, clearFilters, smartSearch, retry, mathExams, city(String)
        case shuttle(Campus?), classrooms(String), bookings, guide(URL)
    }
    private enum Item {
        case service(NativeCampusService), app(PortalApp), action(String, String, Command), info(String)
    }
    private enum Layout { case service, app, single }
    private struct Section {
        var title: String? = nil
        var layout: Layout
        var items: [Item]
    }

    private let environment: AppEnvironment
    private let sceneState: CampusSceneState
    private let scrollActivity: TabBarScrollActivity?
    private let tabBarRequest: (@MainActor (Bool, UUID) -> Void)?
    private let searchController = UISearchController(searchResultsController: nil)
    private var search: UISearchBar { searchController.searchBar }
    private let scope = UISegmentedControl(items: ["校园服务", "应用目录"])
    private let hotSearch = UIButton(type: .system)
    private let filters = UIButton(type: .system)
    private let favoritesChip = UIButton(type: .system)
    private let edit = UIButton(type: .system)
    private lazy var tools = UIStackView(arrangedSubviews: [filters, favoritesChip, hotSearch, edit])
    private let toolsScroll = UIScrollView()
    private let refresh = UIRefreshControl()
    private var collection: UICollectionView!
    private var sections: [Section] = []
    private var apps: [PortalApp] = []
    private var categories: [ServiceCategory] = []
    private var favoriteIDs: [String] = []
    private var hotWords: [String] = []
    private var owner: UUID?
    private var loadTask: Task<Void, Never>?
    private var readingFailed = false
    private var selectionFeedback: UISelectionFeedbackGenerator?
    private var directory = false
    private var favoritesOnly = false
    private var category: String?
    private var offset: CGFloat = 0
    private var lastSignature: [Int] = []
    private var hasRenderedOnce = false
    private var keyword: String { (search.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    private var hasAppFilters: Bool { favoritesOnly || category != nil }
    private var repository: PortalRepository { environment.repository }

    static func navigation(environment: AppEnvironment, sceneState: CampusSceneState,
                           scrollActivity: TabBarScrollActivity? = nil,
                           tabBarRequest: (@MainActor (Bool, UUID) -> Void)? = nil) -> CampusNavigationController {
        let root = ServiceDirectoryController(environment: environment, sceneState: sceneState,
                                              scrollActivity: scrollActivity, tabBarRequest: tabBarRequest)
        return CampusNavigationController(rootViewController: root)
    }

    private init(environment: AppEnvironment, sceneState: CampusSceneState,
                 scrollActivity: TabBarScrollActivity?, tabBarRequest: (@MainActor (Bool, UUID) -> Void)?) {
        self.environment = environment
        self.sceneState = sceneState
        self.scrollActivity = scrollActivity
        self.tabBarRequest = tabBarRequest
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }
    deinit { loadTask?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.title = "服务大厅"
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = .systemGroupedBackground
        view.tintColor = AppTheme.interactiveTint

        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.hidesNavigationBarDuringPresentation = false
        search.placeholder = "搜索服务和应用"
        search.autocorrectionType = .no
        search.delegate = self
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = true
        definesPresentationContext = true

        scope.selectedSegmentIndex = 0
        scope.accessibilityIdentifier = "services.scope"
        scope.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.setDirectory(self.scope.selectedSegmentIndex == 1)
        }, for: .valueChanged)

        let toolSpecs: [(UIButton, String, String)] = [
            (filters, "服务分类", "line.3.horizontal.decrease.circle"),
            (favoritesChip, "仅收藏", "star"),
            (hotSearch, "热搜", "flame"),
            (edit, "管理收藏", "slider.horizontal.3")
        ]
        for (button, title, symbol) in toolSpecs {
            var style = UIButton.Configuration.tinted()
            style.title = title
            style.image = UIImage(systemName: symbol,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
            style.imagePadding = 5
            style.cornerStyle = .capsule
            style.buttonSize = .small
            style.contentInsets = .init(top: 7, leading: 12, bottom: 7, trailing: 12)
            button.configuration = style
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 34).isActive = true
        }
        hotSearch.showsMenuAsPrimaryAction = true
        filters.showsMenuAsPrimaryAction = true
        favoritesChip.addAction(UIAction { [weak self] _ in
            self?.toggleFavoritesFilter()
        }, for: .primaryActionTriggered)
        edit.addAction(UIAction { [weak self] _ in self?.editFavorites() }, for: .primaryActionTriggered)
        tools.alignment = .center
        tools.spacing = 8
        tools.translatesAutoresizingMaskIntoConstraints = false
        toolsScroll.showsHorizontalScrollIndicator = false
        toolsScroll.alwaysBounceHorizontal = true
        toolsScroll.clipsToBounds = false
        toolsScroll.addSubview(tools)
        // Clearing the search collapses the scroll view, but its content keeps its height.
        let toolsHeight = tools.heightAnchor.constraint(equalTo: toolsScroll.frameLayoutGuide.heightAnchor)
        toolsHeight.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            tools.topAnchor.constraint(equalTo: toolsScroll.contentLayoutGuide.topAnchor),
            tools.bottomAnchor.constraint(equalTo: toolsScroll.contentLayoutGuide.bottomAnchor),
            tools.leadingAnchor.constraint(equalTo: toolsScroll.contentLayoutGuide.leadingAnchor),
            tools.trailingAnchor.constraint(equalTo: toolsScroll.contentLayoutGuide.trailingAnchor),
            toolsHeight,
            tools.heightAnchor.constraint(greaterThanOrEqualToConstant: 36)
        ])

        let header = UIStackView(arrangedSubviews: [scope, toolsScroll])
        header.axis = .vertical
        header.spacing = 8
        header.directionalLayoutMargins = .init(top: 6, leading: 16, bottom: 8, trailing: 16)
        header.isLayoutMarginsRelativeArrangement = true
        header.translatesAutoresizingMaskIntoConstraints = false

        collection = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewCompositionalLayout { [weak self] index, environment in
            self?.layout(index, environment: environment)
        })
        collection.backgroundColor = .clear
        collection.alwaysBounceVertical = true
        collection.contentInset.bottom = 16
        collection.keyboardDismissMode = .interactive
        collection.dataSource = self
        collection.delegate = self
        collection.register(DirectoryCardCell.self, forCellWithReuseIdentifier: "Card")
        collection.register(DirectoryHeader.self, forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
                            withReuseIdentifier: "Heading")
        refresh.addAction(UIAction { [weak self] _ in self?.loadCatalog(force: true) }, for: .valueChanged)
        collection.refreshControl = refresh
        collection.translatesAutoresizingMaskIntoConstraints = false
        selectionFeedback = .campusSelection(in: view)
        view.addSubview(header)
        view.addSubview(collection)
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            collection.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collection.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collection.topAnchor.constraint(equalTo: header.bottomAnchor),
            collection.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
        ])
        observe()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        scrollActivity?.restore()
    }

    private func observe() {
        let (apps, categories, favorites, words, epoch) = withObservationTracking {
            (repository.apps, repository.serviceCategories, repository.favorites.ids, repository.hotSearch,
             environment.session.requestEpoch)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        self.apps = apps
        self.categories = categories
        favoriteIDs = favorites
        hotWords = words
        if let category, !categories.contains(where: { $0.name == category }) { self.category = nil }
        if owner != epoch {
            if owner != nil {
                navigationController?.presentedViewController?.dismiss(animated: false)
                navigationController?.popToRootViewController(animated: false)
            }
            owner = epoch
            search.text = nil
            favoritesOnly = false
            category = nil
            directory = false
            scope.selectedSegmentIndex = directory ? 1 : 0
            readingFailed = false
            loadCatalog(force: false)
        }
        render()
    }

    private func loadCatalog(force: Bool) {
        loadTask?.cancel()
        let epoch = environment.session.requestEpoch
        let includesHotSearch = directory
        loadTask = Task { [weak self, repository] in
            await repository.ensureLoadedForCurrentUser()
            async let loaded = repository.loadAppsIfNeeded(force: force)
            if includesHotSearch { await repository.loadHotSearchIfNeeded(force: force) }
            let success = await loaded
            guard let self, self.owner == epoch, !Task.isCancelled else { return }
            self.readingFailed = !success
            self.refresh.endRefreshing()
            self.render()
        }
    }

    private func toggleFavoritesFilter() {
        favoritesOnly.toggle()
        selectionFeedback?.selectionChanged()
        render()
    }

    private func chooseCategory(_ next: String?) {
        guard category != next else { return }
        category = next
        selectionFeedback?.selectionChanged()
        render()
    }

    private func clearFilters() {
        guard hasAppFilters else { return }
        favoritesOnly = false
        category = nil
        selectionFeedback?.selectionChanged()
        render()
    }

    private func setDirectory(_ enabled: Bool) {
        guard directory != enabled else { return }
        directory = enabled
        selectionFeedback?.selectionChanged()
        scope.selectedSegmentIndex = enabled ? 1 : 0
        if enabled {
            Task { [repository] in await repository.loadHotSearchIfNeeded() }
        }
        render()
    }

    private func render() {
        let word = keyword
        let query = ServiceSearchQuery(word)
        let listing = directory || !word.isEmpty
        // 回到校园服务时筛选栏会收起，下次搜索不沿用看不见的条件。
        if !listing {
            category = nil
            favoritesOnly = false
        }
        scope.isHidden = !word.isEmpty
        toolsScroll.isHidden = !listing
        hotSearch.isHidden = !word.isEmpty || hotWords.isEmpty
        updateMenus()
        var display: [Section] = []
        if readingFailed {
            display.append(Section(layout: .single, items: [.action("应用目录更新失败，点按重试", "exclamationmark.triangle", .retry)]))
        }
        // The category and favorites controls only scope portal apps. A search can
        // still surface the corresponding native action even when those filters match.
        if !directory || !word.isEmpty {
            let services = NativeCampusService.allCases.filter { query.matches($0) }
            for group in word.isEmpty ? NativeCampusService.groups : ["服务"] {
                let rows = services.filter { !word.isEmpty || $0.group == group }.map(Item.service)
                if !rows.isEmpty { display.append(Section(title: group, layout: .service, items: rows)) }
            }
            var more: [Item] = []
            if word.isEmpty || AcademicServiceSearchQuery(word).isClassroomAvailabilityQuery {
                let prefill = word.isEmpty ? AcademicServiceSearchQuery.emptyClassroomPrefill : word
                more.append(.action("空教室与占用查询", "door.left.hand.open", .classrooms(prefill)))
            }
            if query.matchesStudentShuttle {
                more.append(.action("学生班车时刻表", "bus.fill", .shuttle(CampusShuttle.origin(in: word))))
            }
            if word.isEmpty {
                more.append(.action("研修室与场馆预约", "calendar.badge.plus", .bookings))
            } else {
                more += query.bookingGuides.map { .action($0.name, "calendar.badge.plus", .guide($0.url)) }
            }
            if query.matches(fields: ["数学机考预约提醒", "选考", "高数", "线性代数"]) {
                more.append(.action("数学机考预约提醒", "calendar.badge.clock", .mathExams))
            }
            if let cityQuery = ShenyangLife.directoryQuery(word) {
                more.append(.action("沈阳生活", "building.2", .city(cityQuery)))
            }
            if !more.isEmpty { display.append(Section(title: "校园与生活", layout: .single, items: more)) }
        }
        let favorites = favoriteIDs.compactMap { id in apps.first { $0.id == id } }
        if listing {
            let matches = ServiceCatalog(apps: favoritesOnly ? favorites : apps).filtered(query: query, category: category)
            let title = (category ?? (favoritesOnly ? "我的收藏" : "全部应用")) + "（\(matches.count)）"
            if !matches.isEmpty {
                display.append(Section(title: title, layout: .app, items: matches.map(Item.app)))
            } else if hasAppFilters {
                let action = word.isEmpty ? "查看全部应用" : "在全部服务和应用中查找"
                display.append(Section(title: title, layout: .single, items: [
                    .info("当前筛选下没有匹配的应用"),
                    .action(action, "magnifyingglass", .clearFilters)
                ]))
            } else if display.isEmpty {
                let message = word.isEmpty ? "暂无可用应用" : "未找到结果，试试「电费」或「查成绩」"
                display.append(Section(layout: .single, items: [.info(message)]))
            }
            if !word.isEmpty {
                display.append(Section(layout: .single, items: [.action("在智搜平台全校搜索", "sparkle.magnifyingglass", .smartSearch)]))
            }
        } else {
            if !favorites.isEmpty { display.append(Section(title: "常用应用", layout: .app, items: favorites.map(Item.app))) }
            display.append(Section(title: favorites.isEmpty ? "常用应用" : nil, layout: .single, items: [
                .action(favorites.isEmpty ? "添加常用应用" : "编辑常用应用", "star", .favorites),
                .action("浏览全部应用", "square.grid.2x2", .directory)
            ]))
        }
        sections = display
        let signature = display.map(\.items.count)
        let animate = hasRenderedOnce && viewIfLoaded?.window != nil && signature != lastSignature && !UIAccessibility.isReduceMotionEnabled
        lastSignature = signature
        hasRenderedOnce = true
        if animate {
            UIView.transition(with: collection, duration: 0.18, options: [.transitionCrossDissolve, .allowUserInteraction, .beginFromCurrentState]) {
                self.collection.collectionViewLayout.invalidateLayout()
                self.collection.reloadData()
            }
        } else {
            UIView.performWithoutAnimation {
                collection.collectionViewLayout.invalidateLayout()
                collection.reloadData()
            }
        }
    }

    private func updateMenus() {
        hotSearch.menu = UIMenu(title: "热搜", children: hotWords.map { word in
            UIAction(title: word) { [weak self] _ in
                self?.search.text = word
                self?.category = nil
                self?.render()
            }
        })
        var options = [UIAction(title: "全部（\(apps.count)）", state: category == nil ? .on : .off) { [weak self] _ in
            self?.chooseCategory(nil)
        }]
        options += categories.map { group in
            UIAction(title: "\(group.name)（\(group.count)）", state: category == group.name ? .on : .off) { [weak self] _ in
                self?.chooseCategory(group.name)
            }
        }
        let favorite = UIAction(title: "只看收藏", image: UIImage(systemName: "star"), state: favoritesOnly ? .on : .off) { [weak self] _ in
            self?.toggleFavoritesFilter()
        }
        let reset = UIAction(title: "重置筛选") { [weak self] _ in
            guard let self else { return }
            let changed = self.favoritesOnly || self.category != nil || !self.keyword.isEmpty
            self.search.text = nil
            self.favoritesOnly = false
            self.category = nil
            if changed { self.selectionFeedback?.selectionChanged() }
            self.render()
        }
        filters.configuration?.title = category ?? "服务分类"
        filters.menu = UIMenu(children: [UIMenu(title: "服务分类", options: .singleSelection, children: options), favorite, reset])
        var favStyle = favoritesOnly ? UIButton.Configuration.filled() : UIButton.Configuration.tinted()
        favStyle.title = "仅收藏"
        favStyle.image = UIImage(systemName: favoritesOnly ? "star.fill" : "star",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        favStyle.imagePadding = 5
        favStyle.cornerStyle = .capsule
        favStyle.buttonSize = .small
        favStyle.contentInsets = .init(top: 7, leading: 12, bottom: 7, trailing: 12)
        favoritesChip.configuration = favStyle
    }

    private func layout(_ index: Int, environment: NSCollectionLayoutEnvironment) -> NSCollectionLayoutSection? {
        guard sections.indices.contains(index) else { return nil }
        let section = sections[index]
        let accessible = environment.traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let horizontalInset: CGFloat = 16
        let availableWidth = max(1, environment.container.effectiveContentSize.width - horizontalInset * 2)
        let spacing: CGFloat
        let columns: Int
        let height: CGFloat
        switch section.layout {
        case .single:
            spacing = 0
            columns = 1
            height = accessible ? 84 : 52
        case .service:
            spacing = 12
            columns = accessible ? 1 : max(1, Int((availableWidth + spacing) / (160 + spacing)))
            height = accessible ? 148 : 102
        case .app:
            spacing = 10
            columns = accessible
                ? max(1, Int((availableWidth + spacing) / (146 + spacing)))
                : max(1, Int((availableWidth + spacing) / (76 + spacing)))
            height = accessible ? 128 : 96
        }
        let itemWidth = max(1, floor((availableWidth - CGFloat(columns - 1) * spacing) / CGFloat(columns)))
        let itemSize = NSCollectionLayoutSize(widthDimension: .absolute(itemWidth), heightDimension: .absolute(height))
        let groupSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(height))
        let item = NSCollectionLayoutItem(layoutSize: itemSize)
        let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, repeatingSubitem: item, count: columns)
        group.interItemSpacing = .fixed(spacing)
        let layout = NSCollectionLayoutSection(group: group)
        layout.contentInsets = .init(top: 2, leading: horizontalInset, bottom: 14, trailing: horizontalInset)
        layout.interGroupSpacing = section.layout == .single ? 8 : 10
        if section.title != nil {
            let heading = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(38))
            layout.boundarySupplementaryItems = [NSCollectionLayoutBoundarySupplementaryItem(
                layoutSize: heading, elementKind: UICollectionView.elementKindSectionHeader, alignment: .top)]
        }
        return layout
    }

    func numberOfSections(in collectionView: UICollectionView) -> Int { sections.count }
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { sections[section].items.count }

    func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String,
                        at indexPath: IndexPath) -> UICollectionReusableView {
        let header = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: "Heading", for: indexPath)
        (header as? DirectoryHeader)?.title.text = sections[indexPath.section].title
        return header
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collection.dequeueReusableCell(withReuseIdentifier: "Card", for: indexPath)
        guard let card = cell as? DirectoryCardCell else { return cell }
        let item = sections[indexPath.section].items[indexPath.item]
        let epoch = owner
        card.onActivate = { [weak self] in
            guard let self, self.owner == epoch else { return }
            self.activate(item)
        }
        switch item {
        case .service(let service):
            card.configureService(service)
        case .app(let app):
            card.configureApp(app)
        case .action(let title, let icon, _):
            card.configureAction(title: title, symbol: icon, actionable: true)
        case .info(let title):
            card.configureAction(title: title, symbol: "magnifyingglass", actionable: false)
        }
        return card
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        activate(sections[indexPath.section].items[indexPath.item])
    }

    private func open(_ destination: AppDestination) {
        (navigationController as? CampusNavigationController)?.open(
            destination, environment: environment, sceneState: sceneState, tabBarRequest: tabBarRequest)
    }

    private func editFavorites() {
        let favorites = FavoritesController(repository: repository) { [weak self] in
            self?.presentedViewController?.dismiss(animated: true)
        }
        present(UINavigationController(rootViewController: favorites), animated: true)
    }

    private func activate(_ item: Item) {
        if case .info = item { return }
        search.resignFirstResponder()
        switch item {
        case .service(let service): open(.nativeService(service))
        case .app(let app): if let destination = AppDestination.service(app) { open(destination) }
        case .action(_, _, let command):
            switch command {
            case .classrooms(let query): open(.emptyClassrooms(query: query))
            case .shuttle(let campus):
                let page = CampusShuttleView(campus: campus ?? repository.campus, epoch: environment.session.requestEpoch) { [weak self] url in
                    self?.open(.web(url))
                }
                (navigationController as? CampusNavigationController)?.pushHosted(page, environment: environment,
                    sceneState: sceneState, tabBarRequest: tabBarRequest)
            case .bookings:
                let page = CampusListController()
                page.title = "研修室与场馆预约"
                let rows: [CampusListRow] = CampusBookingGuide.all.map { guide in
                    .text(guide.name, icon: "calendar.badge.plus", action: { [weak self] in self?.open(.web(guide.url)) })
                }
                page.apply(sections: [.init(footer: "进入学校办事大厅查看条件与可预约时段。预约需在学校页面确认。", rows: rows)],
                           refresh: nil, scrollActivity: nil)
                navigationController?.pushViewController(page, animated: true)
            case .guide(let url): open(.web(url))
            case .mathExams: environment.pendingActivityURL = MathExamPortal.route
            case .city(let query):
                (navigationController as? CampusNavigationController)?.pushHosted(
                    ShenyangLifeView(campus: repository.campus, search: query), environment: environment,
                    sceneState: sceneState, tabBarRequest: tabBarRequest)
            case .favorites: editFavorites()
            case .directory: setDirectory(true)
            case .clearFilters: clearFilters()
            case .smartSearch:
                if let url = URL(string: "https://so.neu.edu.cn/#/accessLogin?searchWord=\(keyword.urlFormEncoded)") { open(.web(url)) }
            case .retry: loadCatalog(force: true)
            }
        case .info: break
        }
    }

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
                        point: CGPoint) -> UIContextMenuConfiguration? {
        guard indexPaths.count == 1, let indexPath = indexPaths.first,
              sections.indices.contains(indexPath.section), sections[indexPath.section].items.indices.contains(indexPath.item),
              case .app(let app) = sections[indexPath.section].items[indexPath.item] else { return nil }
        let sessionEpoch = environment.session.requestEpoch
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self, self.environment.session.requestEpoch == sessionEpoch else { return nil }
            let favorite = self.repository.favorites.contains(app)
            return UIMenu(children: [UIAction(title: favorite ? "取消收藏" : "添加收藏",
                image: UIImage(systemName: favorite ? "star.slash" : "star")) { [weak self] _ in
                    guard let self, self.environment.session.requestEpoch == sessionEpoch else { return }
                    self.repository.favorites.toggle(app)
                    self.selectionFeedback?.selectionChanged()
                }])
        }
    }

    func updateSearchResults(for searchController: UISearchController) { render() }
    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) { render() }
    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) { searchBar.resignFirstResponder() }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let next = scrollView.contentOffset.y
        defer { offset = next }
        if scrollView.isDragging || scrollView.isDecelerating { scrollActivity?.moved(by: next - offset) }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { scrollActivity?.ended() }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { scrollActivity?.ended() }
    }
}

private final class DirectoryHeader: UICollectionReusableView {
    let title = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        title.font = AppTheme.font(.headline, weight: .bold)
        title.adjustsFontForContentSizeCategory = true
        title.numberOfLines = 0
        title.accessibilityTraits.insert(.header)
        title.translatesAutoresizingMaskIntoConstraints = false
        addSubview(title)
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            title.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            title.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            title.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)
        ])
    }

    required init?(coder: NSCoder) { nil }
}

private final class DirectoryCardCell: UICollectionViewCell {
    private let borderLayer = CALayer()
    private let artGlow = CAGradientLayer()
    private let art = CAShapeLayer()

    // Native service layout views
    private let serviceContainer = UIStackView()
    private let serviceIconBox = UIView()
    private let serviceIconView = UIImageView()
    private let serviceTitleLabel = UILabel()
    private let serviceDetailLabel = UILabel()

    // Portal app tile views
    private let appContainer = UIStackView()
    private let appIconBadge = CampusAppIconBadge(size: 42)
    private let appTitleLabel = UILabel()

    // Single-column action/info views
    private let actionContainer = UIStackView()
    private let actionBadgeView = UIImageView()
    private let actionTitleLabel = UILabel()
    private let actionChevron = UIImageView(image: UIImage(systemName: "chevron.right",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)))

    private var artwork: NativeCampusService?
    var onActivate: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .secondarySystemGroupedBackground
        contentView.layer.cornerRadius = 20
        contentView.layer.cornerCurve = .continuous
        contentView.clipsToBounds = true

        borderLayer.cornerRadius = 20
        borderLayer.cornerCurve = .continuous
        borderLayer.borderWidth = 0.5
        contentView.layer.addSublayer(borderLayer)

        artGlow.type = .radial
        artGlow.startPoint = CGPoint(x: 0.5, y: 0.5)
        artGlow.endPoint = CGPoint(x: 1.0, y: 1.0)
        artGlow.locations = [0, 1]
        contentView.layer.addSublayer(artGlow)

        art.fillColor = nil
        art.lineWidth = 1.15
        art.lineCap = .round
        art.lineJoin = .round
        contentView.layer.addSublayer(art)

        setUpServiceViews()
        setUpAppViews()
        setUpActionViews()

        isAccessibilityElement = true
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (cell: DirectoryCardCell, _) in
            cell.setNeedsLayout()
        }
    }

    required init?(coder: NSCoder) { nil }

    private func setUpServiceViews() {
        serviceIconBox.layer.cornerRadius = 9
        serviceIconBox.layer.cornerCurve = .continuous
        serviceIconBox.translatesAutoresizingMaskIntoConstraints = false
        serviceIconView.contentMode = .scaleAspectFit
        serviceIconView.translatesAutoresizingMaskIntoConstraints = false
        serviceIconBox.addSubview(serviceIconView)
        NSLayoutConstraint.activate([
            serviceIconBox.widthAnchor.constraint(equalToConstant: 30),
            serviceIconBox.heightAnchor.constraint(equalToConstant: 30),
            serviceIconView.centerXAnchor.constraint(equalTo: serviceIconBox.centerXAnchor),
            serviceIconView.centerYAnchor.constraint(equalTo: serviceIconBox.centerYAnchor),
            serviceIconView.widthAnchor.constraint(equalToConstant: 17),
            serviceIconView.heightAnchor.constraint(equalToConstant: 17)
        ])

        serviceTitleLabel.font = AppTheme.font(.subheadline, weight: .semibold)
        serviceTitleLabel.adjustsFontForContentSizeCategory = true
        serviceTitleLabel.numberOfLines = 1

        let topRow = UIStackView(arrangedSubviews: [serviceIconBox, serviceTitleLabel])
        topRow.alignment = .center
        topRow.spacing = 8

        serviceDetailLabel.font = AppTheme.font(.caption1, weight: .regular)
        serviceDetailLabel.adjustsFontForContentSizeCategory = true
        serviceDetailLabel.textColor = .secondaryLabel
        serviceDetailLabel.numberOfLines = 2

        serviceContainer.addArrangedSubview(topRow)
        serviceContainer.addArrangedSubview(serviceDetailLabel)
        serviceContainer.axis = .vertical
        serviceContainer.alignment = .leading
        serviceContainer.spacing = 8
        serviceContainer.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(serviceContainer)
        // This stack stays mounted when the same cell hosts a shorter action row.
        let serviceBottom = serviceContainer.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -11)
        serviceBottom.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            serviceContainer.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 13),
            serviceContainer.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 13),
            serviceContainer.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -11),
            serviceBottom
        ])
    }

    private func setUpAppViews() {
        appTitleLabel.font = AppTheme.font(.caption1, weight: .medium)
        appTitleLabel.adjustsFontForContentSizeCategory = true
        appTitleLabel.textAlignment = .center
        appTitleLabel.numberOfLines = 2

        appContainer.addArrangedSubview(appIconBadge)
        appContainer.addArrangedSubview(appTitleLabel)
        appContainer.axis = .vertical
        appContainer.alignment = .center
        appContainer.spacing = 6
        appContainer.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(appContainer)
        NSLayoutConstraint.activate([
            appContainer.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            appContainer.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            appContainer.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: 6),
            appContainer.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -6)
        ])
    }

    private func setUpActionViews() {
        actionBadgeView.contentMode = .scaleAspectFit
        actionBadgeView.widthAnchor.constraint(equalToConstant: 28).isActive = true
        actionBadgeView.heightAnchor.constraint(equalToConstant: 28).isActive = true

        actionTitleLabel.font = AppTheme.font(.subheadline, weight: .medium)
        actionTitleLabel.adjustsFontForContentSizeCategory = true
        actionTitleLabel.numberOfLines = 2

        actionChevron.tintColor = .tertiaryLabel
        actionChevron.setContentCompressionResistancePriority(.required, for: .horizontal)

        actionContainer.addArrangedSubview(actionBadgeView)
        actionContainer.addArrangedSubview(actionTitleLabel)
        actionContainer.addArrangedSubview(UIView())
        actionContainer.addArrangedSubview(actionChevron)
        actionContainer.alignment = .center
        actionContainer.spacing = 12
        actionContainer.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(actionContainer)
        // A hidden action stack can be wider than a compact app tile.
        let actionTrailing = actionContainer.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14)
        actionTrailing.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            actionContainer.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14),
            actionTrailing,
            actionContainer.centerYAnchor.constraint(equalTo: contentView.centerYAnchor)
        ])
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        appIconBadge.prepareForReuse()
        onActivate = nil
    }

    override func accessibilityActivate() -> Bool {
        guard accessibilityTraits.contains(.button), let onActivate else { return false }
        onActivate()
        return true
    }

    func configureService(_ service: NativeCampusService) {
        serviceContainer.isHidden = false
        appContainer.isHidden = true
        actionContainer.isHidden = true
        contentView.layer.cornerRadius = 20
        borderLayer.cornerRadius = 20

        let accessible = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        serviceTitleLabel.numberOfLines = accessible ? 0 : 1
        serviceDetailLabel.numberOfLines = accessible ? 0 : 2
        serviceTitleLabel.text = service.title
        serviceDetailLabel.text = service.subtitle
        serviceIconView.image = UIImage(systemName: service.symbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        artwork = service

        accessibilityIdentifier = "services.native." + service.rawValue
        accessibilityLabel = service.title
        accessibilityValue = service.subtitle
        accessibilityTraits = .button
        setNeedsLayout()
    }

    func configureApp(_ app: PortalApp) {
        serviceContainer.isHidden = true
        appContainer.isHidden = false
        actionContainer.isHidden = true
        contentView.layer.cornerRadius = 18
        borderLayer.cornerRadius = 18

        artwork = nil
        appTitleLabel.numberOfLines = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 0 : 2
        appTitleLabel.text = app.name
        appIconBadge.configure(app: app)

        accessibilityIdentifier = nil
        accessibilityLabel = app.name
        accessibilityValue = nil
        accessibilityTraits = .button
        setNeedsLayout()
    }

    func configureAction(title: String, symbol: String, actionable: Bool) {
        serviceContainer.isHidden = true
        appContainer.isHidden = true
        actionContainer.isHidden = false
        contentView.layer.cornerRadius = 16
        borderLayer.cornerRadius = 16

        artwork = nil
        actionTitleLabel.text = title
        actionTitleLabel.textColor = actionable ? .label : .secondaryLabel
        actionBadgeView.image = CampusSymbolBadge.image(symbol: symbol,
            tint: actionable ? nil : .secondaryLabel, traits: traitCollection)
        actionChevron.isHidden = !actionable

        accessibilityIdentifier = nil
        accessibilityLabel = title
        accessibilityValue = nil
        accessibilityTraits = actionable ? .button : .staticText
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let dark = traitCollection.userInterfaceStyle == .dark
        let tint = artwork.map { AppTheme.serviceTint(for: $0, traits: traitCollection) }
            ?? AppTheme.interactiveTint.resolvedColor(with: traitCollection)
        borderLayer.frame = contentView.bounds
        borderLayer.borderColor = UIColor.separator.withAlphaComponent(dark ? 0.25 : 0.16).cgColor

        serviceIconBox.backgroundColor = tint.withAlphaComponent(dark ? 0.20 : 0.11)
        serviceIconView.tintColor = tint

        if artwork != nil {
            artGlow.isHidden = false
            let glowSize: CGFloat = 128
            artGlow.frame = CGRect(
                x: contentView.bounds.width - glowSize * 0.72,
                y: contentView.bounds.height - glowSize * 0.65,
                width: glowSize,
                height: glowSize
            )
            let glowAlpha: CGFloat = traitCollection.accessibilityContrast == .high ? 0.04 : (dark ? 0.14 : 0.085)
            artGlow.colors = [tint.withAlphaComponent(glowAlpha).cgColor, tint.withAlphaComponent(0).cgColor]
            art.strokeColor = tint.withAlphaComponent(traitCollection.accessibilityContrast == .high ? 0.08 : (dark ? 0.22 : 0.14)).cgColor
            art.frame = contentView.bounds
            let rect = CGRect(x: max(0, contentView.bounds.width - 104), y: max(0, contentView.bounds.height - 76), width: 100, height: 74)
            art.path = artwork.map { NativeServiceCardArt(service: $0).path(in: rect) }
        } else {
            artGlow.isHidden = true
            art.path = nil
        }
        CATransaction.commit()
    }

    override var isHighlighted: Bool {
        didSet {
            let alpha: CGFloat = isHighlighted ? 0.80 : 1
            let scale: CGFloat = isHighlighted ? 0.975 : 1
            if UIAccessibility.isReduceMotionEnabled {
                contentView.alpha = alpha
            } else {
                UIView.animate(withDuration: 0.14, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                    self.contentView.alpha = alpha
                    self.transform = CGAffineTransform(scaleX: scale, y: scale)
                }
            }
        }
    }
}
