import SwiftUI
import UIKit

struct NativeServiceSwitcherPanel: View {
    let selected: NativeCampusService
    let choose: (NativeCampusService) -> Void

    var body: some View {
        ServiceSwitcherPage(selected: selected, choose: choose)
            .presentationDetents([.fraction(0.72), .large])
            .presentationDragIndicator(.visible)
            .presentationCornerRadius(28)
            .presentationBackground(Color(.systemGroupedBackground))
    }
}

private struct ServiceSwitcherPage: UIViewControllerRepresentable {
    let selected: NativeCampusService
    let choose: (NativeCampusService) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> ServiceSwitcherController {
        ServiceSwitcherController(selected: selected, choose: choose)
    }

    func updateUIViewController(_ controller: ServiceSwitcherController, context: Context) {
        controller.update(selected: selected, choose: choose, close: { dismiss() })
    }
}

private final class ServiceSwitcherController: UIViewController {
    private let grid: NativeServiceSwitcherGridController
    private let status = UILabel()
    private var close: (() -> Void)?

    init(selected: NativeCampusService, choose: @escaping (NativeCampusService) -> Void) {
        grid = NativeServiceSwitcherGridController(selected: selected, choose: choose)
        super.init(nibName: nil, bundle: nil)
        update(selected: selected, choose: choose, close: {})
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        view.accessibilityIdentifier = "services.switcher-panel"

        let heading = UILabel()
        heading.text = "切换服务"
        heading.font = .preferredFont(forTextStyle: .title2).withTraits(.traitBold)
        heading.adjustsFontForContentSizeCategory = true
        heading.numberOfLines = 0
        heading.accessibilityTraits.insert(.header)

        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: "xmark"), for: .normal)
        button.tintColor = .secondaryLabel
        button.accessibilityLabel = "关闭"
        button.accessibilityIdentifier = "services.panel.close"
        button.widthAnchor.constraint(equalToConstant: 44).isActive = true
        button.heightAnchor.constraint(equalToConstant: 44).isActive = true
        button.addAction(UIAction { [weak self] _ in self?.close?() }, for: .primaryActionTriggered)

        let header = UIStackView(arrangedSubviews: [heading, button])
        header.alignment = .center
        status.font = .preferredFont(forTextStyle: .subheadline)
        status.adjustsFontForContentSizeCategory = true
        status.textColor = .secondaryLabel
        status.numberOfLines = 0

        addChild(grid)
        let content = UIStackView(arrangedSubviews: [header, status, grid.view])
        content.axis = .vertical
        content.spacing = 16
        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 20),
            content.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -20),
            content.topAnchor.constraint(equalTo: safe.topAnchor, constant: 20),
            content.bottomAnchor.constraint(equalTo: safe.bottomAnchor)
        ])
        grid.didMove(toParent: self)
    }

    func update(selected: NativeCampusService, choose: @escaping (NativeCampusService) -> Void,
                close: @escaping () -> Void) {
        self.close = close
        grid.choose = choose
        grid.updateSelection(selected)
        let services = NativeCampusService.allCases
        let index = (services.firstIndex(of: selected) ?? 0) + 1
        status.text = "当前：\(selected.title) · \(index) / \(services.count)"
    }
}

private final class NativeServiceSwitcherGridController: UICollectionViewController {
    private static let spacing: CGFloat = 12
    private let services = NativeCampusService.allCases
    private var selectedService: NativeCampusService
    var choose: (NativeCampusService) -> Void
    private var feedback: UISelectionFeedbackGenerator?

    init(selected: NativeCampusService, choose: @escaping (NativeCampusService) -> Void) {
        selectedService = selected
        self.choose = choose
        super.init(collectionViewLayout: Self.makeLayout())
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.backgroundColor = .clear
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.alwaysBounceVertical = true
        collectionView.register(NativeServiceSwitcherCell.self, forCellWithReuseIdentifier: NativeServiceSwitcherCell.reuseID)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: NativeServiceSwitcherGridController, _) in
            controller.collectionView.collectionViewLayout.invalidateLayout()
        }
        if #available(iOS 17.5, *) { feedback = UISelectionFeedbackGenerator(view: collectionView) }
    }

    func updateSelection(_ service: NativeCampusService) {
        guard selectedService != service else { return }
        selectedService = service
        if isViewLoaded { collectionView.reloadData() }
    }

    override func numberOfSections(in collectionView: UICollectionView) -> Int { 1 }

    override func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        services.count
    }

    override func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard let cell = collectionView.dequeueReusableCell(withReuseIdentifier: NativeServiceSwitcherCell.reuseID, for: indexPath)
                as? NativeServiceSwitcherCell else { preconditionFailure("Unexpected service cell type") }
        let service = services[indexPath.item]
        let active = service == selectedService
        cell.configure(service: service, active: active)
        cell.onActivate = { [weak self] in self?.chooseService(service) }
        return cell
    }

    override func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        chooseService(services[indexPath.item])
    }

    private func chooseService(_ service: NativeCampusService) {
        if service != selectedService { feedback?.selectionChanged() }
        choose(service)
    }

    private static func makeLayout() -> UICollectionViewLayout {
        let spacing = Self.spacing
        return UICollectionViewCompositionalLayout { _, environment in
            let traits = environment.traitCollection
            let width = max(1, environment.container.effectiveContentSize.width - 4)
            let columns = traits.preferredContentSizeCategory.isAccessibilityCategory
                ? 1 : max(1, Int((width + spacing) / (100 + spacing)))
            let lineHeight = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traits).lineHeight
            let height = NSCollectionLayoutDimension.absolute(max(108, ceil(66 + 2 * lineHeight)))
            let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: height)
            let item = NSCollectionLayoutItem(layoutSize: size)
            let group = NSCollectionLayoutGroup.horizontal(layoutSize: size, repeatingSubitem: item, count: columns)
            group.interItemSpacing = .fixed(spacing)
            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = spacing
            section.contentInsets = .init(top: 2, leading: 2, bottom: 12, trailing: 2)
            return section
        }
    }
}

private final class NativeServiceSwitcherCell: UICollectionViewCell {
    static let reuseID = "NativeServiceSwitcherCell"
    private let illustration = CAShapeLayer()
    private let icon = UIImageView()
    private let checkmark = UIImageView(image: UIImage(systemName: "checkmark.circle.fill"))
    private let name = UILabel()
    private var service: NativeCampusService?
    private var active = false
    var onActivate: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        contentView.layer.cornerRadius = 18
        contentView.clipsToBounds = true
        illustration.fillColor = nil
        illustration.lineWidth = 1.2
        illustration.lineCap = .round
        illustration.lineJoin = .round
        contentView.layer.addSublayer(illustration)

        for image in [icon, checkmark] {
            image.contentMode = .scaleAspectFit
            image.tintColor = AppTheme.tintColor
            image.widthAnchor.constraint(equalToConstant: 24).isActive = true
            image.heightAnchor.constraint(equalToConstant: 24).isActive = true
        }
        let symbols = UIStackView(arrangedSubviews: [icon, UIView(), checkmark])
        name.font = .preferredFont(forTextStyle: .callout).withTraits(.traitBold)
        name.adjustsFontForContentSizeCategory = true
        name.numberOfLines = 0

        let stack = UIStackView(arrangedSubviews: [symbols, name])
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -12),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -12)
        ])
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) {
            (cell: NativeServiceSwitcherCell, _) in cell.setNeedsLayout()
        }
    }

    required init?(coder: NSCoder) { nil }

    override func prepareForReuse() {
        super.prepareForReuse()
        onActivate = nil
    }

    func configure(service: NativeCampusService, active: Bool) {
        self.service = service
        self.active = active
        icon.image = UIImage(systemName: service.symbol, withConfiguration: UIImage.SymbolConfiguration(textStyle: .title3))
        checkmark.alpha = active ? 1 : 0
        name.text = service.title
        accessibilityTraits = active ? [.button, .selected] : .button
        accessibilityLabel = service.title
        accessibilityValue = active ? "当前服务" : service.subtitle
        accessibilityIdentifier = "services.panel." + service.rawValue
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let dark = traitCollection.userInterfaceStyle == .dark
        let ink = dark ? UIColor(red: 0.59, green: 0.69, blue: 0.95, alpha: 1) : AppTheme.tintColor
        let opacity: CGFloat = traitCollection.accessibilityContrast == .high ? 0.07 : (dark ? 0.24 : 0.15)
        illustration.strokeColor = ink.withAlphaComponent(opacity).cgColor
        illustration.frame = contentView.bounds
        let rect = CGRect(x: contentView.bounds.width - 96, y: contentView.bounds.height - 82, width: 92, height: 78)
        illustration.path = service.map { service in NativeServiceCardArt(service: service).path(in: rect) }
        contentView.backgroundColor = active ? ink.withAlphaComponent(0.09) : .secondarySystemGroupedBackground
        contentView.layer.borderWidth = active ? 2 : 0
        contentView.layer.borderColor = ink.cgColor
    }

    override func accessibilityActivate() -> Bool {
        guard let onActivate else { return false }
        onActivate()
        return true
    }

    override var isHighlighted: Bool {
        didSet {
            let opacity: CGFloat = isHighlighted ? 0.82 : 1
            if UIAccessibility.isReduceMotionEnabled {
                contentView.alpha = opacity
            } else {
                UIView.animate(withDuration: 0.14, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                    self.contentView.alpha = opacity
                }
            }
        }
    }
}

private extension UIFont {
    func withTraits(_ traits: UIFontDescriptor.SymbolicTraits) -> UIFont {
        guard let descriptor = fontDescriptor.withSymbolicTraits(traits) else { return self }
        return UIFont(descriptor: descriptor, size: 0)
    }
}
