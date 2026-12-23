import UIKit

final class AquaCoreEasterEggController: UIViewController {
    private let gradient = CAGradientLayer()
    private let waveExperience = CampusHapticExperienceView(.ocean)

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done,
            primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        navigationItem.rightBarButtonItem?.tintColor = .white
        let appearance = UINavigationBarAppearance()
        appearance.configureWithTransparentBackground()
        navigationItem.standardAppearance = appearance
        navigationItem.scrollEdgeAppearance = appearance
        gradient.colors = [UIColor(red: 0.03, green: 0.27, blue: 0.45, alpha: 1).cgColor,
                           UIColor(red: 0.04, green: 0.58, blue: 0.70, alpha: 1).cgColor]
        gradient.startPoint = .zero
        gradient.endPoint = CGPoint(x: 1, y: 1)
        view.layer.insertSublayer(gradient, at: 0)

        let avatar = UIImageView(image: UIImage(named: "AquaCore"))
        avatar.contentMode = .scaleAspectFit
        avatar.clipsToBounds = true
        avatar.layer.cornerRadius = 48
        avatar.widthAnchor.constraint(equalToConstant: 96).isActive = true
        avatar.heightAnchor.constraint(equalToConstant: 96).isActive = true
        avatar.accessibilityLabel = "AquaCore 团队头像"
        avatar.isAccessibilityElement = true
        let heading = label("欢迎加入海洋之心团队", style: .title2)
        heading.accessibilityTraits.insert(.header)
        let detail = label("让热爱汇成浪潮，一起做有趣、有用的校园项目。", style: .subheadline)
        detail.textColor = .white.withAlphaComponent(0.82)
        var style = AppTheme.actionButton()
        style.title = "探索 AquaCore"
        style.image = UIImage(systemName: "arrow.up.right")
        style.imagePadding = 8
        style.cornerStyle = .capsule
        style.baseBackgroundColor = .white
        style.baseForegroundColor = UIColor(red: 0.03, green: 0.27, blue: 0.45, alpha: 1)
        let link = UIButton(configuration: style)
        link.titleLabel?.numberOfLines = 0
        link.titleLabel?.textAlignment = .center
        link.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        link.addAction(UIAction { _ in
            if let url = URL(string: "https://github.com/NEU-AquaCore") { UIApplication.shared.open(url) }
        }, for: .primaryActionTriggered)

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        let elements = UIStackView(arrangedSubviews: [avatar, heading, detail, waveExperience, link])
        elements.axis = .vertical
        elements.alignment = .center
        elements.spacing = 18
        elements.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(elements)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: safe.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            elements.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 24),
            elements.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -24),
            elements.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 24),
            elements.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            elements.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -48),
            heading.widthAnchor.constraint(equalTo: elements.widthAnchor),
            detail.widthAnchor.constraint(equalTo: elements.widthAnchor),
            link.widthAnchor.constraint(lessThanOrEqualTo: elements.widthAnchor),
            waveExperience.widthAnchor.constraint(equalTo: elements.widthAnchor)
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        waveExperience.playOceanOnAppearance()
    }

    override func viewWillDisappear(_ animated: Bool) {
        waveExperience.stop()
        super.viewWillDisappear(animated)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        gradient.frame = view.bounds
    }

    private func label(_ text: String, style: UIFont.TextStyle) -> UILabel {
        let label = UILabel()
        label.text = text
        label.textColor = .white
        label.font = .preferredFont(forTextStyle: style)
        label.adjustsFontForContentSizeCategory = true
        label.textAlignment = .center
        label.numberOfLines = 0
        return label
    }
}
