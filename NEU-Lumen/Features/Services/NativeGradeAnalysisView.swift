import Observation
import SwiftUI
import UIKit

struct NativeGradeAnalysisView: View {
    var active = true
    var embedded = false
    @Environment(AppEnvironment.self) private var environment
    @State private var showsPlan = false

    var body: some View {
        GradeAnalysisTable(environment: environment) { showsPlan = true }
            .padding(.horizontal, AppTheme.sectionCardInset)
            .background(Color(.systemGroupedBackground))
            .navigationDestination(isPresented: $showsPlan) { AcademicPlanView() }
            .task(id: String(active) + environment.session.requestEpoch.uuidString) {
                guard active else { return }
                await environment.repository.ensureLoadedForCurrentUser()
                await environment.repository.loadGrades()
            }
            .navigationTitle(embedded ? "" : "成绩分析")
            .navigationBarTitleDisplayMode(.inline)
            .privacySensitive()
    }
}

private struct GradeAnalysisTable: UIViewControllerRepresentable {
    let environment: AppEnvironment
    let onPlan: () -> Void

    func makeUIViewController(context: Context) -> GradeAnalysisController {
        GradeAnalysisController(environment: environment, onPlan: onPlan)
    }

    func updateUIViewController(_ controller: GradeAnalysisController, context: Context) { controller.onPlan = onPlan }
}

final class GradeAnalysisController: UITableViewController {
    private enum Row {
        case terms, chart([GradeAnalysis.Band]), trend([(String, Double)]), filter, sync, plan, loading
        case fact(String, String), note(String, warning: Bool)
    }

    private struct Section {
        var heading: String? = nil
        var footer: String? = nil
        var rows: [Row]
    }

    private let environment: AppEnvironment
    private var repository: PortalRepository { environment.repository }
    private let filter = UISegmentedControl(items: ["未及格", "状态记录"])
    private var sections: [Section] = []
    private var semesters: [GradeSemester] = []
    private var loadState: LoadState = .idle
    private var warning: String?
    private var account: UUID?
    private var term = ""
    var onPlan: () -> Void

    init(environment: AppEnvironment, onPlan: @escaping () -> Void) {
        self.environment = environment
        self.onPlan = onPlan
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { nil }

    override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        AppTheme.styleSectionRow(cell, in: tableView, at: indexPath)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "GradeFact")
        let refresh = UIRefreshControl()
        refresh.addAction(UIAction { [weak self] _ in self?.sync() }, for: .valueChanged)
        refreshControl = refresh
        filter.selectedSegmentIndex = 0
        filter.accessibilityLabel = "成绩记录筛选"
        filter.addAction(UIAction { [weak self] _ in self?.updateRows() }, for: .valueChanged)
        observe()
    }

    private func observe() {
        let (semesters, state, warning, epoch) = withObservationTracking {
            (repository.grades, repository.gradesState, repository.gradesWarning, environment.session.requestEpoch)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        if epoch != account {
            account = epoch
            term = ""
            filter.selectedSegmentIndex = 0
        }
        self.semesters = semesters
        self.loadState = state
        self.warning = warning
        if !term.isEmpty, !semesters.contains(where: { $0.id == term }) { term = "" }
        updateRows()
    }

    private func updateRows() {
        var overview: [Row] = [.terms]
        if loadState == .loading { overview.append(.loading) }
        if case .failed(let reason) = loadState { overview.append(.note(reason, warning: true)) }
        if let warning { overview.append(.note(warning, warning: true)) }
        var result = [Section(rows: overview)]
        if !semesters.isEmpty {
            let analysis = GradeAnalysis(courses: semesters.filter { term.isEmpty || $0.id == term }.flatMap(\.courses))
            result.append(Section(heading: "成绩概览",
                footer: "按学校返回的成绩记录统计，每条补修或重修记录分别计入。毕业学分要求可在培养计划中核对。",
                rows: [
                    .fact("成绩记录", "\(analysis.courses.count) 门"),
                    .fact("已折算成绩", "\(analysis.scored.count) 门"),
                    .fact("成绩记录学分", analysis.gradedCredits.formatted(.number.precision(.fractionLength(0...2)))),
                    .fact("通过记录学分", analysis.passedCredits.formatted(.number.precision(.fractionLength(0...2)))),
                    .fact("加权均分", analysis.weightedAverage.map(average) ?? "未提供可折算成绩")
                ]))
            result.append(Section(heading: "分数分布", rows: [.chart(analysis.bands)]))
            let termPoints: [(String, Double)] = semesters.compactMap { semester in
                GradeAnalysis(courses: semester.courses).weightedAverage.map { (semester.name, $0) }
            }
            if !termPoints.isEmpty {
                var termRows: [Row] = []
                if termPoints.count >= 2 { termRows.append(.trend(termPoints.reversed())) }
                termRows += termPoints.map { .fact($0.0, average($0.1)) }
                result.append(Section(heading: "学期均分", rows: termRows))
            }
            let courses = filter.selectedSegmentIndex == 0 ? analysis.failed : analysis.statusRecords
            let records: [Row] = courses.isEmpty
                ? [.note("当前范围没有此类记录", warning: false)] : courses.map { .fact($0.name, $0.scoreText) }
            result.append(Section(heading: "需要留意的记录", footer: "缓考、待公布等文字状态单独列出，分数和学分沿用教务记录。",
                                  rows: [.filter] + records))
        } else if loadState == .loaded {
            result.append(Section(rows: [.note("暂无成绩记录", warning: false)]))
        }
        result.append(Section(rows: [.sync, .plan]))
        sections = result
        tableView.reloadData()
    }

    private func average(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(2))) }

    private func sync() {
        guard loadState != .loading else { refreshControl?.endRefreshing(); return }
        Task {
            await repository.loadGrades(force: true)
            refreshControl?.endRefreshing()
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].rows.count }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { sections[section].heading }
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? { sections[section].footer }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let row = sections[indexPath.section].rows[indexPath.row]
        switch row {
        case .chart(let bands): return customCell(GradeDistributionView(bands: bands))
        case .trend(let points): return customCell(SemesterTrendSparklineView(points: points))
        case .filter: return customCell(filter)
        default: break
        }
        let cell = tableView.dequeueReusableCell(withIdentifier: "GradeFact", for: indexPath)
        var content = UIListContentConfiguration.valueCell()
        content.textProperties.numberOfLines = 0
        content.secondaryTextProperties.numberOfLines = 0
        cell.selectionStyle = .none
        cell.accessoryType = .none
        cell.accessoryView = nil
        switch row {
        case .terms:
            content.text = "分析学期"
            content.textProperties.font = AppTheme.font(.body, weight: .medium)
            cell.accessoryView = termMenu()
        case .fact(let label, let value):
            content.text = label
            content.secondaryText = value
            content.textProperties.font = AppTheme.font(.body, weight: label == "加权均分" ? .semibold : .regular)
            content.secondaryTextProperties.font = AppTheme.font(
                .callout,
                weight: label == "加权均分" ? .bold : .semibold,
                design: .rounded,
                monospacedDigits: true
            )
            if label == "加权均分" { content.secondaryTextProperties.color = AppTheme.interactiveTint }
        case .note(let message, let warning):
            content.text = message
            content.textProperties.font = AppTheme.font(.footnote, weight: .regular)
            content.textProperties.color = warning ? .systemOrange : .secondaryLabel
        case .loading:
            content.text = "正在加载成绩…"
            content.textProperties.font = AppTheme.font(.subheadline, weight: .regular)
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.startAnimating()
            cell.accessoryView = spinner
        case .sync, .plan:
            let isPlan: Bool
            if case .plan = row { isPlan = true } else { isPlan = false }
            content.text = isPlan ? "查看培养计划" : "重新同步成绩"
            content.textProperties.font = AppTheme.font(.body, weight: .medium)
            content.image = CampusSymbolBadge.image(symbol: isPlan ? "list.bullet.rectangle" : "arrow.clockwise",
                                                    tint: nil, traits: cell.traitCollection)
            cell.selectionStyle = (isPlan || loadState != .loading) ? .default : .none
            if isPlan { cell.accessoryType = .disclosureIndicator }
        default: break
        }
        content.directionalLayoutMargins = .init(top: 13, leading: 16, bottom: 13, trailing: 16)
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch sections[indexPath.section].rows[indexPath.row] {
        case .sync: sync()
        case .plan: onPlan()
        default: break
        }
    }

    private func termMenu() -> UIButton {
        let choices = [("", "全部学期")] + semesters.map { ($0.id, $0.name) }
        var style = UIButton.Configuration.plain()
        style.title = choices.first { $0.0 == term }?.1
        style.image = UIImage(systemName: "chevron.up.chevron.down",
                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
        style.imagePlacement = .trailing
        style.imagePadding = 5
        style.baseForegroundColor = AppTheme.interactiveTint
        style.titleLineBreakMode = .byTruncatingMiddle
        style.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = AppTheme.font(.subheadline, weight: .medium)
            return out
        }
        let button = UIButton(configuration: style)
        button.accessibilityLabel = "分析学期"
        button.accessibilityValue = style.title
        button.menu = UIMenu(options: .singleSelection, children: choices.map { id, title in
            UIAction(title: title, state: term == id ? .on : .off) { [weak self] _ in
                self?.term = id
                self?.updateRows()
            }
        })
        button.showsMenuAsPrimaryAction = true
        button.sizeToFit()
        if tableView.bounds.width > 0 { button.frame.size.width = min(button.frame.width, tableView.bounds.width * 0.52) }
        button.frame.size.height = max(44, button.frame.height)
        return button
    }

    private func customCell(_ child: UIView) -> UITableViewCell {
        let cell = UITableViewCell()
        cell.selectionStyle = .none
        child.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(child)
        let guide = cell.contentView.layoutMarginsGuide
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            child.topAnchor.constraint(equalTo: guide.topAnchor),
            child.bottomAnchor.constraint(equalTo: guide.bottomAnchor)
        ])
        return cell
    }
}

private final class GradeDistributionView: UIView {
    init(bands: [GradeAnalysis.Band]) {
        super.init(frame: .zero)
        accessibilityLabel = "课程成绩分布"
        let highest = max(1, bands.map(\.count).max() ?? 0)
        let columns = UIStackView(arrangedSubviews: bands.map { column($0, highest: highest) })
        columns.distribution = .fillEqually
        columns.alignment = .top
        columns.spacing = 5
        columns.translatesAutoresizingMaskIntoConstraints = false
        addSubview(columns)
        NSLayoutConstraint.activate([
            columns.leadingAnchor.constraint(equalTo: leadingAnchor),
            columns.trailingAnchor.constraint(equalTo: trailingAnchor),
            columns.topAnchor.constraint(equalTo: topAnchor),
            columns.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }

    private func column(_ band: GradeAnalysis.Band, highest: Int) -> UIView {
        let track = UIView()
        let rail = UIView()
        rail.backgroundColor = .tertiarySystemFill
        rail.layer.cornerRadius = 8
        rail.layer.cornerCurve = .continuous
        rail.translatesAutoresizingMaskIntoConstraints = false
        track.addSubview(rail)

        let bar = GradeGradientBarView(isWarning: band.title.contains("未及格"))
        bar.layer.cornerRadius = 8
        bar.layer.cornerCurve = .continuous
        bar.clipsToBounds = true
        bar.translatesAutoresizingMaskIntoConstraints = false
        track.addSubview(bar)

        let height = CGFloat(band.count) / CGFloat(highest) * 88
        NSLayoutConstraint.activate([
            track.heightAnchor.constraint(equalToConstant: 92),
            rail.centerXAnchor.constraint(equalTo: track.centerXAnchor),
            rail.widthAnchor.constraint(equalTo: track.widthAnchor, multiplier: 0.56),
            rail.topAnchor.constraint(equalTo: track.topAnchor, constant: 4),
            rail.bottomAnchor.constraint(equalTo: track.bottomAnchor),
            bar.centerXAnchor.constraint(equalTo: track.centerXAnchor),
            bar.widthAnchor.constraint(equalTo: track.widthAnchor, multiplier: 0.56),
            bar.heightAnchor.constraint(equalToConstant: band.count == 0 ? 0 : max(6, height)),
            bar.bottomAnchor.constraint(equalTo: track.bottomAnchor)
        ])

        let countLabel = UILabel()
        countLabel.text = String(band.count)
        countLabel.textAlignment = .center
        countLabel.font = AppTheme.font(.caption1, weight: band.count > 0 ? .bold : .regular, design: .rounded, monospacedDigits: true)
        countLabel.textColor = band.count > 0 ? .label : .tertiaryLabel
        countLabel.adjustsFontForContentSizeCategory = true

        let rangeLabel = UILabel()
        rangeLabel.text = band.title
        rangeLabel.textAlignment = .center
        rangeLabel.numberOfLines = 0
        rangeLabel.font = AppTheme.font(.caption2, weight: .medium, monospacedDigits: true)
        rangeLabel.textColor = .secondaryLabel
        rangeLabel.adjustsFontForContentSizeCategory = true

        let stack = UIStackView(arrangedSubviews: [countLabel, track, rangeLabel])
        stack.axis = .vertical
        stack.spacing = 5
        stack.isAccessibilityElement = true
        stack.accessibilityLabel = band.title
        stack.accessibilityValue = "\(band.count) 门"
        return stack
    }
}

private final class GradeGradientBarView: UIView {
    private let gradient = CAGradientLayer()
    private let isWarning: Bool

    init(isWarning: Bool) {
        self.isWarning = isWarning
        super.init(frame: .zero)
        gradient.startPoint = CGPoint(x: 0.5, y: 0)
        gradient.endPoint = CGPoint(x: 0.5, y: 1)
        layer.addSublayer(gradient)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: GradeGradientBarView, _) in
            view.updateColors()
        }
        updateColors()
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        CATransaction.commit()
    }

    private func updateColors() {
        let dark = traitCollection.userInterfaceStyle == .dark
        if isWarning {
            gradient.colors = [
                UIColor.systemRed.withAlphaComponent(0.95).cgColor,
                UIColor.systemRed.withAlphaComponent(0.62).cgColor
            ]
        } else {
            let top = dark ? UIColor(red: 0.65, green: 0.77, blue: 0.99, alpha: 1) : UIColor(red: 0.30, green: 0.48, blue: 0.88, alpha: 1)
            let bottom = dark ? UIColor(red: 0.40, green: 0.55, blue: 0.89, alpha: 1) : AppTheme.tintColor
            gradient.colors = [top.cgColor, bottom.cgColor]
        }
    }
}

/// 多学期加权均分折线趋势微图。
private final class SemesterTrendSparklineView: UIView {
    private let points: [(name: String, score: Double)]

    init(points: [(String, Double)]) {
        self.points = points
        super.init(frame: .zero)
        backgroundColor = .clear
        heightAnchor.constraint(equalToConstant: 96).isActive = true
        isAccessibilityElement = true
        accessibilityLabel = "学期加权均分趋势"
        accessibilityValue = self.points.map { "\($0.name) \(String(format: "%.2f", $0.score))" }.joined(separator: "，")
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: SemesterTrendSparklineView, _) in
            view.setNeedsDisplay()
        }
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ rect: CGRect) {
        guard points.count >= 2, let ctx = UIGraphicsGetCurrentContext() else { return }
        let inset = UIEdgeInsets(top: 22, left: 22, bottom: 20, right: 22)
        let area = bounds.inset(by: inset)
        guard area.width > 0, area.height > 0 else { return }

        let scores = points.map(\.score)
        let rawMin = scores.min() ?? 60
        let rawMax = scores.max() ?? 100
        let spread = max(4.0, rawMax - rawMin)
        let low = max(0, rawMin - spread * 0.25)
        let high = min(100, rawMax + spread * 0.25)
        let span = max(1.0, high - low)

        let coords: [CGPoint] = points.enumerated().map { index, item in
            let x = area.minX + area.width * CGFloat(index) / CGFloat(points.count - 1)
            let ratio = CGFloat((item.score - low) / span)
            let y = area.maxY - area.height * ratio
            return CGPoint(x: x, y: y)
        }

        let tint = AppTheme.interactiveTint.resolvedColor(with: traitCollection)
        let dark = traitCollection.userInterfaceStyle == .dark

        // Soft baseline guides
        for step in [0.0, 1.0] {
            let y = area.maxY - area.height * CGFloat(step)
            let guide = UIBezierPath()
            guide.move(to: CGPoint(x: area.minX, y: y))
            guide.addLine(to: CGPoint(x: area.maxX, y: y))
            guide.lineWidth = 0.5
            guide.setLineDash([2.5, 3], count: 2, phase: 0)
            UIColor.separator.withAlphaComponent(0.45).setStroke()
            guide.stroke()
        }

        // Gradient area fill under trend line
        let linePath = UIBezierPath()
        linePath.move(to: coords[0])
        for pt in coords.dropFirst() { linePath.addLine(to: pt) }

        let fillPath = UIBezierPath(cgPath: linePath.cgPath)
        fillPath.addLine(to: CGPoint(x: coords.last!.x, y: area.maxY))
        fillPath.addLine(to: CGPoint(x: coords.first!.x, y: area.maxY))
        fillPath.close()

        if let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [tint.withAlphaComponent(dark ? 0.28 : 0.16).cgColor, tint.withAlphaComponent(0).cgColor] as CFArray,
            locations: [0, 1]
        ) {
            ctx.saveGState()
            fillPath.addClip()
            ctx.drawLinearGradient(gradient, start: CGPoint(x: area.midX, y: area.minY),
                                   end: CGPoint(x: area.midX, y: area.maxY), options: [])
            ctx.restoreGState()
        }

        tint.setStroke()
        linePath.lineWidth = 2.2
        linePath.lineJoinStyle = .round
        linePath.lineCapStyle = .round
        linePath.stroke()

        let valueAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold),
            .foregroundColor: tint
        ]
        for (index, pt) in coords.enumerated() {
            let dot = UIBezierPath(ovalIn: CGRect(x: pt.x - 3.5, y: pt.y - 3.5, width: 7, height: 7))
            UIColor.secondarySystemGroupedBackground.setFill()
            dot.fill()
            tint.setStroke()
            dot.lineWidth = 2
            dot.stroke()

            let label = String(format: "%.1f", points[index].score) as NSString
            let size = label.size(withAttributes: valueAttrs)
            let lx = min(max(4, pt.x - size.width / 2), bounds.width - size.width - 4)
            label.draw(at: CGPoint(x: lx, y: max(2, pt.y - size.height - 6)), withAttributes: valueAttrs)
        }
    }
}
