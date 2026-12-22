import SwiftUI
import UIKit
import WebKit

/// A short-lived school login. The caller owns this store only while the reminder
/// page is open. There is no credential bridge and no access to the portal jar.
struct MathExamBrowser: UIViewControllerRepresentable {
    let viaGateway: Bool
    let website: WKWebsiteDataStore
    let onRead: ([MathExamPortal.Event]) -> Void

    func makeUIViewController(context: Context) -> UINavigationController {
        UINavigationController(rootViewController: MathExamWebController(
            viaGateway: viaGateway, website: website, onRead: onRead))
    }

    func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {}

    static func dismantleUIViewController(_ controller: UINavigationController, coordinator: ()) {
        (controller.viewControllers.first as? MathExamWebController)?.stop()
    }
}

private final class MathExamWebController: UIViewController, WKNavigationDelegate {
    private let viaGateway: Bool
    private let webView: WKWebView
    private let onRead: ([MathExamPortal.Event]) -> Void
    private var reading: Task<Void, Never>?
    private var revision = 0

    init(viaGateway: Bool, website: WKWebsiteDataStore, onRead: @escaping ([MathExamPortal.Event]) -> Void) {
        self.viaGateway = viaGateway
        self.onRead = onRead
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = website
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { nil }

    override func loadView() { view = webView }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = viaGateway ? "数学机考 · WebVPN" : "数学机考 · HTTP"
        navigationItem.prompt = "登录后选择科目，或展开“我的考试”中的场次"
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.stop()
            self?.dismiss(animated: true)
        })
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "读取本页", primaryAction: UIAction { [weak self] _ in
            self?.read()
        })
        toolbarItems = [
            UIBarButtonItem(title: "网站首页", primaryAction: UIAction { [weak self] _ in self?.load("") }),
            .flexibleSpace(),
            UIBarButtonItem(title: "选考", primaryAction: UIAction { [weak self] _ in self?.load("main/xkxt/chooseExam") }),
            .flexibleSpace(),
            UIBarButtonItem(title: "我的考试", primaryAction: UIAction { [weak self] _ in self?.load("main/xkxt/ViewExam") })
        ]
        navigationController?.setToolbarHidden(false, animated: false)
        webView.allowsBackForwardNavigationGestures = true
        webView.navigationDelegate = self
        load("")
    }

    private func load(_ path: String) {
        guard let direct = URL(string: path, relativeTo: MathExamPortal.home)?.absoluteURL else { return }
        let target = viaGateway ? URL(string: WebVPN.wrap(direct.absoluteString)) : direct
        guard let target, allows(target) else { return }
        webView.load(URLRequest(url: target))
    }

    private func allows(_ url: URL) -> Bool {
        guard url.user == nil, url.password == nil else { return false }
        if !viaGateway { return MathExamPortal.isSchoolSite(url) }
        guard url.scheme == "https", url.port == nil || url.port == 443 else { return false }
        return ["webvpn.neu.edu.cn", "pass.neu.edu.cn"].contains(url.host?.lowercased() ?? "")
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url, allows(url), !action.shouldPerformDownload else { return .cancel }
        return .allow
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        revision &+= 1
        reading?.cancel()
        navigationItem.rightBarButtonItem?.isEnabled = false
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        navigationItem.rightBarButtonItem?.isEnabled = true
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled {
            explain("未能打开学校网站。请检查校园网或 WebVPN，也可以返回手动设置提醒。")
        }
    }

    private func read() {
        guard let url = webView.url, allows(url), !webView.isLoading,
              let original = viaGateway ? WebVPN.unwrap(url) : url,
              let page = MathExamPortal.page(original),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            explain("请先登录，进入选考页选中科目，或打开“我的考试”并展开要提醒的场次。")
            return
        }
        parts.query = nil
        parts.fragment = nil
        guard let expected = parts.string else { return }
        let version = revision
        navigationItem.rightBarButtonItem?.isEnabled = false
        reading?.cancel()
        reading = Task { @MainActor [weak self, webView] in
            let raw = try? await webView.callAsyncJavaScript(MathExamPortal.readVisible,
                arguments: ["expectedPage": expected, "mode": page.rawValue], in: nil, contentWorld: .defaultClient)
            guard let self, !Task.isCancelled, version == self.revision else { return }
            self.navigationItem.rightBarButtonItem?.isEnabled = true
            guard webView.url == url, !webView.isLoading, self.viewIfLoaded?.window != nil else { return }
            let events = MathExamPortal.events(raw as? [[String: String]] ?? [], on: page)
            guard !events.isEmpty else {
                self.explain("本页没有可识别的日期。请等待加载完成，选择科目或展开已约考试后再试。也可以返回手动添加。")
                return
            }
            self.onRead(events)
        }
    }

    private func explain(_ text: String) {
        guard presentedViewController == nil, viewIfLoaded?.window != nil else { return }
        let alert = UIAlertController(title: "数学机考", message: text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
    }

    func stop() {
        revision &+= 1
        reading?.cancel()
        reading = nil
        webView.navigationDelegate = nil
        webView.stopLoading()
    }
}
