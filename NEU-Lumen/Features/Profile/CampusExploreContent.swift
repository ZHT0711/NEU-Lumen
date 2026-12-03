import SwiftUI
import UIKit

struct CampusExploreContent: UIViewControllerRepresentable {
    @Environment(AppEnvironment.self) private var environment
    let startAtCampuses: Bool

    func makeUIViewController(context: Context) -> UINavigationController {
        let explorer = CampusExploreController(environment: environment, sceneState: CampusSceneState(), startAtCampuses: startAtCampuses)
        return CampusNavigationController(rootViewController: explorer)
    }

    func updateUIViewController(_ navigation: UINavigationController, context: Context) {}
}

final class CampusExploreController: CampusListController {
    private let environment: AppEnvironment
    private let sceneState: CampusSceneState
    private let tabBarRequest: (@MainActor (Bool, UUID) -> Void)?
    private var startAtCampuses: Bool
    private var firstCampusSection = 0
    private let history = [
        ("1923", "东北大学创办", "学校始建于 1923 年 4 月，爱国主义传统贯穿办学历程。"),
        ("1931", "流亡办学", "九一八事变后，学校辗转北平、西安、开封、四川三台等地，坚持办学。"),
        ("1950", "东北工学院", "1950 年 8 月，学校定名为东北工学院。"),
        ("1993", "复名东北大学", "1993 年 3 月，学校恢复东北大学校名。"),
        ("2023", "百年东大", "跨越百年的办学历程，延续育人兴邦的追求。")
    ]

    init(environment: AppEnvironment, sceneState: CampusSceneState,
         tabBarRequest: (@MainActor (Bool, UUID) -> Void)? = nil, startAtCampuses: Bool = false) {
        self.environment = environment
        self.sceneState = sceneState
        self.tabBarRequest = tabBarRequest
        self.startAtCampuses = startAtCampuses
        super.init()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "走进东大"
        navigationItem.largeTitleDisplayMode = .never
        apply(sections: makeSections(), refresh: nil, scrollActivity: nil)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if startAtCampuses {
            startAtCampuses = false
            tableView.scrollToRow(at: IndexPath(row: 0, section: firstCampusSection), at: .top, animated: false)
        }
    }

    private func makeSections() -> [CampusListSection] {
        var sections = [
            CampusListSection(rows: [
                .custom { [weak self] in self?.exploreHeader() ?? UIView() },
                .custom { CampusExploreIllustration(.gates) },
                schoolLink("东大官网", icon: "globe.asia.australia", path: "/"),
                schoolLink("校史纵览", icon: "building.columns", path: "/xygk/lsyg.htm")
            ]),
            CampusListSection(title: "百年校史",
                rows: history.map { year, title, detail in .text(year + " · " + title, detail: detail) } +
                    [schoolLink("读完整校史", icon: "book", path: "/xygk/bnlc.htm")]),
            CampusListSection(title: "校训与文化", rows: [
                .customView({
                    let motto = UIImageView(image: UIImage(named: "NEUMotto"))
                    motto.contentMode = .scaleAspectFit
                    motto.heightAnchor.constraint(equalToConstant: 46).isActive = true
                    motto.accessibilityLabel = "知行合一"
                    motto.isAccessibilityElement = true
                    return motto
                }(), plainBackground: true)
            ]),
            CampusListSection(rows: [
                .text("自强不息、知行合一", detail: "走近校徽、校歌与校训，了解东大人的精神传承。"),
                schoolLink("校徽 · 校歌 · 校训", icon: "music.note", path: "/xygk/dxwh.htm")
            ])
        ]
        firstCampusSection = sections.count
        sections += Campus.allCases.map { campus in
            CampusListSection(title: campus.title, rows: [
                .custom { CampusExploreIllustration(.campus(campus)) },
                .text(campus == .nanhu ? "主楼 · 中心花园" : "浑南图书馆 · 阅读庭院", detail: campus.address),
                .text("在地图里探索", icon: "map", action: { [weak self] in self?.openMap(campus) }),
                .text("复制校区地址", icon: "doc.on.doc", action: { UIPasteboard.general.string = campus.address })
            ])
        }
        sections.append(CampusListSection(title: "看见校园", footer: "校史与校训依据学校官网整理，校区地址取自学校综合信息。校园插画为装饰性创作；完整介绍与动态内容以学校页面为准。", rows: [
            schoolLink("校园风景", icon: "leaf", path: "/zjdd/xyfj.htm"),
            schoolLink("校园看点", icon: "sparkles", path: "/xykd.htm"),
            schoolLink("校园生活", icon: "figure.walk", path: "/zjdd/xysh.htm"),
            schoolLink("认识今天的东大", icon: "building.columns", path: "/xygk/xxjj.htm"),
            .text("新生服务指南", icon: "person.crop.rectangle.badge.plus", action: { [weak self] in
                if let url = URL(string: "https://xwb.neu.edu.cn/10010/list.htm") { self?.open(url) }
            }),
            schoolLink("内容来源与校区信息", icon: "link", path: "/zhxx1.htm")
        ]))
        return sections
    }

    private func schoolLink(_ title: String, icon: String, path: String) -> CampusListRow {
        .text(title, icon: icon, action: { [weak self] in
            if let url = URL(string: "https://www.neu.edu.cn" + path) { self?.open(url) }
        })
    }

    private func open(_ url: URL) {
        (navigationController as? CampusNavigationController)?.open(
            .web(url), environment: environment, sceneState: sceneState, tabBarRequest: tabBarRequest)
    }

    private func openMap(_ campus: Campus) {
        guard let navigation = navigationController as? CampusNavigationController else { return }
        let map = CampusMapController(environment: environment, initialCampus: campus)
        map.openIndoor = { [weak self] in self?.openIndoor() }
        map.openJourney = { [weak self] in self?.openJourney() }
        navigation.pushViewController(map, animated: true)
    }

    private func openIndoor() {
        let indoor = IndoorNavigationController(environment: environment) { [weak self] in
            self?.openJourney()
        }
        indoor.hidesBottomBarWhenPushed = true
        navigationController?.pushViewController(indoor, animated: true)
    }

    private func openJourney() {
        navigationController?.pushViewController(CampusJourneyController(environment: environment), animated: true)
    }

    private func exploreHeader() -> UIView {
        let heading = UILabel()
        heading.text = "走进东大"
        heading.font = .preferredFont(forTextStyle: .headline)
        heading.adjustsFontForContentSizeCategory = true
        heading.accessibilityTraits.insert(.header)
        heading.isUserInteractionEnabled = true
        let gesture = UITapGestureRecognizer(target: self, action: #selector(openTribute))
        gesture.numberOfTapsRequired = 3
        heading.addGestureRecognizer(gesture)
        heading.accessibilityCustomActions = [UIAccessibilityCustomAction(name: "查看致意") { [weak self] _ in
            guard let self else { return false }
            self.openTribute()
            return true
        }]

        var style = UIButton.Configuration.plain()
        style.title = "自强不息、知行合一"
        style.subtitle = "东大精神，日常相伴"
        style.image = UIImage(systemName: "arrow.up.right")
        style.imagePlacement = .trailing
        style.imagePadding = 8
        let culture = UIButton(configuration: style)
        culture.contentHorizontalAlignment = .leading
        culture.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
        culture.addAction(UIAction { [weak self] _ in
            if let url = URL(string: "https://www.neu.edu.cn/xygk/dxwh.htm") { self?.open(url) }
        }, for: .primaryActionTriggered)

        let stack = UIStackView(arrangedSubviews: [heading, culture])
        stack.axis = .vertical
        stack.spacing = 4
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = .init(top: 14, leading: 16, bottom: 4, trailing: 16)
        return stack
    }

    @objc private func openTribute() {
        let navigation = UINavigationController(rootViewController: AquaCoreEasterEggController())
        navigation.modalPresentationStyle = .pageSheet
        navigation.sheetPresentationController?.detents = [.medium()]
        present(navigation, animated: true)
    }
}

private final class CampusExploreIllustration: UIView {
    enum Subject { case gates, campus(Campus) }
    private let subject: Subject
    private let art = CAShapeLayer()

    init(_ subject: Subject) {
        self.subject = subject
        super.init(frame: .zero)
        art.fillColor = nil
        art.lineWidth = 1.2
        art.lineCap = .round
        art.lineJoin = .round
        layer.addSublayer(art)
        switch subject {
        case .gates:
            heightAnchor.constraint(equalToConstant: 104).isActive = true
            accessibilityLabel = "南湖校区与浑南校区校门线稿"
        case .campus(let campus):
            heightAnchor.constraint(equalToConstant: 142).isActive = true
            accessibilityLabel = campus == .nanhu ? "南湖校区主楼与中心花园线稿" : "浑南校区图书馆线稿"
        }
        isAccessibilityElement = true
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) {
            (view: CampusExploreIllustration, _) in view.setNeedsLayout()
        }
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let rect = bounds.insetBy(dx: 16, dy: 8)
        let ink = traitCollection.userInterfaceStyle == .dark
            ? UIColor(red: 0.59, green: 0.69, blue: 0.95, alpha: 1) : AppTheme.tintColor
        art.frame = bounds
        art.strokeColor = ink.withAlphaComponent(traitCollection.accessibilityContrast == .high ? 0.9 : 0.7).cgColor
        art.path = switch subject {
        case .gates: CampusGatesArt().cgPath(in: rect)
        case .campus(.nanhu): CampusLineArt().cgPath(in: rect)
        case .campus(.hunnan): CampusLibraryArt().cgPath(in: rect)
        }
    }
}
