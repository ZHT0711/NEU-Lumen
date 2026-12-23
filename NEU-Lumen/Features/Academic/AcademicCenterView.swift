import SwiftUI
import UIKit

struct AcademicCenterView: View {
    var active = true
    var embedded = false
    @Environment(AppEnvironment.self) private var environment
    @State private var destination: AcademicHubEntry?

    var body: some View {
        AcademicHubTable(term: environment.repository.academicTerms.first(where: { $0.current })?.name ?? "学习记录") { entry in
            switch entry {
            case .grades: environment.pendingActivityURL = URL(string: "neulumen://activity/learning?section=grades")
            case .schedule: environment.pendingActivityURL = URL(string: "neulumen://activity/course")
            default: destination = entry
            }
        }
        .padding(.horizontal, AppTheme.sectionCardInset)
        .background(Color(.systemGroupedBackground))
        .navigationDestination(item: $destination) { entry in
            switch entry {
            case .exams: AcademicExamsView().academicDetailTitle("考试安排")
            case .calendar: AcademicCalendarView()
            case .plan: AcademicPlanView()
            case .classroom: AcademicServicesView(initialQuery: AcademicServiceSearchQuery.emptyClassroomPrefill)
            case .directory: AcademicServicesView()
            case .grades, .schedule: EmptyView()
            }
        }
        .navigationTitle(embedded ? "" : "学业查询")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: String(active) + environment.session.requestEpoch.uuidString) {
            if active { await environment.repository.loadAcademicQuery(.terms) }
        }
    }
}

extension View {
    func academicDetailTitle(_ title: String) -> some View {
        navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarRole(.editor)
            .toolbar {
                let item = ToolbarItem(placement: .topBarLeading) {
                    Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                }
                if #available(iOS 26.0, *) {
                    item.sharedBackgroundVisibility(.hidden)
                } else {
                    item
                }
            }
    }
}

private enum AcademicHubEntry: Hashable {
    case grades, schedule, exams, calendar, plan, classroom, directory

    var copy: (String, String, String) {
        switch self {
        case .grades: ("成绩与绩点", "学期成绩、学分与加权均分", "chart.bar.doc.horizontal")
        case .schedule: ("我的课表", "每周课程与课程详情", "calendar.day.timeline.left")
        case .exams: ("考试安排", "时间、地点、座位与提醒", "pencil.and.list.clipboard")
        case .calendar: ("校历与周次", "学期日期与教学周", "calendar")
        case .plan: ("培养计划", "个人方案与学分要求", "list.bullet.rectangle.portrait")
        case .classroom: ("空教室查询", "空闲、占用与使用情况查询", "building.2")
        case .directory: ("全部教务功能", "选课、考试、学籍与学校业务", "square.grid.2x2")
        }
    }
}

private struct AcademicHubTable: UIViewControllerRepresentable {
    let term: String
    let open: (AcademicHubEntry) -> Void

    func makeUIViewController(context: Context) -> AcademicHubController {
        AcademicHubController(term: term, open: open)
    }

    func updateUIViewController(_ controller: AcademicHubController, context: Context) {
        controller.open = open
        controller.updateTerm(term)
    }
}

private final class AcademicHubController: UITableViewController {
    private let sections: [[AcademicHubEntry]] = [[.grades, .schedule], [.exams, .calendar, .plan], [.classroom, .directory]]
    private var term: String
    var open: (AcademicHubEntry) -> Void

    init(term: String, open: @escaping (AcademicHubEntry) -> Void) {
        self.term = term
        self.open = open
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { nil }

    override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        AppTheme.styleSectionRow(cell, in: tableView, at: indexPath)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "AcademicHub")
    }

    func updateTerm(_ term: String) {
        guard self.term != term else { return }
        self.term = term
        if isViewLoaded { tableView.reloadSections(IndexSet(integer: 0), with: .none) }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].count }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch section {
        case 0: term
        case 1: "教学安排"
        default: nil
        }
    }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let (title, detail, icon) = sections[indexPath.section][indexPath.row].copy
        let cell = tableView.dequeueReusableCell(withIdentifier: "AcademicHub", for: indexPath)
        var value = UIListContentConfiguration.subtitleCell()
        value.text = title
        value.secondaryText = detail
        value.image = CampusSymbolBadge.image(symbol: icon, tint: nil, traits: cell.traitCollection)
        value.imageToTextPadding = 13
        value.textToSecondaryTextVerticalPadding = 3.5
        value.textProperties.font = AppTheme.font(.subheadline, weight: .semibold)
        value.secondaryTextProperties.font = AppTheme.font(.caption1, weight: .regular)
        value.secondaryTextProperties.color = .secondaryLabel
        value.textProperties.numberOfLines = 0
        value.secondaryTextProperties.numberOfLines = 0
        value.directionalLayoutMargins.top = 13
        value.directionalLayoutMargins.bottom = 13
        cell.contentConfiguration = value
        cell.accessoryType = .disclosureIndicator
        return cell
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        open(sections[indexPath.section][indexPath.row])
    }
}

struct AcademicEntryCard: View {
    let title: String
    let subtitle: String
    let icon: String
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.title3).foregroundStyle(AppTheme.accent)
                .frame(width: 36, height: 40).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.body.weight(.medium)).foregroundStyle(.primary)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }
}

struct AcademicNotice: View {
    let text: String
    var body: some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "info.circle") }
            .font(.footnote).foregroundStyle(.secondary)
    }
}

struct AcademicQuerySection<Content: View>: View {
    let repo: PortalRepository
    let key: AcademicQueryKey
    let content: () -> Content
    init(repo: PortalRepository, key: AcademicQueryKey, @ViewBuilder content: @escaping () -> Content) {
        self.repo = repo; self.key = key; self.content = content
    }
    var body: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                switch repo.academicState(for: key) {
                case .failed(let message):
                    ErrorStateView(message: message) { Task { await repo.loadAcademicQuery(key, force: true) } }
                case .idle, .loading:
                    HStack { ProgressView(); Text("正在读取\(key.title)…").font(.subheadline) }
                    if repo.academicPayload(for: key) != nil { content() }
                case .loaded: content()
                }
                if let warning = repo.academicWarning(for: key) {
                    Label(warning, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(.orange)
                        .accessibilityLabel("保留上次结果。\(warning)")
                    Button("重试\(key.title)", systemImage: "arrow.clockwise") {
                        Task { await repo.loadAcademicQuery(key, force: true) }
                    }.buttonStyle(.bordered).disabled(repo.academicState(for: key) == .loading)
                }
                if let date = repo.academicUpdatedAt(for: key) {
                    Text("教务接口 · 更新于 \(date.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
        }
    }
}
