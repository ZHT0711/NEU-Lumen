import Foundation
import Observation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// test_browser_downloads.py appends the production controller and cell methods.
// Record their outputs here. UIKit layout and actual reuse still need the simulator.
private struct NSDiffableDataSourceSnapshot<Section, Row> {
    var sections: [Section] = [], itemIdentifiers: [Row] = [], refreshed: [Row] = []
    var sectionIdentifiers: [Section] { sections }
    mutating func appendSections(_ value: [Section]) { sections += value }
    mutating func appendItems(_ value: [Row]) { itemIdentifiers += value }
    mutating func reconfigureItems(_ value: [Row]) { refreshed += value }
}

private struct UIImage { let systemName: String }
private typealias UIMenu = UIAction
private final class UIAction {
    enum Option { case destructive, singleSelection, on, off }
    let title: String, children: [UIAction], perform: (UIAction) -> Void
    init(title: String, image: UIImage? = nil, attributes: Option? = nil, state: Option = .off,
         perform: @escaping (UIAction) -> Void) {
        self.title = title; children = []; self.perform = perform
    }
    init(title: String = "", options: Option? = nil, children: [UIAction]) {
        self.title = title; self.children = children; perform = { _ in }
    }
    func choose() { perform(self) }
}
private struct UIAlertAction {
    enum Style { case cancel, destructive }
    let title: String, style: Style, handler: ((UIAlertAction) -> Void)?
}
private final class UIAlertController {
    enum Style { case alert }
    var actions: [UIAlertAction] = []
    init(title: String, message: String, preferredStyle: Style) {}
    func addAction(_ action: UIAlertAction) { actions.append(action) }
}
private protocol QLPreviewItem { var previewItemURL: URL? { get } }
private class UIViewController {
    var dismissed = false
    func dismiss(animated: Bool) { dismissed = true }
}
private final class QLPreviewController: UIViewController { weak var dataSource: AnyObject? }
private final class UIActivityViewController: UIViewController {
    let popoverPresentationController: Control? = Control()
    init(activityItems: [URL], applicationActivities: Any?) {}
}

private enum AppTheme { case interactiveTint, systemOrange, secondaryLabel }
private struct Traits: OptionSet {
    let rawValue: Int
    static let staticText = Self(rawValue: 1), updatesFrequently = Self(rawValue: 2)
}
private final class Control {
    enum State { case normal }
    var accessibilityValue: String?, sourceView: Control?, sourceRect = CGRect.zero, bounds = CGRect.zero
    func setImage(_ image: UIImage, for state: State) { self.image = image }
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
        var cancelled: [UUID] = [], deleted: [UUID] = []
        func cancel(_ id: UUID) { cancelled.append(id) }
        func delete(_ id: UUID) { deleted.append(id) }
        func previewURL(for id: UUID) -> URL? {
            guard records.contains(where: { $0.id == id && $0.state == .completed }) else { return nil }
            return FileManager.default.temporaryDirectory.appendingPathComponent(id.uuidString)
        }
    }
    private final class Table {
        var result = NSDiffableDataSourceSnapshot<Section, Row>()
        func snapshot() -> NSDiffableDataSourceSnapshot<Section, Row> { result }
        func apply(_ next: NSDiffableDataSourceSnapshot<Section, Row>, animatingDifferences: Bool) { result = next }
        func itemIdentifier(for path: IndexPath) -> Row? { result.itemIdentifiers[path[0]] }
        func deselectRow(at path: IndexPath, animated: Bool) {}
        func setNeedsLayout() {}
        // Download section title
    }
    private typealias UITableView = Table
    private let store = Store(), tableView = Table(), search = Control(), summary = Control(), embedded = true
    private var data: Table? { tableView }
    private var presentedViewController: UIViewController?, onClose: (() -> Void)?
    private var events: [String] = []
    private let filters = Control(), view = Control()
    private var confirmation: UIAlertAction?
    private func present(_ controller: QLPreviewController, animated: Bool) {
        presentedViewController = controller
        events.append("preview")
    }
    private func present(_ controller: UIActivityViewController, animated: Bool) {
        presentedViewController = controller
        events.append("share")
    }
    private func present(_ alert: UIAlertController, animated: Bool) {
        confirmation = alert.actions.first { $0.style == .destructive }
        events.append(confirmation == nil ? "error" : "confirm")
    }
    // Download view state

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
        updateFilters()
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
        old.children[0].choose()
        let quickLook = presentedViewController as! QLPreviewController
        let firstItem = previewController(quickLook, previewItemAt: 0)
        check(numberOfPreviewItems(in: quickLook) == 1 &&
              previewController(quickLook, previewItemAt: 0).previewItemURL == store.previewURL(for: saved.id),
              "active preview did not resolve file")
        old.children[0].choose()
        check(events == ["preview"], "a second tap replaced an active sheet")
        presentedViewController = nil
        events.removeAll()
        old.children[2].choose()
        let delayed = confirmation!
        check(events == ["confirm"] && store.deleted.isEmpty, "deletion must wait for confirmation")
        events.removeAll()
        let oldFilters = filters.menu!.children
        observeStore()
        check(tableView.result.refreshed.isEmpty, "unchanged progress tick")
        store.scope = UUID()
        check(numberOfPreviewItems(in: quickLook) == 0 && previewController(quickLook, previewItemAt: 0).previewItemURL == nil,
              "Quick Look returned old account file before observation callback")
        delayed.handler?(delayed)
        check(store.deleted.isEmpty, "old confirmation deleted after account switch")
        cancel.perform(cancel)
        old.children.forEach { $0.perform($0) }
        // A long press before the observation callback must not borrow the new session.
        actions(for: saved).children.forEach { $0.perform($0) }
        check(events.isEmpty, "stale menu accepted after scope change: \(events)")
        events.removeAll()
        observeStore()
        if tableView.result.refreshed.contains(.download(saved.id)) { render(saved) }
        check(firstItem.previewItemURL == nil && quickLook.dataSource == nil, "old Quick Look item retained a file after sign-in")
        card.menu.menu!.children.forEach { $0.perform($0); presentedViewController = nil }
        check(numberOfPreviewItems(in: quickLook) == 0 && previewController(quickLook, previewItemAt: 0).previewItemURL == nil,
              "previous Quick Look controller gained access to the new account")
        check(store.cancelled == [file.id] && events == ["preview", "share", "confirm"], "same records after sign-in: \(events)")
        oldFilters[0].children[1].choose()
        oldFilters[1].choose()
        check(fileType == "全部" && !sortByName, "old filter/sort menu changed new session")
        search.text = "找不到"
        filters.menu!.children[0].children[1].choose()
        filters.menu!.children[1].choose()
        oldFilters[2].choose()
        check(search.text == "找不到" && fileType == "PDF" && sortByName, "old reset removed new filters")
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
        check(events == ["preview"], "only completed rows open after clearing filters")
        let activeSheet = presentedViewController as! QLPreviewController
        let activeItem = previewController(activeSheet, previewItemAt: 0)
        store.records = [file, active]
        observeStore()
        check(activeSheet.dismissed && activeSheet.dataSource == nil && activeItem.previewItemURL == nil &&
              numberOfPreviewItems(in: activeSheet) == 0, "a deleted download remained available in Quick Look")
        presentedViewController = nil
        store.records = [file, saved, active]
        observeStore()
        view.bounds = CGRect(x: 12, y: 8, width: 640, height: 480)
        actions(for: saved).children[1].choose()
        let share = presentedViewController as! UIActivityViewController
        let popover = share.popoverPresentationController
        check(popover?.sourceView === view && popover?.sourceRect == CGRect(x: 332, y: 248, width: 1, height: 1),
              "share popover was not anchored to the center of the download view")
        store.records = [file, active]
        observeStore()
        check(share.dismissed, "a share sheet remained open after file deletion")
        presentedViewController = nil
        store.records = [file, saved, active]
        observeStore()
        search.text = "missing"
        let lastSection = tableView.result.sections.count - 1
        check(tableView.tableView(tableView, titleForHeaderInSection: lastSection) == "文件存储", "missing section header")
        applySnapshot()
        check(tableView.tableView(tableView, titleForHeaderInSection: lastSection) == nil &&
              tableView.tableView(tableView, titleForHeaderInSection: -1) == nil, "stale header after filtering")
        store.scope = UUID()
        tableView(tableView, didSelectRowAt: IndexPath(index: 0))
        check(tableView.result.itemIdentifiers == [.noResults, .help], "a stale filter tap redisplayed the old account")
        observeStore()
        fileType = "PDF"
        applySnapshot()
        check(tableView.result.itemIdentifiers == [.download(active.id), .download(file.id), .help] &&
              summary.text?.hasPrefix("PDF 2 项  ·  已保存 0 份") == true, "filter summary included a hidden file")
        var renamed = active
        renamed.filename = "测试.txt"
        renamed.receivedBytes = 29
        renamed.totalBytes = 100
        store.records = [file, saved, renamed]
        observeStore()
        check(tableView.result.itemIdentifiers == [.download(file.id), .help] && tableView.result.refreshed.isEmpty,
              "renamed hidden file reconfigured a missing row")
        renamed.filename = "测试.PDF"
        store.records = [file, saved, renamed]
        observeStore()
        render(renamed)
        check(tableView.result.refreshed.isEmpty && tableView.result.itemIdentifiers.first == .download(active.id) &&
              card.status.text?.hasPrefix("29%") == true, "re-entering filter lost progress")
        renamed.state = .completed
        renamed.receivedBytes = 100
        store.records = [file, saved, renamed]
        observeStore()
        render(renamed)
        check(tableView.result.refreshed == [.download(active.id)] && tableView.result.sections == [.completed, .incomplete, .info] &&
              summary.text?.hasPrefix("PDF 2 项  ·  已保存 1 份") == true && card.progress.isHidden &&
              !card.spinner.isAnimating && !card.details.accessibilityTraits.contains(.updatesFrequently), "filtered completion")
        events.removeAll()
        store.records = [file, saved]
        card.menu.menu!.children[0].choose()
        check(events == ["error"], "current account unavailable file should show an error")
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
