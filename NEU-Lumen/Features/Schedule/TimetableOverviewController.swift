import Observation
import UIKit

/// A view of the same protected weekly snapshots that the timetable reads.
/// Only an explicit action fills missing weeks, one request at a time.
final class TimetableOverviewController: CampusListController {
    private let repository: PortalRepository
    private let owner: RepositoryRequestContext
    private var periods: [ScheduleTimeline.Period]
    private let visibleWeek: Int
    private let onSelect: (Date?, Bool) -> Void
    private var selected: Int
    private var task: Task<Void, Never>?
    private var batch: UUID?
    private var message: String?

    init?(repository: PortalRepository, week: Int, onSelect: @escaping (Date?, Bool) -> Void) {
        let timeline = repository.timetableTimeline
        guard let owner = repository.academicRequestContext, !timeline.periods.isEmpty else { return nil }
        self.repository = repository
        self.owner = owner
        visibleWeek = week
        periods = timeline.periods
        selected = timeline.period(at: week).flatMap { timeline.periods.firstIndex(of: $0) }
            ?? timeline.periods.indices.min { a, b in
                func distance(_ index: Int) -> Int {
                    let range = timeline.periods[index].weeks
                    return min(abs(range.lowerBound - week), abs(range.upperBound - week))
                }
                return distance(a) < distance(b)
            } ?? 0
        self.onSelect = onSelect
        super.init()
    }

    required init?(coder: NSCoder) { nil }
    deinit { task?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "学期总览与离线课表"
        navigationItem.backButtonTitle = "学期总览"
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.finish(nil)
        })
        NotificationCenter.default.addObserver(self, selector: #selector(stop),
            name: UIApplication.didEnterBackgroundNotification, object: nil)
        observe()
    }

    private func observe() {
        withObservationTracking {
            guard repository.academicRequestContext == owner else { finish(nil); return }
            let timeline = repository.timetableTimeline
            let previous = periods[selected]
            if periods != timeline.periods {
                guard !timeline.periods.isEmpty else { finish(nil); return }
                periods = timeline.periods
                selected = periods.firstIndex(of: previous)
                    ?? periods.firstIndex(where: { $0.weeks.lowerBound == previous.weeks.lowerBound })
                    ?? periods.firstIndex(where: { $0.weeks.contains(previous.weeks.lowerBound) }) ?? 0
                if periods[selected].weeks != previous.weeks {
                    cancelBatch()
                    message = "学期日期已更新，请确认新的周次范围。"
                }
            }
            render()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        cancelBatch()
    }

    func makeCourseSearch() -> TimetableCourseSearchController {
        TimetableCourseSearchController(repository: repository, owner: owner) { [weak self] date in
            self?.finish(date, daily: true)
        }
    }

    private func finish(_ date: Date?, daily: Bool = false) {
        cancelBatch()
        onSelect(repository.academicRequestContext == owner ? date : nil, daily)
    }

    private func cancelBatch() {
        batch = nil
        task?.cancel()
        task = nil
    }

    @objc private func stop() {
        guard task != nil else { return }
        cancelBatch()
        message = "已停止补齐，已保存的周次会保留。"
        render()
    }

    private func render() {
        guard repository.academicRequestContext == owner else { finish(nil); return }
        let period = periods[selected]
        let range = period.weeks
        var rows: [CampusListRow] = []
        if task == nil {
            rows.append(.text("跨学期搜课", detail: "按课名、教师、教室或日期查已读课程", icon: "magnifyingglass",
                              identifier: "schedule.overview.search", action: { [weak self] in
                guard let self, self.task == nil, self.repository.academicRequestContext == self.owner else { return }
                self.navigationController?.pushViewController(self.makeCourseSearch(), animated: true)
            }))
            rows.append(.menu("查看学期", icon: "calendar", value: period.name,
                options: periods.indices.map { (String($0), periods[$0].name) }, selectedID: String(selected)) { [weak self, periods] id in
                    guard let self, self.task == nil, let index = Int(id), periods.indices.contains(index),
                          self.periods == periods else { return }
                    self.selected = index
                    self.message = nil
                    self.render()
                })
        } else {
            rows.append(.text(period.name, icon: "calendar"))
        }
        let coverage = repository.timetableCoverage(for: range)
        if let coverage {
            rows.append(.value("已保存在本机", value: "\(coverage.savedCount) / \(coverage.weeks.count) 周",
                               icon: "internaldrive", identifier: "schedule.offline.count"))
            if task != nil {
                rows.append(.text("停止保存", detail: "逐周读取中，关闭页面后停止。",
                                  icon: "stop.circle", tint: .systemOrange, action: { [weak self] in self?.stop() }))
            } else if !coverage.missing.isEmpty {
                rows.append(.text("补齐未保存的课表", detail: "只读取缺少的周次和调课参照日。", icon: "arrow.down.circle",
                                  identifier: "schedule.offline.fill", action: { [weak self] in self?.start() }))
            }
        } else {
            rows.append(.text("暂时无法确认离线内容", detail: repository.scheduleCacheWarning,
                              icon: "exclamationmark.triangle", tint: .systemOrange))
        }
        if let message { rows.append(.text(message)) }
        var sections = [CampusListSection(footer: "只统计门户课表，空课表也算已读取。每个账号最多保留 \(TimetableCoverage.cacheLimit) 个门户周，补齐时优先保留所选学期。", rows: rows)]
        if let coverage {
            let weeks: [CampusListRow] = coverage.weeks.map { week in
                let monday = Semester.monday(of: week.key)
                let sunday = Semester.weekStart(of: week.key + 1)
                let dates = PortalDate.isoDay(monday) + " 至 " + PortalDate.isoDay(sunday)
                let update = week.savedAt.map { "最早更新于 " + $0.formatted(date: .abbreviated, time: .shortened) } ?? "尚未完整保存"
                let mark = visibleWeek == week.key ? " · 正在查看" : ""
                return .text("第 \(week.number) 周" + mark, detail: dates + "\n" + update,
                    icon: week.savedAt == nil ? "cloud" : "checkmark.circle.fill", identifier: "schedule.overview.week.\(week.number)",
                    hint: "跳转到这周的课表", iconTint: week.savedAt == nil ? .secondaryLabel : .systemGreen,
                    action: { [weak self] in self?.finish(monday) })
            }
            sections.append(CampusListSection(title: "按日期查看", icon: "calendar", rows: weeks))
        }
        apply(sections: sections, refresh: nil, scrollActivity: nil)
    }

    private func start() {
        guard task == nil, repository.academicRequestContext == owner else { return }
        let range = periods[selected].weeks
        guard let coverage = repository.timetableCoverage(for: range), !coverage.missing.isEmpty else { render(); return }
        let required = coverage.sourceKeys
        guard required.count <= TimetableCoverage.cacheLimit else {
            message = "调课参照周较多，超出本机保存上限。请按周查看。"
            render()
            return
        }
        message = nil
        let token = UUID()
        batch = token
        task = Task { [weak self, repository, owner] in
            defer {
                if let self, self.batch == token {
                    self.batch = nil
                    self.task = nil
                    if self.viewIfLoaded?.window != nil { self.render() }
                }
            }
            for sunday in coverage.missing {
                guard !Task.isCancelled, repository.academicRequestContext == owner,
                      let current = repository.timetableCoverage(for: range) else { return }
                if !current.missing.contains(sunday) { continue }
                await repository.loadWeek(containing: sunday, force: true, keeping: required)
                guard !Task.isCancelled, repository.academicRequestContext == owner else { return }
                if case .failed(let reason) = repository.weekStates[sunday] {
                    self?.message = "读取中断，已保留成功的周次。\(reason)"
                    return
                }
                guard let check = repository.timetableCoverage(for: range), !check.missing.contains(sunday) else {
                    self?.message = "未能保存本次结果，稍后可继续。"
                    return
                }
            }
            if repository.timetableCoverage(for: range)?.missing.isEmpty == true {
                self?.message = "这一学期的门户课表已保存。调课后请在对应周刷新。"
            } else {
                self?.message = "课表或调课来源有变化，请继续补齐剩余周次。"
            }
        }
        render()
    }
}
