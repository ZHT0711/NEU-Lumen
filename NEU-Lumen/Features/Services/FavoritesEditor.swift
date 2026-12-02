import Observation
import SwiftUI
import UIKit

struct FavoritesEditor: UIViewControllerRepresentable {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UINavigationController {
        let controller = FavoritesController(repository: environment.repository) { dismiss() }
        return UINavigationController(rootViewController: controller)
    }

    func updateUIViewController(_ navigation: UINavigationController, context: Context) {
        (navigation.viewControllers.first as? FavoritesController)?.onClose = { dismiss() }
    }
}

final class FavoritesController: UITableViewController, UISearchResultsUpdating {
    private enum Section: Int, CaseIterable { case count, favorites, catalog, reset }
    private static let countKey = "lumen.home.quickServiceCount"
    private let repository: PortalRepository
    private let count = UISegmentedControl(items: ["4 个", "8 个"])
    private let search = UISearchController(searchResultsController: nil)
    private var ids: [String] = []
    private var apps: [PortalApp] = []
    private var catalog: [PortalApp] = []
    var onClose: () -> Void

    init(repository: PortalRepository, onClose: @escaping () -> Void) {
        self.repository = repository
        self.onClose = onClose
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "编辑常用与收藏"
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.onClose() })
        search.searchBar.placeholder = "搜索可添加的服务"
        search.searchBar.autocorrectionType = .no
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        navigationItem.searchController = search
        definesPresentationContext = true
        count.selectedSegmentIndex = HomeQuickServiceCount.normalized(UserDefaults.standard.integer(forKey: Self.countKey)) == 8 ? 1 : 0
        count.accessibilityLabel = "首页显示数量"
        count.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            UserDefaults.standard.set(self.count.selectedSegmentIndex == 1 ? 8 : 4, forKey: Self.countKey)
        }, for: .valueChanged)
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "Favorite")
        tableView.allowsSelectionDuringEditing = true
        setEditing(true, animated: false)
        observe()
        Task { [repository] in _ = await repository.loadAppsIfNeeded() }
    }

    private func observe() {
        (ids, apps) = withObservationTracking { (repository.favorites.ids, repository.apps) } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        filterCatalog()
        tableView.reloadData()
    }

    private func filterCatalog() {
        let favorites = Set(ids)
        catalog = ServiceCatalog(apps: apps).filtered(query: search.searchBar.text ?? "", category: nil)
            .filter { !favorites.contains($0.id) }
    }

    func updateSearchResults(for searchController: UISearchController) {
        filterCatalog()
        tableView.reloadSections(IndexSet(integer: Section.catalog.rawValue), with: .none)
    }

    override func numberOfSections(in tableView: UITableView) -> Int { Section.allCases.count }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection index: Int) -> String? {
        switch Section(rawValue: index) {
        case .favorites: "我的收藏（\(ids.count)）"
        case .catalog: "添加服务"
        default: nil
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .favorites: ids.count
        case .catalog: catalog.count
        default: 1
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "Favorite", for: indexPath)
        cell.accessoryView = nil
        cell.selectionStyle = .none
        var value = UIListContentConfiguration.cell()
        value.textProperties.numberOfLines = 0
        switch Section(rawValue: indexPath.section) {
        case .count:
            value.text = "首页显示"
            cell.accessoryView = count
        case .favorites:
            let id = ids[indexPath.row]
            value.text = apps.first { $0.id == id }?.name ?? "暂不可用的服务"
        case .catalog:
            value.text = catalog[indexPath.row].name
            value.image = UIImage(systemName: "plus.circle.fill")
            value.imageProperties.tintColor = AppTheme.tintColor
            cell.selectionStyle = .default
        case .reset:
            value.text = "恢复默认常用应用"
            value.textProperties.color = AppTheme.tintColor
            cell.selectionStyle = .default
        case nil: break
        }
        cell.contentConfiguration = value
        return cell
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection index: Int) -> String? {
        index == Section.count.rawValue ? "拖动收藏右侧手柄排序，点击减号移除。首页按顺序显示所选数量的服务。" : nil
    }

    override func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool { isFavorite(indexPath) }
    override func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool { isFavorite(indexPath) }
    override func tableView(_ tableView: UITableView, shouldIndentWhileEditingRowAt indexPath: IndexPath) -> Bool { isFavorite(indexPath) }

    override func tableView(_ tableView: UITableView, commit editingStyle: UITableViewCell.EditingStyle, forRowAt indexPath: IndexPath) {
        if editingStyle == .delete, ids.indices.contains(indexPath.row) {
            repository.favorites.remove(id: ids[indexPath.row])
        }
    }

    override func tableView(_ tableView: UITableView, targetIndexPathForMoveFromRowAt source: IndexPath,
                            toProposedIndexPath proposed: IndexPath) -> IndexPath {
        if isFavorite(proposed) { return proposed }
        return IndexPath(row: proposed.section < source.section ? 0 : max(0, ids.count - 1), section: source.section)
    }

    override func tableView(_ tableView: UITableView, moveRowAt source: IndexPath, to destination: IndexPath) {
        guard ids == repository.favorites.ids, source != destination else { tableView.reloadData(); return }
        let offset = source.row < destination.row ? destination.row + 1 : destination.row
        repository.favorites.move(from: IndexSet(integer: source.row), to: offset)
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch Section(rawValue: indexPath.section) {
        case .catalog: if catalog.indices.contains(indexPath.row) { repository.favorites.toggle(catalog[indexPath.row]) }
        case .reset: repository.favorites.reset(apps: repository.apps)
        default: break
        }
    }

    private func isFavorite(_ indexPath: IndexPath) -> Bool { indexPath.section == Section.favorites.rawValue }
}
