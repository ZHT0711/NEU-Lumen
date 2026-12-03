import UIKit

enum CampusSymbolBadge {
    @MainActor private static let cache: NSCache<NSString, UIImage> = {
        let store = NSCache<NSString, UIImage>()
        store.countLimit = 260
        return store
    }()

    @MainActor static func image(symbol: String, tint: UIColor?, traits: UITraitCollection, filledGradient: Bool = false) -> UIImage? {
        let baseTint = (tint ?? AppTheme.interactiveTint).resolvedColor(with: traits)
        let dark = traits.userInterfaceStyle == .dark
        let contrast = traits.accessibilityContrast == .high
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        baseTint.getRed(&r, green: &g, blue: &b, alpha: &a)
        let key = String(format: "%@|%d|%d|%d|%.3f,%.3f,%.3f",
                         symbol, dark ? 1 : 0, contrast ? 1 : 0, filledGradient ? 1 : 0, r, g, b) as NSString
        if let existing = cache.object(forKey: key) { return existing }

        let boxSize: CGFloat = filledGradient ? 42 : 29
        let pointSize: CGFloat = filledGradient ? 18 : 13.5
        let radius: CGFloat = filledGradient ? 11.5 : 8
        let glyphColor = filledGradient ? UIColor.white : baseTint
        let symbolConfig = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
        guard let glyph = UIImage(systemName: symbol, withConfiguration: symbolConfig)?
            .withTintColor(glyphColor, renderingMode: .alwaysOriginal) else { return nil }

        let box = CGSize(width: boxSize, height: boxSize)
        let format = UIGraphicsImageRendererFormat(for: traits)
        format.opaque = false
        let rendered = UIGraphicsImageRenderer(size: box, format: format).image { context in
            let rect = CGRect(origin: .zero, size: box)
            let path = UIBezierPath(roundedRect: rect, cornerRadius: radius)
            if filledGradient,
               let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                         colors: [AppTheme.tintColor.cgColor, AppTheme.accentDeepColor.cgColor] as CFArray,
                                         locations: [0, 1]) {
                context.cgContext.saveGState()
                path.addClip()
                context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: box.width, y: box.height), options: [])
                context.cgContext.restoreGState()
            } else {
                let backgroundAlpha: CGFloat = contrast ? (dark ? 0.28 : 0.18) : (dark ? 0.20 : 0.11)
                baseTint.withAlphaComponent(backgroundAlpha).setFill()
                path.fill()
            }

            let maxGlyph: CGFloat = filledGradient ? 22 : 16.5
            let scale = min(1, min(maxGlyph / max(1, glyph.size.width), maxGlyph / max(1, glyph.size.height)))
            let drawSize = CGSize(width: glyph.size.width * scale, height: glyph.size.height * scale)
            let origin = CGPoint(x: (box.width - drawSize.width) / 2, y: (box.height - drawSize.height) / 2)
            glyph.draw(in: CGRect(origin: origin, size: drawSize))
        }.withRenderingMode(.alwaysOriginal)

        cache.setObject(rendered, forKey: key)
        return rendered
    }
}

@MainActor
struct CampusListSection {
    var title: String? = nil
    var icon: String? = nil
    var footer: String? = nil
    var headerActionTitle: String? = nil
    var headerSymbol: String? = nil
    var headerMenu: UIMenu? = nil
    var headerAction: (() -> Void)? = nil
    var rows: [CampusListRow]
}

@MainActor
enum CampusListRow {
    case text(String, detail: String? = nil, icon: String? = nil, identifier: String? = nil,
              hint: String? = nil, tint: UIColor? = nil, action: (() -> Void)? = nil)
    case value(String, value: String, detail: String? = nil, icon: String? = nil,
               monospaced: Bool = true, tint: UIColor? = nil, valueColor: UIColor? = nil,
               identifier: String? = nil, action: (() -> Void)? = nil)
    case menu(String, icon: String? = nil, value: String, options: [(String, String)],
              selectedID: String, change: (String) -> Void)
    case unavailable(String, detail: String? = nil, symbol: String, spinning: Bool = false)
    case customView(UIView, plainBackground: Bool = false)
    case custom(() -> UIView)

    static func toggle(_ title: String, icon: String? = nil, isOn: Bool,
                       change: @escaping (Bool) -> Void) -> Self {
        .custom {
            let control = UISwitch()
            control.isOn = isOn
            control.onTintColor = AppTheme.tintColor
            control.accessibilityLabel = title
            control.addAction(UIAction { [weak control] _ in
                if let control { change(control.isOn) }
            }, for: .valueChanged)
            return controlRow(title, icon: icon, control: control)
        }
    }

    static func stepper(_ title: String, value: Int, range: ClosedRange<Int>, step: Int = 1,
                        change: @escaping (Int) -> Void) -> Self {
        .custom {
            let control = UIStepper()
            control.minimumValue = Double(range.lowerBound)
            control.maximumValue = Double(range.upperBound)
            control.stepValue = Double(step)
            control.value = Double(value)
            control.autorepeat = false
            control.accessibilityLabel = title
            control.addAction(UIAction { [weak control] _ in
                if let control { change(Int(control.value)) }
            }, for: .valueChanged)
            return controlRow(title, control: control)
        }
    }

    private static func controlRow(_ title: String, icon: String? = nil, control: UIControl) -> UIView {
        let label = UILabel()
        label.text = title
        label.font = AppTheme.font(.body, weight: .medium)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.isAccessibilityElement = false
        control.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = UIStackView(arrangedSubviews: [label, control])
        if let icon {
            let image = UIImageView(image: CampusSymbolBadge.image(symbol: icon, tint: nil, traits: UITraitCollection.current))
            image.contentMode = .scaleAspectFit
            image.widthAnchor.constraint(equalToConstant: 29).isActive = true
            image.heightAnchor.constraint(equalToConstant: 29).isActive = true
            row.insertArrangedSubview(image, at: 0)
        }
        row.alignment = .center
        row.spacing = 12
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = .init(top: 9, leading: 16, bottom: 9, trailing: 16)
        return row
    }
}

final class CampusSegmentedControl: UISegmentedControl {
    var onSelect: ((Int) -> Void)?

    init(titles: [String], label: String) {
        super.init(items: titles)
        accessibilityLabel = label
        setTitleTextAttributes([.font: AppTheme.font(.subheadline, weight: .medium)], for: .normal)
        setTitleTextAttributes([.font: AppTheme.font(.subheadline, weight: .semibold)], for: .selected)
        addTarget(self, action: #selector(selectionChanged), for: .valueChanged)
    }

    required init?(coder: NSCoder) { nil }

    @objc private func selectionChanged() {
        UISelectionFeedbackGenerator().selectionChanged()
        onSelect?(selectedSegmentIndex)
    }
}

class CampusListController: UITableViewController {
    private var sections: [CampusListSection] = []
    private var refresh: (() async -> Void)?
    private weak var scrollActivity: TabBarScrollActivity?
    private var previousOffset: CGFloat = 0

    var usesServiceCards = false

    override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        guard usesServiceCards else { return }
        AppTheme.styleSectionRow(cell, in: tableView, at: indexPath)
    }

    init() { super.init(style: .insetGrouped) }
    convenience init(serviceCards: Bool) {
        self.init()
        usesServiceCards = serviceCards
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.tintColor = AppTheme.interactiveTint
        tableView.backgroundColor = .systemGroupedBackground
        tableView.separatorInsetReference = .fromAutomaticInsets
        tableView.sectionHeaderTopPadding = 8
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "Fact")
        tableView.register(CampusValueCell.self, forCellReuseIdentifier: "Value")
        tableView.register(CampusMenuCell.self, forCellReuseIdentifier: "Menu")
        tableView.register(CampusHostCell.self, forCellReuseIdentifier: "Host")
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "Unavailable")
        tableView.register(CampusSectionHeaderView.self, forHeaderFooterViewReuseIdentifier: "RichHeader")
        tableView.keyboardDismissMode = .interactive
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        sizeHeader()
    }

    func setHeader(_ header: UIView) {
        tableView.tableHeaderView = header
        sizeHeader()
    }

    private func sizeHeader() {
        guard let header = tableView.tableHeaderView, tableView.bounds.width > 0 else { return }
        let width = tableView.bounds.width
        let size = header.systemLayoutSizeFitting(CGSize(width: width, height: 0),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        let desired = CGSize(width: width, height: ceil(size.height))
        if header.frame.size != desired {
            header.frame.size = desired
            tableView.tableHeaderView = header
        }
    }

    func apply(sections: [CampusListSection], refresh: (() async -> Void)?, scrollActivity: TabBarScrollActivity?) {
        self.sections = sections
        self.refresh = refresh
        self.scrollActivity = scrollActivity
        loadViewIfNeeded()
        if refresh != nil, refreshControl == nil {
            let control = UIRefreshControl()
            control.addAction(UIAction { [weak self] _ in
                Task { [weak self] in
                    await self?.refresh?()
                    self?.refreshControl?.endRefreshing()
                }
            }, for: .valueChanged)
            refreshControl = control
        }
        UIView.performWithoutAnimation {
            tableView.reloadData()
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].rows.count }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { nil }

    override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        let model = sections[section]
        guard usesRichHeader(model),
              let header = tableView.dequeueReusableHeaderFooterView(withIdentifier: "RichHeader") as? CampusSectionHeaderView else {
            return nil
        }
        header.configure(section: model)
        return header
    }

    override func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        usesRichHeader(sections[section]) ? UITableView.automaticDimension : 6
    }

    override func tableView(_ tableView: UITableView, estimatedHeightForHeaderInSection section: Int) -> CGFloat {
        usesRichHeader(sections[section]) ? 38 : 6
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? { sections[section].footer }

    private func usesRichHeader(_ section: CampusListSection) -> Bool {
        section.title != nil || section.icon != nil || section.headerActionTitle != nil || section.headerSymbol != nil || section.headerMenu != nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch sections[indexPath.section].rows[indexPath.row] {
        case .customView(let child, let plainBackground):
            guard let cell = tableView.dequeueReusableCell(withIdentifier: "Host", for: indexPath) as? CampusHostCell else {
                return UITableViewCell()
            }
            cell.mount(child, plainBackground: plainBackground)
            return cell
        case .custom(let make):
            guard let cell = tableView.dequeueReusableCell(withIdentifier: "Host", for: indexPath) as? CampusHostCell else {
                return UITableViewCell()
            }
            cell.mount(make(), plainBackground: false)
            return cell
        case let .unavailable(title, detail, symbol, spinning):
            let cell = tableView.dequeueReusableCell(withIdentifier: "Unavailable", for: indexPath)
            var config = spinning ? UIContentUnavailableConfiguration.loading() : UIContentUnavailableConfiguration.empty()
            config.text = title
            config.secondaryText = detail
            if !spinning {
                config.image = UIImage(systemName: symbol)
                config.imageProperties.tintColor = .tertiaryLabel
                config.imageProperties.maximumSize = CGSize(width: 34, height: 34)
            }
            config.textProperties.font = AppTheme.font(.subheadline, weight: .semibold)
            config.secondaryTextProperties.font = AppTheme.font(.footnote, weight: .regular)
            config.directionalLayoutMargins = .init(top: 22, leading: 16, bottom: 22, trailing: 16)
            cell.contentConfiguration = config
            cell.selectionStyle = .none
            cell.accessoryType = .none
            return cell
        case let .menu(title, icon, value, options, selectedID, change):
            guard let cell = tableView.dequeueReusableCell(withIdentifier: "Menu", for: indexPath) as? CampusMenuCell else {
                return UITableViewCell()
            }
            cell.configure(title: title, icon: icon, value: value, options: options, selectedID: selectedID, change: change)
            return cell
        case let .value(title, value, detail, icon, monospaced, tint, valueColor, identifier, action):
            guard let cell = tableView.dequeueReusableCell(withIdentifier: "Value", for: indexPath) as? CampusValueCell else {
                return UITableViewCell()
            }
            cell.configure(title: title, value: value, detail: detail, icon: icon, monospaced: monospaced,
                           tint: tint, valueColor: valueColor, actionable: action != nil)
            cell.accessibilityIdentifier = identifier
            return cell
        case let .text(title, detail, icon, identifier, hint, tint, action):
            let cell = tableView.dequeueReusableCell(withIdentifier: "Fact", for: indexPath)
            let isHeroCard = identifier == "home.card"
            let hasDetail = detail != nil && detail?.isEmpty == false
            var configuration = hasDetail ? UIListContentConfiguration.subtitleCell() : UIListContentConfiguration.cell()
            configuration.text = title
            configuration.secondaryText = detail
            configuration.image = icon.flatMap {
                CampusSymbolBadge.image(symbol: $0, tint: tint, traits: cell.traitCollection, filledGradient: isHeroCard)
            }
            configuration.imageToTextPadding = isHeroCard ? 14 : 12
            configuration.textToSecondaryTextVerticalPadding = 3.5
            configuration.directionalLayoutMargins = isHeroCard
                ? .init(top: 14, leading: 14, bottom: 14, trailing: 16)
                : .init(top: 11.5, leading: 16, bottom: 11.5, trailing: 16)
            if isHeroCard {
                configuration.textProperties.font = AppTheme.font(.subheadline, weight: .bold)
                configuration.secondaryTextProperties.font = AppTheme.font(.caption1, weight: .regular, monospacedDigits: true)
            } else if hasDetail {
                configuration.textProperties.font = AppTheme.font(.subheadline, weight: .semibold)
                configuration.secondaryTextProperties.font = AppTheme.font(.caption1, weight: .regular)
            } else if action != nil {
                configuration.textProperties.font = AppTheme.font(.body, weight: .medium)
            } else {
                configuration.textProperties.font = AppTheme.font(.subheadline, weight: .regular)
            }
            configuration.textProperties.numberOfLines = 0
            configuration.secondaryTextProperties.numberOfLines = 0
            configuration.secondaryTextProperties.color = .secondaryLabel
            if let tint { configuration.textProperties.color = tint }
            cell.contentConfiguration = configuration
            cell.selectionStyle = action == nil ? .none : .default
            cell.accessoryType = action == nil ? .none : .disclosureIndicator
            cell.accessibilityIdentifier = identifier
            cell.accessibilityHint = hint
            return cell
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch sections[indexPath.section].rows[indexPath.row] {
        case .text(_, _, _, _, _, _, let action?):
            UISelectionFeedbackGenerator().selectionChanged()
            action()
        case .value(_, _, _, _, _, _, _, _, let action?):
            UISelectionFeedbackGenerator().selectionChanged()
            action()
        default:
            break
        }
    }

    override func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let next = scrollView.contentOffset.y
        defer { previousOffset = next }
        if scrollView.isDragging || scrollView.isDecelerating { scrollActivity?.moved(by: next - previousOffset) }
    }

    override func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { scrollActivity?.ended() }
    override func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { scrollActivity?.ended() }
    }
}

private final class CampusHostCell: UITableViewCell {
    private weak var hosted: UIView?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
    }

    required init?(coder: NSCoder) { nil }

    func mount(_ child: UIView, plainBackground: Bool) {
        if plainBackground {
            var bg = UIBackgroundConfiguration.clear()
            bg.backgroundColor = .clear
            backgroundConfiguration = bg
            separatorInset = UIEdgeInsets(top: 0, left: 10_000, bottom: 0, right: 0)
        } else {
            backgroundConfiguration = nil
            separatorInset = .zero
        }
        if hosted === child, child.superview === contentView { return }
        contentView.subviews.forEach { $0.removeFromSuperview() }
        if child.superview != nil { child.removeFromSuperview() }
        child.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(child)
        let bottom = child.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        bottom.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            child.topAnchor.constraint(equalTo: contentView.topAnchor),
            bottom,
            child.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: contentView.trailingAnchor)
        ])
        hosted = child
    }
}

private final class CampusValueCell: UITableViewCell {
    private let badgeView = UIImageView()
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private let valueLabel = UILabel()
    private let leftStack = UIStackView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        badgeView.contentMode = .scaleAspectFit
        badgeView.widthAnchor.constraint(equalToConstant: 29).isActive = true
        badgeView.heightAnchor.constraint(equalToConstant: 29).isActive = true

        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 0

        detailLabel.font = AppTheme.font(.caption1, weight: .regular)
        detailLabel.adjustsFontForContentSizeCategory = true
        detailLabel.textColor = .secondaryLabel
        detailLabel.numberOfLines = 0

        valueLabel.adjustsFontForContentSizeCategory = true
        valueLabel.textAlignment = .right
        valueLabel.numberOfLines = 2
        valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)

        let textStack = UIStackView(arrangedSubviews: [titleLabel, detailLabel])
        textStack.axis = .vertical
        textStack.spacing = 3

        leftStack.addArrangedSubview(badgeView)
        leftStack.addArrangedSubview(textStack)
        leftStack.alignment = .center
        leftStack.spacing = 12

        let row = UIStackView(arrangedSubviews: [leftStack, valueLabel])
        row.alignment = .center
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)
        let bottom = row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -11.5)
        bottom.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 11.5),
            bottom,
            row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16)
        ])
    }

    required init?(coder: NSCoder) { nil }

    func configure(title: String, value: String, detail: String?, icon: String?, monospaced: Bool,
                   tint: UIColor?, valueColor: UIColor?, actionable: Bool) {
        let hasDetail = detail != nil && detail?.isEmpty == false
        titleLabel.font = AppTheme.font(hasDetail ? .subheadline : .body, weight: hasDetail ? .semibold : .medium)
        titleLabel.text = title
        titleLabel.textColor = tint ?? .label
        detailLabel.text = detail
        detailLabel.isHidden = !hasDetail
        valueLabel.text = value
        valueLabel.textColor = valueColor ?? (hasDetail ? .label : .secondaryLabel)
        if monospaced {
            valueLabel.font = AppTheme.font(
                .callout,
                weight: (valueColor != nil || hasDetail) ? .bold : .semibold,
                design: (valueColor != nil || hasDetail) ? .rounded : .default,
                monospacedDigits: true
            )
        } else {
            valueLabel.font = AppTheme.font(.subheadline, weight: .medium)
        }
        if let icon {
            badgeView.image = CampusSymbolBadge.image(symbol: icon, tint: tint, traits: traitCollection)
            badgeView.isHidden = false
        } else {
            badgeView.isHidden = true
        }
        selectionStyle = actionable ? .default : .none
        accessoryType = actionable ? .disclosureIndicator : .none
        isAccessibilityElement = true
        accessibilityTraits = actionable ? .button : .staticText
        accessibilityLabel = [title, detail].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "，")
        accessibilityValue = value
    }
}

private final class CampusMenuCell: UITableViewCell {
    private let badgeView = UIImageView()
    private let titleLabel = UILabel()
    private let button = UIButton(type: .system)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        badgeView.contentMode = .scaleAspectFit
        badgeView.widthAnchor.constraint(equalToConstant: 29).isActive = true
        badgeView.heightAnchor.constraint(equalToConstant: 29).isActive = true

        titleLabel.font = AppTheme.font(.body, weight: .medium)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 0
        titleLabel.isAccessibilityElement = false

        button.showsMenuAsPrimaryAction = true
        button.contentHorizontalAlignment = .trailing
        button.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true

        let row = UIStackView(arrangedSubviews: [badgeView, titleLabel, UIView(), button])
        row.alignment = .center
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)
        let bottom = row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -4)
        bottom.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4),
            bottom,
            row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -12)
        ])
    }

    required init?(coder: NSCoder) { nil }

    func configure(title: String, icon: String?, value: String, options: [(String, String)],
                   selectedID: String, change: @escaping (String) -> Void) {
        titleLabel.text = title
        if let icon {
            badgeView.image = CampusSymbolBadge.image(symbol: icon, tint: nil, traits: traitCollection)
            badgeView.isHidden = false
        } else {
            badgeView.isHidden = true
        }
        var style = UIButton.Configuration.plain()
        style.title = value
        style.image = UIImage(systemName: "chevron.up.chevron.down",
                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
        style.imagePlacement = .trailing
        style.imagePadding = 5
        style.baseForegroundColor = AppTheme.interactiveTint
        style.contentInsets = .init(top: 6, leading: 8, bottom: 6, trailing: 4)
        style.titleLineBreakMode = .byTruncatingMiddle
        style.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = AppTheme.font(.subheadline, weight: .medium)
            return out
        }
        button.configuration = style
        button.isEnabled = !options.isEmpty
        button.accessibilityLabel = title
        button.accessibilityValue = value
        button.menu = UIMenu(options: .singleSelection, children: options.map { id, name in
            UIAction(title: name, state: id == selectedID ? .on : .off) { _ in
                UISelectionFeedbackGenerator().selectionChanged()
                change(id)
            }
        })
    }
}

private final class CampusSectionHeaderView: UITableViewHeaderFooterView {
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let actionButton = UIButton(type: .system)
    private var onTap: (() -> Void)?

    override init(reuseIdentifier: String?) {
        super.init(reuseIdentifier: reuseIdentifier)
        iconView.contentMode = .scaleAspectFit
        iconView.tintColor = AppTheme.interactiveTint
        iconView.widthAnchor.constraint(equalToConstant: 17).isActive = true
        iconView.heightAnchor.constraint(equalToConstant: 17).isActive = true

        titleLabel.font = AppTheme.font(.headline, weight: .bold)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .label
        titleLabel.numberOfLines = 0
        titleLabel.accessibilityTraits.insert(.header)

        actionButton.addAction(UIAction { [weak self] _ in
            UISelectionFeedbackGenerator().selectionChanged()
            self?.onTap?()
        }, for: .primaryActionTriggered)
        actionButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        let left = UIStackView(arrangedSubviews: [iconView, titleLabel])
        left.alignment = .center
        left.spacing = 6

        let bar = UIStackView(arrangedSubviews: [left, UIView(), actionButton])
        bar.alignment = .center
        bar.spacing = 8
        bar.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(bar)
        let bottom = bar.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -7)
        bottom.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 8),
            bottom,
            bar.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 2),
            bar.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -2),
            actionButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 32)
        ])
    }

    required init?(coder: NSCoder) { nil }

    func configure(section: CampusListSection) {
        titleLabel.text = section.title
        let prominent = section.icon != nil || section.headerActionTitle != nil || section.headerSymbol != nil || section.headerMenu != nil
        titleLabel.font = AppTheme.font(prominent ? .headline : .subheadline, weight: prominent ? .bold : .semibold)
        titleLabel.textColor = prominent ? .label : .secondaryLabel
        if let icon = section.icon {
            iconView.image = UIImage(systemName: icon,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold))
            iconView.isHidden = false
        } else {
            iconView.isHidden = true
        }

        onTap = section.headerAction
        if section.headerMenu != nil || section.headerActionTitle != nil || section.headerSymbol != nil {
            var style = UIButton.Configuration.plain()
            style.title = section.headerActionTitle
            if let symbol = section.headerSymbol {
                style.image = UIImage(systemName: symbol,
                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
            } else if section.headerActionTitle != nil && section.headerMenu == nil {
                style.image = UIImage(systemName: "chevron.right",
                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold))
                style.imagePlacement = .trailing
                style.imagePadding = 3
            }
            style.baseForegroundColor = AppTheme.interactiveTint
            style.contentInsets = .init(top: 4, leading: 6, bottom: 4, trailing: 2)
            style.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = AppTheme.font(.footnote, weight: .medium)
                return out
            }
            actionButton.configuration = style
            actionButton.menu = section.headerMenu
            actionButton.showsMenuAsPrimaryAction = section.headerMenu != nil
            actionButton.accessibilityLabel = section.headerActionTitle ?? ((section.title ?? "分组") + "更多操作")
            actionButton.isHidden = false
        } else {
            actionButton.menu = nil
            actionButton.isHidden = true
        }
    }
}
