import Observation
import SwiftUI
import UIKit

struct CampusIntelligenceCoordinator: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let repo = environment.repository
            let key = repo.intelligenceRefreshKey(now: context.date, foreground: scenePhase == .active)
            Color.clear.task(id: key) {
                guard key.foreground, key.available, key.preferences.enabled, environment.session.phase == .loggedIn else { return }
                await repo.refreshIntelligenceSummaries(now: context.date)
            }
        }
        .onChange(of: environment.session.requestEpoch) { _, _ in environment.repository.intelligence.reset() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { environment.repository.intelligence.cancelPending() }
        }
    }
}

struct CampusIntelligenceDigestView: View {
    let title: String
    let digest: CampusIntelligenceStore.Digest
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: "sparkles").font(.subheadline.weight(.semibold)).foregroundStyle(AppTheme.accent)
            Text(digest.text).font(.subheadline).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Text(digest.caption + " · Apple 智能生成，请以原始信息为准")
                .font(.caption2).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

@MainActor
func assignmentIntelligenceSections(_ repository: PortalRepository) -> [CampusListSection] {
    guard let digest = repository.intelligenceDigest(for: .assignments) else { return [] }
    let rows: [CampusListRow] = [.text(digest.text, icon: "sparkles")] +
        repository.intelligenceAssignments.prefix(5).map { item in
            .text(item.title, detail: item.platform + " · 截止 " + item.deadline.formatted(date: .abbreviated, time: .shortened))
        }
    return [CampusListSection(title: "临期作业速览", footer: digest.caption + " · Apple 智能生成，请以原始信息为准", rows: rows)]
}


final class CampusIntelligenceSettingsController: CampusListController {
    private let store: CampusIntelligenceStore
    private let viewReminders: () -> Void

    init(store: CampusIntelligenceStore, viewReminders: @escaping () -> Void) {
        self.store = store
        self.viewReminders = viewReminders
        super.init()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Apple 智能"
        navigationItem.largeTitleDisplayMode = .never
        observe()
    }

    private func observe() {
        let sections = withObservationTracking { makeSections() } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        apply(sections: sections, refresh: nil, scrollActivity: nil)
    }

    private func makeSections() -> [CampusListSection] {
        guard store.available else { return [] }
        var sections = [CampusListSection(
            footer: "在本机总结已同步的作业、校园新闻和已规划的路线。关闭后，各页面的智能摘要区域一并隐藏。",
            rows: [toggle("启用 Apple 智能", key: \.enabled)])]
        if store.preferences.enabled {
            sections.append(CampusListSection(title: "显示内容", rows: [
                toggle("临期作业提醒", key: \.assignments),
                toggle("东大要闻摘要", key: \.news),
                toggle("路线速览", key: \.journey)
            ]))
            sections.append(CampusListSection(
                footer: "摘要仅根据已读取的信息生成，未同步的平台不会计为已完成。系统通知仍按“提醒与通知”中的设置发送。路线由地图服务计算。",
                rows: [.text("作业通知与提前时间", icon: "bell", action: viewReminders)]))
        }
        return sections
    }

    private func toggle(_ title: String, key: WritableKeyPath<CampusIntelligencePreferences, Bool>) -> CampusListRow {
        .toggle(title, isOn: store.preferences[keyPath: key]) { [store] in store.preferences[keyPath: key] = $0 }
    }
}
