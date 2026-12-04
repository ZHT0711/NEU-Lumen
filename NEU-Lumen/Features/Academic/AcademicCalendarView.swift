import Observation
import SwiftUI
import UIKit

struct AcademicCalendarView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var showOriginalWeb = false

    var body: some View {
        AcademicCalendarPage(environment: environment) { showOriginalWeb = true }
            .academicDetailTitle("校历与周次")
            .sheet(isPresented: $showOriginalWeb) {
                NavigationStack { PortalWebViewScreen(url: AcademicWebSyncSheet.entryURL) }
            }
    }
}

private struct AcademicCalendarPage: UIViewControllerRepresentable {
    let environment: AppEnvironment
    let openWeb: () -> Void

    func makeUIViewController(context: Context) -> AcademicCalendarController {
        AcademicCalendarController(environment: environment, openWeb: openWeb)
    }

    func updateUIViewController(_ controller: AcademicCalendarController, context: Context) {
        controller.openWeb = openWeb
    }
}

final class AcademicCalendarController: UIViewController {
    private let environment: AppEnvironment
    private let list = CampusListController(serviceCards: true)
    private let picker = UIDatePicker()
    private var day: String { AcademicQueryPolicy.schoolDay(picker.date) }
    private var account: UUID?
    private var selectedTermCode: String?
    private var requestedTerm: String?
    private var termsTask: Task<Void, Never>?
    private var calendarTask: Task<Void, Never>?
    private var weekTask: Task<Void, Never>?
    private var repository: PortalRepository { environment.repository }
    var openWeb: () -> Void

    init(environment: AppEnvironment, openWeb: @escaping () -> Void) {
        self.environment = environment
        self.openWeb = openWeb
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        termsTask?.cancel()
        calendarTask?.cancel()
        weekTask?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        picker.datePickerMode = .date
        picker.preferredDatePickerStyle = .compact
        picker.timeZone = TimeZone(identifier: "Asia/Shanghai")
        picker.accessibilityLabel = "查询教务周次"
        picker.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.loadWeek()
            self.render()
        }, for: .valueChanged)

        addChild(list)
        let content = UIStackView(arrangedSubviews: [AppTheme.serviceHeader(dateRow(), horizontalInset: 0), list.view])
        content.axis = .vertical
        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: AppTheme.sectionCardInset),
            content.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -AppTheme.sectionCardInset),
            content.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            content.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        list.didMove(toParent: self)
        observe()
    }

    private var term: AcademicTerm? {
        repository.academicTerms.first { $0.code == selectedTermCode }
            ?? repository.academicTerms.first { $0.current } ?? repository.academicTerms.first
    }

    private func observe() {
        let (epoch, termCode, sections) = withObservationTracking {
            (environment.session.requestEpoch, term?.code, makeSections())
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        if account != epoch {
            account = epoch
            selectedTermCode = nil
            requestedTerm = nil
            termsTask?.cancel()
            calendarTask?.cancel()
            termsTask = Task { [repository] in await repository.loadAcademicQuery(.terms) }
            loadWeek()
            loadCalendar(term?.code)
            apply(makeSections())
        } else {
            loadCalendar(termCode)
            apply(sections)
        }
    }

    private func loadCalendar(_ code: String?) {
        guard requestedTerm != code else { return }
        requestedTerm = code
        calendarTask?.cancel()
        guard let code else { return }
        calendarTask = Task { [repository] in await repository.loadAcademicQuery(.calendar(code)) }
    }

    private func loadWeek() {
        weekTask?.cancel()
        let key = AcademicQueryKey.week(day)
        weekTask = Task { [repository] in await repository.loadAcademicQuery(key) }
    }

    private func refresh() async {
        let epoch = environment.session.requestEpoch
        await repository.loadAcademicQuery(.terms, force: true)
        guard epoch == environment.session.requestEpoch, !Task.isCancelled else { return }
        if let code = term?.code { await repository.loadAcademicQuery(.calendar(code), force: true) }
        guard epoch == environment.session.requestEpoch, !Task.isCancelled else { return }
        await repository.loadAcademicQuery(.week(day), force: true)
    }

    private func render() { apply(makeSections()) }

    private func apply(_ sections: [CampusListSection]) {
        list.apply(sections: sections, refresh: { [weak self] in await self?.refresh() }, scrollActivity: nil)
    }

    private func makeSections() -> [CampusListSection] {
        var sections = [CampusListSection(rows: [
            .text("数据范围：教务学期列表、结构化学期起止日期及假期区间、所选日期的教务周次。不包含学校校历图片中的全部开学安排、考试与活动。",
                  icon: "info.circle")
        ])]
        let terms = repository.academicTerms
        let term = self.term
        let termRows: [CampusListRow]
        if let term {
            termRows = [
                .custom { [weak self] in self?.termMenu(terms: terms, current: term) ?? UIView() },
                .text("学期代码", detail: term.code + (term.current ? " · 教务标记当前" : ""))
            ]
        } else {
            termRows = [.text("教务暂未返回学期列表")]
        }
        sections.append(querySection(.terms, rows: termRows))
        if let term {
            let key = AcademicQueryKey.calendar(term.code)
            var dates: [CampusListRow] = []
            if case .calendar(let details)? = repository.academicPayload(for: key) {
                dates = calendarRows(details)
            }
            sections.append(querySection(key, rows: dates))
        }

        let weekKey = AcademicQueryKey.week(day)
        var weekRows: [CampusListRow] = []
        if case .week(let week)? = repository.academicPayload(for: weekKey) {
            weekRows.append(.text("\(week.day) 的教务周次", detail: week.value ?? "该日期暂未返回教学周次"))
            weekRows.append(.text("周次按日期查询，不限定上方所选学期；不使用个人校准推算。"))
        }
        sections.append(querySection(weekKey, rows: weekRows))
        sections.append(CampusListSection(rows: [
            .text("学期起始日期不等同于所有学生的报到 / 上课日期。本页不会自动覆盖课表的个人学期校准。",
                  icon: "info.circle"),
            .text("打开学校完整校历网页", icon: "globe", action: { [weak self] in self?.openWeb() })
        ]))
        return sections
    }

    private func querySection(_ key: AcademicQueryKey, rows: [CampusListRow]) -> CampusListSection {
        let state = repository.academicState(for: key)
        let retry: () -> Void = { [weak self] in
            guard let self else { return }
            Task { await self.repository.loadAcademicQuery(key, force: true) }
        }
        var result: [CampusListRow] = []
        switch state {
        case .idle, .loading:
            result.append(.text("正在读取\(key.title)…", icon: "arrow.clockwise"))
            if repository.academicPayload(for: key) != nil { result += rows }
        case .failed(let message):
            result.append(.text("重试\(key.title)", detail: message, icon: "exclamationmark.triangle",
                                tint: .systemOrange, action: retry))
        case .loaded:
            result += rows
        }
        if let warning = repository.academicWarning(for: key) {
            result.append(.text("保留上次结果", detail: warning, icon: "exclamationmark.circle", tint: .systemOrange))
            if state != .loading { result.append(.text("重试\(key.title)", icon: "arrow.clockwise", action: retry)) }
        }
        let updated = repository.academicUpdatedAt(for: key).map {
            "教务接口 · 更新于 \($0.formatted(date: .abbreviated, time: .shortened))"
        }
        return CampusListSection(title: key.title, footer: updated, rows: result)
    }

    private func calendarRows(_ details: AcademicCalendarDetails) -> [CampusListRow] {
        guard details.hasStructuredDates else {
            return [.text("暂不可原生读取该学期的完整校历",
                          detail: "结构化接口未提供日期；学校可能仅发布了校历图片。请使用原始网页确认，不把缺失数据当作尚未开学。")]
        }
        var rows: [CampusListRow] = [
            .text("学期起始日期", detail: details.startDate ?? "未提供"),
            .text("学期结束日期", detail: details.endDate ?? "未提供")
        ]
        if !details.holidays.isEmpty {
            rows.append(.text("校历假期区间", detail: details.holidays.map { "\($0.startDate) — \($0.endDate)" }.joined(separator: "\n")))
            rows.append(.text("接口仅核实了 startDate / endDate，不补造假期名称或调休安排。"))
        }
        return rows
    }

    private func termMenu(terms: [AcademicTerm], current: AcademicTerm) -> UIButton {
        var style = UIButton.Configuration.plain()
        style.title = current.name
        style.image = UIImage(systemName: "chevron.up.chevron.down")
        style.imagePadding = 8
        let button = UIButton(configuration: style)
        button.contentHorizontalAlignment = .leading
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.accessibilityLabel = "选择学期"
        button.accessibilityValue = current.name
        button.showsMenuAsPrimaryAction = true
        button.menu = UIMenu(options: .singleSelection, children: terms.map { term in
            UIAction(title: term.name + (term.current ? "（当前）" : ""), state: term.code == current.code ? .on : .off) { [weak self] _ in
                self?.selectedTermCode = term.code
                self?.loadCalendar(term.code)
                self?.render()
            }
        })
        return button
    }

    private func dateRow() -> UIView {
        let label = UILabel()
        label.text = "查询教务周次"
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.isAccessibilityElement = false
        picker.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = UIStackView(arrangedSubviews: [label, picker])
        row.spacing = 8
        row.alignment = .center
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = .init(top: 8, leading: 16, bottom: 8, trailing: 16)
        return row
    }
}
