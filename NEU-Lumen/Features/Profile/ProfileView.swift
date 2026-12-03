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
        title = "我的"
        navigationItem.rightBarButtonItem = refreshButton
        refreshButton.accessibilityLabel = "刷新个人资料"
        observe()
    }

    private func observe() {
        let (sections, refreshing) = withObservationTracking {
            (profileSections, environment.session.refreshingProfile)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        refreshButton.isEnabled = !refreshing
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
        case .explore: pushHosted(ProfileCampusExploreView())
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
        let user = environment.session.user
        let details = [user?.sid, user?.identityDetails, user?.email].compactMap { $0 }.filter { !$0.isEmpty }
        let name = user?.displayName ?? "未登录"
        let collegeEmblem = user?.department.contains("未来技术") == true
        var account: [CampusListRow] = [.custom {
            ProfileIdentityView(name: name, details: details, collegeEmblem: collegeEmblem)
        }]
        if user?.hasCoreProfile != true { account.append(.text("个人资料尚未同步完整")) }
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
        return [
            CampusListSection(rows: account),
            CampusListSection(title: "校园与提醒", rows: campus),
            CampusListSection(title: "设置与支持", footer: "NEU-Lumen " + profileVersion, rows: settings)
        ]
    }

    private func pageRow(_ title: String, icon: String, page: ProfilePage) -> CampusListRow {
        .text(title, icon: icon, action: { [weak self] in self?.open(page) })
    }

}

private final class ProfileSettingsController: CampusListController {
    enum Page: String { case appearance = "校园外观", account = "账号与登录", about = "关于 NEU-Lumen" }

    private let environment: AppEnvironment
    private let page: Page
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
        navigationItem.largeTitleDisplayMode = .never
        observe()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        render(sections)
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
        [
            CampusListSection(title: "关于", rows: [
                .custom { ProfileIdentityView.brand() },
                .text("版本", detail: profileVersion),
                .text("数据来源", detail: "东北大学一号通门户"),
                .text("GitHub 仓库", detail: "ZHT0711/NEU-Lumen", icon: "link", action: {
                    if let url = URL(string: "https://github.com/ZHT0711/NEU-Lumen") { UIApplication.shared.open(url) }
                }),
                .text("慕课解析器开源许可", icon: "doc.plaintext", action: { [weak self] in self?.navigationController?.pushViewController(ProfileLicenseController(), animated: true) })
            ]),
            CampusListSection(title: "隐私与免责声明", rows: [
                .text("NEU-Lumen 是东北大学一号通门户（personal.neu.edu.cn）的第三方原生 iOS 客户端，与学校官方无关。凭据仅保存在本机钥匙串，不上传、不打日志；请遵守学校相关使用规定。")
            ])
        ]
    }
}

private var profileVersion: String {
    let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
    return "\(name) (\(build))"
}

private struct ProfileCampusExploreView: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var showAquaCoreEasterEgg = false

    private var campusInk: Color {
        colorScheme == .dark ? Color(red: 0.59, green: 0.69, blue: 0.95) : AppTheme.accent
    }

    var body: some View {
        ScrollView { campusExploreSection.padding(20) }
            .navigationTitle("走进东大")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showAquaCoreEasterEgg) {
                AquaCoreEasterEggView().presentationDetents([.medium])
            }
    }

    private var campusExploreSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("走进东大", systemImage: "building.columns")
                .font(.headline)
                .onTapGesture(count: 3) { showAquaCoreEasterEgg = true }
                .accessibilityAction(named: Text("查看致意")) { showAquaCoreEasterEgg = true }
            NavigationLink {
                PortalWebViewScreen(url: URL(string: "https://www.neu.edu.cn/xygk/dxwh.htm")!)
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("自强不息\n知行合一")
                            .font(.system(.title3, design: .serif).weight(.semibold))
                            .tracking(4)
                        Label("东大精神，日常相伴", systemImage: "arrow.up.right")
                            .font(.caption)
                    }
                    CampusGatesArt()
                        .stroke(campusInk.opacity(0.65), style: StrokeStyle(lineWidth: 1.1, lineCap: .round, lineJoin: .round))
                        .frame(height: 90).accessibilityHidden(true)
                    HStack {
                        Text("南湖校区").frame(maxWidth: .infinity)
                        Text("浑南校区").frame(maxWidth: .infinity)
                    }.font(.caption2).foregroundStyle(.secondary)
                }
                .foregroundStyle(campusInk)
                .padding(20)
                .frame(minHeight: 136)
                .background(AppTheme.accent.opacity(0.045))
                .clipShape(RoundedRectangle(cornerRadius: 20))
            }
            .buttonStyle(.lumenPress)
            HStack {
                campusLink("东大官网", icon: "globe.asia.australia", url: "https://www.neu.edu.cn/")
                campusLink("校史纵览", icon: "building.columns", url: "https://www.neu.edu.cn/xygk/lsyg.htm")
            }
            CampusExploreContent()
        }
    }

    private func campusLink(_ title: String, icon: String, url: String) -> some View {
        NavigationLink { PortalWebViewScreen(url: URL(string: url)!) } label: {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(AppTheme.accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.lumenPress)
    }


}

private final class ProfileIdentityView: UIStackView {
    init(name: String, details: [String], collegeEmblem: Bool) {
        super.init(frame: .zero)
        alignment = .center
        spacing = 14
        isLayoutMarginsRelativeArrangement = true
        directionalLayoutMargins = .init(top: 14, leading: 16, bottom: 14, trailing: 16)
        let emblem = UIImageView(image: UIImage(named: collegeEmblem ? "FutureTechnologyEmblem" : "NEUEmblemDark"))
        emblem.accessibilityLabel = collegeEmblem ? "未来技术学院院徽" : "东北大学校徽"
        emblem.isAccessibilityElement = true
        emblem.contentMode = .scaleAspectFit
        emblem.widthAnchor.constraint(equalToConstant: 54).isActive = true
        emblem.heightAnchor.constraint(equalToConstant: 54).isActive = true
        let labels = UIStackView(arrangedSubviews: [Self.label(name, style: .headline, color: .label)] +
            details.map { Self.label($0, style: .subheadline, color: .secondaryLabel) })
        labels.axis = .vertical
        labels.spacing = 4
        addArrangedSubview(emblem)
        addArrangedSubview(labels)
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    static func brand() -> UIView {
        let logo = UIImageView(image: UIImage(named: "NEULogo"))
        let motto = UIImageView(image: UIImage(named: "NEUMotto"))
        for image in [logo, motto] { image.contentMode = .scaleAspectFit }
        logo.heightAnchor.constraint(equalToConstant: 30).isActive = true
        motto.heightAnchor.constraint(equalToConstant: 26).isActive = true
        motto.isAccessibilityElement = true
        motto.accessibilityLabel = "校训：知行合一"
        let stack = UIStackView(arrangedSubviews: [logo, motto])
        stack.axis = .vertical
        stack.spacing = 10
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = .init(top: 12, leading: 16, bottom: 12, trailing: 16)
        return stack
    }

    private static func label(_ text: String, style: UIFont.TextStyle, color: UIColor) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: style)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = color
        label.numberOfLines = 0
        return label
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
