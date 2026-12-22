import Observation
import QuickLook
import SwiftUI
import UIKit

/// Tracks the active account at the application root.
@MainActor
struct BrowserDownloadCoordinator: View {
    @Environment(AppEnvironment.self) private var environment

    private struct Identity: Equatable {
        let account: String?
        let epoch: UUID
    }

    private var identity: Identity {
        let session = environment.session
        let account: String?
        if session.phase == .loggedIn, let user = session.user {
            let value = user.sid.isEmpty ? user.uid : user.sid
            account = value.isEmpty ? nil : value
        } else { account = nil }
        return Identity(account: account, epoch: session.requestEpoch)
    }

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .onChange(of: identity, initial: true) { _, value in
                BrowserDownloadStore.shared.activate(account: value.account, epoch: value.epoch)
            }
            .accessibilityHidden(true)
    }
}

@MainActor
struct BrowserDownloadsView: UIViewControllerRepresentable {
    let store: BrowserDownloadStore
    var embedded = false
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIViewController {
        let controller = BrowserDownloadsController(store: store, embedded: embedded)
        controller.onClose = { dismiss() }
        if embedded { return controller }
        return UINavigationController(rootViewController: controller)
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {
        let page = (controller as? UINavigationController)?.viewControllers.first ?? controller
        (page as? BrowserDownloadsController)?.onClose = { dismiss() }
    }
}

final class BrowserDownloadsController: UITableViewController, UISearchBarDelegate, QLPreviewControllerDataSource {
    private final class PreviewItem: NSObject, QLPreviewItem {
        private(set) var previewItemURL: URL?
        init(_ url: URL?) { previewItemURL = url }
        func invalidate() { previewItemURL = nil }
    }

    private enum Section: String, Hashable {
        case status = "", downloading = "正在下载", completed = "已完成", incomplete = "未完成", info = "文件存储"
    }

    private enum Row: Hashable {
        case download(UUID), storage, empty, noResults, help
    }

    private final class DataSource: UITableViewDiffableDataSource<Section, Row> {
        override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
            let sections = snapshot().sectionIdentifiers
            guard sections.indices.contains(section) else { return nil }
            let name = sections[section].rawValue
            return name.isEmpty ? nil : name
        }
    }

    private let store: BrowserDownloadStore
    private let embedded: Bool
    private let search = UISearchBar()
    private let filters = UIButton(type: .system)
    private let summary = UILabel()
    private var data: DataSource?
    private var records: [UUID: BrowserDownloadRecord] = [:]
    private var storageError: String?
    private var hasAccount = false
    private var fileType = "全部"
    private var sortByName = false
    private var preview: PreviewItem?
    private weak var fileSheet: UIViewController?
    private var presentedFileID: UUID?
    private var displayedScope: UUID?
    var onClose: (() -> Void)?

    init(store: BrowserDownloadStore, embedded: Bool) {
        self.store = store
        self.embedded = embedded
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { nil }

    override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        guard !(cell is BrowserDownloadCell) else { return }
        AppTheme.styleSectionRow(cell, in: tableView, at: indexPath)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "下载中心"
        navigationItem.largeTitleDisplayMode = .never
        if !embedded {
            navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.onClose?() })
        }
        tableView.keyboardDismissMode = .interactive
        tableView.separatorStyle = .none
        tableView.estimatedRowHeight = 122
        tableView.sectionHeaderTopPadding = 4
        tableView.tintColor = AppTheme.interactiveTint
        tableView.register(BrowserDownloadCell.self, forCellReuseIdentifier: "File")
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "Download")
        data = DataSource(tableView: tableView) { [weak self] table, index, row in
            self?.cell(for: row, table: table, index: index)
        }
        buildSearch()
        observeStore()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let header = tableView.tableHeaderView, tableView.bounds.width > 0 else { return }
        let width = tableView.bounds.width
        let fit = header.systemLayoutSizeFitting(CGSize(width: width, height: 0),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        let size = CGSize(width: width, height: ceil(fit.height))
        guard header.frame.size != size else { return }
        header.frame.size = size
        tableView.tableHeaderView = header
    }

    private func buildSearch() {
        search.placeholder = "搜索文件名"
        search.autocorrectionType = .no
        search.searchBarStyle = .minimal
        search.delegate = self
        filters.accessibilityLabel = "筛选与排序"
        filters.showsMenuAsPrimaryAction = true
        filters.widthAnchor.constraint(equalToConstant: 44).isActive = true
        filters.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        let row = UIStackView(arrangedSubviews: [search, filters])
        summary.font = AppTheme.font(.subheadline, weight: .medium, monospacedDigits: true)
        summary.adjustsFontForContentSizeCategory = true
        summary.numberOfLines = 0
        summary.textColor = .secondaryLabel
        let header = UIStackView(arrangedSubviews: [row, summary])
        header.axis = .vertical
        header.spacing = 6
        header.isLayoutMarginsRelativeArrangement = true
        header.directionalLayoutMargins = .init(top: 4, leading: 16, bottom: 10, trailing: 16)
        header.frame = CGRect(x: 0, y: 0, width: tableView.bounds.width, height: 84)
        tableView.tableHeaderView = header
        updateFilters()
    }

    private func observeStore() {
        let (downloads, scope, error, account) = withObservationTracking {
            (store.records, store.scope, store.storageError, store.accountKey)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeStore() }
        }
        let scopeChanged = displayedScope != scope
        if displayedScope != nil, scopeChanged {
            invalidateFilePresentation()
            presentedViewController?.dismiss(animated: false)
            search.text = nil
            fileType = "全部"
            sortByName = false
            updateFilters()
            if !embedded { onClose?() }
        } else if let id = presentedFileID, !downloads.contains(where: { $0.id == id && $0.state == .completed }) {
            // Another download list may delete the file while a sheet is open here.
            let sheet = fileSheet
            invalidateFilePresentation()
            if presentedViewController === sheet { sheet?.dismiss(animated: false) }
        }
        displayedScope = scope
        let previous = records
        records = Dictionary(uniqueKeysWithValues: downloads.map { ($0.id, $0) })
        storageError = error
        hasAccount = account != nil
        // A fresh login can restore identical records. Their button actions still capture the old scope.
        applySnapshot(reconfiguring: downloads.filter { scopeChanged || previous[$0.id] != $0 }.map { .download($0.id) })
    }

    private func applySnapshot(reconfiguring changed: [Row] = []) {
        guard displayedScope == store.scope, let data else { return }
        let query = (search.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let visible = records.values.filter { record in
            (query.isEmpty || record.filename.localizedStandardContains(query)) &&
                (fileType == "全部" || category(record.filename) == fileType)
        }.sorted {
            if sortByName {
                let order = $0.filename.localizedStandardCompare($1.filename)
                if order != .orderedSame { return order == .orderedAscending }
            }
            if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
            return $0.id.uuidString < $1.id.uuidString
        }
        var snapshot = NSDiffableDataSourceSnapshot<Section, Row>()
        let completed = visible.filter { $0.state == .completed }
        let bytes = completed.reduce(Int64(0)) { sum, file in
            let size = sum.addingReportingOverflow(max(0, file.receivedBytes))
            return size.overflow ? .max : size.partialValue
        }
        let scope = fileType == "全部" ? "共" : fileType
        summary.text = "\(scope) \(visible.count) 项  ·  已保存 \(completed.count) 份  ·  \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))"
        summary.isHidden = records.isEmpty
        tableView.setNeedsLayout()
        var messages: [Row] = storageError == nil ? [] : [.storage]
        if records.isEmpty {
            if storageError == nil { messages.append(.empty) }
        } else if visible.isEmpty { messages.append(.noResults) }
        if !messages.isEmpty { snapshot.appendSections([.status]); snapshot.appendItems(messages) }
        let groups: [(Section, [BrowserDownloadRecord.State])] = [
            (.downloading, [.downloading]), (.completed, [.completed]), (.incomplete, [.failed, .cancelled, .interrupted])
        ]
        for (section, states) in groups {
            let rows = visible.filter { states.contains($0.state) }.map { Row.download($0.id) }
            if !rows.isEmpty { snapshot.appendSections([section]); snapshot.appendItems(rows) }
        }
        snapshot.appendSections([.info])
        snapshot.appendItems([.help])
        let currentRows = Set(data.snapshot().itemIdentifiers)
        let nextRows = Set(snapshot.itemIdentifiers)
        snapshot.reconfigureItems((changed + [.storage, .empty]).filter { currentRows.contains($0) && nextRows.contains($0) })
        data.apply(snapshot, animatingDifferences: false)
    }

    private func updateFilters() {
        let scope = store.scope
        filters.accessibilityValue = fileType
        filters.setImage(UIImage(systemName: fileType == "全部" && !sortByName ?
            "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill"), for: .normal)
        let types = ["全部", "PDF", "图片", "文档", "其他"].map { type in
            UIAction(title: type, state: fileType == type ? .on : .off) { [weak self] _ in
                guard self?.store.scope == scope else { return }
                self?.fileType = type
                self?.updateFilters()
                self?.applySnapshot()
            }
        }
        let sort = UIAction(title: "按文件名排序", state: sortByName ? .on : .off) { [weak self] _ in
            guard self?.store.scope == scope else { return }
            self?.sortByName.toggle()
            self?.updateFilters()
            self?.applySnapshot()
        }
        let reset = UIAction(title: "重置筛选") { [weak self] _ in
            guard self?.store.scope == scope else { return }
            self?.clearFilters()
        }
        filters.menu = UIMenu(children: [UIMenu(title: "文件类型", options: .singleSelection, children: types), sort, reset])
    }

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) { applySnapshot() }
    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) { searchBar.resignFirstResponder() }

    private func category(_ name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "pdf": "PDF"
        case "png", "jpg", "jpeg", "gif", "heic", "webp", "tiff": "图片"
        case "doc", "docx", "xls", "xlsx", "ppt", "pptx", "csv", "txt", "md": "文档"
        default: "其他"
        }
    }

    private func cell(for row: Row, table: UITableView, index: IndexPath) -> UITableViewCell {
        if case .download(let id) = row, let record = records[id],
           let card = table.dequeueReusableCell(withIdentifier: "File", for: index) as? BrowserDownloadCell {
            card.configure(record, category: category(record.filename), statusText: status(record), actions: actions(for: record))
            return card
        }
        let cell = table.dequeueReusableCell(withIdentifier: "Download", for: index)
        var value = UIListContentConfiguration.subtitleCell()
        value.textProperties.numberOfLines = 0
        value.secondaryTextProperties.numberOfLines = 0
        cell.accessoryView = nil
        cell.selectionStyle = .none
        cell.accessibilityIdentifier = nil
        switch row {
        case .download: break
        case .empty:
            value.text = "暂无下载"
            value.secondaryText = hasAccount ? "网页附件和原始 PDF 将保存在这里。" : "登录后可查看当前账号的下载。"
            value.image = UIImage(systemName: "arrow.down.circle")
        case .storage:
            value.text = storageError
            value.textProperties.color = .systemOrange
            value.image = UIImage(systemName: "exclamationmark.triangle")
        case .noResults:
            value.text = "没有匹配的文件"
            value.secondaryText = "轻点以清空搜索和筛选条件"
            value.image = UIImage(systemName: "magnifyingglass")
            cell.selectionStyle = .default
        case .help:
            value.image = UIImage(systemName: "lock.shield")
            value.text = "仅在本机保存"
            value.secondaryText = "文件仅对当前账号可见并保存在本机。关闭网页不会主动取消下载。应用被系统挂起时，下载可能中断，可回原网页重新下载。"
        }
        cell.contentConfiguration = value
        return cell
    }

    private func actions(for record: BrowserDownloadRecord) -> UIMenu {
        guard let scope = displayedScope, scope == store.scope else { return UIMenu(children: []) }
        var choices: [UIAction] = []
        if record.state == .downloading {
            choices.append(UIAction(title: "取消下载", image: UIImage(systemName: "xmark.circle")) { [weak self] _ in
                guard let self, self.store.scope == scope else { return }
                self.store.cancel(record.id)
            })
        }
        if record.state == .completed {
            choices.append(UIAction(title: "预览文件", image: UIImage(systemName: "eye")) { [weak self] _ in
                self?.open(record, scope: scope, sharing: false)
            })
            choices.append(UIAction(title: "分享 / 存到“文件”", image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
                self?.open(record, scope: scope, sharing: true)
            })
        }
        choices.append(UIAction(title: "删除", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
            self?.confirmDeletion(record, scope: scope)
        })
        return UIMenu(children: choices)
    }

    override func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath,
                            point: CGPoint) -> UIContextMenuConfiguration? {
        guard case .download(let id)? = data?.itemIdentifier(for: indexPath), let record = records[id] else { return nil }
        let menu = actions(for: record)
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
    }

    private func clearFilters() {
        search.text = nil
        search.resignFirstResponder()
        fileType = "全部"
        sortByName = false
        updateFilters()
        applySnapshot()
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard displayedScope == store.scope else { return }
        if data?.itemIdentifier(for: indexPath) == .noResults {
            clearFilters()
            return
        }
        guard case .download(let id)? = data?.itemIdentifier(for: indexPath),
              let record = records[id], record.state == .completed else { return }
        open(record, scope: displayedScope, sharing: false)
    }

    private func status(_ record: BrowserDownloadRecord) -> String {
        let bytes = ByteCountFormatter.string(fromByteCount: record.receivedBytes, countStyle: .file)
        switch record.state {
        case .downloading:
            guard let total = record.totalBytes, total > 0 else { return "已下载 \(bytes)" }
            // Floor the exact ratio without rounding down 29/100 or overflowing on large byte counts.
            let received = min(total, max(0, record.receivedBytes))
            let percent = total.dividingFullWidth(received.multipliedFullWidth(by: 100)).quotient
            return "\(percent)%  ·  \(bytes) / \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))"
        case .completed: return "已完成 · \(bytes)"
        case .failed: return "下载失败 · \(bytes)"
        case .cancelled: return "已取消 · \(bytes)"
        case .interrupted: return "已中断 · 请回原网页重新下载"
        }
    }

    private func confirmDeletion(_ record: BrowserDownloadRecord, scope: UUID) {
        guard store.scope == scope, presentedViewController == nil else { return }
        let alert = UIAlertController(title: "删除这条下载及其本机文件？", message: record.filename, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel, handler: nil))
        alert.addAction(UIAlertAction(title: "删除下载", style: .destructive) { [weak self] _ in
            guard let self, self.store.scope == scope else { return }
            self.store.delete(record.id)
        })
        present(alert, animated: true)
    }

    private func open(_ record: BrowserDownloadRecord, scope: UUID?, sharing: Bool) {
        guard scope == store.scope, presentedViewController == nil else { return }
        invalidateFilePresentation()
        guard let url = store.previewURL(for: record.id) else {
            let alert = UIAlertController(title: "无法打开文件", message: "文件已不存在或暂时无法读取，请稍后重试。", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .cancel, handler: nil))
            present(alert, animated: true)
            return
        }
        presentedFileID = record.id
        if sharing {
            let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            fileSheet = sheet
            sheet.popoverPresentationController?.sourceView = view
            sheet.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            present(sheet, animated: true)
        } else {
            let controller = QLPreviewController()
            preview = PreviewItem(url)
            fileSheet = controller
            controller.dataSource = self
            present(controller, animated: true)
        }
    }

    private func invalidateFilePresentation() {
        preview?.invalidate()
        preview = nil
        (fileSheet as? QLPreviewController)?.dataSource = nil
        fileSheet = nil
        presentedFileID = nil
    }

    // Quick Look can ask before an observation callback, or after another preview has opened.
    private func currentPreview(in controller: QLPreviewController) -> PreviewItem? {
        guard controller === fileSheet, displayedScope == store.scope, let id = presentedFileID,
              store.records.contains(where: { $0.id == id && $0.state == .completed }) else { return nil }
        return preview
    }

    func numberOfPreviewItems(in controller: QLPreviewController) -> Int { currentPreview(in: controller) == nil ? 0 : 1 }

    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
        guard index == 0, let item = currentPreview(in: controller) else { return PreviewItem(nil) }
        return item
    }
}
