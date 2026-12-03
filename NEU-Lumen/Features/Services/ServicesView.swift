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

final class ServiceDirectoryController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate, UISearchBarDelegate {
    private enum Command { case favorites, directory, resetCategory, smartSearch, retry }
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
    private let search = UISearchBar()
    private let scope = UISegmentedControl(items: ["校园服务", "应用目录"])
    private let hotSearch = UIButton(type: .system)
    private let filters = UIButton(type: .system)
    private let edit = UIButton(type: .system)
    private lazy var tools = UIStackView(arrangedSubviews: [hotSearch, filters, edit])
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
    private var tapFeedback: UISelectionFeedbackGenerator?
    private var directory = false
    private var favoritesOnly = false
    private var category: String?
    private var offset: CGFloat = 0
    private var keyword: String { (search.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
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
        view.tintColor = AppTheme.tintColor
        search.placeholder = "搜索服务和应用"
        search.autocorrectionType = .no
        search.searchBarStyle = .minimal
        search.delegate = self
        scope.selectedSegmentIndex = 0
        scope.accessibilityIdentifier = "services.scope"
        scope.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.setDirectory(self.scope.selectedSegmentIndex == 1)
        }, for: .valueChanged)
        for (button, title) in [(hotSearch, "热搜"), (filters, "服务分类"), (edit, "管理收藏")] {
            var style = UIButton.Configuration.tinted()
            style.title = title
            style.titleLineBreakMode = .byWordWrapping
            button.configuration = style
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        }
        hotSearch.showsMenuAsPrimaryAction = true
        filters.showsMenuAsPrimaryAction = true
        edit.addAction(UIAction { [weak self] _ in self?.editFavorites() }, for: .primaryActionTriggered)
        tools.distribution = .fillEqually
        tools.spacing = 6
        let header = UIStackView(arrangedSubviews: [search, scope, tools])
        header.axis = .vertical
        header.spacing = 8
        header.directionalLayoutMargins = .init(top: 0, leading: 16, bottom: 8, trailing: 16)
        header.isLayoutMarginsRelativeArrangement = true
        header.translatesAutoresizingMaskIntoConstraints = false

        collection = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewCompositionalLayout { [weak self] index, environment in
            self?.layout(index, environment: environment)
        })
        collection.backgroundColor = .clear
        collection.alwaysBounceVertical = true
        collection.keyboardDismissMode = .interactive
        collection.dataSource = self
        collection.delegate = self
        collection.register(DirectoryCardCell.self, forCellWithReuseIdentifier: "Card")
        collection.register(DirectoryHeader.self, forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
                            withReuseIdentifier: "Heading")
        refresh.addAction(UIAction { [weak self] _ in self?.loadCatalog(force: true) }, for: .valueChanged)
        collection.refreshControl = refresh
        collection.translatesAutoresizingMaskIntoConstraints = false
        if #available(iOS 17.5, *) { tapFeedback = UISelectionFeedbackGenerator(view: collection) }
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

    private func setDirectory(_ enabled: Bool) {
        directory = enabled
        scope.selectedSegmentIndex = enabled ? 1 : 0
        if enabled {
            Task { [repository] in await repository.loadHotSearchIfNeeded() }
        } else {
            category = nil
            favoritesOnly = false
        }
        render()
    }

    private func render() {
        let word = keyword
        let listing = directory || !word.isEmpty
        scope.isHidden = !word.isEmpty
        tools.isHidden = !listing
        hotSearch.isHidden = !word.isEmpty || hotWords.isEmpty
        updateMenus()
        var display: [Section] = []
        if readingFailed {
            display.append(Section(layout: .single, items: [.action("应用目录更新失败，点按重试", "exclamationmark.triangle", .retry)]))
        }
        if !directory || !word.isEmpty {
            let services = NativeCampusService.allCases.filter {
                word.isEmpty || ($0.title + $0.subtitle).localizedCaseInsensitiveContains(word)
            }
            for group in word.isEmpty ? NativeCampusService.groups : ["服务"] {
                let rows = services.filter { !word.isEmpty || $0.group == group }.map(Item.service)
                if !rows.isEmpty { display.append(Section(title: group, layout: .service, items: rows)) }
            }
        }
        let favorites = favoriteIDs.compactMap { id in apps.first { $0.id == id } }
        if listing {
            let matches = ServiceCatalog(apps: favoritesOnly ? favorites : apps).filtered(query: word, category: category)
            let title = (category ?? (favoritesOnly ? "我的收藏" : "全部应用")) + "（\(matches.count)）"
            if matches.isEmpty {
                var items: [Item] = [.info(word.isEmpty ? "暂无可用应用" : "没有匹配「\(word)」的应用")]
                if category != nil { items.append(.action("在全部分类中查找", "magnifyingglass", .resetCategory)) }
                display.append(Section(title: title, layout: .single, items: items))
            } else { display.append(Section(title: title, layout: .app, items: matches.map(Item.app))) }
            if !word.isEmpty {
                display.append(Section(layout: .single, items: [.action("在智搜平台全校搜索", "sparkle.magnifyingglass", .smartSearch)]))
            }
        } else {
            if !favorites.isEmpty { display.append(Section(title: "常用应用", layout: .app, items: favorites.map(Item.app))) }
            display.append(Section(title: favorites.isEmpty ? "常用应用" : nil, layout: .single, items: [
                .action(favorites.isEmpty ? "添加常用应用" : "编辑常用应用", "star", .favorites),
                .action("浏览全部应用", "arrow.right", .directory)
            ]))
        }
        sections = display
        collection.collectionViewLayout.invalidateLayout()
        collection.reloadData()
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
            self?.category = nil
            self?.render()
        }]
        options += categories.map { group in
            UIAction(title: "\(group.name)（\(group.count)）", state: category == group.name ? .on : .off) { [weak self] _ in
                self?.category = group.name
                self?.render()
            }
        }
        let favorite = UIAction(title: "只看收藏", image: UIImage(systemName: "star"), state: favoritesOnly ? .on : .off) { [weak self] _ in
            self?.favoritesOnly.toggle()
            self?.render()
        }
        let reset = UIAction(title: "重置筛选") { [weak self] _ in
            self?.search.text = nil
            self?.favoritesOnly = false
            self?.category = nil
            self?.render()
        }
        filters.configuration?.title = category ?? "服务分类"
        filters.menu = UIMenu(children: [UIMenu(title: "服务分类", options: .singleSelection, children: options), favorite, reset])
    }

    private func layout(_ index: Int, environment: NSCollectionLayoutEnvironment) -> NSCollectionLayoutSection? {
        guard sections.indices.contains(index) else { return nil }
        let section = sections[index]
        let accessible = environment.traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let width = environment.container.effectiveContentSize.width - 32
        let columns: Int
        let height: CGFloat
        switch section.layout {
        case .single: columns = 1; height = accessible ? 88 : 52
        case .service: columns = accessible ? 1 : max(1, Int((width + 12) / 158)); height = accessible ? 148 : 96
        case .app: columns = accessible ? max(1, Int(width / 150)) : max(1, Int(width / 80)); height = accessible ? 126 : 92
        }
        let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(height))
        let item = NSCollectionLayoutItem(layoutSize: size)
        let group = NSCollectionLayoutGroup.horizontal(layoutSize: size, repeatingSubitem: item, count: columns)
        group.interItemSpacing = .fixed(10)
        let layout = NSCollectionLayoutSection(group: group)
        layout.contentInsets = .init(top: 2, leading: 16, bottom: 12, trailing: 16)
        layout.interGroupSpacing = 8
        if section.title != nil {
            let heading = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(40))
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
        case .service(let service): card.configure(title: service.title, detail: service.subtitle, symbol: service.symbol, artwork: service)
        case .app(let app): card.configure(title: app.name, symbol: "square.grid.2x2", app: app)
        case .action(let title, let icon, _): card.configure(title: title, symbol: icon)
        case .info(let title): card.configure(title: title, actionable: false)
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
        tapFeedback?.selectionChanged()
        search.resignFirstResponder()
        switch item {
        case .service(let service): open(.nativeService(service))
        case .app(let app): if let destination = AppDestination.service(app) { open(destination) }
        case .action(_, _, let command):
            switch command {
            case .favorites: editFavorites()
            case .directory: setDirectory(true)
            case .resetCategory: category = nil; render()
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
                }])
        }
    }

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
        title.font = .preferredFont(forTextStyle: .headline)
        title.adjustsFontForContentSizeCategory = true
        title.numberOfLines = 0
        title.accessibilityTraits.insert(.header)
        title.translatesAutoresizingMaskIntoConstraints = false
        addSubview(title)
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor),
            title.trailingAnchor.constraint(equalTo: trailingAnchor),
            title.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            title.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)
        ])
    }

    required init?(coder: NSCoder) { nil }
}

private final class DirectoryCardCell: UICollectionViewCell {
    private let icon = UIImageView()
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private let art = CAShapeLayer()
    private let row = UIStackView()
    private var artwork: NativeCampusService?
    private var iconTask: Task<Void, Never>?
    var onActivate: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .secondarySystemGroupedBackground
        contentView.layer.cornerRadius = 16
        contentView.clipsToBounds = true
        art.fillColor = nil
        art.lineWidth = 1.2
        art.lineCap = .round
        art.lineJoin = .round
        contentView.layer.addSublayer(art)
        icon.contentMode = .scaleAspectFit
        icon.tintColor = AppTheme.tintColor
        icon.widthAnchor.constraint(equalToConstant: 28).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 28).isActive = true
        for label in [titleLabel, detailLabel] {
            label.numberOfLines = 0
            label.adjustsFontForContentSizeCategory = true
        }
        titleLabel.font = .preferredFont(forTextStyle: .subheadline)
        detailLabel.font = .preferredFont(forTextStyle: .caption2)
        detailLabel.textColor = .secondaryLabel
        let labels = UIStackView(arrangedSubviews: [titleLabel, detailLabel])
        labels.axis = .vertical
        labels.spacing = 3
        row.addArrangedSubview(icon)
        row.addArrangedSubview(labels)
        row.alignment = .center
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            row.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -8),
            row.centerYAnchor.constraint(equalTo: contentView.centerYAnchor)
        ])
        isAccessibilityElement = true
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (cell: DirectoryCardCell, _) in
            cell.setNeedsLayout()
        }
    }

    required init?(coder: NSCoder) { nil }

    override func prepareForReuse() {
        super.prepareForReuse()
        iconTask?.cancel()
        onActivate = nil
    }

    override func accessibilityActivate() -> Bool {
        guard accessibilityTraits.contains(.button), let onActivate else { return false }
        onActivate()
        return true
    }

    func configure(title: String, detail: String? = nil, symbol: String? = nil, artwork: NativeCampusService? = nil,
                   app: PortalApp? = nil, actionable: Bool = true) {
        iconTask?.cancel()
        titleLabel.text = title
        detailLabel.text = detail
        detailLabel.isHidden = detail == nil
        icon.image = symbol.flatMap { UIImage(systemName: $0) }
        icon.isHidden = symbol == nil
        row.axis = (app != nil || artwork != nil) ? .vertical : .horizontal
        titleLabel.textAlignment = row.axis == .vertical ? .center : .natural
        detailLabel.textAlignment = .center
        titleLabel.numberOfLines = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 0 : 2
        self.artwork = artwork
        accessibilityIdentifier = artwork.map { "services.native." + $0.rawValue }
        accessibilityLabel = title
        accessibilityValue = detail
        accessibilityTraits = actionable ? .button : .staticText
        setNeedsLayout()
        if let app, let url = ServiceIconImage.resolve(app.iconUrl) {
            iconTask = Task { [weak self] in
                guard let image = await ServiceIconImage.load(url), !Task.isCancelled else { return }
                self?.icon.image = image
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let tint = traitCollection.userInterfaceStyle == .dark ? UIColor(red: 0.59, green: 0.69, blue: 0.95, alpha: 1) : AppTheme.tintColor
        art.strokeColor = tint.withAlphaComponent(traitCollection.accessibilityContrast == .high ? 0.07 : 0.16).cgColor
        art.frame = contentView.bounds
        let rect = CGRect(x: max(0, contentView.bounds.width - 116), y: max(0, contentView.bounds.height - 82), width: 112, height: 82)
        art.path = artwork.map { NativeServiceCardArt(service: $0).path(in: rect) }
    }

    override var isHighlighted: Bool {
        didSet {
            let alpha: CGFloat = isHighlighted ? 0.78 : 1
            if UIAccessibility.isReduceMotionEnabled { contentView.alpha = alpha }
            else { UIView.animate(withDuration: 0.14, delay: 0, options: .beginFromCurrentState) { self.contentView.alpha = alpha } }
        }
    }
}
