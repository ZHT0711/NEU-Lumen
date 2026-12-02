import SwiftUI

private struct ActivityLoadKey: Hashable {
    let epoch: UUID
    let account: String?
    let source: String
    let enabled: Bool
    let foreground: Bool
    let day: String
    let networkRevision: Int
    let refreshWindow: Int
}

private struct ScheduledActivityLoadKey: Equatable {
    let event: ScheduledLiveActivityPlan.Event?
    let epoch: UUID
    let foreground: Bool
}

struct LiveActivityCoordinator: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let session = environment.session
            let store = environment.dynamicIslandStore
            let request = environment.liveActivityRequest(foreground: scenePhase == .active, now: Date())
            let refreshWindow = Int(context.date.timeIntervalSince1970 / (LiveActivityContentState.accountFreshness / 2))
            let loadKey = ActivityLoadKey(epoch: session.requestEpoch, account: request.accountID, source: store.kind.rawValue,
                enabled: store.enabled, foreground: scenePhase == .active, day: PortalDate.isoDay(context.date),
                networkRevision: session.networkRevision, refreshWindow: refreshWindow)
            let scheduledKey = ScheduledActivityLoadKey(event: environment.liveActivityManager.scheduledCountdown?.event,
                epoch: session.requestEpoch, foreground: scenePhase == .active)
            Color.clear
                .task(id: loadKey) {
                    guard loadKey.foreground, loadKey.enabled, loadKey.account != nil else { return }
                    await environment.repository.prepareLiveActivityData(for: store)
                }
                .task(id: scheduledKey) {
                    guard scheduledKey.foreground, request.accountID != nil, let event = scheduledKey.event else { return }
                    await environment.repository.loadScheduledLiveActivitySource(event)
                }
                .onChange(of: request, initial: true) { _, value in
                    guard session.phase != .booting else { return }
                    guard scenePhase != .background || value.accountID == nil || !value.enabled else { return }
                    environment.liveActivityManager.synchronize(value)
                }
                .onChange(of: session.phase) { _, phase in
                    if phase != .booting { environment.liveActivityManager.synchronize(request) }
                }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct LiveActivitySettingsView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var isSynchronizing = false

    var body: some View {
        @Bindable var store = environment.dynamicIslandStore
        let manager = environment.liveActivityManager
        Form {
            Section {
                Toggle("持续显示实时活动", isOn: $store.enabled)
                Toggle("允许后台刷新", isOn: $store.backgroundRefresh)
                    .disabled(!store.enabled)
                Picker("展示内容", selection: $store.kind) {
                    ForEach(DynamicIslandStore.ContentKind.allCases) { kind in
                        Label(kind.title, systemImage: kind.icon).tag(kind)
                    }
                }
            } footer: {
                Text("锁屏和灵动岛的倒计时由 iOS 运行。后台刷新会在系统允许时同步所选来源。课程和考试跨过时间节点后，活动会保留已排定时间，等待同步当前状态。")
            }
            Section {
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    LiveActivityContentPreview(state: environment.repository.liveActivityState(store: store, now: context.date))
                }
            } header: {
                Text("内容预览")
            } footer: {
                Text("这是应用内内容与紧凑布局示意，实际锁屏和灵动岛由 iOS 渲染。余额、日程与学业信息可能出现在锁屏上。")
            }
            LiveActivityAppearanceFields(store: store)
            if store.kind == .custom {
                LiveActivityCustomizationFields(store: store)
            }
            Section {
                LabeledContent("状态", value: manager.status)
                Text(environment.repository.liveActivityDataStatus(for: store.kind))
                    .font(.footnote).foregroundStyle(.secondary)
                if let error = manager.lastError {
                    Text(error).font(.footnote).foregroundStyle(.secondary)
                }
                Button(isSynchronizing ? "正在同步…" : manager.isRunning ? "同步来源并更新活动" : "同步来源并开启活动") {
                    Task { @MainActor in
                        isSynchronizing = true
                        defer { isSynchronizing = false }
                        await environment.repository.prepareLiveActivityData(for: store, force: true)
                        manager.synchronize(environment.liveActivityRequest(foreground: scenePhase == .active))
                        manager.restart()
                    }
                }
                .disabled(!store.enabled || isSynchronizing || scenePhase != .active)
                Menu("打开数据来源") {
                    Button("课表与个人日程") { openSource("course") }
                    Button("校园卡、网费与电费") { openSource("card") }
                    Button("学习平台作业") { openSource("learning") }
                    Button("学业成绩") { openSource("learning?section=grades") }
                }
                Button("打开系统设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            } footer: {
                Text("点按实时活动可打开对应来源。作业后台同步使用已登录的中国大学 MOOC 会话，其他学习平台及自定义变量使用已同步的数据。iOS 决定后台刷新时机和活动展示时长。")
            }
            if #available(iOS 26.0, *) { scheduledCountdownSection(manager) }
            Section {
                Button("恢复默认配置", role: .destructive) { store.reset() }
            }
        }
        .navigationTitle("实时活动")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func scheduledCountdownSection(_ manager: DynamicIslandActivityManager) -> some View {
        Section("定时实时活动") {
            if let plan = manager.scheduledCountdown {
                LabeledContent("已预约", value: plan.event.title)
                LabeledContent("开启时间（北京时间）", value: LiveActivityDataPolicy.dateText(
                    plan.activatesAt, format: "M月d日 HH:mm", calendar: CampusReminderPolicy.calendar))
                Button("取消预约") { manager.cancelScheduledCountdown() }
                    .disabled(manager.isChangingScheduledCountdown)
            } else if let message = manager.scheduledCountdownMessage {
                Text(message).foregroundStyle(.secondary)
            } else {
                Text("可在课表或考试安排中预约一个倒计时。").foregroundStyle(.secondary)
            }
        }
    }

    private func openSource(_ path: String) {
        if let url = URL(string: "neulumen://activity/\(path)") { openURL(url) }
    }
}
