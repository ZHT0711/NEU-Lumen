import SwiftUI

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

    var body: some View {
        List {
            Section("查询与借阅") {
                NavigationLink {
                    PortalWebViewScreen(url: URL(string: "http://210.30.202.58:8991/F/-?func=find-b-0")!, nativeService: .library)
                } label: {
                    AcademicEntryCard(title: "馆藏书刊检索", subtitle: "书名、作者、索书号与馆藏复本", icon: "magnifyingglass")
                }
                NavigationLink {
                    PortalWebViewScreen(url: NativeCampusService.library.entryURL(apps: environment.repository.apps), nativeService: .library)
                } label: {
                    AcademicEntryCard(title: "我的借阅与续借", subtitle: "借阅记录、归还日期与续借操作", icon: "book.closed")
                }
            }
            Section {
                NavigationLink {
                    PortalWebViewScreen(url: URL(string: "http://www.lib.neu.edu.cn/page/jygz/")!)
                } label: { Label("新生入馆与借阅指南", systemImage: "person.crop.rectangle") }
                NavigationLink {
                    PortalWebViewScreen(url: URL(string: "http://www.lib.neu.edu.cn/page/zy/gd/")!)
                } label: { Label("电子资源导航", systemImage: "books.vertical") }
                NavigationLink {
                    PortalWebViewScreen(url: URL(string: "http://www.lib.neu.edu.cn/")!)
                } label: { Label("图书馆公告与开放安排", systemImage: "building.columns") }
            } header: { Text("读者服务") } footer: {
                Text("馆藏和借阅来自学校图书馆。查询表单、复本表格与可识别操作在原生视图中呈现，续借结果以学校返回为准。")
            }
        }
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
                        .id(environment.session.requestEpoch)
                } else if !webVisible {
                    LoadingView(text: "正在加载电话簿…")
                }
            }
        }
    }
}
