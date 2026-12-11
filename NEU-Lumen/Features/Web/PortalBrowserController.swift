import Observation
import SwiftUI
import UIKit
import WebKit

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
        if let platform = request.learningPlatform {
            let report = try await browser.syncAssignments(platform, previous: repo.assignmentReports[platform])
            try validateSync(epoch)
            repo.applyAssignments(report, platform: platform)
        } else if request.cgMode {
            let report = try await browser.syncCGAssignments()
            try validateSync(epoch)
            repo.applyCGReport(report)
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
