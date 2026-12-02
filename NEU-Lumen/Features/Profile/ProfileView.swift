import SwiftUI

/// 我的：账号信息、会话管理、关于与免责声明。
struct ProfileView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var path: [AppDestination] = []
    @Environment(\.colorScheme) private var colorScheme
    private var campusInk: Color {
        colorScheme == .dark ? Color(red: 0.59, green: 0.69, blue: 0.95) : AppTheme.accent
    }
    @State private var showWebLogin = false
    @AppStorage("lumen.home.quickServiceCount") private var quickServiceCount = 4
    @State private var confirmLogout = false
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
                .background {
                    ZStack {
                    AppTheme.accent.opacity(0.045)
                    }
                }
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
            List {
                Section {
                    HStack(spacing: 14) {
                        CollegeEmblemView(department: environment.session.user?.department ?? "")
                        VStack(alignment: .leading, spacing: 4) {
                            Text(environment.session.user?.displayName ?? "未登录")
                                .font(.headline)
                            Text(environment.session.user?.sid ?? "")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            if let details = environment.session.user?.identityDetails, !details.isEmpty {
                                Text(details)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if let email = environment.session.user?.email, !email.isEmpty {
                                Text(email).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                    .frame(minHeight: 88)
                    if environment.session.user?.hasCoreProfile != true {
                        Text("个人资料尚未同步完整").font(.caption).foregroundStyle(.secondary)
                    }
                    if let error = environment.session.profileSyncError {
                        Text(error).font(.caption).foregroundStyle(.orange)
                    }
                }

                Section("校园与提醒") {
                    if environment.repository.intelligence.available {
                        NavigationLink { CampusIntelligenceSettingsView() } label: {
                            Label("Apple 智能", systemImage: "sparkles")
                        }
                    }
                    NavigationLink { CampusReminderView() } label: {
                        Label("提醒与通知", systemImage: "bell.badge")
                    }
                    NavigationLink {
                        LiveActivitySettingsView()
                    } label: {
                        Label("锁屏与灵动岛", systemImage: "circle.dotted.and.circle")
                    }
                    NavigationLink { CampusWidgetSettingsView() } label: {
                        Label("小组件", systemImage: "rectangle.grid.1x2")
                    }
                }

                Section("设置与支持") {
                    NavigationLink { appearanceSettings } label: {
                        Label("校园外观", systemImage: "paintpalette")
                    }
                    NavigationLink { accountSettings } label: {
                        Label("账号与登录", systemImage: "person.crop.circle.badge.checkmark")
                    }
                    NavigationLink { WebDAVBackupView() } label: {
                        Label("WebDAV 备份", systemImage: "externaldrive.badge.icloud")
                    }
                    NavigationLink {
                        ScrollView { campusExploreSection.padding(20) }
                            .navigationTitle("走进东大").navigationBarTitleDisplayMode(.inline)
                    } label: {
                        Label("走进东大", systemImage: "building.columns")
                    }
                    NavigationLink { aboutPage } label: {
                        Label("关于 NEU-Lumen", systemImage: "info.circle")
                    }
                }
                Section {
                    Text("NEU-Lumen " + version).font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).listRowBackground(Color.clear)
                }

            }
            .tracksTabBarScrolling()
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

    private var appearanceSettings: some View {
        Form {
            Section("首页常用应用") {
                Picker("显示数量", selection: $quickServiceCount) {
                    Text("4 个").tag(4)
                    Text("8 个").tag(8)
                }.pickerStyle(.segmented)
                Text("按收藏顺序显示，应用不足时显示已有收藏。可在首页编辑与排序。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("校园外观") {
                Picker("首页校区", selection: Binding(
                    get: { environment.repository.campusOverride?.rawValue ?? "auto" },
                    set: { environment.repository.setCampusOverride(Campus(rawValue: $0)) }
                )) {
                    Text("自动识别").tag("auto")
                    ForEach(Campus.allCases) { campus in Text(campus.title).tag(campus.rawValue) }
                }
                Text(environment.repository.suggestedCampus.map { "根据学院/专业识别为\($0.title)，可手动调整。" }
                     ?? "学院/专业尚无法确定校区，当前展示\(environment.repository.campus.title)插画，可手动选择。")
                    .font(.caption).foregroundStyle(.secondary)
            }

        }
        .navigationTitle("校园外观").navigationBarTitleDisplayMode(.inline)
    }

    private var accountSettings: some View {
        Form {
            Section("会话") {
                LabeledContent("记住的账号", value: environment.session.rememberedUsername.isEmpty ? "未保存" : environment.session.rememberedUsername)
                LabeledContent("保持登录", value: environment.session.hasSavedCredentials ?
                    (environment.session.canAutomaticallySignIn ? "密码已保存，自动续登" : "密码已保存，需更新认证") :
                    (environment.session.usesWebSession ? "会话已保存，未保存密码" : "关闭"))
                if let error = environment.session.sessionSaveError {
                    Text(error).font(.caption).foregroundStyle(.orange)
                }
                if let error = environment.session.credentialSaveError {
                    Text(error).font(.caption).foregroundStyle(.orange)
                }
                Button(environment.session.hasSavedCredentials ? "更新网页登录（保留账号和收藏）" : "保存密码并更新网页登录") { showWebLogin = true }
                if environment.session.hasSavedCredentials {
                    Button("清除保存的密码", role: .destructive) { environment.session.disablePasswordLogin() }
                    Text("清除密码后保留当前会话、账号与收藏，下次认证过期时需手动登录。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                LabeledContent("登录会话", value: environment.session.client.hasLoginSession ? "已取得" : "需重新登录")
                Button(role: .destructive) {
                    confirmLogout = true
                } label: {
                    Text("退出登录")
                }
            }

        }
        .navigationTitle("账号与登录").navigationBarTitleDisplayMode(.inline)
    }

    private var aboutPage: some View {
        List {
            Section("关于") {
                VStack(spacing: 10) {
                    Image("NEULogo")
                        .resizable()
                        .scaledToFit()
                        .frame(height: 30)
                    Image("NEUMotto")
                        .resizable()
                        .scaledToFit()
                        .frame(height: 26)
                        .accessibilityLabel("校训：知行合一")
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                LabeledContent("版本", value: version)
                LabeledContent("数据来源", value: "东北大学一号通门户")
                Link(destination: URL(string: "https://github.com/ZHT0711/NEU-Lumen")!) {
                    LabeledContent("GitHub 仓库", value: "ZHT0711/NEU-Lumen")
                }
                NavigationLink("慕课解析器开源许可") {
                    ScrollView {
                        Text(Bundle.main.url(forResource: "MOOC-reminder-LICENSE", withExtension: "txt")
                            .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "MIT License · Copyright (c) 2026 furina061006")
                            .font(.footnote).textSelection(.enabled).padding()
                    }.navigationTitle("开源许可")
                }
            }

            Section {
                Text("NEU-Lumen 是东北大学一号通门户（personal.neu.edu.cn）的第三方原生 iOS 客户端，与学校官方无关。凭据仅保存在本机钥匙串，不上传、不打日志；请遵守学校相关使用规定。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } header: {
                Text("隐私与免责声明")
            }
        }
        .navigationTitle("关于 NEU-Lumen").navigationBarTitleDisplayMode(.inline)
    }

}
