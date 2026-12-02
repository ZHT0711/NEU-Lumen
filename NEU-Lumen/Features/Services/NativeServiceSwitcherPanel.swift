import SwiftUI
import UIKit

struct NativeServiceSwitcherPanel: View {
    let selected: NativeCampusService
    let choose: (NativeCampusService) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("切换服务").font(.title2.bold())
                Spacer()
                Button("关闭", systemImage: "xmark") { dismiss() }
                    .labelStyle(.iconOnly).font(.title3).foregroundStyle(.secondary)
                    .frame(width: 44, height: 44).accessibilityIdentifier("services.panel.close")
            }
            Text("当前：\(selected.title) · \((NativeCampusService.allCases.firstIndex(of: selected) ?? 0) + 1) / \(NativeCampusService.allCases.count)")
                .font(.subheadline).foregroundStyle(.secondary)
            NativeServiceSwitcherGrid(selected: selected, choose: choose)
        }
        .padding(.horizontal, 20).padding(.top, 20)
        .background(Color(.systemGroupedBackground))
        .accessibilityIdentifier("services.switcher-panel")
        .presentationDetents([.fraction(0.72), .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(28)
        .presentationBackground(Color(.systemGroupedBackground))
    }
}

private struct NativeServiceSwitcherGrid: UIViewControllerRepresentable {
    let selected: NativeCampusService
    let choose: (NativeCampusService) -> Void

    func makeUIViewController(context: Context) -> NativeServiceSwitcherGridController {
        NativeServiceSwitcherGridController(selected: selected, choose: choose)
    }

    func updateUIViewController(_ controller: NativeServiceSwitcherGridController, context: Context) {
        controller.choose = choose
        controller.updateSelection(selected)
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
        cell.contentConfiguration = UIHostingConfiguration {
            NativeServiceSwitcherCard(service: service, active: active)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        }.margins(.all, 0)
        cell.isAccessibilityElement = true
        cell.accessibilityTraits = active ? [.button, .selected] : .button
        cell.accessibilityLabel = service.title
        cell.accessibilityValue = active ? "当前服务" : service.subtitle
        cell.accessibilityIdentifier = "services.panel." + service.rawValue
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
    var onActivate: (() -> Void)?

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

private struct NativeServiceSwitcherCard: View {
    let service: NativeCampusService
    let active: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let ink = colorScheme == .dark ? Color(red: 0.59, green: 0.69, blue: 0.95) : AppTheme.accent
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: service.symbol).font(.title3)
                Spacer(minLength: 0)
                if active { Image(systemName: "checkmark.circle.fill") }
            }.foregroundStyle(AppTheme.accent)
            Text(service.title).font(.callout.weight(.semibold))
                .foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(alignment: .bottomTrailing) {
            NativeServiceCardArt(service: service)
                .stroke(ink.opacity(contrast == .increased ? 0.07 : colorScheme == .dark ? 0.24 : 0.15),
                        style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
                .frame(width: 92, height: 78).padding(4)
        }
        .background(active ? AppTheme.accent.opacity(0.09) : Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 18))
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(active ? AppTheme.accent : .clear, lineWidth: 2) }
    }
}
