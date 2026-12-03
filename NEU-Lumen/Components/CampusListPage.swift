import SwiftUI
import UIKit

@MainActor
struct CampusListSection {
    var title: String? = nil
    var footer: String? = nil
    var rows: [CampusListRow]
}

@MainActor
enum CampusListRow {
    case text(String, detail: String? = nil, icon: String? = nil, identifier: String? = nil,
              tint: UIColor? = nil, action: (() -> Void)? = nil)
    case custom(() -> UIView)

    static func toggle(_ title: String, icon: String? = nil, isOn: Bool,
                       change: @escaping (Bool) -> Void) -> Self {
        .custom {
            let control = UISwitch()
            control.isOn = isOn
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
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.isAccessibilityElement = false
        control.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = UIStackView(arrangedSubviews: [label, control])
        if let icon {
            let image = UIImageView(image: UIImage(systemName: icon))
            image.tintColor = AppTheme.tintColor
            image.contentMode = .scaleAspectFit
            image.widthAnchor.constraint(equalToConstant: 22).isActive = true
            row.insertArrangedSubview(image, at: 0)
        }
        row.alignment = .center
        row.spacing = 12
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = .init(top: 8, leading: 16, bottom: 8, trailing: 16)
        return row
    }
}

final class CampusSegmentedControl: UISegmentedControl {
    var onSelect: ((Int) -> Void)?

    init(titles: [String], label: String) {
        super.init(items: titles)
        accessibilityLabel = label
        addTarget(self, action: #selector(selectionChanged), for: .valueChanged)
    }

    required init?(coder: NSCoder) { nil }

    @objc private func selectionChanged() {
        UISelectionFeedbackGenerator().selectionChanged()
        onSelect?(selectedSegmentIndex)
    }
}

struct CampusListPage: UIViewControllerRepresentable {
    var sections: [CampusListSection]
    var refresh: (() async -> Void)?
    @Environment(\.tabBarScrollActivity) private var scrollActivity

    init(sections: [CampusListSection], refresh: (() async -> Void)? = nil) {
        self.sections = sections
        self.refresh = refresh
    }

    func makeUIViewController(context: Context) -> CampusListController {
        CampusListController()
    }

    func updateUIViewController(_ controller: CampusListController, context: Context) {
        controller.apply(sections: sections, refresh: refresh, scrollActivity: scrollActivity)
    }
}

class CampusListController: UITableViewController {
    private var sections: [CampusListSection] = []
    private var refresh: (() async -> Void)?
    private weak var scrollActivity: TabBarScrollActivity?
    private var previousOffset: CGFloat = 0

    init() { super.init(style: .insetGrouped) }
    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = .systemGroupedBackground
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "Fact")
        tableView.keyboardDismissMode = .interactive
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
        tableView.reloadData()
    }

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].rows.count }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { sections[section].title }
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? { sections[section].footer }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch sections[indexPath.section].rows[indexPath.row] {
        case .custom(let make):
            let cell = UITableViewCell()
            cell.selectionStyle = .none
            let child = make()
            child.translatesAutoresizingMaskIntoConstraints = false
            cell.contentView.addSubview(child)
            NSLayoutConstraint.activate([
                child.topAnchor.constraint(equalTo: cell.contentView.topAnchor),
                child.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor),
                child.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor),
                child.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor)
            ])
            return cell
        case let .text(title, detail, icon, identifier, tint, action):
            let cell = tableView.dequeueReusableCell(withIdentifier: "Fact", for: indexPath)
            var configuration = UIListContentConfiguration.subtitleCell()
            configuration.text = title
            configuration.secondaryText = detail
            configuration.image = icon.flatMap { UIImage(systemName: $0) }
            configuration.imageProperties.tintColor = tint ?? AppTheme.tintColor
            configuration.textProperties.numberOfLines = 0
            configuration.secondaryTextProperties.numberOfLines = 0
            if let tint { configuration.textProperties.color = tint }
            cell.contentConfiguration = configuration
            cell.selectionStyle = action == nil ? .none : .default
            cell.accessoryType = action == nil ? .none : .disclosureIndicator
            cell.accessibilityIdentifier = identifier
            return cell
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if case .text(_, _, _, _, _, let action?) = sections[indexPath.section].rows[indexPath.row] {
            UISelectionFeedbackGenerator().selectionChanged()
            action()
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
