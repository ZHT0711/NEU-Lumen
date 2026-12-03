import SwiftUI
import UIKit

/// 门户应用使用学校提供的图标；原生工具不替换门户应用。
struct ServiceAppIcon: View {
    let app: PortalApp
    @State private var loaded: (url: URL, image: UIImage)?

    var body: some View {
        let url = ServiceIconImage.resolve(app.iconUrl)
        Group {
            if let loaded, loaded.url == url {
                Image(uiImage: loaded.image).resizable().scaledToFit()
            } else if let url, let cached = ServiceIconImage.cached(url) {
                Image(uiImage: cached).resizable().scaledToFit()
            } else {
                Image(systemName: "square.grid.2x2").resizable().scaledToFit().foregroundStyle(.tertiary)
            }
        }
        .accessibilityHidden(true)
        .task(id: url) {
            guard let url, loaded?.url != url else { return }
            if let cached = ServiceIconImage.cached(url) {
                loaded = (url, cached)
                return
            }
            loaded = nil
            let image = await ServiceIconImage.load(url)
            guard !Task.isCancelled, let image else { return }
            loaded = (url, image)
        }
    }
}

/// UIKit 连续圆角应用图标容器：同步读取主线程缓存，避免列表刷新时占位图标闪烁。
final class CampusAppIconBadge: UIView {
    private let imageView = UIImageView()
    private let borderLayer = CALayer()
    private let boxSize: CGFloat
    private var currentURL: URL?
    private var loadTask: Task<Void, Never>?

    init(size: CGFloat = 44) {
        self.boxSize = size
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        layer.cornerRadius = round(size * 0.235)
        layer.cornerCurve = .continuous
        clipsToBounds = true

        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageView)

        borderLayer.cornerRadius = layer.cornerRadius
        borderLayer.cornerCurve = .continuous
        borderLayer.borderWidth = 0.5
        layer.addSublayer(borderLayer)

        let inset = round(size * 0.16)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size),
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
            imageView.topAnchor.constraint(equalTo: topAnchor, constant: inset),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -inset)
        ])

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (badge: CampusAppIconBadge, _) in
            badge.updateAppearance()
        }
        updateAppearance()
    }

    required init?(coder: NSCoder) { nil }

    deinit { loadTask?.cancel() }

    override func layoutSubviews() {
        super.layoutSubviews()
        borderLayer.frame = bounds
    }

    func prepareForReuse() {
        loadTask?.cancel()
        loadTask = nil
        currentURL = nil
    }

    func configure(app: PortalApp, fallbackSymbol: String = "app.dashed") {
        let resolved = ServiceIconImage.resolve(app.iconUrl)
        if let resolved, resolved == currentURL, imageView.image != nil, loadTask == nil {
            return
        }
        loadTask?.cancel()
        loadTask = nil
        currentURL = resolved

        if let resolved, let cached = ServiceIconImage.cached(resolved) {
            applyLoadedIcon(cached)
            return
        }

        applyFallback(symbol: fallbackSymbol)
        guard let resolved else { return }
        loadTask = Task { [weak self] in
            let image = await ServiceIconImage.load(resolved)
            guard !Task.isCancelled, let self, self.currentURL == resolved else { return }
            self.loadTask = nil
            if let image {
                self.applyLoadedIcon(image)
            }
        }
    }

    private func applyLoadedIcon(_ image: UIImage) {
        imageView.image = image.withRenderingMode(.alwaysOriginal)
        imageView.tintColor = nil
        updateAppearance()
    }

    private func applyFallback(symbol: String) {
        let config = UIImage.SymbolConfiguration(pointSize: round(boxSize * 0.42), weight: .medium)
        imageView.image = UIImage(systemName: symbol, withConfiguration: config)
        imageView.tintColor = AppTheme.interactiveTint
        updateAppearance()
    }

    private func updateAppearance() {
        let dark = traitCollection.userInterfaceStyle == .dark
        let hasRemote = imageView.tintColor == nil && imageView.image != nil
        if hasRemote {
            backgroundColor = dark ? UIColor.tertiarySystemGroupedBackground : UIColor.systemBackground
        } else {
            backgroundColor = AppTheme.interactiveTint.withAlphaComponent(dark ? 0.16 : 0.09)
        }
        borderLayer.borderColor = UIColor.separator.withAlphaComponent(dark ? 0.28 : 0.18).cgColor
    }
}

enum ServiceIconImage {
    @MainActor private static let fastCache: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.countLimit = 160
        return cache
    }()

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 25
        return URLSession(configuration: configuration)
    }()

    @MainActor static func cached(_ url: URL) -> UIImage? {
        fastCache.object(forKey: url as NSURL)
    }

    static func load(_ url: URL) async -> UIImage? {
        if let immediate = await MainActor.run(body: { fastCache.object(forKey: url as NSURL) }) {
            return immediate
        }
        let loaded = await CampusImageCache.serviceIcons.image(at: url) { try await fetch($0) }
        if let loaded {
            await MainActor.run { fastCache.setObject(loaded, forKey: url as NSURL) }
        }
        return loaded
    }

    private static func fetch(_ url: URL) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    static func resolve(_ raw: String) -> URL? {
        let path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return nil }
        let address: String
        if path.hasPrefix("//") { address = "https:" + path }
        else if path.hasPrefix("/") { address = PortalClient.portalBase + path }
        else { address = withScheme(path) }
        guard let url = URL(string: address), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.host != nil, url.user == nil, url.password == nil else { return nil }
        return url
    }
}
