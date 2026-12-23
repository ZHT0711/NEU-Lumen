import Observation
import UIKit

/// Search is local to the open sheet. It never issues portal reads or saves search history.
final class TimetableCourseSearchController: CampusListController, UISearchBarDelegate {
    private let repository: PortalRepository
    private let owner: RepositoryRequestContext
    private let onSelect: (Date?) -> Void
    private let searchBar = UISearchBar()
    private var index: TimetableCourseSearch?
    private var indexing: Task<Void, Never>?
    private var weekCount = 0
    private var limit = 30
    private var today = Semester.calendar.startOfDay(for: Date())

    init(repository: PortalRepository, owner: RepositoryRequestContext, onSelect: @escaping (Date?) -> Void) {
        self.repository = repository
        self.owner = owner
        self.onSelect = onSelect
        super.init()
    }

    required init?(coder: NSCoder) { nil }
    deinit { indexing?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "跨学期搜课"
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.finish(nil)
        })
        searchBar.placeholder = "课名、教师、教室、学期或日期"
        searchBar.searchTextField.accessibilityIdentifier = "schedule.search.query"
        searchBar.searchBarStyle = .minimal
        searchBar.autocorrectionType = .no
        searchBar.autocapitalizationType = .none
        searchBar.scopeButtonTitles = ["全部", "今天起", "今天前"]
        searchBar.showsScopeBar = true
        searchBar.delegate = self
        setHeader(searchBar)
        NotificationCenter.default.addObserver(self, selector: #selector(checkDate),
            name: UIApplication.significantTimeChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(checkDate),
            name: UIApplication.didBecomeActiveNotification, object: nil)
        observe()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if weekCount > 0 { searchBar.becomeFirstResponder() }
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) { searchBar.resignFirstResponder() }
    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) { resetResults() }
    func searchBar(_ searchBar: UISearchBar, selectedScopeButtonIndexDidChange selectedScope: Int) { resetResults() }

    private func resetResults() {
        limit = 30
        render()
        tableView.setContentOffset(CGPoint(x: 0, y: -tableView.adjustedContentInset.top), animated: false)
    }

    private func finish(_ date: Date?) {
        indexing?.cancel()
        searchBar.resignFirstResponder()
        onSelect(repository.academicRequestContext == owner ? date : nil)
    }

    @objc private func checkDate() {
        guard repository.academicRequestContext == owner, !Semester.calendar.isDateInToday(today),
              let input = repository.timetableSearchInput else { return }
        rebuild(input)
    }

    private func observe() {
        let input = withObservationTracking {
            repository.academicRequestContext == owner ? repository.timetableSearchInput : nil
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        guard let input else {
            index = nil
            searchBar.text = nil
            apply(sections: [], refresh: nil, scrollActivity: nil)
            finish(nil)
            return
        }
        rebuild(input)
    }

    private func rebuild(_ input: TimetableSearchInput) {
        indexing?.cancel()
        index = nil
        weekCount = input.weekCount
        today = Semester.calendar.startOfDay(for: Date())
        render()
        indexing = Task { [weak self, today] in
            let result = await Task.detached(priority: .userInitiated) { input.search(today: today) }.value
            guard let self, !Task.isCancelled, self.repository.academicRequestContext == self.owner else { return }
            self.index = result
            self.render()
        }
    }

    private func render() {
        guard repository.academicRequestContext == owner else { return }
        guard let index else {
            apply(sections: [.init(rows: [.unavailable("正在整理已读课程", symbol: "book", spinning: true)])],
                  refresh: nil, scrollActivity: nil)
            return
        }
        let hits = index.matches(searchBar.text ?? "").filter { hit in
            switch searchBar.selectedScopeButtonIndex {
            case 1: return hit.occurrence.date >= today
            case 2: return hit.occurrence.date < today
            default: return true
            }
        }
        let info = "仅搜索当前账号已读取的 \(weekCount) 个门户周，按调课后的日期显示。可用空格组合条件。"
        let overview = CampusListRow.text("查看各学期已保存的周次", detail: info, icon: "calendar.badge.checkmark",
            action: { [weak self] in self?.navigationController?.popViewController(animated: true) })
        var rows: [CampusListRow] = hits.prefix(limit).map { hit in
            let item = hit.occurrence
            let time = PortalDate.isoDay(item.date) + "  " + item.slot.timeText
            let place = [item.slot.room, item.slot.teacher].filter { !$0.isEmpty }.joined(separator: " · ")
            let detail = [time, place, hit.term ?? ""].filter { !$0.isEmpty }.joined(separator: "\n")
            return .text(item.slot.name, detail: detail, icon: "book", identifier: "schedule.search.result",
                         hint: "查看这一天的课表", action: { [weak self] in self?.finish(item.date) })
        }
        if hits.isEmpty {
            rows.append(.unavailable(weekCount == 0 ? "还没有读取课表" : "已读课程中没有匹配项",
                detail: "可返回学期总览补齐课表，再来搜索。", symbol: "magnifyingglass"))
        } else if hits.count > limit {
            rows.append(.text("再显示 \(min(30, hits.count - limit)) 次上课", icon: "chevron.down", action: { [weak self] in
                self?.limit += 30
                self?.render()
            }))
        }
        apply(sections: [.init(rows: [overview]), .init(title: "共 \(hits.count) 次上课", rows: rows)],
              refresh: nil, scrollActivity: nil)
    }
}
