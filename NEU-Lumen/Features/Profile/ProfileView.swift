import Observation
import SwiftUI
import UIKit

final class CampusProfileController: CampusListController {
    private enum ProfilePage {
        case intelligence, reminders, liveActivity, widgets, appearance, account, backup, explore, about
    }

    private let environment: AppEnvironment
    private let sceneState: CampusSceneState
    private let scrollActivity: TabBarScrollActivity?
    private let tabBarRequest: (@MainActor (Bool, UUID) -> Void)?

    private lazy var refreshButton = UIBarButtonItem(image: UIImage(systemName: "arrow.clockwise"),
        primaryAction: UIAction { [weak self] _ in
            guard let session = self?.environment.session else { return }
            Task { await session.refreshUserProfile() }
        })

    init(environment: AppEnvironment, sceneState: CampusSceneState, scrollActivity: TabBarScrollActivity?,
         tabBarRequest: (@MainActor (Bool, UUID) -> Void)?) {
        self.environment = environment
        self.sceneState = sceneState
        self.scrollActivity = scrollActivity
        self.tabBarRequest = tabBarRequest
        super.init()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.title = "我的"
        navigationItem.rightBarButtonItem = refreshButton
        refreshButton.accessibilityLabel = "刷新个人资料"
        // Badge images are rendered in the resolved tint for the current traits.
        tableView.registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (table: UITableView, _) in
            // Include prepared cells just outside the viewport as well.
            let rows = (0..<table.numberOfSections).flatMap { section in
                (0..<table.numberOfRows(inSection: section)).map { IndexPath(row: $0, section: section) }
            }
            guard !rows.isEmpty else { return }
            table.reconfigureRows(at: rows)
        }
        observe()
    }

    private func observe() {
        let (sections, identity, refreshing) = withObservationTracking {
            let user = environment.session.user
            let details = [user?.sid, user?.identityDetails, user?.email].compactMap { $0 }.filter { !$0.isEmpty }
            let identity = ProfileIdentityView(name: user?.displayName ?? "未登录", details: details,
                collegeEmblem: user?.department.contains("未来技术") == true, campus: environment.repository.campus)
            return (profileSections, identity, environment.session.refreshingProfile)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        refreshButton.isEnabled = !refreshing
        setHeader(AppTheme.serviceHeader(identity))
        apply(sections: sections, refresh: nil, scrollActivity: scrollActivity)
    }

    private func open(_ page: ProfilePage) {
        switch page {
        case .appearance: openSettings(.appearance)
        case .account: openSettings(.account)
        case .about: openSettings(.about)
        case .widgets:
            let controller = WidgetSettingsController(repository: environment.repository)
            controller.title = "小组件"
            controller.navigationItem.largeTitleDisplayMode = .never
            navigationController?.pushViewController(controller, animated: true)
        case .intelligence:
            let intelligence = CampusIntelligenceSettingsController(store: environment.repository.intelligence) { [weak self] in
                self?.open(.reminders)
            }
            navigationController?.pushViewController(intelligence, animated: true)
        case .reminders:
            navigationController?.pushViewController(CampusReminderController(environment: environment), animated: true)
        case .liveActivity: pushHosted(LiveActivitySettingsView())
        case .backup:
            navigationController?.pushViewController(WebDAVBackupController(environment: environment), animated: true)
        case .explore:
            let explorer = CampusExploreController(environment: environment, sceneState: sceneState, tabBarRequest: tabBarRequest)
            navigationController?.pushViewController(explorer, animated: true)
        }
    }

    private func openSettings(_ page: ProfileSettingsController.Page) {
        let controller = ProfileSettingsController(environment: environment, page: page)
        navigationController?.pushViewController(controller, animated: true)
    }

    private func pushHosted<Content: View>(_ content: Content) {
        (navigationController as? CampusNavigationController)?.pushHosted(
            content, environment: environment, sceneState: sceneState, tabBarRequest: tabBarRequest)
    }

    private var profileSections: [CampusListSection] {
        var account: [CampusListRow] = []
        if environment.session.user?.hasCoreProfile != true { account.append(.text("个人资料尚未同步完整")) }
        if let error = environment.session.profileSyncError { account.append(.text(error, tint: .systemOrange)) }

        var campus: [CampusListRow] = []
        if environment.repository.intelligence.available {
            campus.append(pageRow("Apple 智能", icon: "sparkles", page: .intelligence))
        }
        campus += [
            pageRow("提醒与通知", icon: "bell.badge", page: .reminders),
            pageRow("锁屏与灵动岛", icon: "circle.dotted.and.circle", page: .liveActivity),
            pageRow("小组件", icon: "rectangle.grid.1x2", page: .widgets)
        ]
        let settings: [CampusListRow] = [
            pageRow("校园外观", icon: "paintpalette", page: .appearance),
            pageRow("账号与登录", icon: "person.crop.circle.badge.checkmark", page: .account),
            pageRow("WebDAV 备份", icon: "externaldrive.badge.icloud", page: .backup),
            pageRow("走进东大", icon: "building.columns", page: .explore),
            pageRow("关于 NEU-Lumen", icon: "info.circle", page: .about)
        ]
        let status = account.isEmpty ? [] : [CampusListSection(rows: account)]
        return status + [
            CampusListSection(title: "校园与提醒", rows: campus),
            CampusListSection(title: "设置与支持", footer: "NEU-Lumen " + profileVersion, rows: settings)
        ]
    }

    private func pageRow(_ title: String, icon: String, page: ProfilePage) -> CampusListRow {
        .text(title, icon: icon, iconTint: AppTheme.interactiveTint, action: { [weak self] in self?.open(page) })
    }

}

private final class ProfileSettingsController: CampusListController {
    enum Page: String { case appearance = "校园外观", account = "账号与登录", about = "关于 NEU-Lumen" }

    private let environment: AppEnvironment
    private let page: Page
    private var heartbeatExperience: CampusHapticExperienceView?
    private var showingCredits = false
    private var credits: ProfileAcknowledgementsView?
    private var aboutBrand: UIView?
    private weak var aboutHeader: UIStackView?
    private weak var heartbeatPrompt: UILabel?
    private var quickServiceCount: Int {
        get { UserDefaults.standard.object(forKey: "lumen.home.quickServiceCount") as? Int ?? 4 }
        set { UserDefaults.standard.set(newValue, forKey: "lumen.home.quickServiceCount") }
    }

    init(environment: AppEnvironment, page: Page) {
        self.environment = environment
        self.page = page
        super.init()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = page.rawValue
        if page == .about {
            let heartbeat = CampusHapticExperienceView(.heartbeat)
            heartbeatExperience = heartbeat
            let header = UIStackView(arrangedSubviews: [ProfileIdentityView.brand(), heartbeat])
            let prompt = UILabel()
            prompt.text = "喜欢我的项目吗"
            prompt.font = AppTheme.font(.subheadline, weight: .medium)
            prompt.textColor = .secondaryLabel
            prompt.textAlignment = .center
            prompt.accessibilityTraits = .header
            prompt.adjustsFontForContentSizeCategory = true
            prompt.numberOfLines = 0
            header.insertArrangedSubview(prompt, at: 1)
            aboutHeader = header
            heartbeatPrompt = prompt
            aboutBrand = header.arrangedSubviews.first
            credits = ProfileAcknowledgementsView()
            heartbeat.onReveal = { [weak self] in self?.showCredits(true) }
            updateCreditsButton()
            header.axis = .vertical
            header.spacing = 8
            header.setCustomSpacing(20, after: header.arrangedSubviews[0])
            header.isLayoutMarginsRelativeArrangement = true
            header.directionalLayoutMargins = .init(top: 0, leading: 20, bottom: 12, trailing: 20)
            setHeader(header)
        }
        navigationItem.largeTitleDisplayMode = .never
        observe()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        render(sections)
    }

    override func viewWillDisappear(_ animated: Bool) {
        heartbeatExperience?.stop()
        super.viewWillDisappear(animated)
    }

    private var sections: [CampusListSection] {
        switch page {
        case .appearance: appearanceSettings
        case .account: accountSettings
        case .about: aboutPage
        }
    }

    private func observe() {
        let sections = withObservationTracking { self.sections } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        render(sections)
    }

    private func render(_ sections: [CampusListSection]) {
        apply(sections: sections, refresh: nil, scrollActivity: nil)
    }

    private func updateCreditsButton() {
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: showingCredits ? "返回关于" : "鸣谢",
            primaryAction: UIAction { [weak self] _ in
                guard let self else { return }
                self.showCredits(!self.showingCredits)
            })
    }

    /// Keep the playback controls mounted while changing pages. Moving the heart
    /// between navigation controllers would detach it and cancel the user's tap.
    private func showCredits(_ visible: Bool) {
        guard page == .about, showingCredits != visible, let aboutHeader, let aboutBrand, let credits else { return }
        if !visible { heartbeatExperience?.stop() }
        showingCredits = visible
        title = visible ? "鸣谢" : page.rawValue
        updateCreditsButton()
        UIView.performWithoutAnimation {
            if visible {
                aboutBrand.removeFromSuperview()
                aboutHeader.insertArrangedSubview(credits, at: 2)
            } else {
                credits.removeFromSuperview()
                aboutHeader.insertArrangedSubview(aboutBrand, at: 0)
                aboutHeader.setCustomSpacing(20, after: aboutBrand)
            }
            render(sections)
            view.setNeedsLayout()
            view.layoutIfNeeded()
            tableView.setContentOffset(CGPoint(x: 0, y: -tableView.adjustedContentInset.top), animated: false)
        }
        UIAccessibility.post(notification: .screenChanged, argument: heartbeatPrompt)
    }

    private func openWebLogin() {
        let session = environment.session
        let login = CampusWebLoginController(session: session) { await session.completeWebLogin($0) }
        login.onClose = { [weak login] in login?.dismiss(animated: true) }
        present(UINavigationController(rootViewController: login), animated: true)
    }

    private func confirmLogout() {
        let alert = UIAlertController(title: "退出登录？", message: "将清除本机保存的会话与凭据。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "退出", style: .destructive) { [session = environment.session] _ in session.logout() })
        present(alert, animated: true)
    }

    private var appearanceSettings: [CampusListSection] {
        let repository = environment.repository
        let active = repository.campusOverride
        let automatic = repository.suggestedCampus.map { "根据学院/专业识别为\($0.title)，可手动调整。" }
            ?? "学院/专业尚无法确定校区，当前展示\(repository.campus.title)插画，可手动选择。"
        let campuses: [Campus?] = [nil] + Campus.allCases.map(Optional.some)
        return [
            CampusListSection(title: "首页常用应用", footer: "按收藏顺序显示，应用不足时显示已有收藏。可在首页编辑与排序。", rows: [
                .custom { [weak self] in
                    let picker = CampusSegmentedControl(titles: ["4 个", "8 个"], label: "显示数量")
                    picker.selectedSegmentIndex = HomeQuickServiceCount.normalized(self?.quickServiceCount ?? 4) == 4 ? 0 : 1
                    picker.onSelect = { [weak self] in self?.quickServiceCount = $0 == 0 ? 4 : 8 }
                    let container = UIStackView(arrangedSubviews: [picker])
                    container.isLayoutMarginsRelativeArrangement = true
                    container.directionalLayoutMargins = .init(top: 8, leading: 16, bottom: 8, trailing: 16)
                    return container
                }
            ]),
            CampusListSection(title: "首页校区", footer: automatic, rows: campuses.map { campus in
                .text(campus?.title ?? "自动识别", icon: campus == active ? "checkmark" : "building.columns",
                      action: { repository.setCampusOverride(campus) })
            })
        ]
    }

    private var accountSettings: [CampusListSection] {
        let session = environment.session
        let username = session.rememberedUsername.isEmpty ? "未保存" : session.rememberedUsername
        let saved = session.hasSavedCredentials
        let status: String
        if saved { status = session.canAutomaticallySignIn ? "密码已保存，自动续登" : "密码已保存，需更新认证" }
        else { status = session.usesWebSession ? "会话已保存，未保存密码" : "关闭" }
        var rows: [CampusListRow] = [
            .text("记住的账号", detail: username),
            .text("保持登录", detail: status)
        ]
        for error in [session.sessionSaveError, session.credentialSaveError].compactMap({ $0 }) {
            rows.append(.text(error, icon: "exclamationmark.triangle", tint: .systemOrange))
        }
        rows.append(.text(saved ? "更新网页登录（保留账号和收藏）" : "保存密码并更新网页登录",
                          icon: "globe", action: { [weak self] in self?.openWebLogin() }))
        if saved {
            rows.append(.text("清除保存的密码", detail: "保留当前会话、账号与收藏。下次认证过期时需手动登录。",
                              icon: "key.slash", tint: .systemRed, action: { session.disablePasswordLogin() }))
        }
        rows.append(.text("登录会话", detail: session.client.hasLoginSession ? "已取得" : "需重新登录"))
        rows.append(.text("退出登录", icon: "rectangle.portrait.and.arrow.right", tint: .systemRed, action: { [weak self] in self?.confirmLogout() }))
        return [CampusListSection(title: "会话", rows: rows)]
    }

    private var aboutPage: [CampusListSection] {
        if showingCredits {
            return [CampusListSection(title: "项目与许可", rows: [
                .text("慕课解析器开源许可", icon: "doc.plaintext", action: { [weak self] in
                    self?.navigationController?.pushViewController(ProfileLicenseController(), animated: true)
                }),
                .text("地图数据许可", detail: "Open Database License 1.0", icon: "map", action: {
                    if let url = URL(string: "https://opendatacommons.org/licenses/odbl/1-0/") { UIApplication.shared.open(url) }
                })
            ])]
        }
        return [
            CampusListSection(title: "项目", rows: [
                .text("GitHub 仓库", detail: "ZHT0711/NEU-Lumen", icon: "link", action: {
                    if let url = URL(string: "https://github.com/ZHT0711/NEU-Lumen") { UIApplication.shared.open(url) }
                }),
                .text("贡献者与鸣谢", icon: "person.2", action: { [weak self] in self?.showCredits(true) }),
                .text("慕课解析器开源许可", icon: "doc.plaintext", action: { [weak self] in self?.navigationController?.pushViewController(ProfileLicenseController(), animated: true) })
            ]),
            CampusListSection(title: "数据与隐私", rows: [
                .text("数据来源", detail: "东北大学一号通门户", icon: "building.columns"),
                .text("NEU-Lumen 是东北大学一号通门户（personal.neu.edu.cn）的第三方原生 iOS 客户端，与学校官方无关。凭据仅保存在本机钥匙串，不上传、不打日志；请遵守学校相关使用规定。")
            ])
        ]
    }
}

private final class ProfileAcknowledgementsView: UIView {
    init() {
        super.init(frame: .zero)
        AppTheme.styleSectionCard(self)
        let note = UILabel()
        note.text = "谢谢你使用 Lumen。每一份课表截图、每一条报错和每一个建议，都让它更贴近东大的日常。"
        note.font = .preferredFont(forTextStyle: .subheadline)
        note.adjustsFontForContentSizeCategory = true
        note.textColor = .secondaryLabel
        note.numberOfLines = 0
        let stack = UIStackView(arrangedSubviews: [note])
        stack.axis = .vertical
        stack.spacing = 9
        stack.setCustomSpacing(16, after: note)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18)
        ])
        for (symbol, title, detail, link) in [
            ("star", "NEU-Lumen", "在 GitHub 关注项目或反馈问题", "https://github.com/ZHT0711/NEU-Lumen"),
            ("point.topleft.down.to.point.bottomright.curvepath", "Pathly", "楼内导航、教室与楼层图", "https://pathly.top"),
            ("building.2", "NEU-Hunnan-3D", "stephenzhang0529 与贡献者 · 浑南地图资料", "https://github.com/stephenzhang0529/NEU-Hunnan-3D"),
            ("map", "© OpenStreetMap 贡献者", "校园建筑轮廓与道路 · ODbL", "https://www.openstreetmap.org/copyright"),
            ("books.vertical", "MOOC_reminder", "furina061006 · 慕课解析器", "https://github.com/furina061006/MOOC_reminder")
        ] {
            var config = UIButton.Configuration.plain()
            config.title = title
            config.subtitle = detail
            config.titleAlignment = .leading
            config.titleLineBreakMode = .byWordWrapping
            config.subtitleLineBreakMode = .byWordWrapping
            config.titlePadding = 3
            config.image = UIImage(systemName: symbol)
            config.imagePadding = 12
            config.contentInsets = .init(top: 7, leading: 0, bottom: 7, trailing: 0)
            config.baseForegroundColor = AppTheme.interactiveTint
            config.subtitleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                var result = attributes
                result.foregroundColor = .secondaryLabel
                return result
            }
            let button = UIButton(configuration: config, primaryAction: UIAction { _ in
                if let url = URL(string: link) { UIApplication.shared.open(url) }
            })
            button.contentHorizontalAlignment = .leading
            button.accessibilityTraits.insert(.link)
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            stack.addArrangedSubview(button)
        }
    }

    required init?(coder: NSCoder) { nil }
}

private var profileVersion: String {
    let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
    return "\(name) (\(build))"
}

private final class ProfileIdentityView: UIView {
    private let landmark = CAShapeLayer()
    private let borderLayer = CALayer()
    private let emblemHalo = UIView()
    private let campus: Campus

    init(name: String, details: [String], collegeEmblem: Bool, campus: Campus = .nanhu) {
        self.campus = campus
        super.init(frame: .zero)
        clipsToBounds = true

        landmark.fillColor = UIColor.clear.cgColor
        landmark.lineWidth = 1.0
        landmark.lineCap = .round
        landmark.lineJoin = .round
        layer.addSublayer(landmark)

        borderLayer.cornerRadius = AppTheme.sectionCardRadius
        borderLayer.cornerCurve = .continuous
        borderLayer.borderWidth = 0.5
        layer.addSublayer(borderLayer)

        emblemHalo.layer.cornerRadius = 16
        emblemHalo.layer.cornerCurve = .continuous
        emblemHalo.translatesAutoresizingMaskIntoConstraints = false
        let emblem = UIImageView(image: UIImage(named: collegeEmblem ? "FutureTechnologyEmblem" : "NEUEmblemDark"))
        emblem.accessibilityLabel = collegeEmblem ? "未来技术学院院徽" : "东北大学校徽"
        emblem.isAccessibilityElement = true
        emblem.contentMode = .scaleAspectFit
        emblem.translatesAutoresizingMaskIntoConstraints = false
        emblemHalo.addSubview(emblem)
        NSLayoutConstraint.activate([
            emblemHalo.widthAnchor.constraint(equalToConstant: 62),
            emblemHalo.heightAnchor.constraint(equalToConstant: 62),
            emblem.centerXAnchor.constraint(equalTo: emblemHalo.centerXAnchor),
            emblem.centerYAnchor.constraint(equalTo: emblemHalo.centerYAnchor),
            emblem.widthAnchor.constraint(equalToConstant: 48),
            emblem.heightAnchor.constraint(equalToConstant: 48)
        ])

        let labels = UIStackView(arrangedSubviews: [Self.label(name, font: AppTheme.font(.title3, weight: .bold), color: .label)] +
            details.map { Self.label($0, font: AppTheme.font(.footnote, weight: .regular, monospacedDigits: true), color: .secondaryLabel) })
        labels.axis = .vertical
        labels.spacing = 4

        let row = UIStackView(arrangedSubviews: [emblemHalo, labels])
        row.alignment = .center
        row.spacing = 14
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16)
        ])

        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (view: ProfileIdentityView, _) in
            view.setNeedsLayout()
        }
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let dark = traitCollection.userInterfaceStyle == .dark
        let ink = AppTheme.interactiveTint.resolvedColor(with: traitCollection)
        emblemHalo.backgroundColor = ink.withAlphaComponent(dark ? 0.16 : 0.08)
        borderLayer.frame = bounds
        borderLayer.borderColor = UIColor.separator.withAlphaComponent(dark ? 0.24 : 0.14).cgColor
        landmark.strokeColor = ink.withAlphaComponent(dark ? 0.15 : 0.10).cgColor
        let art = CGRect(x: 0, y: 0, width: min(170, bounds.width * 0.52), height: bounds.height * 0.90)
        landmark.frame = art.offsetBy(dx: bounds.width - art.width + 12, dy: bounds.height - art.height + 6)
        landmark.path = CampusLandmarkArt(campus: campus).cgPath(in: art)
        CATransaction.commit()
    }

    static func brand() -> UIView {
        let name = label("NEU-Lumen", font: AppTheme.font(.largeTitle, weight: .bold, design: .rounded), color: .white)
        name.accessibilityTraits = .header
        let version = label("版本 " + profileVersion, font: AppTheme.font(.footnote, monospacedDigits: true),
                            color: .white.withAlphaComponent(0.86))
        let motto = label("自强不息    知行合一", font: AppTheme.font(.subheadline, weight: .semibold),
                          color: UIColor(red: 1, green: 0.87, blue: 0.61, alpha: 1))
        for line in [name, version, motto] { line.textAlignment = .center }
        let stack = UIStackView(arrangedSubviews: [name, version, motto])
        stack.axis = .vertical
        stack.spacing = 4
        stack.setCustomSpacing(16, after: version)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let card = ProfileCampusBanner(frame: .zero)
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -80)
        ])
        return card
    }

    private static func label(_ text: String, font: UIFont, color: UIColor) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = font
        label.adjustsFontForContentSizeCategory = true
        label.textColor = color
        label.numberOfLines = 0
        return label
    }
}

/// Reserve the lower strip for both campus gates at every text size.
private final class ProfileCampusBanner: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }
    private let gates = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        layer.cornerCurve = .continuous
        layer.cornerRadius = AppTheme.sectionCardRadius
        (layer as? CAGradientLayer)?.colors = [
            UIColor(red: 0.035, green: 0.16, blue: 0.34, alpha: 1).cgColor,
            UIColor(red: 0.06, green: 0.33, blue: 0.52, alpha: 1).cgColor
        ]
        gates.fillColor = nil
        gates.strokeColor = UIColor.white.withAlphaComponent(0.68).cgColor
        gates.lineJoin = .round
        gates.lineCap = .round
        layer.addSublayer(gates)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = min(440, max(0, bounds.width - 24))
        gates.path = CampusGatesArt().cgPath(in: CGRect(x: bounds.midX - width / 2, y: bounds.maxY - 80,
                                                       width: width, height: 72))
    }
}

private final class ProfileLicenseController: UIViewController {
    override func loadView() {
        title = "开源许可"
        navigationItem.largeTitleDisplayMode = .never
        let text = UITextView()
        text.isEditable = false
        text.adjustsFontForContentSizeCategory = true
        text.font = .preferredFont(forTextStyle: .footnote)
        text.textContainerInset = .init(top: 16, left: 16, bottom: 16, right: 16)
        text.text = Bundle.main.url(forResource: "MOOC-reminder-LICENSE", withExtension: "txt")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "MIT License · Copyright (c) 2026 furina061006"
        view = text
    }
}
