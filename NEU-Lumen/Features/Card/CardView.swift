import Observation
import SwiftUI
import UIKit

struct CardView: UIViewControllerRepresentable {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.scenePhase) private var phase
    @State private var sceneState = CampusSceneState()

    func makeUIViewController(context: Context) -> UINavigationController {
        sceneState.phase = phase
        return UINavigationController(rootViewController: CampusCardController(environment: environment, sceneState: sceneState))
    }

    func updateUIViewController(_ controller: UINavigationController, context: Context) {
        let next = phase
        guard sceneState.phase != next else { return }
        Task { @MainActor in sceneState.phase = next }
    }
}

final class CampusCardController: CampusListController {
    private let environment: AppEnvironment
    private let sceneState: CampusSceneState
    private var loadTask: Task<Void, Never>?
    private var epoch: UUID?
    private var repo: PortalRepository { environment.repository }
    var onClose: (() -> Void)?

    init(environment: AppEnvironment, sceneState: CampusSceneState) {
        self.environment = environment
        self.sceneState = sceneState
        super.init()
    }

    required init?(coder: NSCoder) { nil }

    deinit { loadTask?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "校园卡"
        navigationItem.largeTitleDisplayMode = .never
        let web = UIBarButtonItem(image: UIImage(systemName: "safari"),
            primaryAction: UIAction { [weak self] _ in self?.openCardWeb() })
        web.accessibilityLabel = "一卡通网页"
        let refresh = UIBarButtonItem(image: UIImage(systemName: "arrow.clockwise"), primaryAction: UIAction { [weak self] _ in
            self?.load(force: true)
        })
        refresh.accessibilityLabel = "刷新校园卡"
        navigationItem.rightBarButtonItems = [refresh, web]
        if onClose != nil {
            navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .done,
                primaryAction: UIAction { [weak self] _ in self?.onClose?() })
        }
        observe()
    }

    private func observe() {
        let (account, sections) = withObservationTracking { (environment.session.requestEpoch, makeSections()) } onChange: {
            [weak self] in Task { @MainActor [weak self] in self?.observe() }
        }
        if epoch != account {
            if epoch != nil { presentedViewController?.dismiss(animated: false) }
            epoch = account
            load(force: false)
        }
        apply(sections: sections, refresh: { [weak self] in await self?.refresh(force: true) }, scrollActivity: nil)
    }

    private func load(force: Bool) {
        loadTask?.cancel()
        loadTask = Task { [weak self] in await self?.refresh(force: force) }
    }

    private func refresh(force: Bool) async {
        await repo.ensureLoadedForCurrentUser()
        guard !Task.isCancelled else { return }
        await repo.loadCardOverview(force: force)
        guard !Task.isCancelled else { return }
        await repo.loadBills(year: repo.billsYear, month: repo.billsMonth, force: force)
    }

    private func makeSections() -> [CampusListSection] {
        var balance = [balanceCard, rechargeEntry]
        if let warning = repo.cardWarning { balance.append(.text(warning, tint: .systemOrange)) }
        return [CampusListSection(footer: repo.cardUpdatedAt.map {
            "来源：一卡通自助平台 · \($0.formatted(date: .omitted, time: .shortened)) 同步"
        }, rows: balance), billsSection, querySection, netSection, electricSection]
    }

    private var rechargeEntry: CampusListRow {
        .custom { [weak self] in
            var style = UIButton.Configuration.tinted()
            style.title = "校园卡充值"
            style.image = UIImage(systemName: "creditcard.and.123")
            style.imagePadding = 8
            let button = UIButton(configuration: style)
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            button.accessibilityHint = "打开学校充值页面，金额与支付由你确认"
            button.accessibilityIdentifier = "card.recharge"
            button.addAction(UIAction { [weak self] _ in self?.openRecharge() }, for: .primaryActionTriggered)
            return button
        }
    }

    private func openRecharge() {
        openBrowser(.init(url: CampusPaymentEntry.cardRecharge, nativeService: .payment))
    }

    private var balanceCard: CampusListRow {
        switch repo.cardState {
        case .idle, .loading:
            return .text("正在同步一卡通…", icon: "arrow.clockwise")
        case .failed(let message):
            return .text("重新同步一卡通", detail: message, icon: "exclamationmark.triangle", tint: .systemOrange,
                         action: { [repo] in Task { await repo.loadCardBalance(force: true) } })
        case .loaded:
            let balance = repo.cardBalance
            let value = balance.map { String(format: "%.2f", $0.balance) } ?? "—"
            let subsidy = balance?.subsidy.map { "补助 " + String(format: "%.2f", $0) } ?? "补助未提供"
            let status = balance?.status.isEmpty == false ? (balance?.status ?? "") : "状态未提供"
            return .custom { CardBalanceBanner(value: value, detail: subsidy + " · " + status) }
        }
    }

    private var billsSection: CampusListSection {
        let month = "\(String(repo.billsYear)) 年 \(repo.billsMonth) 月"
        var rows: [CampusListRow] = [.custom { [weak self] in self?.monthToolbar(month) ?? UIView() }]
        let state = repo.billsState
        if (state == .idle || state == .loading) && repo.cardBills.isEmpty {
            rows.append(.text("正在读取本月流水…", icon: "arrow.clockwise"))
        } else if case .failed(let message) = state {
            rows.append(.text("重新读取月流水", detail: message, icon: "exclamationmark.triangle", tint: .systemOrange,
                              action: { [repo] in Task { await repo.loadBills(year: repo.billsYear, month: repo.billsMonth, force: true) } }))
        } else {
            if state == .loading { rows.append(.text("正在刷新所选月份…", icon: "arrow.clockwise")) }
            let spends = repo.daySpends()
            rows.append(.custom { CardSpendingChart(spends: spends) })
            let total = spends.reduce(0) { $0 + $1.spend }
            let count = spends.reduce(0) { $0 + $1.count }
            rows.append(.text("合计消费 " + String(format: "%.2f", total) + " 元", detail: "\(count) 笔"))
            if repo.billTruncated { rows.append(.text("本月流水较多，可能不完整", icon: "exclamationmark.triangle", tint: .systemOrange)) }
            if repo.cardBills.isEmpty { rows.append(.text("该月没有流水记录")) }
            rows += repo.cardBills.map { bill in
                let label = bill.subject + " · " + String(format: "%+.2f", bill.amount)
                let balance = bill.balanceAfter.map { "余额 " + String(format: "%.2f", $0) } ?? "余额未提供"
                let detail = [bill.timeText, bill.station, balance].filter { !$0.isEmpty }.joined(separator: " · ")
                return .text(label, detail: detail, tint: bill.isRecharge ? .systemGreen : nil)
            }
        }
        if let warning = repo.billsWarning { rows.append(.text(warning, tint: .systemOrange)) }
        return CampusListSection(title: "月流水", footer: repo.billsUpdatedAt.map {
            "上次成功查询：" + $0.formatted(date: .abbreviated, time: .shortened)
        }, rows: rows)
    }

    private func monthToolbar(_ month: String) -> UIView {
        let label = UILabel()
        label.text = month
        label.font = .preferredFont(forTextStyle: .headline)
        label.adjustsFontForContentSizeCategory = true
        label.textAlignment = .center
        label.numberOfLines = 0
        let previous = monthButton("上个月", symbol: "chevron.left") { [repo] in
            Task { await repo.shiftBillsMonth(-1) }
        }
        let next = monthButton("下个月", symbol: "chevron.right") { [repo] in
            Task { await repo.shiftBillsMonth(1) }
        }
        let stack = UIStackView(arrangedSubviews: [previous, label, next])
        stack.alignment = .center
        stack.directionalLayoutMargins = .init(top: 0, leading: 6, bottom: 0, trailing: 6)
        stack.isLayoutMarginsRelativeArrangement = true
        return stack
    }

    private func monthButton(_ title: String, symbol: String, action: @escaping () -> Void) -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: symbol), for: .normal)
        button.accessibilityLabel = title
        button.heightAnchor.constraint(equalToConstant: 44).isActive = true
        button.widthAnchor.constraint(equalToConstant: 44).isActive = true
        button.addAction(UIAction { _ in action() }, for: .primaryActionTriggered)
        return button
    }

    private var querySection: CampusListSection {
        let queries = ["存款信息查询", "补助信息查询", "圈存信息查询", "取款信息查询", "消费信息查询", "交易汇总信息", "捡到卡信息"]
        return CampusListSection(title: "一卡通查询", rows: queries.map { title in
            .text(title, action: { [weak self] in self?.openCardWeb(query: title) })
        })
    }

    private func openCardWeb(query: String? = nil) {
        guard let url = URL(string: PortalClient.serviceCard) else { return }
        openBrowser(.init(url: url, cardMode: true, cardQuery: query))
    }

    private var netSection: CampusListSection {
        var rows: [CampusListRow]
        switch repo.netState {
        case .idle, .loading:
            rows = [.text("正在同步网费…", icon: "arrow.clockwise")]
        case .failed(let message):
            rows = [.text("重新同步网费", detail: message, icon: "exclamationmark.triangle", tint: .systemOrange,
                          action: { [repo] in Task { await repo.loadNetInfo(force: true) } })]
        case .loaded:
            let net = repo.netInfo
            rows = [.text("余额（元）", detail: net.map { String(format: "%.2f", $0.balance) } ?? "—", icon: "wifi")]
            if net?.flowFromPortal == true { rows.append(.text("本月已用", detail: net?.usedFlowText ?? "—")) }
            if net?.timesFromPortal == true, let times = net?.monthTimes, times >= 0 {
                rows.append(.text("连接次数", detail: "\(times)"))
            }
        }
        if let warning = repo.netWarning { rows.append(.text(warning, tint: .systemOrange)) }
        return CampusListSection(title: "网费", footer: repo.netUpdatedAt.map {
            "上次成功同步：" + $0.formatted(date: .abbreviated, time: .shortened)
        }, rows: rows)
    }

    private var electricSection: CampusListSection {
        let room = repo.electricRoomCode
        var rows: [CampusListRow] = [
            .text("缴纳电费", icon: "bolt.fill", action: { [weak self] in self?.openElectricityPayment() }),
            .text(room.isEmpty ? "输入宿舍房间码" : "修改宿舍房间码", detail: room.isEmpty ? nil : room, icon: "door.left.hand.open",
                  action: { [weak self] in self?.editRoom() })
        ]
        let state = repo.electricState
        if (state == .idle || state == .loading) && repo.electricInfo == nil {
            rows.append(.text("正在读取宿舍电费…", icon: "arrow.clockwise"))
        } else if case .failed(let message) = state {
            rows.append(.text("重新查询电费", detail: message, icon: "exclamationmark.triangle", tint: .systemOrange,
                              action: { [repo] in Task { await repo.loadElectric(force: true) } }))
        } else if let info = repo.electricInfo {
            if info.unbound {
                rows.append(.text("填写宿舍房间码后可查询电费余量（抄表约每日 0:00）"))
            } else {
                rows.append(.text("剩余电量（度）", detail: info.remainKwh.map { String(format: "%.1f", $0) } ?? "未读取"))
                if let label = info.roomLabel, !label.isEmpty { rows.append(.text("房间", detail: label)) }
                if let read = info.lastReadAt, !read.isEmpty { rows.append(.text("抄表时间", detail: read)) }
            }
        }
        if let warning = repo.electricWarning { rows.append(.text(warning, tint: .systemOrange)) }
        return CampusListSection(title: "电费", footer: repo.electricUpdatedAt.map {
            "上次成功同步：" + $0.formatted(date: .abbreviated, time: .shortened)
        }, rows: rows)
    }

    private func openElectricityPayment() {
        openBrowser(.init(url: CampusPaymentEntry.electricity, nativeService: .payment))
    }

    private func editRoom() {
        let expectedEpoch = environment.session.requestEpoch
        let alert = UIAlertController(title: "宿舍房间码", message: "请输入 3 位宿舍码和 4 位寝室码", preferredStyle: .alert)
        alert.addTextField { [repo] field in
            field.text = repo.electricRoomCode
            field.keyboardType = .numbersAndPunctuation
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.accessibilityLabel = "宿舍房间码"
        }
        guard let field = alert.textFields?.first else { return }
        let search = UIAlertAction(title: "查询", style: .default) { [weak self, weak field] _ in
            guard let self, let roomDraft = field?.text, ElectricRoomKey.isValid(roomDraft),
                  self.environment.session.requestEpoch == expectedEpoch else { return }
            let repo = self.repo
            repo.electricRoomCode = roomDraft
            Task { await repo.loadElectric(force: true) }
        }
        search.isEnabled = ElectricRoomKey.isValid(field.text ?? "")
        field.addAction(UIAction { [weak field, weak search] _ in
            search?.isEnabled = ElectricRoomKey.isValid(field?.text ?? "")
        }, for: .editingChanged)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(search)
        present(alert, animated: true)
    }

    private func openBrowser(_ request: PortalBrowserRequest) {
        let browser = PortalBrowserController.navigation(request: request, environment: environment, sceneState: sceneState)
        present(browser, animated: true)
    }
}

private final class CardBalanceBanner: UIView {
    private let gradient = CAGradientLayer()

    init(value: String, detail: String) {
        super.init(frame: .zero)
        gradient.colors = [AppTheme.tintColor.cgColor, UIColor(red: 0.12, green: 0.17, blue: 0.38, alpha: 1).cgColor]
        gradient.startPoint = .zero
        gradient.endPoint = CGPoint(x: 1, y: 1)
        layer.addSublayer(gradient)
        let caption = label("校园卡余额（元）", style: .caption1, opacity: 0.85)
        let balance = label(value, style: .largeTitle, opacity: 1)
        let font = UIFont.monospacedDigitSystemFont(ofSize: 40, weight: .bold)
        balance.font = UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: font)
        let description = label(detail, style: .caption1, opacity: 0.85)
        let stack = UIStackView(arrangedSubviews: [caption, balance, description])
        stack.axis = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -18)
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        gradient.frame = bounds
    }

    private func label(_ title: String, style: UIFont.TextStyle, opacity: CGFloat) -> UILabel {
        let label = UILabel()
        label.text = title
        label.textColor = .white.withAlphaComponent(opacity)
        label.font = .preferredFont(forTextStyle: style)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        return label
    }
}

private final class CardSpendingChart: UIView {
    private let spends: [CardDaySpend]

    init(spends: [CardDaySpend]) {
        self.spends = spends
        super.init(frame: .zero)
        heightAnchor.constraint(equalToConstant: 144).isActive = true
        backgroundColor = .clear
        accessibilityLabel = "本月每日消费"
        let significant = spends.filter { $0.spend > 0 }
        accessibilityElements = significant.map { item in
            let point = UIAccessibilityElement(accessibilityContainer: self)
            point.accessibilityLabel = item.date.formatted(date: .abbreviated, time: .omitted)
            point.accessibilityValue = String(format: "%.2f 元", item.spend)
            point.accessibilityTraits = .staticText
            return point
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) {
            (view: CardSpendingChart, _) in view.setNeedsDisplay()
        }
    }

    required init?(coder: NSCoder) { nil }

    private var plot: CGRect { bounds.inset(by: .init(top: 12, left: 16, bottom: 25, right: 16)) }

    override func layoutSubviews() {
        super.layoutSubviews()
        let area = plot
        let column = area.width / CGFloat(max(1, spends.count))
        let points = accessibilityElements as? [UIAccessibilityElement] ?? []
        var next = 0
        for (index, item) in spends.enumerated() where item.spend > 0 && next < points.count {
            points[next].accessibilityFrameInContainerSpace = CGRect(x: area.minX + CGFloat(index) * column, y: area.minY,
                width: column, height: area.height)
            next += 1
        }
    }

    override func draw(_ rect: CGRect) {
        let area = plot
        guard area.width > 0, area.height > 0 else { return }
        UIColor.separator.setStroke()
        let lines = UIBezierPath()
        for offset in [0.0, 0.5, 1.0] {
            let y = area.minY + area.height * CGFloat(offset)
            lines.move(to: CGPoint(x: area.minX, y: y))
            lines.addLine(to: CGPoint(x: area.maxX, y: y))
        }
        lines.lineWidth = 0.5
        lines.stroke()
        let maximum = max(1, spends.map(\.spend).max() ?? 0)
        let column = area.width / CGFloat(max(1, spends.count))
        let color = traitCollection.userInterfaceStyle == .dark
            ? UIColor(red: 0.59, green: 0.69, blue: 0.95, alpha: 1) : AppTheme.tintColor
        color.setFill()
        let stride = max(1, Int(ceil(Double(spends.count) / 6)))
        let text: [NSAttributedString.Key: Any] = [.font: UIFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular),
                                                   .foregroundColor: UIColor.secondaryLabel]
        for (index, item) in spends.enumerated() {
            let x = area.minX + CGFloat(index) * column
            let height = area.height * CGFloat(item.spend / maximum)
            if height > 0 {
                let bar = CGRect(x: x + column * 0.15, y: area.maxY - height, width: column * 0.7, height: height)
                UIBezierPath(roundedRect: bar, cornerRadius: 2).fill()
            }
            if index.isMultiple(of: stride) {
                let day = String(Calendar.current.component(.day, from: item.date)) as NSString
                day.draw(at: CGPoint(x: x, y: area.maxY + 5), withAttributes: text)
            }
        }
    }
}
