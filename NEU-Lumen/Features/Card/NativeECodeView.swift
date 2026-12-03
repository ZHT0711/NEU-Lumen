import Observation
import SwiftUI
import UIKit
import WebKit

struct NativeECodeView: UIViewControllerRepresentable {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.scenePhase) private var phase
    @State private var sceneState = CampusSceneState()

    func makeUIViewController(context: Context) -> UINavigationController {
        sceneState.phase = phase
        return UINavigationController(rootViewController: ECodeController(environment: environment, sceneState: sceneState))
    }

    func updateUIViewController(_ controller: UINavigationController, context: Context) {
        let next = phase
        guard sceneState.phase != next else { return }
        Task { @MainActor in sceneState.phase = next }
    }
}

final class ECodeController: UIViewController {
    private struct ScreenState: Equatable {
        let png: String?
        let observedAt: Date?
        let facts: [String]
        let linkLabels: [String]
        let name: String?
        let message: String?
        let error: String?
        let loading: Bool
        let website: Bool
    }

    private let environment: AppEnvironment
    private let sceneState: CampusSceneState
    private let list = CampusListController()
    private let webContainer = UIView()
    private var browser = PortalBrowser()
    private var document: ECodeDocument?
    private var image: UIImage?
    private var observedAt: Date?
    private var showWebsite = false
    private var message: String?
    private var owner = UUID()
    private var foreground = false
    private var online: Bool?
    private var networkRevision: Int?
    private var epoch: UUID?
    private var lastLoading: Bool?
    private var lastURL: URL?
    private var screen: ScreenState?
    private var runTask: Task<Void, Never>?
    private var attachedWebView: WKWebView?
    private weak var visibleCode: UIImageView?
    private var visible = false
    private static let world = WKContentWorld.world(name: "NEULumen.ECode")
    private lazy var website = UIBarButtonItem(title: "学校页面",
        primaryAction: UIAction { [weak self] _ in self?.toggleWebsite() })

    init(environment: AppEnvironment, sceneState: CampusSceneState) {
        self.environment = environment
        self.sceneState = sceneState
        super.init(nibName: nil, bundle: nil)
        hidesBottomBarWhenPushed = true
    }

    required init?(coder: NSCoder) { nil }

    deinit { runTask?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.title = "e码通"
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.rightBarButtonItem = website
        view.backgroundColor = .systemGroupedBackground
        addChild(list)
        pin(list.view, to: view)
        list.didMove(toParent: self)
        pin(webContainer, to: view)
        NotificationCenter.default.addObserver(self, selector: #selector(willResignActive),
                                               name: UIApplication.willResignActiveNotification, object: nil)
        observeSession()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        visible = true
        start()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        visible = false
        owner = UUID()
        runTask?.cancel()
        clearCode()
        document = nil
        browser.close()
        render()
    }

    @objc private func willResignActive() {
        foreground = false
        clearCode()
        render()
    }

    private func start() {
        runTask?.cancel()
        runTask = Task { [weak self] in await self?.run() }
    }

    private func observeSession() {
        let (phase, connected, revision, account) = withObservationTracking {
            (sceneState.phase, environment.session.networkAvailable, environment.session.networkRevision,
             environment.session.requestEpoch)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeSession() }
        }
        let active = phase == .active
        let changed = foreground != active || online != connected || networkRevision != revision
        foreground = active
        online = connected
        networkRevision = revision
        if epoch != account {
            epoch = account
            owner = UUID()
            runTask?.cancel()
            clearCode()
            document = nil
            message = nil
            showWebsite = false
            if visible { start() }
        }
        if changed {
            clearCode()
            if foreground && connected { refresh() }
        }
        render()
    }

    private func observeBrowser(_ page: PortalBrowser) {
        let (loading, url, web, _) = withObservationTracking {
            (page.isLoading, page.currentURL, page.webView, page.error)
        } onChange: { [weak self, weak page] in
            Task { @MainActor [weak self, weak page] in
                guard let self, let page, self.browser === page else { return }
                self.observeBrowser(page)
            }
        }
        if lastLoading != loading || lastURL != url { clearCode() }
        lastLoading = loading
        lastURL = url
        if attachedWebView !== web {
            attachedWebView?.removeFromSuperview()
            pin(web, to: webContainer)
            attachedWebView = web
        }
        render()
    }

    private func pin(_ content: UIView, to container: UIView) {
        content.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: container.topAnchor),
            content.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: container.trailingAnchor)
        ])
    }

    private func toggleWebsite() {
        showWebsite.toggle()
        clearCode()
        document = nil
        message = nil
        render()
    }

    private func render() {
        webContainer.isHidden = !showWebsite || !foreground
        list.view.isHidden = showWebsite
        website.title = showWebsite ? "校园码" : "学校页面"

        let showsCode = foreground && online == true && image != nil && !showWebsite
        let facts = showsCode ? (document?.facts ?? []).filter { $0.label != "姓名" } : []
        let links = document?.links ?? []
        let name = showsCode ? environment.session.user?.name : nil
        let next = ScreenState(png: showsCode ? document?.png : nil, observedAt: observedAt,
                               facts: facts.map { $0.label + "\n" + $0.value },
                               linkLabels: links.map { $0.title + "\n" + $0.url.absoluteString }, name: name,
                               message: message, error: browser.error, loading: browser.isLoading, website: showWebsite)
        guard next != screen else { return }
        screen = next
        let brand = CampusListSection(rows: [.custom {
            let logo = UIImageView(image: UIImage(named: "NEULogo")?.withRenderingMode(.alwaysTemplate))
            logo.tintColor = AppTheme.tintColor
            logo.contentMode = .scaleAspectFit
            logo.heightAnchor.constraint(equalToConstant: 54).isActive = true
            logo.accessibilityLabel = "东北大学"
            logo.isAccessibilityElement = true
            return logo
        }])

        var rows: [CampusListRow] = []
        if browser.isLoading { rows.append(.text("正在读取学校校园码…", icon: "arrow.clockwise")) }
        if showsCode, let image, let observedAt {
            rows.append(.custom { [weak self] in self?.codeView(image) ?? UIView() })
            if let name, !name.isEmpty { rows.append(.text(name)) }
            rows += facts.map { .text($0.label, detail: $0.value) }
            rows.append(.text("读取于 " + observedAt.formatted(date: .omitted, time: .standard)))
        } else if !browser.isLoading {
            rows.append(.text("校园码尚未就绪", detail: message ?? "请在学校页面完成认证或进入出码页面，校园码就绪后会自动显示。",
                              icon: "qrcode"))
        }
        if let error = browser.error { rows.append(.text(error)) }

        var actions: [CampusListRow] = links.map { link in
            .text(link.title, icon: "qrcode", action: { [weak self] in Task { await self?.open(link.url) } })
        }
        let refreshAction: (() -> Void)? = browser.isLoading ? nil : { [weak self] in
            self?.refresh()
            self?.render()
        }
        actions.append(.text("刷新校园码", icon: "arrow.clockwise", action: refreshAction))
        let footnote = "保持联网，校园码随学校页面自动更新。"
        list.apply(sections: [brand, CampusListSection(rows: rows), CampusListSection(footer: footnote, rows: actions)],
                   refresh: nil, scrollActivity: nil)
    }

    private func codeView(_ image: UIImage) -> UIView {
        let code = UIImageView(image: image)
        code.contentMode = .scaleAspectFit
        code.backgroundColor = .white
        code.layer.magnificationFilter = .nearest
        code.layer.minificationFilter = .nearest
        code.accessibilityLabel = "学校当前账号的校园码"
        code.isAccessibilityElement = true
        code.translatesAutoresizingMaskIntoConstraints = false
        let holder = UIView()
        holder.addSubview(code)
        let width = code.widthAnchor.constraint(equalToConstant: 300)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            width,
            code.widthAnchor.constraint(lessThanOrEqualTo: holder.widthAnchor, constant: -36),
            code.heightAnchor.constraint(equalTo: code.widthAnchor),
            code.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
            code.topAnchor.constraint(equalTo: holder.topAnchor, constant: 18),
            code.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -18)
        ])
        visibleCode = code
        return holder
    }

    private func clearCode() {
        image = nil
        observedAt = nil
        visibleCode?.image = nil
    }
    private func refresh() {
        clearCode(); document = nil; message = nil
        guard !browser.isLoading, !browser.webView.isLoading, browser.webView.url != nil else { return }
        // A POST-backed page can still be read. Only confirmed GET documents are reloaded.
        _ = browser.reloadReadOnlyDocument()
    }

    private func open(_ url: URL) async {
        guard ECodeDocument.allows(url) else { return }
        let session = environment.session, epoch = session.requestEpoch
        let requestOwner = owner, browser = self.browser
        let destination = await session.client.prepareBrowserURL(url)
        guard owner == requestOwner, session.requestEpoch == epoch, !Task.isCancelled else { return }
        clearCode(); document = nil
        browser.webView.load(URLRequest(url: destination))
    }

    private func run() async {
        let runOwner = UUID()
        owner = runOwner
        let session = environment.session, epoch = session.requestEpoch
        let account = session.user?.sid.isEmpty == false ? session.user!.sid : (session.user?.uid ?? "")
        clearCode(); document = nil; message = nil
        browser.close()
        let browser = PortalBrowser()
        self.browser = browser
        lastLoading = nil
        lastURL = nil
        observeBrowser(browser)
        defer {
            browser.close()
            if owner == runOwner {
                clearCode()
                document = nil
                render()
            }
        }
        await environment.repository.ensureLoadedForCurrentUser()
        _ = await environment.repository.loadAppsIfNeeded()
        guard owner == runOwner, session.requestEpoch == epoch, session.phase == .loggedIn, !Task.isCancelled else { return }
        await browser.start(environment.repository.ecodeEntryURL, client: session.client, session: session)
        guard owner == runOwner, !Task.isCancelled else { return }
        while owner == runOwner, !Task.isCancelled, session.requestEpoch == epoch, session.phase == .loggedIn {
            if !showWebsite, foreground, session.networkAvailable, !browser.isLoading, browser.error == nil,
               let url = browser.webView.url, ECodeDocument.allows(WebVPN.unwrap(url) ?? url) {
                do {
                    let raw = try await browser.webView.callAsyncJavaScript(ECodeDocument.reader,
                        arguments: ["expectedAccount": account], in: nil, contentWorld: Self.world)
                    guard owner == runOwner, session.requestEpoch == epoch,
                          session.phase == .loggedIn, !Task.isCancelled else { return }
                    guard browser.webView.url == url, !browser.isLoading,
                          foreground, session.networkAvailable else {
                        clearCode()
                        do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                        continue
                    }
                    let next = try JSONDecoder().decode(ECodeDocument.self, from: JSONSerialization.data(withJSONObject: raw ?? [:]))
                    let replaced = document?.png != next.png
                    document = next
                    if next.state == "ready", let png = next.png, png.hasPrefix("data:image/png;base64,"),
                       let data = Data(base64Encoded: String(png.dropFirst(22))), let decoded = UIImage(data: data) {
                        if image == nil || replaced {
                            observedAt = Date()
                            image = decoded
                        }
                        message = nil
                    } else {
                        clearCode()
                        message = next.state == "account" ? "学校页面账号与当前账号不一致，请核对学校登录。" :
                            next.state == "login" ? "请先完成学校认证。" : "请在学校页面进入校园码，完成认证后会自动读取。"
                    }
                } catch {
                    guard owner == runOwner, session.requestEpoch == epoch, !Task.isCancelled else { return }
                    clearCode()
                    if !NetworkError.isCancellation(error) { message = "校园码暂未读取成功，请重试或在学校页面查看。" }
                }
            } else { clearCode() }
            render()
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
        }
    }
}
