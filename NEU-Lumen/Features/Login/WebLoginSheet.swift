import Observation
import SwiftUI
import UIKit
import WebKit

struct WebLoginSheet: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppEnvironment.self) private var environment
    var rememberCredentials = true
    let onCookies: (WebLoginSession) async -> Bool

    func makeUIViewController(context: Context) -> UINavigationController {
        let controller = CampusWebLoginController(session: environment.session, rememberCredentials: rememberCredentials,
                                                 onCookies: onCookies)
        controller.onClose = { dismiss() }
        return UINavigationController(rootViewController: controller)
    }

    func updateUIViewController(_ navigation: UINavigationController, context: Context) {
        guard let controller = navigation.viewControllers.first as? CampusWebLoginController else { return }
        controller.onCookies = onCookies
        controller.onClose = { dismiss() }
    }
}

@MainActor
final class CampusWebLoginController: UIViewController {
    private let session: SessionStore
    private let remember: UISwitch
    private let content = UIView()
    private let loading = UIView()
    private let errorLabel = UILabel()
    private var gatewayOverride: Bool?
    private var webView: WKWebView?
    private var driver: CampusWebLoginDriver?
    var onCookies: (WebLoginSession) async -> Bool
    var onClose: (() -> Void)?

    init(session: SessionStore, rememberCredentials: Bool = true, onCookies: @escaping (WebLoginSession) async -> Bool) {
        self.session = session
        self.onCookies = onCookies
        let toggle = UISwitch()
        toggle.isOn = rememberCredentials
        remember = toggle
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "统一身份认证"
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.close()
        })
        view.backgroundColor = .systemBackground
        view.tintColor = AppTheme.tintColor
        buildLayout()
        updateMenu()
        observeError()
        loadEntry()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || navigationController?.isBeingDismissed == true || view.window == nil { disconnectBrowser() }
    }

    private func buildLayout() {
        let heading = makeLabel("本机自动登录", style: .subheadline)
        let caption = makeLabel("认证成功后将账号密码保存到钥匙串，会话过期时自动续登", style: .caption2)
        caption.textColor = .secondaryLabel
        let description = UIStackView(arrangedSubviews: [heading, caption])
        description.axis = .vertical
        description.spacing = 3
        remember.accessibilityLabel = "本机自动登录"
        remember.setContentHuggingPriority(.required, for: .horizontal)
        remember.addAction(UIAction { [weak self] _ in self?.rememberDidChange() }, for: .valueChanged)
        let settings = UIStackView(arrangedSubviews: [description, remember])
        settings.alignment = .center
        settings.spacing = 12
        settings.isLayoutMarginsRelativeArrangement = true
        settings.directionalLayoutMargins = .init(top: 8, leading: 16, bottom: 8, trailing: 16)
        settings.backgroundColor = .secondarySystemBackground
        errorLabel.font = .preferredFont(forTextStyle: .caption2)
        errorLabel.adjustsFontForContentSizeCategory = true
        errorLabel.textColor = .systemOrange
        errorLabel.numberOfLines = 0
        errorLabel.isHidden = true
        let alert = UIStackView(arrangedSubviews: [errorLabel])
        alert.isLayoutMarginsRelativeArrangement = true
        alert.directionalLayoutMargins = .init(top: 4, leading: 16, bottom: 4, trailing: 16)
        alert.backgroundColor = .secondarySystemBackground

        let page = UIStackView(arrangedSubviews: [settings, alert, content])
        page.axis = .vertical
        page.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(page)
        NSLayoutConstraint.activate([
            page.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            page.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            page.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
        ])

        loading.backgroundColor = .systemBackground
        pin(loading, in: content)
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.startAnimating()
        let status = makeLabel("正在选择校内 / 校外登录入口…", style: .footnote)
        status.textAlignment = .center
        let wait = UIStackView(arrangedSubviews: [spinner, status])
        wait.axis = .vertical
        wait.alignment = .center
        wait.spacing = 12
        wait.translatesAutoresizingMaskIntoConstraints = false
        loading.addSubview(wait)
        NSLayoutConstraint.activate([
            wait.centerXAnchor.constraint(equalTo: loading.centerXAnchor),
            wait.centerYAnchor.constraint(equalTo: loading.centerYAnchor),
            wait.widthAnchor.constraint(lessThanOrEqualTo: loading.widthAnchor, constant: -32)
        ])
    }

    private func makeLabel(_ text: String, style: UIFont.TextStyle) -> UILabel {
        let label = UILabel()
        label.text = text
        label.numberOfLines = 0
        label.font = .preferredFont(forTextStyle: style)
        label.adjustsFontForContentSizeCategory = true
        return label
    }

    private func pin(_ child: UIView, in parent: UIView) {
        child.translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(child)
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
            child.topAnchor.constraint(equalTo: parent.topAnchor),
            child.bottomAnchor.constraint(equalTo: parent.bottomAnchor)
        ])
    }

    private func observeError() {
        let error = withObservationTracking { session.lastError } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeError() }
        }
        errorLabel.text = error
        errorLabel.superview?.isHidden = error == nil
        errorLabel.isHidden = error == nil
    }

    private func updateMenu() {
        let routes: [(String, Bool?)] = [("自动检测", nil), ("校内直连", false), ("校外 WebVPN", true)]
        let actions = routes.map { title, route in
            UIAction(title: title, state: route == gatewayOverride ? .on : .off) { [weak self] _ in
                guard let self, self.gatewayOverride != route else { return }
                self.gatewayOverride = route
                self.updateMenu()
                self.loadEntry()
            }
        }
        let menu = UIMenu(title: "登录入口", children: actions)
        let entry = UIBarButtonItem(image: UIImage(systemName: "network"), menu: menu)
        entry.accessibilityLabel = "登录入口"
        navigationItem.rightBarButtonItem = entry
    }

    private func loadEntry() {
        disconnectBrowser()
        loading.isHidden = false
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let driver = CampusWebLoginDriver()
        driver.rememberCredentials = remember.isOn
        driver.automaticCredentials = { [weak session] in session?.beginBrowserPasswordLogin() }
        driver.onPasswordRejected = { [weak session] in session?.pauseRejectedBrowserPasswordLogin() }
        driver.onPortalLanding = { [weak self] captured in
            guard let self else { return false }
            let success = await self.onCookies(captured)
            if success { self.close() }
            return success
        }
        configuration.userContentController.add(driver, contentWorld: CampusWebLoginDriver.credentialWorld,
                                                name: CampusCredentialBridge.handler)
        installDraftScript(in: configuration)
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.customUserAgent = session.client.browserUserAgent
        web.navigationDelegate = driver
        web.scrollView.keyboardDismissMode = .interactive
        self.webView = web
        self.driver = driver
        pin(web, in: content)
        content.bringSubviewToFront(loading)
        driver.begin(web, client: session.client,
                     reuseSession: session.phase == .loggedIn && session.canAutomaticallySignIn,
                     gatewayOverride: gatewayOverride) { [weak self] in self?.loading.isHidden = true }
    }

    private func installDraftScript(in configuration: WKWebViewConfiguration) {
        configuration.userContentController.removeAllUserScripts()
        configuration.userContentController.addUserScript(WKUserScript(
            source: CampusCredentialBridge.draftScript(rememberCredentials: remember.isOn),
            injectionTime: .atDocumentStart, forMainFrameOnly: true, in: CampusWebLoginDriver.credentialWorld))
    }

    private func rememberDidChange() {
        guard let webView, let driver else { return }
        let enabled = remember.isOn
        driver.rememberCredentials = enabled
        if !enabled { driver.credentials = nil }
        installDraftScript(in: webView.configuration)
        Task { @MainActor [weak webView] in
            _ = try? await webView?.callAsyncJavaScript("window.__lumenRememberLogin = enabled;",
                arguments: ["enabled": enabled], in: nil, contentWorld: CampusWebLoginDriver.credentialWorld)
        }
    }

    private func disconnectBrowser() {
        driver?.captureTask?.cancel()
        driver?.credentials = nil
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: CampusCredentialBridge.handler,
                                                                                contentWorld: CampusWebLoginDriver.credentialWorld)
        webView?.navigationDelegate = nil
        webView?.stopLoading()
        webView?.removeFromSuperview()
        webView = nil
        driver = nil
    }

    private func close() {
        disconnectBrowser()
        if let onClose { onClose() }
        else { navigationController?.dismiss(animated: true) }
    }
}

@MainActor
private final class CampusWebLoginDriver: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    static let credentialWorld = WKContentWorld.world(name: "NEULumen.CampusLogin")
    var rememberCredentials = true
    var credentials: CampusLoginCredentials?
    var automaticCredentials: (() -> CampusLoginCredentials?)?
    var onPasswordRejected: (() -> Void)?
    private var attemptedAutomaticLogin = false
    var onPortalLanding: ((WebLoginSession) async -> Bool)?
    var captureTask: Task<Void, Never>?
    private var flow = PortalLoginFlow()
    private var gatewayFirst = false
    private var completed = false
    private var capturing = false

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard rememberCredentials, !completed, message.name == CampusCredentialBridge.handler,
              message.frameInfo.isMainFrame, let url = message.frameInfo.request.url,
              message.frameInfo.securityOrigin.host == url.host,
              CampusCredentialBridge.isLoginURL(url) || CampusCredentialBridge.isGatewayLoginURL(url),
              let value = message.body as? [String: Any],
              let username = value["username"] as? String, let password = value["password"] as? String else { return }
        credentials = CampusLoginCredentials(username: username, password: password)
    }

    func begin(_ webView: WKWebView, client: PortalClient, reuseSession: Bool, gatewayOverride: Bool?, onPrepared: @escaping () -> Void) {
        captureTask = Task { @MainActor [weak self, weak webView] in
            let entry: URL
            if let gatewayOverride { entry = gatewayOverride ? URL(string: WebVPN.casService)! : CasCrypto.casLoginURL }
            else { entry = await client.browserLoginEntryURL() }
            guard !Task.isCancelled, let self, let webView else { return }
            self.gatewayFirst = WebVPN.isWrapped(entry.absoluteString)
            self.flow = PortalLoginFlow(gatewayFirst: self.gatewayFirst)
            if reuseSession {
                for cookie in client.browserCookies() { await webView.configuration.websiteDataStore.httpCookieStore.setCookie(cookie) }
            }
            guard !Task.isCancelled else { return }
            onPrepared()
            webView.load(URLRequest(url: entry))
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !completed, !capturing, onPortalLanding != nil else { return }
        capturing = true
        captureTask = Task { @MainActor [weak self, weak webView] in
            guard let self, let webView else { return }
            defer { self.capturing = false }
            let initial = await self.readDocument(webView)
            guard !Task.isCancelled, let url = webView.url else { return }
            switch self.flow.action(for: url, hasLoginForm: initial.hasLoginForm) {
            case .wait:
                if self.attemptedAutomaticLogin, CampusCredentialBridge.isLoginURL(url) {
                    let rejected = try? await webView.callAsyncJavaScript(CampusCredentialBridge.rejectionScript,
                        arguments: [:], in: nil, contentWorld: Self.credentialWorld) as? Bool
                    if rejected == true, webView.url == url, !Task.isCancelled { self.onPasswordRejected?() }
                }
                if initial.hasLoginForm, self.rememberCredentials, !self.attemptedAutomaticLogin,
                   CampusCredentialBridge.canResume(url), let saved = self.automaticCredentials?() {
                    self.attemptedAutomaticLogin = true
                    _ = try? await webView.callAsyncJavaScript(CampusCredentialBridge.autofillScript,
                        arguments: ["username": saved.username, "password": saved.password],
                        in: nil, contentWorld: Self.credentialWorld)
                }
                return
            case .navigate(let destination):
                webView.load(URLRequest(url: destination))
            case .capture:
                await self.capture(webView, initial: initial)
            }
        }
    }

    private func readDocument(_ webView: WKWebView) async -> PortalLoginDocument {
        PortalLoginDocument.decode(try? await webView.evaluateJavaScript(PortalLoginDocument.script))
    }

    private func capture(_ webView: WKWebView, initial: PortalLoginDocument) async {
        var user = initial.user
        for _ in 0..<6 {
            guard !Task.isCancelled else { return }
            guard let url = webView.url, PortalLoginFlow.isPersonalPortal(url) else { break }
            let document = await readDocument(webView)
            guard !document.hasLoginForm else { return }
            if let next = document.user { user = user?.merging(next) ?? next }
            if user?.hasCoreProfile == true { break }
            try? await Task.sleep(nanoseconds: 700_000_000)
        }
        guard !Task.isCancelled, let url = webView.url,
              !WebVPN.isSecondAuthURL(url),
              ["personal.neu.edu.cn", "webvpn.neu.edu.cn", "portal.neu.edu.cn"].contains(url.host ?? "") else { return }
        let current = await readDocument(webView)
        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        guard PortalLoginDocument.canComplete(user: user, cookies: cookies, hasLoginForm: current.hasLoginForm) else { return }
        let agent = (try? await webView.evaluateJavaScript("navigator.userAgent")) as? String ?? ""
        guard !Task.isCancelled, webView.url == url, let handler = onPortalLanding else { return }
        completed = await handler(WebLoginSession(cookies: cookies, user: user, userAgent: agent,
                                                  hasLoginForm: current.hasLoginForm,
                                                  credentials: rememberCredentials ? credentials : nil,
                                                  rememberCredentials: rememberCredentials))
        if completed { credentials = nil }
        if !completed { flow = PortalLoginFlow(gatewayFirst: gatewayFirst) }
    }

}
