import SwiftUI
import UIKit

/// 我的：账号信息、会话管理、关于与免责声明。
struct ProfileView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var path: [AppDestination] = []
    @State private var selectedPage: ProfilePage?
    @Environment(\.openURL) private var openURL
    @Environment(\.colorScheme) private var colorScheme
    private var campusInk: Color {
        colorScheme == .dark ? Color(red: 0.59, green: 0.69, blue: 0.95) : AppTheme.accent
    }
    @State private var showWebLogin = false
    @AppStorage("lumen.home.quickServiceCount") private var quickServiceCount = 4
    @State private var confirmLogout = false
    @State private var showLicense = false
    @State private var showAquaCoreEasterEgg = false

    private var version: String {
        let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(name) (\(build))"
    }

    private var campusExploreSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("走进东大", systemImage: "building.columns")
                .font(.headline)
                .onTapGesture(count: 3) { showAquaCoreEasterEgg = true }
                .accessibilityAction(named: Text("查看致意")) { showAquaCoreEasterEgg = true }
            Button {
                path.append(.web(URL(string: "https://www.neu.edu.cn/xygk/dxwh.htm")!))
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
        Button { path.append(.web(URL(string: url)!)) } label: {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(AppTheme.accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.lumenPress)
    }

    var body: some View {
        NavigationStack(path: $path) {
            CampusListPage(sections: profileSections)
            .sheet(isPresented: $showWebLogin) {
                WebLoginSheet { await environment.session.completeWebLogin($0) }
            }
            .sheet(isPresented: $showAquaCoreEasterEgg) {
                AquaCoreEasterEggView()
                    .presentationDetents([.medium])
            }
            .navigationTitle("我的")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("刷新个人资料", systemImage: "arrow.clockwise") {
                        Task { await environment.session.refreshUserProfile() }
                    }.disabled(environment.session.refreshingProfile)
                }
            }
            .navigationDestination(item: $selectedPage, destination: profileDestination)
            .navigationDestination(for: AppDestination.self) { destination in
                switch destination {
                case .web(let url): PortalWebViewScreen(url: url)
                case .card: CardView()
                case .academic: AcademicCenterView()
                case .ecode: NativeECodeView()
                case .nativeService(let service): NativeServiceHost(initial: service)
                }
            }
            .alert("退出登录？", isPresented: $confirmLogout) {
                Button("退出", role: .destructive) {
                    environment.session.logout()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将清除本机保存的会话与凭据。")
            }
        }
    }


    private enum ProfilePage: Hashable {
        case intelligence, reminders, liveActivity, widgets, appearance, account, backup, explore, about
    }

    @ViewBuilder
    private func profileDestination(_ destination: ProfilePage) -> some View {
        switch destination {
        case .intelligence: CampusIntelligenceSettingsView()
        case .reminders: CampusReminderView()
        case .liveActivity: LiveActivitySettingsView()
        case .widgets: CampusWidgetSettingsView()
        case .appearance: appearanceSettings
        case .account: accountSettings
        case .backup: WebDAVBackupView()
        case .explore:
            ScrollView { campusExploreSection.padding(20) }
                .navigationTitle("走进东大").navigationBarTitleDisplayMode(.inline)
        case .about: aboutPage
        }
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
            CampusListSection(title: "设置与支持", footer: "NEU-Lumen " + version, rows: settings)
        ]
    }

    private func pageRow(_ title: String, icon: String, page: ProfilePage) -> CampusListRow {
        .text(title, icon: icon, action: { selectedPage = page })
    }

    private var appearanceSettings: some View {
        let repository = environment.repository
        let active = repository.campusOverride
        let automatic = repository.suggestedCampus.map { "根据学院/专业识别为\($0.title)，可手动调整。" }
            ?? "学院/专业尚无法确定校区，当前展示\(repository.campus.title)插画，可手动选择。"
        let campuses: [Campus?] = [nil] + Campus.allCases.map(Optional.some)
        return CampusListPage(sections: [
            CampusListSection(title: "首页常用应用", footer: "按收藏顺序显示，应用不足时显示已有收藏。可在首页编辑与排序。", rows: [
                .custom {
                    let picker = CampusSegmentedControl(titles: ["4 个", "8 个"], label: "显示数量")
                    picker.selectedSegmentIndex = HomeQuickServiceCount.normalized(quickServiceCount) == 4 ? 0 : 1
                    picker.onSelect = { quickServiceCount = $0 == 0 ? 4 : 8 }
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
        ])
        .navigationTitle("校园外观").navigationBarTitleDisplayMode(.inline)
    }

    private var accountSettings: some View {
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
                          icon: "globe", action: { showWebLogin = true }))
        if saved {
            rows.append(.text("清除保存的密码", detail: "保留当前会话、账号与收藏。下次认证过期时需手动登录。",
                              icon: "key.slash", tint: .systemRed, action: { session.disablePasswordLogin() }))
        }
        rows.append(.text("登录会话", detail: session.client.hasLoginSession ? "已取得" : "需重新登录"))
        rows.append(.text("退出登录", icon: "rectangle.portrait.and.arrow.right", tint: .systemRed, action: { confirmLogout = true }))
        return CampusListPage(sections: [CampusListSection(title: "会话", rows: rows)])
            .navigationTitle("账号与登录").navigationBarTitleDisplayMode(.inline)
    }

    private var aboutPage: some View {
        CampusListPage(sections: [
            CampusListSection(title: "关于", rows: [
                .custom { ProfileIdentityView.brand() },
                .text("版本", detail: version),
                .text("数据来源", detail: "东北大学一号通门户"),
                .text("GitHub 仓库", detail: "ZHT0711/NEU-Lumen", icon: "link", action: {
                    if let url = URL(string: "https://github.com/ZHT0711/NEU-Lumen") { openURL(url) }
                }),
                .text("慕课解析器开源许可", icon: "doc.plaintext", action: { showLicense = true })
            ]),
            CampusListSection(title: "隐私与免责声明", rows: [
                .text("NEU-Lumen 是东北大学一号通门户（personal.neu.edu.cn）的第三方原生 iOS 客户端，与学校官方无关。凭据仅保存在本机钥匙串，不上传、不打日志；请遵守学校相关使用规定。")
            ])
        ])
        .navigationTitle("关于 NEU-Lumen").navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $showLicense) {
            ProfileLicensePage()
                .navigationTitle("开源许可")
        }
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

private struct ProfileLicensePage: UIViewRepresentable {
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.adjustsFontForContentSizeCategory = true
        view.font = .preferredFont(forTextStyle: .footnote)
        view.textContainerInset = .init(top: 16, left: 16, bottom: 16, right: 16)
        view.text = Bundle.main.url(forResource: "MOOC-reminder-LICENSE", withExtension: "txt")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "MIT License · Copyright (c) 2026 furina061006"
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {}
}
