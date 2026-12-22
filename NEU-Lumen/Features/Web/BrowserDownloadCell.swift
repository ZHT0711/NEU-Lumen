import UIKit

/// The table owns the horizontal margins. Two neighbouring cells leave a 12 pt gap.
final class BrowserDownloadCell: UITableViewCell {
    private let card = UIView()
    private let icon = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let name = UILabel()
    private let metadata = UILabel()
    private let status = UILabel()
    private let failure = UILabel()
    private let progress = UIProgressView(progressViewStyle: .default)
    private let menu = UIButton(type: .system)
    private let details = UIStackView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundConfiguration = .clear()
        backgroundColor = .clear
        selectionStyle = .none
        AppTheme.styleSectionCard(card)
        card.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(card)

        let tile = UIView()
        tile.backgroundColor = AppTheme.interactiveTint.withAlphaComponent(0.10)
        tile.layer.cornerRadius = 12
        tile.layer.cornerCurve = .continuous
        tile.tintColor = AppTheme.interactiveTint
        icon.contentMode = .scaleAspectFit
        icon.preferredSymbolConfiguration = .init(pointSize: 20, weight: .medium)
        for view: UIView in [icon, spinner] {
            view.translatesAutoresizingMaskIntoConstraints = false
            tile.addSubview(view)
            view.centerXAnchor.constraint(equalTo: tile.centerXAnchor).isActive = true
            view.centerYAnchor.constraint(equalTo: tile.centerYAnchor).isActive = true
        }

        name.font = AppTheme.font(.headline, weight: .semibold)
        metadata.font = .preferredFont(forTextStyle: .caption1)
        metadata.textColor = .secondaryLabel
        status.font = AppTheme.font(.footnote, weight: .medium, monospacedDigits: true)
        failure.font = .preferredFont(forTextStyle: .footnote)
        failure.textColor = .secondaryLabel
        details.axis = .vertical
        details.spacing = 5
        for label in [name, metadata, status, failure] {
            label.numberOfLines = 0
            label.adjustsFontForContentSizeCategory = true
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            details.addArrangedSubview(label)
        }
        details.isAccessibilityElement = true
        progress.progressTintColor = AppTheme.interactiveTint
        progress.isAccessibilityElement = false
        menu.setImage(UIImage(systemName: "ellipsis.circle"), for: .normal)
        menu.tintColor = AppTheme.interactiveTint
        menu.showsMenuAsPrimaryAction = true
        let row = UIStackView(arrangedSubviews: [tile, details, menu])
        row.alignment = .top
        row.spacing = 8
        row.setCustomSpacing(12, after: tile)
        let column = UIStackView(arrangedSubviews: [row, progress])
        column.axis = .vertical
        column.spacing = 14
        column.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(column)
        let bottom = card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6)
        bottom.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6), bottom,
            card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            tile.widthAnchor.constraint(equalToConstant: 42), tile.heightAnchor.constraint(equalToConstant: 42),
            menu.widthAnchor.constraint(equalToConstant: 44), menu.heightAnchor.constraint(equalToConstant: 44),
            column.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            column.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            column.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            column.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16)
        ])
        isAccessibilityElement = false
        accessibilityElements = [details, menu]
    }

    required init?(coder: NSCoder) { nil }

    func configure(_ record: BrowserDownloadRecord, category: String, statusText: String, actions: UIMenu) {
        let downloading = record.state == .downloading
        let symbol: String
        switch category {
        case "PDF": symbol = "doc.richtext"
        case "图片": symbol = "photo"
        case "文档": symbol = "doc.text"
        default: symbol = "doc"
        }
        icon.image = UIImage(systemName: downloading ? "arrow.down" : symbol)
        icon.isHidden = downloading && record.fraction == nil
        if icon.isHidden { spinner.startAnimating() } else { spinner.stopAnimating() }
        name.text = record.filename
        let kind = record.kind == .webpagePDF ? "网页导出 PDF · 非原文件" : category == "其他" ? "原始文件" : category
        let date = record.createdAt.formatted(.dateTime.year().month().day().hour().minute())
        metadata.text = "\(kind)  ·  \(date)"
        status.textColor = record.state == .failed ? .systemOrange : downloading ? AppTheme.interactiveTint : .secondaryLabel
        progress.isHidden = !downloading || record.fraction == nil
        progress.progress = Float(record.fraction ?? 0)
        let percent = downloading ? record.fraction.map { "\(Int($0 * 100))%  ·  " } : nil
        status.text = (percent ?? "") + statusText
        failure.text = record.failure?.message
        failure.isHidden = record.failure == nil
        menu.menu = actions
        menu.accessibilityLabel = "管理下载：\(record.filename)"
        accessibilityIdentifier = "browser-download-\(record.state.rawValue)"
        details.accessibilityLabel = [name.text, metadata.text, status.text, failure.text].compactMap { $0 }.joined(separator: "，")
        details.accessibilityTraits = downloading ? [.staticText, .updatesFrequently] : .staticText
    }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        card.backgroundColor = highlighted ? .tertiarySystemFill : .secondarySystemGroupedBackground
    }
}
