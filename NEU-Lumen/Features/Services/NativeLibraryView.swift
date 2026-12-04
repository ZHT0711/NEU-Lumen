import SwiftUI
import UIKit

struct CampusPhoneRow: View {
    let entry: CampusPhoneEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(entry.office.isEmpty ? entry.department : entry.office).font(.headline)
            if !entry.office.isEmpty, !entry.department.isEmpty, entry.department != entry.office {
                Text(entry.department).font(.subheadline).foregroundStyle(.secondary)
            }
            if !entry.address.isEmpty {
                Label(entry.address, systemImage: "mappin.and.ellipse")
                    .font(.subheadline).foregroundStyle(.secondary).textSelection(.enabled)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { phoneText.fixedSize(horizontal: true, vertical: false); actions }
                VStack(alignment: .leading, spacing: 0) { phoneText; actions }
            }
        }
        .padding(.vertical, 8)
    }

    private var phoneText: some View {
        Text(entry.phone.isEmpty ? "未提供电话" : entry.phone)
            .font(.subheadline.monospacedDigit())
            .foregroundStyle(entry.phone.isEmpty ? Color.secondary : Color.primary)
            .textSelection(.enabled)
    }

    private var actions: some View {
        HStack(spacing: 4) {
            Spacer(minLength: 0)
            let numbers = entry.dialNumbers
            if numbers.count == 1, let number = numbers.first, let url = URL(string: "tel:" + number) {
                Link(destination: url) { actionIcon("phone.fill") }
                    .accessibilityLabel("拨打\(number)")
            } else if !numbers.isEmpty {
                Menu {
                    ForEach(numbers, id: \.self) { number in
                        if let url = URL(string: "tel:" + number) { Link(number, destination: url) }
                    }
                } label: { actionIcon("phone.fill") }
                .accessibilityLabel("选择要拨打的电话")
            }
            ShareLink(item: entry.shareText) { actionIcon("square.and.arrow.up") }
                .accessibilityLabel("分享办公联系方式")
        }
        .buttonStyle(.borderless)
    }

    private func actionIcon(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.subheadline.weight(.semibold))
            .frame(width: 44, height: 44)
            .background(Color.accentColor.opacity(0.09), in: Circle())
            .contentShape(Circle())
    }
}

struct NativeLibraryView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var destination: LibraryEntry?

    var body: some View {
        LibraryTable(catalog: NativeCampusService.library.entryURL(apps: environment.repository.apps)) { destination = $0 }
            .navigationDestination(item: $destination) { entry in
                PortalWebViewScreen(url: entry.url, nativeService: entry.usesNativeForm ? .library : nil)
            }
    }
}

private struct LibraryEntry: Hashable {
    let title: String
    var detail: String? = nil
    let symbol: String
    let url: URL
    var usesNativeForm = false
}

private struct LibraryTable: UIViewControllerRepresentable {
    let catalog: URL
    let open: (LibraryEntry) -> Void

    func makeUIViewController(context: Context) -> LibraryTableController {
        LibraryTableController(catalog: catalog, open: open)
    }

    func updateUIViewController(_ controller: LibraryTableController, context: Context) {
        controller.catalog = catalog
        controller.open = open
    }
}

private final class LibraryTableController: UITableViewController {
    var catalog: URL
    var open: (LibraryEntry) -> Void

    init(catalog: URL, open: @escaping (LibraryEntry) -> Void) {
        self.catalog = catalog
        self.open = open
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { nil }

    override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        AppTheme.styleSectionRow(cell, in: tableView, at: indexPath)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "LibraryEntry")
    }

    private var sections: [[LibraryEntry]] {
        [[
            LibraryEntry(title: "馆藏书刊检索", detail: "书名、作者、索书号与馆藏复本", symbol: "magnifyingglass",
                         url: URL(string: "http://210.30.202.58:8991/F/-?func=find-b-0")!, usesNativeForm: true),
            LibraryEntry(title: "我的借阅与续借", detail: "借阅记录、归还日期与续借操作", symbol: "book.closed",
                         url: catalog, usesNativeForm: true)
        ], [
            LibraryEntry(title: "新生入馆与借阅指南", symbol: "person.crop.rectangle",
                         url: URL(string: "http://www.lib.neu.edu.cn/page/jygz/")!),
            LibraryEntry(title: "电子资源导航", symbol: "books.vertical",
                         url: URL(string: "http://www.lib.neu.edu.cn/page/zy/gd/")!),
            LibraryEntry(title: "图书馆公告与开放安排", symbol: "building.columns",
                         url: URL(string: "http://www.lib.neu.edu.cn/")!)
        ]]
    }

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].count }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? "查询与借阅" : "读者服务"
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        section == 1 ? "馆藏与借阅数据来自学校图书馆，续借结果以学校返回为准。" : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let entry = sections[indexPath.section][indexPath.row]
        let cell = tableView.dequeueReusableCell(withIdentifier: "LibraryEntry", for: indexPath)
        var content = UIListContentConfiguration.subtitleCell()
        content.text = entry.title
        content.secondaryText = entry.detail
        content.image = UIImage(systemName: entry.symbol)
        content.imageProperties.tintColor = AppTheme.tintColor
        content.secondaryTextProperties.numberOfLines = 0
        content.directionalLayoutMargins = .init(top: 13, leading: 16, bottom: 13, trailing: 16)
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        open(sections[indexPath.section][indexPath.row])
    }
}

struct NativeTelephoneView: View {
    let active: Bool
    @Binding var browser: PortalBrowser?
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.scenePhase) private var scenePhase
    @State private var showWebsite = false
    private let entryURL = NativeCampusService.telephone.fallbackURL

    var body: some View {
        Group {
            if let browser {
                directory(browser)
            } else {
                LoadingView(text: "正在加载电话簿…")
            }
        }
        .task(id: active ? environment.session.requestEpoch : nil) {
            guard active else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            let directoryBrowser = browser ?? PortalBrowser()
            browser = directoryBrowser
            await directoryBrowser.start(entryURL, client: environment.session.client, session: environment.session, service: .telephone)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active, let browser { Task { await browser.saveSession() } }
        }
        .onChange(of: environment.session.networkRevision) { _, _ in
            if let browser { Task { await browser.recoverAfterNetworkChange() } }
        }
    }

    private func directory(_ browser: PortalBrowser) -> some View {
        let source = browser.currentURL.map { WebVPN.unwrap($0) ?? $0 }
        let native = source.map(NativeCampusService.telephone.allowsNativeDocument) == true
        let webVisible = showWebsite || (source != nil && !native && !browser.isLoading)
        return VStack(spacing: 0) {
            if webVisible {
                HStack {
                    if native {
                        Button("返回原生电话簿", systemImage: "list.bullet") { showWebsite = false }
                    }
                    Spacer()
                    Button("重新加载", systemImage: "arrow.clockwise") { browser.reload() }
                        .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
                }
                .font(.subheadline)
                .padding(.horizontal, 16)
            }
            ZStack {
                PortalWebView(browser: browser)
                    .id(ObjectIdentifier(browser.webView))
                    .opacity(webVisible ? 1 : 0)
                    .allowsHitTesting(webVisible)
                    .accessibilityHidden(!webVisible)
                if let error = browser.error {
                    ErrorStateView(message: error, retryTitle: "重新加载电话簿") { browser.reload() }
                        .frame(maxHeight: .infinity)
                        .background(Color(.systemGroupedBackground))
                } else if native && !webVisible {
                    NativeServiceDocumentView(browser: browser, service: .telephone, active: active) { showWebsite = true }
                        .contentMargins(.horizontal, AppTheme.sectionCardInset, for: .scrollContent)
                        .id(environment.session.requestEpoch)
                } else if !webVisible {
                    LoadingView(text: "正在加载电话簿…")
                }
            }
        }
    }
}
