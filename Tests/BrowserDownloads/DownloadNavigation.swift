import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Exercise the request, response, close, conversion and reentry code with recorded loads.
private final class WKWebView {
    var url: URL?
    var isLoading = false
    var loads = [URLRequest]()
    func load(_ request: URLRequest) { loads.append(request); isLoading = true }
    func stopLoading() { isLoading = false }
    var configuration: WKWebView { self }
    var websiteDataStore: WKWebView { self }
    var httpCookieStore: WKWebView { self }
    func add(_ observer: AnyObject) {}
    func remove(_ observer: AnyObject) {}
}
private struct WKNavigationAction {
    struct Frame { let request: URLRequest; var isMainFrame = true }
    let request: URLRequest
    var sourceFrame: Frame { Frame(request: request) }
    var targetFrame: Frame? { sourceFrame }
    var shouldPerformDownload = false
}
private struct WKNavigationResponse {
    let response: URLResponse
    var canShowMIMEType: Bool
    var isForMainFrame = true
}
private enum WKNavigationResponsePolicy { case allow, download, cancel }
private final class WKDownload { func cancel(_ completion: ((Data?) -> Void)?) { preconditionFailure() } }
@MainActor private final class BrowserDownloadStore {
    static let shared = BrowserDownloadStore()
    var adopted = 0
    func adopt(_ download: WKDownload, from web: WKWebView, scope: UUID, requirePDF: Bool = false) { adopted += 1 }
}
private struct Session {
    enum Phase { case loggedIn }
    let phase = Phase.loggedIn, requestEpoch = UUID(), sessionGeneration = UUID()
    func clear() { preconditionFailure() }
}

@main @MainActor private final class NavigationProbe {
    private let webView = WKWebView(), started = true, client = Session(), nativeFormDraft = Session()
    private let session: Session? = nil, downloadSessionEpoch = UUID(), clientEpoch = UUID()
    private var isClosed = false, isLoading = false, error: String?, savedLearningSnapshot: Int?
    private let navigationGeneration = UUID()
    private var suspendedRead: (request: URLRequest, generation: UUID)?
    private var campusRecoveryTask: Task<Void, Never>?, electricityPrefillTask: Task<Void, Never>?, cookieSaveTask: Task<Void, Never>?
    private var entryURL: URL?, documentMIMEType: String?
    // Document state
    private func validDownloadScope() -> UUID? { downloadSessionEpoch }
    private static func downloadReferer(from: URL, to: URL) -> String? { nil }
    private func reopen() {
        // Resume
    }
    private func begin(_ url: URL, method: String = "GET") {
        var request = URLRequest(url: url)
        request.httpMethod = method
        let navigationAction = WKNavigationAction(request: request)
        webView.load(request)
        // Request
    }
    // Callbacks

    static func main() async {
        let file = URL(string: "https://example.invalid/file")!, page = file.deletingLastPathComponent()
        var failed = [String]()
        for timing in ["beforePolicy", "beforeConversion", "afterConversion", "nextPage", "subframe", "ordinary", "postRedirect"] {
            let probe = NavigationProbe(), download = WKDownload()
            let web = probe.webView
            probe.entryURL = file
            if timing == "postRedirect" { probe.begin(page, method: "POST") }
            probe.begin(file)
            if timing == "beforePolicy" { probe.close() }
            let inline = timing == "ordinary" || timing == "postRedirect"
            let response = URLResponse(url: file, mimeType: inline ? "text/html" : "application/octet-stream",
                                       expectedContentLength: 10, textEncodingName: nil)
            let nav = WKNavigationResponse(response: response, canShowMIMEType: inline, isForMainFrame: timing != "subframe")
            let before = BrowserDownloadStore.shared.adopted
            let action = await probe.webView(web, decidePolicyFor: nav)
            precondition(action == (inline ? .allow : .download))
            if timing == "beforeConversion" { probe.close() }
            if timing == "nextPage" { probe.begin(page) }
            if !inline { probe.webView(web, navigationResponse: nav, didBecome: download) }
            precondition(BrowserDownloadStore.shared.adopted == before + (inline ? 0 : 1))
            if timing == "afterConversion" { web.stopLoading() }
            if !probe.isClosed { probe.close() }
            let initial = web.loads.count
            probe.reopen()
            probe.reopen()
            let expected = timing == "nextPage" ? [page] : ["ordinary", "subframe"].contains(timing) ? [file] : []
            if web.loads.dropFirst(initial).compactMap(\.url) != expected { failed.append(timing) }
        }
        if !failed.isEmpty { print("Wrong resume sequence: \(failed)"); exit(1) }
        print("PASS: download conversion never replays the attachment or consumes another navigation")
    }
}
