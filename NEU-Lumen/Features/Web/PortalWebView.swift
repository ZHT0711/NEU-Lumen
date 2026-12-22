import Observation
import SwiftUI
import UIKit
import WebKit

struct PortalBrowserRequest {
    let url: URL
    var nativeService: NativeCampusService?
    var academicMode = false
    var cardMode = false
    var cgMode = false
    var learningPlatform: LearningPlatform?
    var cardQuery: String?
    var retainedBrowser: PortalBrowser?
}

/// Adapts the UIKit browser for destinations that are still presented by SwiftUI.
struct PortalWebViewScreen: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.scenePhase) private var phase
    @State private var scene = CampusSceneState()
    private let request: PortalBrowserRequest

    init(url: URL, nativeService: NativeCampusService? = nil, academicMode: Bool = false,
         cardMode: Bool = false, cgMode: Bool = false, learningPlatform: LearningPlatform? = nil,
         cardQuery: String? = nil, retainedBrowser: PortalBrowser? = nil) {
        request = .init(url: url, nativeService: nativeService, academicMode: academicMode, cardMode: cardMode,
                        cgMode: cgMode, learningPlatform: learningPlatform, cardQuery: cardQuery, retainedBrowser: retainedBrowser)
    }

    var body: some View {
        PortalBrowserPage(request: request, environment: environment, sceneState: scene)
            .toolbar(.hidden, for: .navigationBar)
            .hidesCampusTabBar()
            .onChange(of: phase, initial: true) { _, value in scene.phase = value }
    }
}

private struct PortalBrowserPage: UIViewControllerRepresentable {
    let request: PortalBrowserRequest
    let environment: AppEnvironment
    let sceneState: CampusSceneState
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UINavigationController {
        let page = PortalBrowserController(request: request, environment: environment, sceneState: sceneState)
        page.onClose = { dismiss() }
        return UINavigationController(rootViewController: page)
    }

    func updateUIViewController(_ navigation: UINavigationController, context: Context) {
        (navigation.viewControllers.first as? PortalBrowserController)?.onClose = { dismiss() }
    }
}

final class PortalBrowserController: UIViewController, UIAdaptivePresentationControllerDelegate {
    private let request: PortalBrowserRequest
    private let environment: AppEnvironment
    private let sceneState: CampusSceneState
    private let browser: PortalBrowser
    private let canvas = UIView()
    private let hostLabel = UILabel()
    private let securityIcon = UIImageView()
    private let downloadButton = UIButton(type: .system)
    private let progress = UIProgressView(progressViewStyle: .bar)
    private let paymentNotice = UILabel()
    private let syncLabel = UILabel()
    private let syncButton = UIButton(type: .system)
    private let modeStack = UIStackView()
    private let dock = UIStackView()
    private let backButton = UIButton(type: .system)
    private let reloadButton = UIButton(type: .system)
    private let shareButton = UIButton(type: .system)
    private let errorLabel = UILabel()
    private let errorOverlay = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
    private var attachedWebView: WKWebView?
    private var documentController: UIViewController?
    private var startTask: Task<Void, Never>?
    private var syncTask: Task<Void, Never>?
    private var receivedNetworkRevision: Int?
    private var lastPhase: ScenePhase?
    private var showNativeDocument = true
    private var syncError: String?
    private var browserVisible = false
    private var menuState: ToolMenuState?
    private let tools = UIBarButtonItem(image: UIImage(systemName: "line.3.horizontal.decrease"), menu: nil)
    var onClose: (() -> Void)?

    private struct ToolMenuState: Equatable {
        let nativeDocument: Bool
        let forward: Bool
        let zoom: Double
        let desktop: Bool
        let isPDF: Bool
        let loading: Bool
    }

    private var pageURL: URL { browser.currentURL ?? request.url }

    init(request: PortalBrowserRequest, environment: AppEnvironment, sceneState: CampusSceneState) {
        self.request = request
        self.environment = environment
        self.sceneState = sceneState
        browser = request.retainedBrowser ?? PortalBrowser()
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        startTask?.cancel()
        syncTask?.cancel()
    }

    static func navigation(request: PortalBrowserRequest, environment: AppEnvironment,
                           sceneState: CampusSceneState) -> UINavigationController {
        let page = PortalBrowserController(request: request, environment: environment, sceneState: sceneState)
        page.onClose = { [weak page] in page?.dismiss(animated: true) }
        return UINavigationController(rootViewController: page)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        view.tintColor = AppTheme.tintColor
        navigationItem.largeTitleDisplayMode = .never
        let close = UIBarButtonItem(image: UIImage(systemName: "xmark"),
            primaryAction: UIAction { [weak self] _ in self?.onClose?() })
        close.accessibilityLabel = "关闭网页"
        navigationItem.leftBarButtonItem = close
        tools.accessibilityLabel = "网页工具"
        navigationItem.rightBarButtonItem = tools
        buildContent()
        observe()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !browserVisible {
            browserVisible = true
            start()
        }
        presentPendingBrowserUI()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard presentedViewController == nil else { return }
        browserVisible = false
        startTask?.cancel()
        syncTask?.cancel()
        browser.close()
        Task { [browser] in await browser.saveSession() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let scroll = attachedWebView?.scrollView else { return }
        let inset = dock.bounds.height + 24
        if scroll.contentInset.bottom != inset {
            scroll.contentInset.bottom = inset
            scroll.verticalScrollIndicatorInsets.bottom = inset
        }
    }

    private func start() {
        startTask?.cancel()
        startTask = Task { [weak self, browser, request, environment] in
            if request.cgMode || request.learningPlatform != nil {
                let epoch = environment.session.requestEpoch, account = environment.liveActivityAccount
                await environment.repository.ensureLoadedForCurrentUser()
                guard !Task.isCancelled else { return }
                if browser.learningScopeIsCurrent == nil {
                    browser.learningScopeIsCurrent = environment.repository.learningSyncValidator()
                }
                guard epoch == environment.session.requestEpoch, account == environment.liveActivityAccount,
                      browser.learningScopeIsCurrent?() == true else {
                    self?.syncError = "账号状态已更新，请重新打开学习平台。"
                    self?.renderSyncOptions()
                    return
                }
            }
            await browser.start(request.url, client: environment.session.client, session: environment.session, service: request.nativeService)
            guard let query = request.cardQuery, !Task.isCancelled else { return }
            do { try await browser.openCardQuery(query) }
            catch {
                if !NetworkError.isCancellation(error) {
                    self?.syncError = NetworkError.from(error).message
                    self?.renderSyncOptions()
                }
            }
        }
    }

    private func observe() {
        let (revision, phase) = withObservationTracking {
            updateContent()
            _ = browser.showsDownloads
            _ = browser.showsDownloadNotice
            return (environment.session.networkRevision, sceneState.phase)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        if let previous = receivedNetworkRevision, previous != revision {
            Task { [browser] in await browser.recoverAfterNetworkChange() }
        }
        receivedNetworkRevision = revision
        if let previous = lastPhase, previous != phase, phase != .active, browserVisible {
            Task { [browser] in await browser.saveSession() }
        }
        lastPhase = phase
        presentPendingBrowserUI()
    }

    private func buildContent() {
        configureLabel(hostLabel, style: .caption1)
        hostLabel.numberOfLines = 1
        hostLabel.lineBreakMode = .byTruncatingMiddle
        securityIcon.tintColor = .secondaryLabel
        securityIcon.setContentHuggingPriority(.required, for: .horizontal)
        downloadButton.accessibilityLabel = "正在下载，打开下载管理"
        downloadButton.addAction(UIAction { [weak self] _ in self?.browser.showsDownloads = true }, for: .primaryActionTriggered)
        let header = UIStackView(arrangedSubviews: [securityIcon, hostLabel, downloadButton])
        header.alignment = .center
        header.spacing = 7
        header.isLayoutMarginsRelativeArrangement = true
        header.directionalLayoutMargins = .init(top: 6, leading: 16, bottom: 6, trailing: 16)

        progress.progressTintColor = AppTheme.tintColor
        configureLabel(paymentNotice, style: .footnote)
        let notice = UIStackView(arrangedSubviews: [paymentNotice])
        notice.isLayoutMarginsRelativeArrangement = true
        notice.directionalLayoutMargins = .init(top: 7, leading: 16, bottom: 7, trailing: 16)
        let content = UIStackView(arrangedSubviews: [header, progress, notice, canvas])
        content.axis = .vertical
        pin(content, in: view, top: view.safeAreaLayoutGuide.topAnchor)

        configureLabel(errorLabel, style: .body)
        errorLabel.textAlignment = .center
        let retry = textButton("重新加载", primary: true) { [browser] in browser.reload() }
        let errors = UIStackView(arrangedSubviews: [errorLabel, retry])
        errors.axis = .vertical
        errors.spacing = 12
        errors.alignment = .center
        errors.translatesAutoresizingMaskIntoConstraints = false
        errorOverlay.contentView.addSubview(errors)
        NSLayoutConstraint.activate([
            errors.leadingAnchor.constraint(equalTo: errorOverlay.contentView.leadingAnchor, constant: 24),
            errors.trailingAnchor.constraint(equalTo: errorOverlay.contentView.trailingAnchor, constant: -24),
            errors.centerYAnchor.constraint(equalTo: errorOverlay.contentView.centerYAnchor)
        ])
        pin(errorOverlay, in: canvas)

        buildDock()
        dock.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(dock)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            dock.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 22),
            dock.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -22),
            dock.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -12)
        ])
    }

    private func buildDock() {
        configureLabel(syncLabel, style: .caption1)
        modeStack.axis = .vertical
        modeStack.spacing = 8
        modeStack.addArrangedSubview(syncLabel)
        if request.learningPlatform == .mooc {
            let regular = textButton("普通课程") { [browser] in
                browser.webView.load(URLRequest(url: LearningPlatform.mooc.entryURL))
            }
            let spoc = textButton("学校 SPOC") { [browser] in
                browser.webView.load(URLRequest(url: URL(string: "https://www.icourse163.org/home.htm#/home/spocCourse")!))
            }
            let navigation = UIStackView(arrangedSubviews: [regular, spoc])
            navigation.distribution = .fillEqually
            navigation.spacing = 6
            modeStack.addArrangedSubview(navigation)
        }
        syncButton.addAction(UIAction { [weak self] _ in self?.sync() }, for: .primaryActionTriggered)
        modeStack.addArrangedSubview(syncButton)

        configureTool(backButton, title: "后退", symbol: "chevron.left") { [browser] in browser.webView.goBack() }
        configureTool(shareButton, title: "分享当前网页", symbol: "square.and.arrow.up") { [weak self] in self?.share() }
        configureTool(reloadButton, title: "刷新", symbol: "arrow.clockwise") { [browser] in
            if browser.isLoading { browser.webView.stopLoading() } else { browser.reload() }
        }
        let safari = UIButton(type: .system)
        configureTool(safari, title: "在 Safari 中打开", symbol: "safari") { [weak self] in self?.openInSafari() }
        let leading = capsule([backButton], inset: 4)
        let trailing = capsule([shareButton, reloadButton, safari], inset: 3)
        let controls = UIStackView(arrangedSubviews: [leading, UIView(), trailing])
        controls.spacing = 8
        controls.alignment = .center

        dock.axis = .vertical
        dock.spacing = 10
        if request.learningPlatform != nil || request.cgMode || request.cardMode || request.academicMode {
            modeStack.backgroundColor = .secondarySystemBackground
            modeStack.layer.cornerRadius = 22
            modeStack.isLayoutMarginsRelativeArrangement = true
            modeStack.directionalLayoutMargins = .init(top: 12, leading: 12, bottom: 12, trailing: 12)
            dock.addArrangedSubview(modeStack)
        }
        dock.addArrangedSubview(controls)
    }

    private func capsule(_ buttons: [UIButton], inset: CGFloat) -> UIVisualEffectView {
        let effect: UIVisualEffect
        if #available(iOS 26.0, *) {
            let glass = UIGlassEffect(style: .regular)
            glass.isInteractive = true
            effect = glass
        } else {
            effect = UIBlurEffect(style: .systemMaterial)
        }
        let background = UIVisualEffectView(effect: effect)
        background.layer.cornerRadius = 22
        background.clipsToBounds = true
        let row = UIStackView(arrangedSubviews: buttons)
        row.spacing = 0
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = .init(top: 0, leading: inset, bottom: 0, trailing: inset)
        pin(row, in: background.contentView)
        background.heightAnchor.constraint(equalToConstant: 44).isActive = true
        let width = CGFloat(44 * buttons.count) + 2 * inset
        background.widthAnchor.constraint(equalToConstant: width).isActive = true
        return background
    }

    private func configureTool(_ button: UIButton, title: String, symbol: String, action: @escaping () -> Void) {
        button.accessibilityLabel = title
        button.tintColor = .label
        button.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)), for: .normal)
        button.heightAnchor.constraint(equalToConstant: 44).isActive = true
        button.widthAnchor.constraint(equalToConstant: 44).isActive = true
        button.addAction(UIAction { _ in action() }, for: .primaryActionTriggered)
    }

    private func textButton(_ title: String, primary: Bool = false, action: @escaping () -> Void) -> UIButton {
        let button = UIButton(type: .system)
        var style = AppTheme.actionButton(prominent: primary)
        style.title = title
        button.configuration = style
        button.addAction(UIAction { _ in action() }, for: .primaryActionTriggered)
        return button
    }

    private func configureLabel(_ label: UILabel, style: UIFont.TextStyle) {
        label.font = .preferredFont(forTextStyle: style)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.textColor = .secondaryLabel
    }

    private func pin(_ child: UIView, in parent: UIView, top: NSLayoutYAxisAnchor? = nil, inset: CGFloat = 0) {
        child.translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(child)
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: inset),
            child.trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -inset),
            child.topAnchor.constraint(equalTo: top ?? parent.topAnchor, constant: inset),
            child.bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -inset)
        ])
    }

    private func updateContent() {
        let web = browser.webView
        if attachedWebView !== web {
            attachedWebView?.removeFromSuperview()
            pin(web, in: canvas)
            canvas.sendSubviewToBack(web)
            attachedWebView = web
        }
        title = browser.title.isEmpty ? "校园网页" : browser.title
        hostLabel.text = pageURL.host ?? "校园网页"
        securityIcon.image = UIImage(systemName: pageURL.scheme == "https" ? "lock.fill" : "network",
            withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption1))
        let downloads = browser.downloadCount
        downloadButton.isHidden = downloads == 0
        downloadButton.setTitle("\(downloads) 个下载", for: .normal)
        progress.progress = Float(browser.progress)
        progress.isHidden = !browser.isLoading
        paymentNotice.text = browser.electricityPrefillNotice
        paymentNotice.superview?.isHidden = browser.electricityPrefillNotice == nil
        backButton.isEnabled = browser.canGoBack
        reloadButton.accessibilityLabel = browser.isLoading ? "停止" : "刷新"
        reloadButton.setImage(UIImage(systemName: browser.isLoading ? "xmark" : "arrow.clockwise",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)), for: .normal)
        errorLabel.text = browser.error
        errorOverlay.isHidden = browser.error == nil

        updateDocument()
        renderSyncOptions()
        let nextMenu = ToolMenuState(nativeDocument: showNativeDocument, forward: browser.canGoForward,
                                     zoom: browser.zoom, desktop: browser.desktopMode, isPDF: browser.isCurrentPDF,
                                     loading: browser.isLoading)
        if nextMenu != menuState {
            menuState = nextMenu
            tools.menu = toolsMenu()
        }
    }

    private func updateDocument() {
        let source = browser.currentURL.map { WebVPN.unwrap($0) ?? $0 }
        let service = request.nativeService
        let native = showNativeDocument && service.map { service in
            source.map { service.owns(host: $0.host?.lowercased() ?? "") && !["/tologin.html", "/drCasLogin"].contains($0.path) } ?? false
        } == true
        attachedWebView?.isHidden = native
        attachedWebView?.accessibilityElementsHidden = native
        if native, let service, documentController == nil {
            let document = NativeServiceDocumentView(browser: browser, service: service) { [weak self] in
                self?.showNativeDocument = false
                self?.updateContent()
            }
            let host = UIHostingController(rootView: CampusHostedContent(environment: environment, sceneState: sceneState, content: document))
            addChild(host)
            pin(host.view, in: canvas)
            host.didMove(toParent: self)
            documentController = host
            canvas.bringSubviewToFront(errorOverlay)
        } else if !native, let current = documentController {
            current.willMove(toParent: nil)
            current.view.removeFromSuperview()
            current.removeFromParent()
            documentController = nil
        }
    }

    private func renderSyncOptions() {
        let hint: String
        let action: String
        if let platform = request.learningPlatform {
            hint = platform == .mooc
                ? "登录后可一键同步全部普通课程与学校 SPOC 的作业，无需逐门打开。"
                : "登录后可一键同步全部课程的作业、任务点进度和课程截止日期。"
            action = "同步全部课程到学习"
        } else if request.cgMode {
            hint = "在 CG 平台完成登录后，同步全部作业、截止日期与每题完成情况。"
            action = "同步作业到学习"
        } else if request.cardMode {
            hint = "完成一卡通认证后，同步真实余额与所选月份流水到应用。"
            action = "同步校园卡到应用"
        } else if request.academicMode {
            hint = "进入教务学生首页后，将网页中的成绩同步到应用。"
            action = "同步成绩到应用"
        } else { return }

        syncLabel.text = syncError ?? hint
        syncLabel.textColor = syncError == nil ? .secondaryLabel : .systemOrange
        let syncing = browser.isSyncing || syncTask != nil
        var style = AppTheme.actionButton()
        style.title = syncing ? "正在同步…" : action
        style.showsActivityIndicator = syncing
        syncButton.configuration = style
        syncButton.isEnabled = !browser.isLoading && !syncing
        modeStack.arrangedSubviews.dropFirst().dropLast().forEach { $0.isUserInteractionEnabled = !syncing }
    }

    private func sync() {
        guard syncTask == nil, !browser.isSyncing, !browser.isLoading else { return }
        syncError = nil
        syncTask = Task { [weak self] in
            guard let self else { return }
            defer { self.syncTask = nil; self.renderSyncOptions() }
            do {
                try await self.syncCurrentMode()
                guard !Task.isCancelled else { return }
                self.onClose?()
            } catch {
                if !NetworkError.isCancellation(error) { self.syncError = NetworkError.from(error).message }
            }
        }
        renderSyncOptions()
    }

    private func syncCurrentMode() async throws {
        let repo = environment.repository
        let epoch = environment.session.requestEpoch
        try validateSync(epoch)
        if let platform = request.learningPlatform {
            let report = try await browser.syncAssignments(platform, previous: repo.assignmentReports[platform])
            try validateSync(epoch)
            repo.applyAssignments(report, platform: platform)
        } else if request.cgMode {
            await repo.ensureLoadedForCurrentUser()
            try validateSync(epoch)
            let report = try await browser.syncCGAssignments()
            try validateSync(epoch)
            guard repo.applyCGReport(report) else {
                throw NetworkError(message: CGAssignmentReport.missingCurrentMessage)
            }
        } else if request.cardMode {
            let generation = environment.session.client.sessionGeneration
            let balance = try await browser.syncCardBalance()
            try validateSync(epoch)
            guard generation == environment.session.client.sessionGeneration else { throw CancellationError() }
            repo.cardWebBridge.use(store: browser.webView.configuration.websiteDataStore, currentURL: browser.webView.url)
            repo.applyCardBalance(balance)
            await repo.loadBills(year: repo.billsYear, month: repo.billsMonth, force: true)
            try validateSync(epoch)
            guard generation == environment.session.client.sessionGeneration else { throw CancellationError() }
        } else if request.academicMode {
            let report = try await browser.syncGrades()
            try validateSync(epoch)
            repo.applyGradeReport(report)
        }
    }

    private func validateSync(_ epoch: UUID) throws {
        try Task.checkCancellation()
        guard epoch == environment.session.requestEpoch else { throw CancellationError() }
        if request.cgMode || request.learningPlatform != nil {
            guard browser.learningScopeIsCurrent?() == true else { throw CancellationError() }
        }
    }

    private func toolsMenu() -> UIMenu {
        var items: [UIMenuElement] = []
        if request.nativeService != nil, !showNativeDocument {
            items.append(toolAction("原生表单与订单", "rectangle.on.rectangle") { page in
                page.showNativeDocument = true
                page.updateContent()
            })
        }
        items.append(toolAction("前进", "chevron.right", disabled: !browser.canGoForward) { $0.browser.webView.goForward() })
        items.append(toolAction("在页面中查找", "doc.text.magnifyingglass") {
            $0.browser.webView.findInteraction?.presentFindNavigator(showingReplace: false)
        })
        let zoom = [0.8, 1.0, 1.15, 1.3, 1.5].map { level in
            UIAction(title: "\(Int(level * 100))%", state: browser.zoom == level ? .on : .off) { [browser] _ in
                browser.zoom = level
                browser.webView.pageZoom = level
            }
        }
        items.append(UIMenu(title: "页面缩放", image: UIImage(systemName: "textformat.size"), options: .singleSelection, children: zoom))
        items.append(toolAction(browser.desktopMode ? "请求移动版网页" : "请求桌面版网页",
                               browser.desktopMode ? "iphone" : "desktopcomputer") { $0.browser.toggleDesktop() })
        items.append(toolAction("复制当前链接", "link") { UIPasteboard.general.url = $0.pageURL })
        items.append(toolAction("在 Safari 中打开", "safari") { $0.openInSafari() })
        items.append(toolAction("定位与网页权限", "hand.raised") { $0.showPermissions() })
        items.append(toolAction("下载管理", "arrow.down.circle") { $0.browser.showsDownloads = true })
        items.append(toolAction(browser.isCurrentPDF ? "下载原始PDF" : "下载当前文件", "arrow.down.doc",
                               disabled: browser.isLoading) { $0.browser.downloadCurrentFile() })
        if !browser.isCurrentPDF {
            items.append(toolAction("导出网页为 PDF", "doc.richtext") { page in Task { await page.browser.exportPDF() } })
        }
        items.append(toolAction("回到应用入口", "house") { $0.browser.goToEntry() })
        return UIMenu(children: items)
    }

    private func toolAction(_ title: String, _ symbol: String, disabled: Bool = false,
                            action: @escaping (PortalBrowserController) -> Void) -> UIAction {
        UIAction(title: title, image: UIImage(systemName: symbol), attributes: disabled ? .disabled : []) { [weak self] _ in
            if let self { action(self) }
        }
    }

    private func openInSafari() { UIApplication.shared.open(pageURL) }

    private func share() {
        let sheet = UIActivityViewController(activityItems: [pageURL], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = shareButton
        sheet.popoverPresentationController?.sourceRect = shareButton.bounds
        present(sheet, animated: true)
    }

    private func showPermissions() {
        let alert = UIAlertController(title: "定位与网页权限",
            message: "网页使用定位、相机、麦克风或运动传感器时会请求授权。若已拒绝应用权限，可在系统设置中重新允许。校园乐跑请开启定位服务并允许精确位置，返回后刷新网页，再允许该网站使用位置。",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "打开系统设置", style: .default) { _ in
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        })
        alert.addAction(UIAlertAction(title: "好", style: .cancel))
        present(alert, animated: true)
    }

    private func presentPendingBrowserUI() {
        let downloads = browser.showsDownloads
        let notice = browser.showsDownloadNotice
        guard browserVisible, viewIfLoaded?.window != nil, presentedViewController == nil else { return }
        if downloads {
            browser.showsDownloads = false
            let page = BrowserDownloadsController(store: .shared, embedded: false)
            page.onClose = { [weak self, weak page] in page?.dismiss(animated: true) { self?.presentPendingBrowserUI() } }
            let navigation = UINavigationController(rootViewController: page)
            navigation.modalPresentationStyle = .pageSheet
            navigation.presentationController?.delegate = self
            present(navigation, animated: true)
        } else if notice {
            let alert = UIAlertController(title: "下载提示", message: browser.downloadNotice, preferredStyle: .alert)
            browser.showsDownloadNotice = false
            alert.addAction(UIAlertAction(title: "好", style: .cancel))
            present(alert, animated: true)
        }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        presentPendingBrowserUI()
    }
}

struct PortalWebView: UIViewRepresentable {
    let browser: PortalBrowser
    func makeUIView(context: Context) -> WKWebView { browser.webView }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

struct BrowserSharedFile: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

@MainActor
@Observable
final class PortalBrowser: NSObject, WKNavigationDelegate, WKUIDelegate, WKHTTPCookieStoreObserver {
    private(set) var webView: WKWebView
    var currentURL: URL?
    var title = ""
    var progress = 0.0
    var isLoading = false
    var canGoBack = false
    var canGoForward = false
    var error: String?
    var desktopMode = false
    var zoom = 1.0
    var isSyncing = false
    var showsDownloads = false
    var showsDownloadNotice = false
    var downloadNotice = ""
    private(set) var electricityPrefillNotice: String?
    var documentMIMEType: String?
    var isCurrentPDF: Bool { BrowserDownloadNames.isPDF(documentMIMEType) }
    var downloadCount: Int { BrowserDownloadStore.shared.activeCount }
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private weak var client: PortalClient?
    @ObservationIgnored private weak var session: SessionStore?
    @ObservationIgnored private var learningPlatform: LearningPlatform?
    @ObservationIgnored var learningScopeIsCurrent: (() -> Bool)?
    @ObservationIgnored private var savedLearningSnapshot: Set<SavedWebSession.Cookie>?
    @ObservationIgnored private var cookieSaveTask: Task<Void, Never>?
    @ObservationIgnored private var clientEpoch: UUID?
    @ObservationIgnored private var entryURL: URL?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var attemptedCGLogin = false
    @ObservationIgnored private var attemptedCampusRecovery = false
    @ObservationIgnored private var campusRecoveryTask: Task<Void, Never>?
    @ObservationIgnored private var downloadScope: UUID?
    @ObservationIgnored private var downloadSessionEpoch: UUID?
    @ObservationIgnored private var pendingDocumentRequest: URLRequest?
    @ObservationIgnored private var convertedToDownload = false
    @ObservationIgnored private var documentRequest: URLRequest?
    @ObservationIgnored private var documentResponseURL: URL?
    @ObservationIgnored private var provisionalUnsafeMethod = false
    @ObservationIgnored private var documentUnsafeMethod = false
    @ObservationIgnored private var service: NativeCampusService?
    @ObservationIgnored private var paymentResumeURL: URL?
    @ObservationIgnored private var paymentResumeAttempted = false
    @ObservationIgnored private var electricityPrefillTask: Task<Void, Never>?
    @ObservationIgnored private var electricityPrefillStatus = "unavailable"
    @ObservationIgnored private var nativeFormDraft = NativeFormDraftCache()
    @ObservationIgnored private var nativeDocumentContext: (token: String, url: URL, epoch: UUID)?
    @ObservationIgnored private var navigationGeneration = UUID()
    @ObservationIgnored var telephoneDirectory: (document: NativeServiceDocument, revision: UUID, epoch: UUID)?
    var documentRevision: UUID { navigationGeneration }
    @ObservationIgnored private var suspendedRead: (request: URLRequest, generation: UUID)?
    @ObservationIgnored private var isClosed = false
    private static let electricityWorld = WKContentWorld.world(name: "NEULumen.ElectricityRoom")

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.preferredContentMode = .mobile
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        observeWebView()
    }

    private func observeWebView() {
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.isFindInteractionEnabled = true
        webView.scrollView.keyboardDismissMode = .interactive
        observations = [
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.updateState() }
            },
            webView.observe(\.isLoading, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.updateState() }
            },
            webView.observe(\.canGoBack, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.updateState() }
            },
            webView.observe(\.canGoForward, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.updateState() }
            },
            webView.observe(\.url, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.updateState() }
            },
            webView.observe(\.title, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.updateState() }
            },
        ]
    }

    private func useLearningProfile(_ identifier: UUID) {
        guard webView.configuration.websiteDataStore.identifier != identifier else { return }
        observations.removeAll()
        let previous = webView
        previous.stopLoading()
        previous.navigationDelegate = nil
        previous.uiDelegate = nil
        let configuration = previous.configuration
        configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: identifier)
        webView = WKWebView(frame: .zero, configuration: configuration)
        webView.scrollView.contentInset = previous.scrollView.contentInset
        webView.scrollView.verticalScrollIndicatorInsets = previous.scrollView.verticalScrollIndicatorInsets
        observeWebView()
    }

    /// Automatic refresh has no visible sign-in UI. Use the browser's ephemeral
    /// store, never the user's open tabs, and only the chosen platform's cookies.
    func startSavedLearning(_ platform: LearningPlatform, session: SessionStore) async throws {
        guard !started, session.phase == .loggedIn, session.hasConfirmedIdentity else { throw CancellationError() }
        let client = session.client
        let cookies = client.browserCookies().filter(platform.ownsCookie)
        guard !cookies.isEmpty else { throw NetworkError(message: "请先登录\(platform.title)") }
        started = true
        self.session = session
        self.client = client
        clientEpoch = client.sessionGeneration
        downloadSessionEpoch = session.requestEpoch
        learningPlatform = platform
        savedLearningSnapshot = Set(cookies.map(SavedWebSession.Cookie.init))
        webView.uiDelegate = nil
        webView.customUserAgent = client.browserUserAgent ?? HTTPClient.userAgent
        webView.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        let store = webView.configuration.websiteDataStore.httpCookieStore
        for cookie in cookies {
            try Task.checkCancellation()
            await store.setCookie(cookie)
        }
        try checkSavedLearning()
        let direct = platform == .cg ? platform.entryURL.appendingPathComponent("assignment", isDirectory: true) : platform.entryURL
        let destination = client.browserDestination(for: direct)
        entryURL = destination
        webView.load(URLRequest(url: destination, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12))
    }

    private func checkSavedLearning() throws {
        try Task.checkCancellation()
        guard learningScopeIsCurrent?() != false else { throw CancellationError() }
        guard let snapshot = savedLearningSnapshot else { return }
        guard !isClosed, let client, client.sessionGeneration == clientEpoch, let platform = learningPlatform,
              let session, session.phase == .loggedIn, session.requestEpoch == downloadSessionEpoch,
              Set(client.browserCookies().filter(platform.ownsCookie).map(SavedWebSession.Cookie.init)) == snapshot
        else { throw CancellationError() }
    }

    func start(_ url: URL, client: PortalClient, session: SessionStore? = nil, service: NativeCampusService? = nil) async {
        // The first task can be cancelled while importing cookies, before WebKit
        // receives any request. A later presentation must be able to initialize it.
        if started, entryURL == nil { started = false }
        guard !started else {
            if let session {
                guard session.phase == .loggedIn, session.requestEpoch == downloadSessionEpoch,
                      client.sessionGeneration == clientEpoch else {
                    nativeFormDraft.clear()
                    error = "登录状态已更新，请关闭页面后重新进入。"
                    return
                }
            }
            isClosed = false
            webView.configuration.websiteDataStore.httpCookieStore.add(self)
            if let suspended = suspendedRead, suspended.generation == navigationGeneration {
                suspendedRead = nil
                pendingDocumentRequest = nil
                provisionalUnsafeMethod = false
                error = nil
                isLoading = true
                webView.load(suspended.request)
            }
            return
        }
        started = true
        isClosed = false
        self.client = client
        self.session = session
        let source = WebVPN.unwrap(url) ?? url
        paymentResumeURL = CampusPaymentEntry.resumableDestination(source)
        let service = service ?? (source.host?.lowercased() == "pay.neu.edu.cn" ? NativeCampusService.payment : nil)
        self.service = service
        if let session {
            guard session.phase == .loggedIn, let user = session.user else { return }
            BrowserDownloadStore.shared.activate(account: user.sid.isEmpty ? user.uid : user.sid, epoch: session.requestEpoch)
            downloadSessionEpoch = session.requestEpoch
        }
        downloadScope = BrowserDownloadStore.shared.scope
        learningPlatform = LearningPlatform.allCases.first { $0.accepts(WebVPN.unwrap(url) ?? url) }
        if let learningPlatform, let identifier = session?.learningBrowserIdentifier(for: learningPlatform) {
            useLearningProfile(identifier)
        } else if let service, let user = session?.user,
                  let identifier = LearningBrowserProfiles().identifier(account: user.sid.isEmpty ? user.uid : user.sid, service: service) {
            useLearningProfile(identifier)
        }
        Task { await session?.cleanRetiredLearningBrowsers() }
        session?.restoreLearningSession()
        clientEpoch = client.sessionGeneration
        webView.customUserAgent = client.browserUserAgent ?? HTTPClient.userAgent
        isLoading = true
        let destination = service == .payment || paymentResumeURL != nil ? source : await client.prepareBrowserURL(url)
        let store = webView.configuration.websiteDataStore.httpCookieStore
        if let learningPlatform, webView.configuration.websiteDataStore.isPersistent {
            let existing = await store.allCookies()
            guard !Task.isCancelled, client.sessionGeneration == clientEpoch, learningScopeIsCurrent?() != false else { return }
            let keepsNativeMOOC: Bool
            if learningPlatform == .mooc, let session {
                guard session.requestEpoch == downloadSessionEpoch else { return }
                keepsNativeMOOC = !session.importBrowserMOOCCookies(existing, observedOnPage: false)
            } else {
                // Durable WebKit cookies may have renewed after the last Keychain snapshot.
                client.absorbBrowserCookies(existing.filter(learningPlatform.ownsCookie))
                keepsNativeMOOC = false
            }
            let scoped = client.browserCookies().filter(learningPlatform.ownsCookie)
            if keepsNativeMOOC {
                for cookie in existing where learningPlatform.ownsCookie(cookie)
                    && !scoped.contains(where: { $0.domain == cookie.domain && $0.path == cookie.path && $0.name == cookie.name }) {
                    guard !Task.isCancelled, client.sessionGeneration == clientEpoch, learningScopeIsCurrent?() != false else { return }
                    await store.deleteCookie(cookie)
                }
            }
            let saved = Set(existing.map(SavedWebSession.Cookie.init))
            for cookie in scoped {
                guard !Task.isCancelled, client.sessionGeneration == clientEpoch, learningScopeIsCurrent?() != false else { return }
                if !saved.contains(SavedWebSession.Cookie(cookie)) { await store.setCookie(cookie) }
            }
        } else if let service, webView.configuration.websiteDataStore.isPersistent {
            let existing = await store.allCookies()
            guard !Task.isCancelled, client.sessionGeneration == clientEpoch else { return }
            for cookie in client.browserCookies() {
                let host = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
                let preserved = service.owns(host: host) && existing.contains {
                    $0.name == cookie.name && $0.domain == cookie.domain && $0.path == cookie.path
                }
                if !preserved { await store.setCookie(cookie) }
            }
        } else {
            for cookie in client.browserCookies() { await store.setCookie(cookie) }
        }
        guard !Task.isCancelled, client.sessionGeneration == clientEpoch, learningScopeIsCurrent?() != false else { return }
        store.add(self)
        entryURL = destination
        currentURL = destination
        if UIApplication.shared.applicationState == .background { webView.frame = CGRect(x: 0, y: 0, width: 390, height: 844) }
        webView.load(URLRequest(url: destination))
    }

    private func updateState() {
        currentURL = webView.url ?? entryURL
        title = webView.title ?? ""
        progress = webView.estimatedProgress
        isLoading = webView.isLoading
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
    }

    func reload() {
        error = nil
        if webView.url != nil { webView.reload() } else { goToEntry() }
    }

    func saveNativeFormDraft(document: NativeServiceDocument?, values: [String: String]) {
        guard let document, let session, session.phase == .loggedIn,
              session.requestEpoch == downloadSessionEpoch,
              let context = nativeDocumentContext, context.token == document.token,
              context.epoch == session.requestEpoch, context.url == webView.url else { return }
        nativeFormDraft.save(document: document, values: values, url: context.url, epoch: context.epoch)
    }

    func takeNativeFormDraft(for document: NativeServiceDocument) -> [String: String] {
        guard let session, session.phase == .loggedIn, session.requestEpoch == downloadSessionEpoch,
              let url = webView.url else { nativeFormDraft.clear(); return [:] }
        nativeDocumentContext = (document.token, url, session.requestEpoch)
        return nativeFormDraft.take(for: document, url: url, epoch: session.requestEpoch)
    }

    /// Automatic consumers may only reload a completed, confirmed GET document.
    /// WebKit's generic reload can replay a school authentication or business POST.
    @discardableResult
    func reloadReadOnlyDocument() -> Bool {
        guard !isLoading, pendingDocumentRequest == nil,
              !documentUnsafeMethod, !provisionalUnsafeMethod,
              let request = documentRequest, (request.httpMethod ?? "GET").uppercased() == "GET",
              let current = webView.url, current == documentResponseURL,
              ["http", "https"].contains(current.scheme?.lowercased() ?? "") else { return false }
        reload()
        return true
    }

    func goToEntry() {
        guard let entryURL else { return }
        error = nil
        webView.load(URLRequest(url: entryURL))
    }

    func toggleDesktop() {
        desktopMode.toggle()
        webView.configuration.defaultWebpagePreferences.preferredContentMode = desktopMode ? .desktop : .mobile
        reload()
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 preferences: WKWebpagePreferences, decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        preferences.preferredContentMode = desktopMode ? .desktop : .mobile
        guard let url = navigationAction.request.url else { decisionHandler(.cancel, preferences); return }
        if savedLearningSnapshot != nil {
            let source = WebVPN.unwrap(url) ?? url
            let allowed = ["http", "https"].contains(url.scheme?.lowercased() ?? "") &&
                learningPlatform?.accepts(source) == true && navigationAction.targetFrame?.isMainFrame == true &&
                !navigationAction.shouldPerformDownload && (navigationAction.request.httpMethod ?? "GET") == "GET"
            decisionHandler(allowed ? .allow : .cancel, preferences)
            return
        }
        // Gateway HTML rewrites most links; handle absolute links and popups that escape that rewriting.
        // Never replay a POST: WebKit may not expose its body, and reloading it could lose a login form.
        if navigationAction.targetFrame?.isMainFrame != false,
           (navigationAction.request.httpMethod ?? "GET") == "GET",
           let destination = routedDestination(url), destination != url {
            decisionHandler(.cancel, preferences)
            var request = navigationAction.request
            request.url = destination
            request.setValue(nil, forHTTPHeaderField: "Cookie")
            request.setValue(nil, forHTTPHeaderField: "Authorization")
            webView.load(request)
            return
        }
        let scheme = url.scheme?.lowercased() ?? ""
        if ["http", "https", "about", "blob", "data"].contains(scheme) {
            if navigationAction.targetFrame?.isMainFrame == true, !navigationAction.shouldPerformDownload {
                convertedToDownload = false
                if pendingDocumentRequest == nil { provisionalUnsafeMethod = false }
                var request = navigationAction.request
                provisionalUnsafeMethod = provisionalUnsafeMethod || (request.httpMethod ?? "GET").uppercased() != "GET"
                if request.value(forHTTPHeaderField: "Referer") == nil,
                   let source = navigationAction.sourceFrame.request.url {
                    request.setValue(Self.downloadReferer(from: source, to: url), forHTTPHeaderField: "Referer")
                }
                pendingDocumentRequest = request
            }
            decisionHandler(navigationAction.shouldPerformDownload ? .download : .allow, preferences)
        } else {
            decisionHandler(.cancel, preferences)
            let destinations = ["tel": "电话", "mailto": "邮件", "sms": "信息",
                                "weixin": "微信", "alipay": "支付宝", "alipays": "支付宝"]
            guard let destination = destinations[scheme] else {
                error = "当前链接需要其他应用打开，可从菜单复制链接"
                return
            }
            // Allow normal top-level payment redirects, but only the person can authorize leaving this app.
            guard navigationAction.targetFrame?.isMainFrame != false,
                  let title = dialogTitle(for: navigationAction.sourceFrame) else { return }
            let page = navigationGeneration
            let alert = UIAlertController(title: title, message: "要打开“\(destination)”继续吗？", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            alert.addAction(UIAlertAction(title: "打开", style: .default) { [weak self] _ in
                guard let self, self.acceptsPageAction(page) else { return }
                UIApplication.shared.open(url)
            })
            Self.present(alert, in: webView) {}
        }
    }

    private func routedDestination(_ url: URL) -> URL? {
        if service == .payment || paymentResumeURL != nil {
            let source = WebVPN.unwrap(url) ?? url
            if ["pay.neu.edu.cn", "pass.neu.edu.cn"].contains(source.host?.lowercased() ?? "") { return source }
            return url
        }
        return client?.browserDestination(for: url)
    }

    func recoverAfterNetworkChange() async {
        guard let client, let session, session.phase == .loggedIn, session.requestEpoch == downloadSessionEpoch,
              client.sessionGeneration == clientEpoch, error != nil || isLoading,
              !documentUnsafeMethod, !provisionalUnsafeMethod else { return }
        if webView.url != nil {
            let dirty = try? await webView.callAsyncJavaScript(#"""
            return Array.from(document.querySelectorAll('input,textarea,select,[contenteditable=true]')).some(el=> {
                if (el.isContentEditable) return true;
                if (el.type==='hidden') return false;
                if (el.type==='checkbox'||el.type==='radio') return el.checked!==el.defaultChecked;
                if (el.tagName==='SELECT') {
                    const options=Array.from(el.options);
                    return options.some(o=>o.defaultSelected) || el.multiple
                        ? options.some(o=>o.selected!==o.defaultSelected) : el.selectedIndex!==options.findIndex(o=>!o.disabled);
                }
                return el.value!==el.defaultValue;
            });
            """#, arguments: [:], in: nil, contentWorld: .world(name: "NEULumen.NetworkRecovery")) as? Bool
            guard dirty == false else { return }
        }
        guard let current = currentURL ?? entryURL else { return }
        let epoch = session.requestEpoch
        let source = WebVPN.unwrap(current) ?? current
        let destination = service == .payment || paymentResumeURL != nil ? source : await client.prepareBrowserURL(source)
        guard session.requestEpoch == epoch, client.sessionGeneration == clientEpoch, !Task.isCancelled else { return }
        webView.stopLoading(); error = nil
        webView.load(URLRequest(url: destination))
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        let disposition = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition") ?? ""
        let attachment = disposition.split(separator: ";", maxSplits: 1).first?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "attachment"
        if !response.canShowMIMEType || attachment {
            guard savedLearningSnapshot == nil else { return .cancel }
            // Close can run on either side of this decision. Consume the read now,
            // before a delayed didBecome callback can affect a subsequent navigation.
            if response.isForMainFrame {
                convertedToDownload = true
                pendingDocumentRequest = nil
                suspendedRead = nil
            }
            return .download
        }
        if response.isForMainFrame {
            documentMIMEType = BrowserDownloadNames.mime(response.response.mimeType)
            documentResponseURL = response.response.url
            documentRequest = pendingDocumentRequest
            documentUnsafeMethod = provisionalUnsafeMethod || pendingDocumentRequest == nil
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        error = nil
        let interrupted = isClosed ? suspendedRead : nil
        navigationGeneration = UUID()
        telephoneDirectory = nil
        suspendedRead = interrupted.map { ($0.request, navigationGeneration) }
        nativeFormDraft.clear()
        nativeDocumentContext = nil
        electricityPrefillTask?.cancel()
        electricityPrefillNotice = nil
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        pendingDocumentRequest = nil
        updateState()
        guard savedLearningSnapshot == nil else { return }
        Task {
            await syncCookies()
            if attemptedCampusRecovery, let session {
                let page = navigationGeneration
                await CampusBrowserLogin.checkForRejection(in: webView, session: session) {
                    !self.isClosed && self.navigationGeneration == page && session.requestEpoch == self.downloadSessionEpoch
                }
            }
            recoverCampusLoginIfNeeded()
            await resumePaymentAfterLogin()
            await clickCampusUnifiedLoginIfNeeded()
            startElectricityPrefill()
        }
    }

    /// Let the visible, trusted CAS page run the school's own login JS once.
    /// Never replay the page's previous business submission.
    private func recoverCampusLoginIfNeeded() {
        guard !attemptedCampusRecovery, !isClosed, let session, let client,
              session.phase == .loggedIn, session.hasSavedCredentials,
              client.sessionGeneration == clientEpoch, let url = webView.url,
              CampusCredentialBridge.canResume(url) else { return }
        let epoch = session.requestEpoch
        let document = navigationGeneration
        attemptedCampusRecovery = true
        campusRecoveryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await CampusBrowserLogin.attempt(in: self.webView, session: session) {
                session.requestEpoch == epoch && self.navigationGeneration == document &&
                    client.sessionGeneration == self.clientEpoch && self.webView.url == url && !self.isClosed
            }
        }
    }

    /// Reuses this account's saved query, including after the normal school login.
    /// Delayed form rendering is retried only while the same document and identity remain active.
    private func startElectricityPrefill() {
        electricityPrefillTask?.cancel()
        guard let session, session.phase == .loggedIn, let user = session.user,
              let url = webView.url, CampusPaymentEntry.isElectricity(url) else { return }
        let account = user.sid.isEmpty ? user.uid : user.sid
        let room = UserDefaults.standard.string(forKey: "lumen.electric.room." + account) ?? ""
        let epoch = session.requestEpoch
        electricityPrefillTask = Task { [weak self] in
            for _ in 0..<24 {
                guard let self, !Task.isCancelled, self.webView.url == url, session.requestEpoch == epoch else { return }
                await self.prefillElectricityRoom(room)
                if self.electricityPrefillStatus != "unavailable" { return }
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
        }
    }

    func prefillElectricityRoom(_ rawRoom: String) async {
        let room = ElectricRoomKey.normalize(rawRoom)
        guard ElectricRoomKey.isValid(room), let session, session.phase == .loggedIn, let user = session.user,
              session.requestEpoch == downloadSessionEpoch,
              let client, client.sessionGeneration == clientEpoch,
              let url = webView.url, url.user == nil, url.password == nil, url.port == nil || url.port == 443,
              CampusPaymentEntry.isElectricity(url) else { return }
        let account = user.sid.isEmpty ? user.uid : user.sid
        guard ElectricRoomKey.normalize(UserDefaults.standard.string(forKey: "lumen.electric.room." + account) ?? "") == room else { return }
        let epoch = session.requestEpoch
        let result = try? await webView.callAsyncJavaScript(ElectricityPaymentPrefill.script,
            arguments: ["room": room], in: nil, contentWorld: Self.electricityWorld) as? [String: Any]
        guard session.phase == .loggedIn, session.requestEpoch == epoch,
              client.sessionGeneration == clientEpoch, webView.url == url, !Task.isCancelled else { return }
        electricityPrefillStatus = result?["status"] as? String ?? "unavailable"
        switch electricityPrefillStatus {
        case "filled": electricityPrefillNotice = "已沿用查询房间码 \(room)，请核对房间后缴费。"
        case "kept": electricityPrefillNotice = "学校页面已有房间信息，请核对后缴费；本机查询房间码为 \(room)。"
        case "edited": electricityPrefillNotice = "已保留你修改的房间信息，请核对后缴费。"
        default: electricityPrefillNotice = "查询房间码 \(room)，请在学校表单核对房间。"
        }
    }

    private func resumePaymentAfterLogin() async {
        guard !Task.isCancelled, !isClosed, !webView.isLoading,
              let paymentResumeURL, !paymentResumeAttempted,
              let session, session.phase == .loggedIn, session.requestEpoch == downloadSessionEpoch,
              let current = webView.url, let client, client.sessionGeneration == clientEpoch else { return }
        let source = WebVPN.unwrap(current) ?? current
        guard NativeCampusService.payment.allowsNativeDocument(source),
              ["/openPortal", "/openPortal/", "/portal.html", "/index.html", "/openApplication"].contains(source.path) else { return }
        // The public root is a login redirect, not proof of a successful CAS landing.
        // Resume one verified GET destination, never the login/business POST or a dorm-room query.
        paymentResumeAttempted = true
        webView.load(URLRequest(url: paymentResumeURL))
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { show(error) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { show(error) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { error = "网页进程已停止，请重新加载" }

    private func show(_ failure: Error) {
        let nsError = failure as NSError
        // Attachment conversion is a navigation policy interruption, not a page-load failure.
        if nsError.code == NSURLErrorCancelled || (nsError.domain == "WebKitErrorDomain" && nsError.code == 102) { return }
        pendingDocumentRequest = nil
        error = NetworkError.from(failure).message
        isLoading = false
    }

    private func syncCookies() async {
        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        guard let client, client.sessionGeneration == clientEpoch, learningScopeIsCurrent?() != false else { return }
        if learningPlatform == .mooc, let session {
            guard entryURL != nil, session.requestEpoch == downloadSessionEpoch else { return }
            session.importBrowserMOOCCookies(cookies, observedOnPage: true)
        } else if let learningPlatform {
            client.replaceLearningCookies(cookies, platform: learningPlatform)
            session?.persistLearningSession()
        } else { client.absorbBrowserCookies(cookies) }
    }

    /// At most one automatic sign-in attempt per browser, including redirect failures.
    private func clickCampusUnifiedLoginIfNeeded() async {
        guard !attemptedCGLogin, let current = webView.url,
              (WebVPN.unwrap(current) ?? current).host == "neucsecg.neu.edu.cn" else { return }
        attemptedCGLogin = true
        _ = try? await webView.callAsyncJavaScript(CGAssignmentReport.campusLoginScript,
            arguments: [:], in: nil, contentWorld: .page)
    }

    func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        cookieSaveTask?.cancel()
        cookieSaveTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) }
            catch { return }
            await self?.syncCookies()
        }
    }

    func close() {
        isClosed = true
        campusRecoveryTask?.cancel()
        campusRecoveryTask = nil
        // Retain an interrupted read, never a submission or a completed form.
        // In particular, a POST -> GET redirect chain remains unsafe to replay.
        let initialReadPending = entryURL != nil && webView.url == nil && documentResponseURL == nil && documentRequest == nil
        if webView.isLoading || initialReadPending { suspendedRead = nil }
        if webView.isLoading || initialReadPending, !provisionalUnsafeMethod, !convertedToDownload {
            let request: URLRequest?
            if let pendingDocumentRequest { request = pendingDocumentRequest }
            else if !documentUnsafeMethod, let documentRequest { request = documentRequest }
            else if documentResponseURL == nil, let entryURL { request = URLRequest(url: entryURL) }
            else { request = nil }
            if let request, (request.httpMethod ?? "GET").uppercased() == "GET",
               let scheme = request.url?.scheme?.lowercased(), ["http", "https"].contains(scheme) {
                suspendedRead = (request, navigationGeneration)
            }
        }
        webView.stopLoading()
        electricityPrefillTask?.cancel()
        electricityPrefillTask = nil
        cookieSaveTask?.cancel()
        webView.configuration.websiteDataStore.httpCookieStore.remove(self)
        // BrowserDownloadStore, not this screen, owns ongoing WKDownload instances.
    }

    func saveSession() async {
        cookieSaveTask?.cancel()
        await syncCookies()
        session?.persistWebSession()
    }

    func syncCardBalance() async throws -> CardBalance {
        guard let client, client.sessionGeneration == clientEpoch, let current = webView.url else {
            throw NetworkError(message: "登录状态已更新，请关闭并重新打开一卡通网页后同步")
        }
        let original = WebVPN.unwrap(current) ?? current
        guard original.host == "ecard.neu.edu.cn" else {
            throw NetworkError(message: "请先完成认证并进入一卡通网页")
        }
        isSyncing = true
        defer { isSyncing = false }
        if let visible = try? await CardWebBridge.readBalance(in: webView, attempts: 1) {
            guard client.sessionGeneration == clientEpoch, !Task.isCancelled else { throw CancellationError() }
            await syncCookies()
            return visible
        }
        try Task.checkCancellation()
        let base = URL(string: PortalClient.cardHomePath, relativeTo: original)!.absoluteURL
        let target = WebVPN.isWrapped(current.absoluteString) ? URL(string: WebVPN.wrap(base.absoluteString))! : base
        let raw = try await webView.callAsyncJavaScript(#"""
        const response = await fetch(url, {credentials:'include'});
        if (!response.ok || response.url.includes('/tpass/login')) throw new Error('一卡通网页尚未完成认证');
        return await response.text();
        """#, arguments: ["url": target.absoluteString], in: nil, contentWorld: .page)
        guard client.sessionGeneration == clientEpoch, !Task.isCancelled else { throw CancellationError() }
        await syncCookies()
        if let balance = try? PortalClient.parseCardBalance(fromHTML: raw as? String ?? "") { return balance }
        var request = URLRequest(url: target)
        request.setValue(current.absoluteString, forHTTPHeaderField: "Referer")
        webView.load(request)
        let balance = try await CardWebBridge.readBalance(in: webView)
        guard client.sessionGeneration == clientEpoch, !Task.isCancelled else { throw CancellationError() }
        await syncCookies()
        return balance
    }

    func syncGrades() async throws -> GradeReport {
        let gatewayPrefixes = ["https://jwxt.neu.edu.cn/", "http://jwxt.neu.edu.cn/"].map { WebVPN.wrap($0) }
        guard let url = webView.url,
              url.host == "jwxt.neu.edu.cn" || gatewayPrefixes.contains(where: { url.absoluteString.hasPrefix($0) }) else {
            throw NetworkError(message: "请先完成认证，进入教务系统学生首页")
        }
        isSyncing = true
        defer { isSyncing = false }
        let raw = try await webView.callAsyncJavaScript(AcademicResponse.browserScript, arguments: [:], in: nil, contentWorld: .page)
        await syncCookies()
        return try AcademicResponse.browserReport(raw ?? [:])
    }

    func syncCGAssignments() async throws -> CGAssignmentReport {
        isSyncing = true
        defer { isSyncing = false }
        for _ in 0..<200 {
            try Task.checkCancellation()
            if webView.url != nil && !webView.isLoading { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard let client, client.sessionGeneration == clientEpoch, let current = webView.url else { throw CancellationError() }
        let original = WebVPN.unwrap(current) ?? current
        guard original.host == "neucsecg.neu.edu.cn" else {
            throw NetworkError(message: "请先打开 CG 实验平台并完成登录")
        }
        let direct = URL(string: "/assignment/", relativeTo: original)!.absoluteURL
        let root = WebVPN.isWrapped(current.absoluteString) ? URL(string: WebVPN.wrap(direct.absoluteString))! : direct
        let raw = try await webView.callAsyncJavaScript(CGAssignmentReport.browserScript,
            arguments: ["rootURL": root.absoluteString, "originalRootURL": direct.absoluteString], in: nil, contentWorld: .page)
        guard client.sessionGeneration == clientEpoch, !Task.isCancelled else { throw CancellationError() }
        let report = try CGAssignmentReport.decode(raw ?? [:])
        try checkSavedLearning()
        if savedLearningSnapshot == nil { await syncCookies() }
        return report
    }

    func syncAssignments(_ platform: LearningPlatform, previous: LearningAssignmentReport? = nil) async throws -> LearningAssignmentReport {
        isSyncing = true
        defer { isSyncing = false }
        for _ in 0..<200 {
            try Task.checkCancellation()
            if webView.url != nil && !webView.isLoading { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard let client, client.sessionGeneration == clientEpoch else { throw CancellationError() }
        guard let current = webView.url, platform.accepts(current) else {
            throw NetworkError(message: "请先进入\(platform.title)网页并完成登录")
        }
        let report = try await LearningWebReader(webView: webView).read(platform, previous: previous)
        guard client.sessionGeneration == clientEpoch, !Task.isCancelled else { throw CancellationError() }
        try checkSavedLearning()
        if savedLearningSnapshot == nil { await syncCookies() }
        return report
    }

    func openCardQuery(_ title: String) async throws {
        for _ in 0..<200 {
            try Task.checkCancellation()
            if !webView.isLoading, webView.url != nil {
                let found = try? await webView.callAsyncJavaScript(#"""
                const wanted = title.replace(/\s/g, '');
                function visit(doc, depth) {
                  if (!doc || depth > 4) return false;
                  for (const link of doc.querySelectorAll('a')) {
                    const name = link.textContent.replace(/\s/g, '').replace('检到卡', '捡到卡');
                    if (name === wanted) { link.click(); return true; }
                  }
                  for (const frame of doc.querySelectorAll('iframe,frame')) {
                    try { if (visit(frame.contentDocument, depth + 1)) return true; } catch (_) {}
                  }
                  return false;
                }
                return visit(document, 0);
                """#, arguments: ["title": title], in: nil, contentWorld: .page)
                if found as? Bool == true { return }
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw NetworkError(message: "请完成一卡通认证后，在网页菜单中选择“\(title)”")
    }

    func exportPDF() async {
        guard let token = validDownloadScope() else { notifyDownload("登录状态已改变，请关闭并重新打开网页。"); return }
        guard !isCurrentPDF else { downloadCurrentFile(); return }
        do {
            let data = try await webView.pdf(configuration: WKPDFConfiguration())
            guard validDownloadScope() == token else { return }
            if BrowserDownloadStore.shared.saveWebpagePDF(data, title: title.isEmpty ? "网页导出" : title, scope: token) {
                showsDownloads = true
            } else { notifyDownload("PDF 保存失败，请在下载管理中查看存储提示。") }
        } catch { notifyDownload("PDF 导出失败，请等待网页加载完成后重试。") }
    }

    func downloadCurrentFile() {
        guard let token = validDownloadScope() else { notifyDownload("登录状态已改变，请关闭并重新打开网页。"); return }
        guard !webView.isLoading, let mime = documentMIMEType, !BrowserDownloadNames.isHTML(mime),
              let target = documentResponseURL, ["http", "https", "blob", "data"].contains(target.scheme?.lowercased() ?? "") else {
            notifyDownload("当前是普通网页或尚未识别到文件。网页请使用“导出网页为 PDF”，嵌入文档请先用网页中的原文件链接打开。"); return
        }
        guard !documentUnsafeMethod, let original = documentRequest,
              (original.httpMethod ?? "GET").uppercased() == "GET" else {
            notifyDownload("此文档来自 POST 提交或无法确认的请求，不能安全地改为 GET 重放。请返回原网页使用下载按钮；原网页的附件响应可直接保存，不会重新提交表单。"); return
        }
        // Keep the actual WebKit/gateway URL. Credentials stay in this WKWebsiteDataStore.
        // Do not copy Authorization, Cookie, Range or signed headers across redirects.
        var request = URLRequest(url: target)
        if let value = original.value(forHTTPHeaderField: "Referer"), let source = URL(string: value) {
            request.setValue(Self.downloadReferer(from: source, to: target), forHTTPHeaderField: "Referer")
        }
        BrowserDownloadStore.shared.start(request, in: webView, scope: token, requirePDF: isCurrentPDF)
        showsDownloads = true
    }

    private func validDownloadScope() -> UUID? {
        guard let downloadScope, BrowserDownloadStore.shared.accepts(downloadScope),
              client?.sessionGeneration == clientEpoch else { return nil }
        if let session {
            guard session.phase == .loggedIn, session.requestEpoch == downloadSessionEpoch,
                  let user = session.user else { return nil }
            let identity = user.sid.isEmpty ? user.uid : user.sid
            guard BrowserDownloadFiles.accountKey(identity.trimmingCharacters(in: .whitespacesAndNewlines)) == BrowserDownloadStore.shared.accountKey else { return nil }
        }
        return downloadScope
    }

    private func notifyDownload(_ text: String) {
        downloadNotice = text
        showsDownloadNotice = true
    }

    /// Same-origin Referer is preserved; cross-origin is origin-only, downgrade sends none.
    private static func downloadReferer(from source: URL, to target: URL) -> String? {
        guard ["http", "https"].contains(source.scheme?.lowercased() ?? ""),
              ["http", "https"].contains(target.scheme?.lowercased() ?? ""),
              !(source.scheme == "https" && target.scheme == "http"),
              var parts = URLComponents(url: source, resolvingAgainstBaseURL: false) else { return nil }
        parts.user = nil
        parts.password = nil
        parts.fragment = nil
        if source.scheme != target.scheme || source.host != target.host || source.port != target.port {
            parts.path = "/"
            parts.query = nil
        }
        return parts.url?.absoluteString
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.targetFrame == nil { webView.load(action.request) }
        return nil
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        guard let token = validDownloadScope() else { download.cancel(nil); return }
        BrowserDownloadStore.shared.adopt(download, from: webView, scope: token)
    }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        guard let token = validDownloadScope() else { download.cancel(nil); return }
        BrowserDownloadStore.shared.adopt(download, from: webView, scope: token,
            requirePDF: BrowserDownloadNames.isPDF(navigationResponse.response.mimeType))
    }

    static func present(_ alert: UIAlertController, in webView: WKWebView, fallback: () -> Void) {
        guard UIApplication.shared.applicationState != .background else { fallback(); return }
        guard var controller = webView.window?.rootViewController else { fallback(); return }
        while let presented = controller.presentedViewController { controller = presented }
        guard !(controller is UIAlertController) else { fallback(); return }
        controller.present(alert, animated: true)
    }

    // 定位由 WebKit 按需发起系统与网站两层授权，Info.plist 提供使用期间定位说明。
    // 媒体和运动权限也交由 WebKit 显示来源明确的授权提示。
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(UIApplication.shared.applicationState == .background ? .deny : .prompt)
    }

    func webView(_ webView: WKWebView, requestDeviceOrientationAndMotionPermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(.prompt)
    }
    private func acceptsPageAction(_ page: UUID) -> Bool {
        guard !isClosed, navigationGeneration == page, webView.window != nil,
              UIApplication.shared.applicationState == .active else { return false }
        if let session { return session.requestEpoch == downloadSessionEpoch }
        return true
    }

    private func dialogTitle(for frame: WKFrameInfo) -> String? {
        guard frame.isMainFrame, acceptsPageAction(navigationGeneration) else { return nil }
        let origin = frame.securityOrigin
        let scheme = origin.protocol.lowercased()
        guard ["http", "https"].contains(scheme), !origin.host.isEmpty else { return nil }
        var parts = URLComponents()
        parts.scheme = scheme
        parts.host = origin.host
        if origin.port > 0 && origin.port != (scheme == "https" ? 443 : 80) { parts.port = origin.port }
        guard let site = parts.string else { return nil }
        return "网页 · " + site
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        guard let title = dialogTitle(for: frame) else { completionHandler(); return }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default) { _ in completionHandler() })
        Self.present(alert, in: webView, fallback: completionHandler)
    }
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        guard let title = dialogTitle(for: frame) else { completionHandler(false); return }
        let page = navigationGeneration
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "确定", style: .default) { [weak self] _ in completionHandler(self?.acceptsPageAction(page) == true) })
        Self.present(alert, in: webView) { completionHandler(false) }
    }
    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        guard let title = dialogTitle(for: frame) else { completionHandler(nil); return }
        let page = navigationGeneration
        let alert = UIAlertController(title: title, message: prompt, preferredStyle: .alert)
        alert.addTextField { $0.text = defaultText }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(nil) })
        alert.addAction(UIAlertAction(title: "确定", style: .default) { [weak self, weak alert] _ in
            completionHandler(self?.acceptsPageAction(page) == true ? alert?.textFields?.first?.text : nil)
        })
        Self.present(alert, in: webView) { completionHandler(nil) }
    }
}
