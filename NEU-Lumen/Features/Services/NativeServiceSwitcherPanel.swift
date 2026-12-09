import SwiftUI
import UIKit

struct NativeServiceSwitcherPanel: View {
    let selected: NativeCampusService
    let choose: (NativeCampusService) -> Void

    var body: some View {
        ServiceSwitcherPage(selected: selected, choose: choose)
            .presentationDetents([.fraction(0.76), .large])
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
        heading.font = AppTheme.font(.title2, weight: .bold)
        heading.adjustsFontForContentSizeCategory = true
        heading.numberOfLines = 0
        heading.accessibilityTraits.insert(.header)

        var closeStyle = AppTheme.actionButton()
        closeStyle.image = UIImage(systemName: "xmark",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold))
        closeStyle.baseBackgroundColor = .tertiarySystemFill
        closeStyle.baseForegroundColor = .secondaryLabel
        closeStyle.cornerStyle = .capsule
        let button = UIButton(configuration: closeStyle)
        button.accessibilityLabel = "关闭"
        button.accessibilityIdentifier = "services.panel.close"
        button.widthAnchor.constraint(equalToConstant: 36).isActive = true
        button.heightAnchor.constraint(equalToConstant: 36).isActive = true
        button.addAction(UIAction { [weak self] _ in self?.close?() }, for: .primaryActionTriggered)

        let header = UIStackView(arrangedSubviews: [heading, UIView(), button])
        header.alignment = .center
        status.font = .preferredFont(forTextStyle: .subheadline)
        status.adjustsFontForContentSizeCategory = true
        status.textColor = .secondaryLabel
        status.numberOfLines = 0

        let titleGroup = UIStackView(arrangedSubviews: [header, status])
        titleGroup.axis = .vertical
        titleGroup.spacing = 4

        addChild(grid)
        let content = UIStackView(arrangedSubviews: [titleGroup, grid.view])
        content.axis = .vertical
        content.spacing = 14
        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 18),
            content.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -18),
            content.topAnchor.constraint(equalTo: safe.topAnchor, constant: 18),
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
    private static let spacing: CGFloat = 10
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
        feedback = .campusSelection(in: collectionView)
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
        if service != selectedService {
            // The panel closes after choosing; don't reload the VoiceOver-focused cell.
            selectedService = service
            feedback?.selectionChanged()
        }
        choose(service)
    }

    private static func makeLayout() -> UICollectionViewLayout {
        let spacing = Self.spacing
        return UICollectionViewCompositionalLayout { _, environment in
            let traits = environment.traitCollection
            let width = max(1, environment.container.effectiveContentSize.width - 4)
            let columns = traits.preferredContentSizeCategory.isAccessibilityCategory
                ? 1 : max(1, Int((width + spacing) / (98 + spacing)))
            let lineHeight = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traits).lineHeight
            let rowHeight = max(98, ceil(56 + 2 * lineHeight))
            let height = NSCollectionLayoutDimension.absolute(rowHeight)
            let itemWidth = max(1, floor((width - CGFloat(columns - 1) * spacing) / CGFloat(columns)))
            let itemSize = NSCollectionLayoutSize(widthDimension: .absolute(itemWidth), heightDimension: height)
            let groupSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: height)
            let item = NSCollectionLayoutItem(layoutSize: itemSize)
            let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, repeatingSubitem: item, count: columns)
            group.interItemSpacing = .fixed(spacing)
            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = spacing
            section.contentInsets = .init(top: 2, leading: 2, bottom: 14, trailing: 2)
            return section
        }
    }
}

private final class NativeServiceSwitcherCell: UICollectionViewCell {
    static let reuseID = "NativeServiceSwitcherCell"
    private let illustration = CAShapeLayer()
    private let iconBadge = UIView()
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
        contentView.layer.cornerCurve = .continuous
        contentView.clipsToBounds = true
        illustration.fillColor = nil
        illustration.lineWidth = 1.15
        illustration.lineCap = .round
        illustration.lineJoin = .round
        contentView.layer.addSublayer(illustration)

        iconBadge.layer.cornerRadius = 8
        iconBadge.layer.cornerCurve = .continuous
        iconBadge.translatesAutoresizingMaskIntoConstraints = false
        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false
        iconBadge.addSubview(icon)
        NSLayoutConstraint.activate([
            iconBadge.widthAnchor.constraint(equalToConstant: 28),
            iconBadge.heightAnchor.constraint(equalToConstant: 28),
            icon.centerXAnchor.constraint(equalTo: iconBadge.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: iconBadge.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16)
        ])

        checkmark.contentMode = .scaleAspectFit
        checkmark.widthAnchor.constraint(equalToConstant: 20).isActive = true
        checkmark.heightAnchor.constraint(equalToConstant: 20).isActive = true

        let symbols = UIStackView(arrangedSubviews: [iconBadge, UIView(), checkmark])
        symbols.alignment = .center

        name.font = AppTheme.font(.subheadline, weight: .semibold)
        name.adjustsFontForContentSizeCategory = true
        name.numberOfLines = 2

        let stack = UIStackView(arrangedSubviews: [symbols, name])
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 11),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 11),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -11),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -10)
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
        icon.image = UIImage(systemName: service.symbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 14.5, weight: .semibold))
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
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let dark = traitCollection.userInterfaceStyle == .dark
        let ink = AppTheme.interactiveTint.resolvedColor(with: traitCollection)
        icon.tintColor = ink
        checkmark.tintColor = ink
        iconBadge.backgroundColor = ink.withAlphaComponent(dark ? 0.22 : 0.11)

        let opacity: CGFloat = traitCollection.accessibilityContrast == .high ? 0.07 : (dark ? 0.24 : 0.14)
        illustration.strokeColor = ink.withAlphaComponent(opacity).cgColor
        illustration.frame = contentView.bounds
        let rect = CGRect(x: contentView.bounds.width - 86, y: contentView.bounds.height - 72, width: 82, height: 68)
        illustration.path = service.map { service in NativeServiceCardArt(service: service).path(in: rect) }
        contentView.backgroundColor = active ? ink.withAlphaComponent(dark ? 0.18 : 0.10) : .secondarySystemGroupedBackground
        contentView.layer.borderWidth = active ? 1.75 : 0.5
        contentView.layer.borderColor = active
            ? ink.cgColor
            : UIColor.separator.withAlphaComponent(dark ? 0.26 : 0.16).cgColor
        CATransaction.commit()
    }

    override func accessibilityActivate() -> Bool {
        guard let onActivate else { return false }
        onActivate()
        return true
    }

    override var isHighlighted: Bool {
        didSet {
            let opacity: CGFloat = isHighlighted ? 0.80 : 1
            let scale: CGFloat = isHighlighted ? 0.965 : 1
            if UIAccessibility.isReduceMotionEnabled {
                contentView.alpha = opacity
            } else {
                UIView.animate(withDuration: 0.14, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                    self.contentView.alpha = opacity
                    self.transform = CGAffineTransform(scaleX: scale, y: scale)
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
