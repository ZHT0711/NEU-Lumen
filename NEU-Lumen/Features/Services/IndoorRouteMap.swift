import UIKit

enum IndoorMapImage {
    static func load(_ url: URL) async -> UIImage? {
        await CampusImageCache.floorMaps.image(at: url) { try await PathlyClient.shared.image($0) }
    }
}

final class IndoorMapDisplayController: UIViewController {
    enum Source { case reference(URL), rendered(UIImage) }
    private let pageTitle: String
    private let source: Source
    private var task: Task<Void, Never>?

    init(title: String, source: Source) {
        pageTitle = title
        self.source = source
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    deinit { task?.cancel() }

    static func navigation(title: String, source: Source) -> UINavigationController {
        let page = IndoorMapDisplayController(title: title, source: source)
        page.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done,
            primaryAction: UIAction { [weak page] _ in page?.dismiss(animated: true) })
        let navigation = UINavigationController(rootViewController: page)
        navigation.modalPresentationStyle = .fullScreen
        return navigation
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.title = pageTitle
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = .systemGroupedBackground
        load()
    }

    private func load() {
        task?.cancel()
        switch source {
        case .rendered(let image): show(image)
        case .reference(let url):
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.accessibilityLabel = "正在加载位置图"
            spinner.startAnimating()
            replaceContent(spinner, centered: true)
            task = Task { [weak self] in
                let image = await IndoorMapImage.load(url)
                guard !Task.isCancelled, let self else { return }
                if let image { self.show(image) } else { self.showFailure() }
            }
        }
    }

    private func show(_ image: UIImage) { replaceContent(IndoorMapScrollView(image: image), centered: false) }

    private func showFailure() {
        let notice = UILabel()
        notice.text = "位置图暂时无法加载，可以重试或通过 Pathly 原站核对。"
        notice.font = .preferredFont(forTextStyle: .body)
        notice.adjustsFontForContentSizeCategory = true
        notice.numberOfLines = 0
        let retry = UIButton(type: .system)
        retry.setTitle("重新加载", for: .normal)
        retry.addAction(UIAction { [weak self] _ in self?.load() }, for: .primaryActionTriggered)
        let official = UIButton(type: .system)
        official.setTitle("Pathly 原站", for: .normal)
        official.addAction(UIAction { _ in
            if let url = URL(string: "https://pathly.top/user/user-path") { UIApplication.shared.open(url) }
        }, for: .primaryActionTriggered)
        let stack = UIStackView(arrangedSubviews: [notice, retry, official])
        stack.axis = .vertical
        stack.spacing = 12
        stack.alignment = .center
        replaceContent(stack, centered: true)
    }

    private func replaceContent(_ content: UIView, centered: Bool) {
        view.subviews.forEach { $0.removeFromSuperview() }
        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content)
        let safe = view.safeAreaLayoutGuide
        if centered {
            NSLayoutConstraint.activate([
                content.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
                content.centerYAnchor.constraint(equalTo: safe.centerYAnchor),
                content.leadingAnchor.constraint(greaterThanOrEqualTo: safe.leadingAnchor, constant: 20),
                content.trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor, constant: -20)
            ])
        } else {
            NSLayoutConstraint.activate([
                content.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
                content.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
                content.topAnchor.constraint(equalTo: safe.topAnchor),
                content.bottomAnchor.constraint(equalTo: view.bottomAnchor)
            ])
        }
    }
}

final class IndoorRouteCardView: UIView {
    private let step: IndoorRouteStep
    private let first: Bool
    private let last: Bool
    private let preview = UIImageView()
    private let thumbnail = UIButton(type: .system)
    private let status = UILabel()
    private let retry = UIButton(type: .system)
    private var image: UIImage?
    private var task: Task<Void, Never>?
    var open: (UIImage) -> Void

    init(step: IndoorRouteStep, first: Bool, last: Bool, open: @escaping (UIImage) -> Void) {
        self.step = step
        self.first = first
        self.last = last
        self.open = open
        super.init(frame: .zero)
        let heading = UILabel()
        heading.text = step.title
        heading.font = .preferredFont(forTextStyle: .headline)
        heading.adjustsFontForContentSizeCategory = true
        heading.numberOfLines = 0
        preview.contentMode = .scaleAspectFit
        preview.backgroundColor = .white
        preview.layer.cornerRadius = 10
        preview.clipsToBounds = true
        preview.translatesAutoresizingMaskIntoConstraints = false
        thumbnail.addSubview(preview)
        thumbnail.accessibilityLabel = step.title + "，放大地图"
        thumbnail.heightAnchor.constraint(equalToConstant: 185).isActive = true
        NSLayoutConstraint.activate([
            preview.topAnchor.constraint(equalTo: thumbnail.topAnchor),
            preview.bottomAnchor.constraint(equalTo: thumbnail.bottomAnchor),
            preview.leadingAnchor.constraint(equalTo: thumbnail.leadingAnchor),
            preview.trailingAnchor.constraint(equalTo: thumbnail.trailingAnchor)
        ])
        thumbnail.addAction(UIAction { [weak self] _ in
            guard let self, let image = self.image else { return }
            self.open(image)
        }, for: .primaryActionTriggered)
        status.font = .preferredFont(forTextStyle: .footnote)
        status.adjustsFontForContentSizeCategory = true
        status.textColor = .secondaryLabel
        status.numberOfLines = 0
        retry.setTitle("楼层图加载失败，点按重试", for: .normal)
        retry.addAction(UIAction { [weak self] _ in self?.load() }, for: .primaryActionTriggered)

        let layout = UIStackView(arrangedSubviews: [heading, thumbnail, status, retry])
        layout.axis = .vertical
        layout.spacing = 8
        layout.translatesAutoresizingMaskIntoConstraints = false
        addSubview(layout)
        NSLayoutConstraint.activate([
            layout.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            layout.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            layout.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            layout.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)
        ])
        updateContent(failed: false)
    }

    required init?(coder: NSCoder) { nil }

    deinit { task?.cancel() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            task?.cancel()
            task = nil
        } else if image == nil && task == nil {
            load()
        }
    }

    private func load() {
        task?.cancel()
        guard let url = step.imageURL else { updateContent(failed: true); return }
        updateContent(failed: false)
        task = Task { [weak self, step, first, last] in
            let source = await IndoorMapImage.load(url)
            guard !Task.isCancelled, let self else { return }
            guard let source else { self.task = nil; self.updateContent(failed: true); return }
            let rendered = await Task.detached(priority: .userInitiated) {
                Self.draw(source: source, points: step.points, first: first, last: last)
            }.value
            guard !Task.isCancelled else { return }
            self.image = rendered
            self.task = nil
            self.updateContent(failed: false)
        }
    }

    private func updateContent(failed: Bool) {
        preview.image = image
        thumbnail.isEnabled = image != nil
        status.text = image == nil ? "正在加载楼层图…" : "点按放大，可双指缩放和拖动"
        status.isHidden = failed
        retry.isHidden = !failed
    }

    nonisolated static func draw(source: UIImage, points: [IndoorCoordinate], first: Bool, last: Bool) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1; format.opaque = true
        return UIGraphicsImageRenderer(size: source.size, format: format).image { _ in
            source.draw(at: .zero)
            let positions = points.map { CGPoint(x: CGFloat($0.x) / 100 * source.size.width, y: CGFloat($0.y) / 100 * source.size.height) }
            let width = max(4, source.size.width / 300)
            let line = UIBezierPath()
            if let start = positions.first {
                line.move(to: start)
                for point in positions.dropFirst() { line.addLine(to: point) }
                line.lineWidth = width; line.lineJoinStyle = .round; line.lineCapStyle = .round
                UIColor.systemRed.setStroke(); line.stroke()
            }
            func marker(_ point: CGPoint, text: String, color: UIColor) {
                let radius = max(15, source.size.width / 65)
                let rect = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
                color.setFill(); UIBezierPath(ovalIn: rect).fill()
                UIColor.white.setStroke(); let border = UIBezierPath(ovalIn: rect); border.lineWidth = width / 2; border.stroke()
                let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.boldSystemFont(ofSize: radius * 1.2), .foregroundColor: UIColor.white]
                let size = (text as NSString).size(withAttributes: attributes)
                (text as NSString).draw(at: CGPoint(x: point.x - size.width / 2, y: point.y - size.height / 2), withAttributes: attributes)
            }
            if first, let point = positions.first { marker(point, text: "起", color: .systemBlue) }
            if last, let point = positions.last { marker(point, text: "终", color: .systemRed) }
        }
    }
}

private final class IndoorMapScrollView: UIScrollView, UIScrollViewDelegate {
    private let map: UIImageView
    private var fittedBounds = CGSize.zero
    init(image: UIImage) {
        map = UIImageView(image: image)
        super.init(frame: .zero)
        backgroundColor = .white
        delegate = self
        map.frame = CGRect(origin: .zero, size: image.size)
        addSubview(map)
        contentSize = image.size
        accessibilityLabel = "楼层路线图，可缩放"
    }
    required init?(coder: NSCoder) { return nil }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0, map.bounds.width > 0, map.bounds.height > 0 else { return }
        if fittedBounds != bounds.size {
            fittedBounds = bounds.size
            let scale = min(bounds.width / map.bounds.width, bounds.height / map.bounds.height)
            minimumZoomScale = scale; maximumZoomScale = max(scale * 8, 2)
            zoomScale = scale
        }
        centerImage()
    }
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { map }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { centerImage() }
    private func centerImage() {
        let inset = UIEdgeInsets(top: max(0, (bounds.height - contentSize.height) / 2), left: max(0, (bounds.width - contentSize.width) / 2), bottom: 0, right: 0)
        if contentInset != inset { contentInset = inset }
    }
}
