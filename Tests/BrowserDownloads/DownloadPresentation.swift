import Foundation
import Observation

// test_browser_downloads.py appends the production controller and cell methods.
// Record their outputs here. UIKit layout and actual reuse still need the simulator.
private struct NSDiffableDataSourceSnapshot<Section, Row> {
    var sections: [Section] = [], itemIdentifiers: [Row] = [], refreshed: [Row] = []
    mutating func appendSections(_ value: [Section]) { sections += value }
    mutating func appendItems(_ value: [Row]) { itemIdentifiers += value }
    mutating func reconfigureItems(_ value: [Row]) { refreshed += value }
}

private struct UIImage { let systemName: String }
private struct UIMenu { let children: [UIAction] }
private struct UIAction {
    enum Attributes { case destructive }
    let title: String, image: UIImage, attributes: Attributes?, perform: (UIAction) -> Void
    init(title: String, image: UIImage, attributes: Attributes? = nil, perform: @escaping (UIAction) -> Void) {
        self.title = title; self.image = image; self.attributes = attributes; self.perform = perform
    }
}

private enum AppTheme { case interactiveTint, systemOrange, secondaryLabel }
private struct Traits: OptionSet {
    let rawValue: Int
    static let staticText = Self(rawValue: 1), updatesFrequently = Self(rawValue: 2)
}
private final class Control {
    var text: String?, accessibilityLabel: String?, textColor: AppTheme?, image: UIImage?, menu: UIMenu?
    var accessibilityTraits: Traits = []
    var isHidden = false, isAnimating = false, progress: Float = 0
    func startAnimating() { isAnimating = true }
    func stopAnimating() { isAnimating = false }
    func resignFirstResponder() {}
}
private final class CardProbe {
    let name = Control(), icon = Control(), spinner = Control(), metadata = Control(), details = Control()
    let progress = Control(), status = Control(), failure = Control(), menu = Control()
    var accessibilityIdentifier: String?
}

@main @MainActor private final class ListProbe {
    private final class Store {
        var records: [BrowserDownloadRecord] = [], scope = UUID(), storageError: String?, accountKey: String? = "fixture"
        var cancelled: [UUID] = []
        func cancel(_ id: UUID) { cancelled.append(id) }
    }
    private final class Table {
        var result = NSDiffableDataSourceSnapshot<Section, Row>()
        func snapshot() -> NSDiffableDataSourceSnapshot<Section, Row> { result }
        func apply(_ next: NSDiffableDataSourceSnapshot<Section, Row>, animatingDifferences: Bool) { result = next }
        func itemIdentifier(for path: IndexPath) -> Row? { result.itemIdentifiers[path[0]] }
        func deselectRow(at path: IndexPath, animated: Bool) {}
        func setNeedsLayout() {}
        func dismiss(animated: Bool) {}
    }
    private typealias UITableView = Table
    private let store = Store(), tableView = Table(), search = Control(), summary = Control(), embedded = true
    private var data: Table? { tableView }
    private var presentedViewController: Table?, onClose: (() -> Void)?
    private var events: [String] = []
    private func updateFilters() { events.append("filters") }
    private func open(_ record: BrowserDownloadRecord, scope: UUID?, sharing: Bool) {
        if store.scope == scope { events.append(sharing ? "share" : "preview") }
    }
    private func confirmDeletion(_ record: BrowserDownloadRecord, scope: UUID) {
        if store.scope == scope { events.append("confirm") }
    }
    private var records: [UUID: BrowserDownloadRecord] = [:], displayedScope: UUID?, preview: URL?, storageError: String?
    private var hasAccount = false, fileType = "全部", sortByName = false

    static func main() {
        let probe = ListProbe()
        probe.exercise()
        if !probe.failures.isEmpty {
            for failure in probe.failures { print("FAIL: \(failure)") }
            exit(1)
        }
        print("PASS: download card state, menus, session changes, filtering and storage errors")
    }

    private var failures: [String] = []
    private func check(_ condition: Bool, _ message: String) {
        if !condition { failures.append(message) }
    }

    private func exercise() {
        let card = CardProbe()
        func render(_ file: BrowserDownloadRecord) {
            card.configure(file, category: category(file.filename), statusText: status(file), actions: actions(for: file))
        }
        var file = BrowserDownloadRecord(filename: "课程.pdf")
        store.records = [file]
        observeStore()
        render(file)
        check(card.spinner.isAnimating && card.icon.isHidden && card.progress.isHidden, "unknown size")
        check(card.menu.menu?.children.map(\.title) == ["取消下载", "删除"], "active menu")
        let cancel = card.menu.menu!.children[0]
        cancel.perform(cancel)
        file.totalBytes = 100
        for n in 0...100 {
            file.receivedBytes = Int64(n)
            render(file)
            check(card.status.text?.hasPrefix("\(n)%") == true, "wrong percent at \(n)/100")
            check(!card.progress.isHidden && !card.spinner.isAnimating && !card.icon.isHidden &&
                  card.progress.progress == Float(n) / 100, "known size at \(n)/100")
        }
        file.receivedBytes = Int64.max - 1
        file.totalBytes = Int64.max
        render(file)
        check(card.status.text?.hasPrefix("99%") == true, "rounded up before completion")
        file.totalBytes = 500
        render(file)
        check(card.status.text?.hasPrefix("100%") == true && card.progress.progress == 1, "clamp overshoot")
        file.totalBytes = nil
        render(file)
        check(card.spinner.isAnimating && card.progress.isHidden && card.progress.progress == 0, "back to unknown size")
        file.state = .failed
        file.failure = .network
        store.records = [file]
        observeStore()
        render(file)
        check(tableView.result.sections == [.incomplete, .info] && tableView.result.refreshed == [.download(file.id)],
              "same ID moved out of active downloads without refreshing its controls")
        check(!card.failure.isHidden && card.progress.isHidden && card.menu.menu?.children.map(\.title) == ["删除"], "failed")
        var saved = BrowserDownloadRecord(filename: "另一份.txt")
        saved.state = .completed
        saved.receivedBytes = 256
        saved.totalBytes = 256
        store.records = [saved]
        observeStore()
        render(saved)
        check(card.failure.isHidden && card.failure.text == nil && card.progress.isHidden &&
              card.progress.progress == 0 && !card.spinner.isAnimating, "reuse")
        check(card.menu.accessibilityLabel == "管理下载：另一份.txt" && card.details.accessibilityLabel?.contains("课程") == false, "stale accessibility")
        let old = card.menu.menu!
        check(old.children.map(\.title) == ["预览文件", "分享 / 存到“文件”", "删除"], "completed menu")
        observeStore()
        check(tableView.result.refreshed.isEmpty, "unchanged progress tick")
        store.scope = UUID()
        cancel.perform(cancel)
        old.children.forEach { $0.perform($0) }
        // A long press before the observation callback must not borrow the new session.
        actions(for: saved).children.forEach { $0.perform($0) }
        check(events.isEmpty, "stale menu accepted after scope change: \(events)")
        events.removeAll()
        observeStore()
        if tableView.result.refreshed.contains(.download(saved.id)) { render(saved) }
        card.menu.menu!.children.forEach { $0.perform($0) }
        check(store.cancelled == [file.id] && events == ["filters", "preview", "share", "confirm"], "same records after sign-in: \(events)")
        search.text = "找不到"
        fileType = "PDF"
        sortByName = true
        applySnapshot()
        check(tableView.result.itemIdentifiers == [.noResults, .help], "no matches")
        events.removeAll()
        tableView(tableView, didSelectRowAt: IndexPath(index: 0))
        check(tableView.result.itemIdentifiers == [.download(saved.id), .help] && !sortByName, "reset filters")
        let active = BrowserDownloadRecord(filename: "测试.PDF")
        store.records = [file, saved, active]
        observeStore()
        check(tableView.result.sections == [.downloading, .completed, .incomplete, .info] &&
              tableView.result.itemIdentifiers == [.download(active.id), .download(saved.id), .download(file.id), .help],
              "state group order")
        for index in tableView.result.itemIdentifiers.indices {
            tableView(tableView, didSelectRowAt: IndexPath(index: index))
        }
        check(events == ["filters", "preview"], "only completed rows open after clearing filters")
        fileType = "PDF"
        applySnapshot()
        check(tableView.result.itemIdentifiers == [.download(active.id), .download(file.id), .help] &&
              summary.text?.hasPrefix("PDF 2 项  ·  已保存 0 份") == true, "filter summary included a hidden file")
        clearFilters()
        store.records = [saved]
        store.storageError = "无法删除文件"
        observeStore()
        check(tableView.result.itemIdentifiers == [.storage, .download(saved.id), .help], "error hid usable records")
        store.records = []
        store.storageError = "无法读取下载记录"
        observeStore()
        check(tableView.result.itemIdentifiers == [.storage, .help] && summary.isHidden, "read error claimed no downloads")
        store.storageError = nil
        observeStore()
        check(tableView.result.itemIdentifiers == [.empty, .help], "empty after recovery")
    }
}
