import Observation
import SwiftUI
import UIKit

struct CardView: UIViewControllerRepresentable {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.scenePhase) private var phase
    @State private var sceneState = CampusSceneState()

    func makeUIViewController(context: Context) -> UINavigationController {
        sceneState.phase = phase
        let navigation = UINavigationController(rootViewController: CampusCardController(environment: environment, sceneState: sceneState))
        navigation.navigationBar.tintColor = AppTheme.interactiveTint
        return navigation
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
            UISelectionFeedbackGenerator().selectionChanged()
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
        let holder = UIView()
        var style = AppTheme.actionButton(prominent: false)
        style.title = "校园卡充值"
        style.image = UIImage(systemName: "creditcard.and.123")
        style.imagePadding = 8
        style.cornerStyle = .capsule
        style.contentInsets = .init(top: 11, leading: 20, bottom: 11, trailing: 20)
        style.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = AppTheme.font(.subheadline, weight: .semibold)
            return out
        }
        let button = UIButton(configuration: style)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.accessibilityHint = "打开学校充值页面，金额与支付由你确认"
        button.accessibilityIdentifier = "card.recharge"
        button.addAction(UIAction { [weak self] _ in self?.openRecharge() }, for: .primaryActionTriggered)
        button.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(button)
        NSLayoutConstraint.activate([
            button.topAnchor.constraint(equalTo: holder.topAnchor, constant: 6),
            button.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -2),
            button.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
            button.trailingAnchor.constraint(equalTo: holder.trailingAnchor)
        ])
        return .customView(holder, plainBackground: true)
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
            return .customView(CardBalanceBanner(value: value, detail: subsidy + " · " + status), plainBackground: true)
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
            rows.append(.value("合计消费 " + String(format: "%.2f", total) + " 元", value: "\(count) 笔", monospaced: false))
            if repo.billTruncated { rows.append(.text("本月流水较多，可能不完整", icon: "exclamationmark.triangle", tint: .systemOrange)) }
            if repo.cardBills.isEmpty { rows.append(.text("该月没有流水记录")) }
            rows += repo.cardBills.map { bill in
                .custom { CardBillRowView(bill: bill) }
            }
        }
        if let warning = repo.billsWarning { rows.append(.text(warning, tint: .systemOrange)) }
        return CampusListSection(
            title: "月流水",
            icon: "chart.bar.xaxis",
            footer: repo.billsUpdatedAt.map {
                "上次成功查询：" + $0.formatted(date: .abbreviated, time: .shortened)
            },
            rows: rows
        )
    }

    private func monthToolbar(_ month: String) -> UIView {
        let label = UILabel()
        label.text = month
        label.font = AppTheme.font(.subheadline, weight: .bold)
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
        stack.directionalLayoutMargins = .init(top: 2, leading: 6, bottom: 2, trailing: 6)
        stack.isLayoutMarginsRelativeArrangement = true
        return stack
    }

    private func monthButton(_ title: String, symbol: String, action: @escaping () -> Void) -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)), for: .normal)
        button.accessibilityLabel = title
        button.heightAnchor.constraint(equalToConstant: 44).isActive = true
        button.widthAnchor.constraint(equalToConstant: 44).isActive = true
        button.addAction(UIAction { _ in
            UISelectionFeedbackGenerator().selectionChanged()
            action()
        }, for: .primaryActionTriggered)
        return button
    }

    private var querySection: CampusListSection {
        let queries = ["存款信息查询", "补助信息查询", "圈存信息查询", "取款信息查询", "消费信息查询", "交易汇总信息", "捡到卡信息"]
        return CampusListSection(title: "一卡通查询", icon: "list.bullet.rectangle", rows: queries.map { title in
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
            var items: [(String, String)] = [("余额（元）", net.map { String(format: "%.2f", $0.balance) } ?? "—")]
            if net?.flowFromPortal == true { items.append(("本月已用", net?.usedFlowText ?? "—")) }
            if net?.timesFromPortal == true, let times = net?.monthTimes, times >= 0 {
                items.append(("连接次数", "\(times)"))
            }
            rows = [.custom { CardStatRowView(stats: items) }]
        }
        if let warning = repo.netWarning { rows.append(.text(warning, tint: .systemOrange)) }
        return CampusListSection(title: "网费", icon: "wifi", footer: repo.netUpdatedAt.map {
            "上次成功同步：" + $0.formatted(date: .abbreviated, time: .shortened)
        }, rows: rows)
    }

    private var electricSection: CampusListSection {
        let room = repo.electricRoomCode
        var rows: [CampusListRow] = [
            .text("缴纳电费", icon: "bolt.fill", action: { [weak self] in self?.openElectricityPayment() }),
            .value(room.isEmpty ? "输入宿舍房间码" : "宿舍房间码", value: room.isEmpty ? "未绑定" : room,
                   icon: "door.left.hand.open", monospaced: !room.isEmpty,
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
                rows.append(.value("剩余电量（度）", value: info.remainKwh.map { String(format: "%.1f", $0) } ?? "未读取"))
                if let label = info.roomLabel, !label.isEmpty { rows.append(.value("房间", value: label, monospaced: false)) }
                if let read = info.lastReadAt, !read.isEmpty { rows.append(.value("抄表时间", value: read)) }
            }
        }
        if let warning = repo.electricWarning { rows.append(.text(warning, tint: .systemOrange)) }
        return CampusListSection(title: "电费", icon: "bolt.fill", footer: repo.electricUpdatedAt.map {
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
    private let shadowWrap = UIView()
    private let surface = UIView()
    private let gradient = CAGradientLayer()
    private let sheen = CAGradientLayer()
    private let rim = CALayer()
    private let emblemWatermark = UIImageView()

    init(value: String, detail: String) {
        super.init(frame: .zero)
        backgroundColor = .clear

        shadowWrap.backgroundColor = .clear
        shadowWrap.layer.shadowColor = AppTheme.accentDeepColor.cgColor
        shadowWrap.layer.shadowOpacity = 0.22
        shadowWrap.layer.shadowRadius = 14
        shadowWrap.layer.shadowOffset = CGSize(width: 0, height: 6)
        shadowWrap.translatesAutoresizingMaskIntoConstraints = false
        addSubview(shadowWrap)

        surface.layer.cornerRadius = 24
        surface.layer.cornerCurve = .continuous
        surface.clipsToBounds = true
        surface.translatesAutoresizingMaskIntoConstraints = false
        shadowWrap.addSubview(surface)

        gradient.colors = [
            UIColor(red: 0x3F / 255.0, green: 0x60 / 255.0, blue: 0xB8 / 255.0, alpha: 1).cgColor,
            AppTheme.tintColor.cgColor,
            AppTheme.accentDeepColor.cgColor
        ]
        gradient.locations = [0, 0.45, 1]
        gradient.startPoint = CGPoint(x: 0, y: 0)
        gradient.endPoint = CGPoint(x: 1, y: 1)
        surface.layer.addSublayer(gradient)

        sheen.colors = [
            UIColor.white.withAlphaComponent(0.16).cgColor,
            UIColor.white.withAlphaComponent(0.0).cgColor,
            UIColor.white.withAlphaComponent(0.06).cgColor
        ]
        sheen.locations = [0, 0.55, 1]
        sheen.startPoint = CGPoint(x: 0.1, y: 0)
        sheen.endPoint = CGPoint(x: 0.9, y: 1)
        surface.layer.addSublayer(sheen)

        emblemWatermark.image = UIImage(named: "NEUEmblemDark")?.withRenderingMode(.alwaysTemplate)
        emblemWatermark.tintColor = .white.withAlphaComponent(0.09)
        emblemWatermark.contentMode = .scaleAspectFit
        emblemWatermark.isUserInteractionEnabled = false
        emblemWatermark.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(emblemWatermark)

        rim.cornerRadius = 24
        rim.cornerCurve = .continuous
        rim.borderWidth = 0.7
        rim.borderColor = UIColor.white.withAlphaComponent(0.22).cgColor
        surface.layer.addSublayer(rim)

        let brand = label("东北大学 · 校园一卡通", font: AppTheme.font(.caption1, weight: .semibold), opacity: 0.88)
        let wave = UIImageView(image: UIImage(systemName: "wave.3.right",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)))
        wave.tintColor = .white.withAlphaComponent(0.70)
        wave.contentMode = .scaleAspectFit
        let headerRow = UIStackView(arrangedSubviews: [brand, UIView(), wave])
        headerRow.alignment = .center

        let currency = label("¥", font: AppTheme.font(.title2, weight: .semibold, design: .rounded), opacity: 0.85)
        let balance = label(value, font: AppTheme.font(size: 40, relativeTo: .largeTitle, weight: .bold, design: .rounded, monospacedDigits: true), opacity: 1)
        balance.adjustsFontSizeToFitWidth = true
        balance.minimumScaleFactor = 0.72
        let balanceRow = UIStackView(arrangedSubviews: [currency, balance, UIView()])
        balanceRow.alignment = .firstBaseline
        balanceRow.spacing = 4

        let detailChip = UIView()
        detailChip.backgroundColor = UIColor.white.withAlphaComponent(0.14)
        detailChip.layer.cornerRadius = 10
        detailChip.layer.cornerCurve = .continuous
        let description = label(detail, font: AppTheme.font(.caption1, weight: .medium), opacity: 0.92)
        description.translatesAutoresizingMaskIntoConstraints = false
        detailChip.addSubview(description)
        NSLayoutConstraint.activate([
            description.topAnchor.constraint(equalTo: detailChip.topAnchor, constant: 5),
            description.bottomAnchor.constraint(equalTo: detailChip.bottomAnchor, constant: -5),
            description.leadingAnchor.constraint(equalTo: detailChip.leadingAnchor, constant: 10),
            description.trailingAnchor.constraint(equalTo: detailChip.trailingAnchor, constant: -10)
        ])

        let detailRow = UIStackView(arrangedSubviews: [detailChip, UIView()])
        detailRow.alignment = .center

        let stack = UIStackView(arrangedSubviews: [headerRow, balanceRow, detailRow])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(stack)
        NSLayoutConstraint.activate([
            shadowWrap.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            shadowWrap.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            shadowWrap.leadingAnchor.constraint(equalTo: leadingAnchor),
            shadowWrap.trailingAnchor.constraint(equalTo: trailingAnchor),
            surface.topAnchor.constraint(equalTo: shadowWrap.topAnchor),
            surface.bottomAnchor.constraint(equalTo: shadowWrap.bottomAnchor),
            surface.leadingAnchor.constraint(equalTo: shadowWrap.leadingAnchor),
            surface.trailingAnchor.constraint(equalTo: shadowWrap.trailingAnchor),
            emblemWatermark.widthAnchor.constraint(equalToConstant: 132),
            emblemWatermark.heightAnchor.constraint(equalToConstant: 132),
            emblemWatermark.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: 18),
            emblemWatermark.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: 24),
            stack.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: surface.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -18)
        ])
        isAccessibilityElement = true
        accessibilityLabel = "校园卡余额 \(value) 元"
        accessibilityValue = detail
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = surface.bounds
        sheen.frame = surface.bounds
        rim.frame = surface.bounds
        shadowWrap.layer.shadowPath = UIBezierPath(roundedRect: shadowWrap.bounds, cornerRadius: 24).cgPath
        CATransaction.commit()
    }

    private func label(_ title: String, font: UIFont, opacity: CGFloat) -> UILabel {
        let label = UILabel()
        label.text = title
        label.textColor = .white.withAlphaComponent(opacity)
        label.font = font
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        return label
    }
}

private final class CardBillRowView: UIView {
    init(bill: CardBill) {
        super.init(frame: .zero)
        let subject = UILabel()
        subject.text = bill.subject
        subject.font = AppTheme.font(.subheadline, weight: .semibold)
        subject.adjustsFontForContentSizeCategory = true
        subject.numberOfLines = 1

        let meta = UILabel()
        meta.text = [bill.timeText, bill.station].filter { !$0.isEmpty }.joined(separator: " · ")
        meta.font = AppTheme.font(.caption1, weight: .regular)
        meta.adjustsFontForContentSizeCategory = true
        meta.textColor = .secondaryLabel
        meta.numberOfLines = 1

        let left = UIStackView(arrangedSubviews: [subject, meta])
        left.axis = .vertical
        left.spacing = 3

        let amount = UILabel()
        amount.text = String(format: "%+.2f", bill.amount)
        amount.font = AppTheme.font(.callout, weight: .bold, design: .rounded, monospacedDigits: true)
        amount.adjustsFontForContentSizeCategory = true
        amount.textAlignment = .right
        amount.textColor = bill.isRecharge ? .systemGreen : .label
        amount.setContentCompressionResistancePriority(.required, for: .horizontal)

        let balance = UILabel()
        balance.text = bill.balanceAfter.map { "余额 " + String(format: "%.2f", $0) } ?? "余额未提供"
        balance.font = AppTheme.font(.caption2, weight: .regular, monospacedDigits: true)
        balance.adjustsFontForContentSizeCategory = true
        balance.textAlignment = .right
        balance.textColor = .secondaryLabel
        balance.setContentCompressionResistancePriority(.required, for: .horizontal)

        let right = UIStackView(arrangedSubviews: [amount, balance])
        right.axis = .vertical
        right.alignment = .trailing
        right.spacing = 3

        let row = UIStackView(arrangedSubviews: [left, UIView(), right])
        row.alignment = .center
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor, constant: 11),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -11),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16)
        ])
        isAccessibilityElement = true
        accessibilityLabel = "\(bill.subject)，\(meta.text ?? "")"
        accessibilityValue = "\(amount.text ?? "") 元，\(balance.text ?? "")"
    }

    required init?(coder: NSCoder) { nil }
}

private final class CardStatRowView: UIView {
    init(stats: [(String, String)]) {
        super.init(frame: .zero)
        let columns = stats.map { name, value -> UIView in
            let title = UILabel()
            title.text = name
            title.font = AppTheme.font(.caption1, weight: .regular)
            title.adjustsFontForContentSizeCategory = true
            title.textColor = .secondaryLabel

            let number = UILabel()
            number.text = value
            number.font = AppTheme.font(.title3, weight: .bold, design: .rounded, monospacedDigits: true)
            number.adjustsFontForContentSizeCategory = true
            number.textColor = .label
            number.numberOfLines = 1
            number.adjustsFontSizeToFitWidth = true
            number.minimumScaleFactor = 0.7

            let stack = UIStackView(arrangedSubviews: [title, number])
            stack.axis = .vertical
            stack.spacing = 4
            stack.isAccessibilityElement = true
            stack.accessibilityLabel = name
            stack.accessibilityValue = value
            return stack
        }
        let row = UIStackView(arrangedSubviews: columns)
        row.distribution = .fillEqually
        row.alignment = .top
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16)
        ])
    }

    required init?(coder: NSCoder) { nil }
}

private final class CardSpendingChart: UIView, UIGestureRecognizerDelegate {
    private let spends: [CardDaySpend]
    private var selectedIndex: Int?
    private let tooltip = UILabel()

    init(spends: [CardDaySpend]) {
        self.spends = spends
        super.init(frame: .zero)
        heightAnchor.constraint(equalToConstant: 164).isActive = true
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

        tooltip.font = AppTheme.font(.caption2, weight: .semibold, design: .rounded, monospacedDigits: true)
        tooltip.textColor = .white
        tooltip.backgroundColor = AppTheme.tintColor
        tooltip.textAlignment = .center
        tooltip.layer.cornerRadius = 9
        tooltip.layer.cornerCurve = .continuous
        tooltip.clipsToBounds = true
        tooltip.isHidden = true
        tooltip.isUserInteractionEnabled = false
        addSubview(tooltip)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.delegate = self
        addGestureRecognizer(tap)
        addGestureRecognizer(pan)

        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) {
            (view: CardSpendingChart, _) in view.setNeedsDisplay()
        }
    }

    required init?(coder: NSCoder) { nil }

    private var plot: CGRect { bounds.inset(by: .init(top: 26, left: 16, bottom: 26, right: 36)) }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if let pan = gestureRecognizer as? UIPanGestureRecognizer {
            let velocity = pan.velocity(in: self)
            return abs(velocity.x) > abs(velocity.y)
        }
        return true
    }

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        guard !spends.isEmpty else { return }
        let index = indexForPoint(recognizer.location(in: self))
        if selectedIndex == index {
            selectedIndex = nil
            tooltip.isHidden = true
            setNeedsDisplay()
        } else {
            select(index: index)
        }
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        guard !spends.isEmpty else { return }
        switch recognizer.state {
        case .began, .changed:
            select(index: indexForPoint(recognizer.location(in: self)))
        default:
            break
        }
    }

    private func indexForPoint(_ point: CGPoint) -> Int {
        let area = plot
        let column = area.width / CGFloat(max(1, spends.count))
        let raw = Int(floor((point.x - area.minX) / max(1, column)))
        return min(max(0, raw), spends.count - 1)
    }

    private func select(index: Int) {
        guard spends.indices.contains(index) else { return }
        if selectedIndex != index {
            UISelectionFeedbackGenerator().selectionChanged()
        }
        selectedIndex = index
        let item = spends[index]
        let cal = Calendar.current
        let m = cal.component(.month, from: item.date)
        let d = cal.component(.day, from: item.date)
        tooltip.text = String(format: "  %d月%d日 · ¥%.2f  ", m, d, item.spend)
        tooltip.sizeToFit()
        let area = plot
        let column = area.width / CGFloat(max(1, spends.count))
        let centerX = area.minX + (CGFloat(index) + 0.5) * column
        let width = tooltip.bounds.width + 6
        let height: CGFloat = 20
        let x = min(max(8, centerX - width / 2), bounds.width - width - 8)
        tooltip.frame = CGRect(x: x, y: 2, width: width, height: height)
        tooltip.isHidden = false
        setNeedsDisplay()
    }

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
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let area = plot
        guard area.width > 0, area.height > 0 else { return }

        let rawMax = spends.map(\.spend).max() ?? 0
        let ceiling = rawMax > 0 ? ceil(rawMax / 5.0) * 5.0 : 15.0
        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular),
            .foregroundColor: UIColor.secondaryLabel
        ]

        // Horizontal reference lines + right-side Y-axis scale
        for step in [0.0, 0.5, 1.0] {
            let y = area.maxY - area.height * CGFloat(step)
            let line = UIBezierPath()
            line.move(to: CGPoint(x: area.minX, y: y))
            line.addLine(to: CGPoint(x: area.maxX, y: y))
            line.lineWidth = 0.5
            if step > 0 && step < 1 {
                line.setLineDash([3, 3], count: 2, phase: 0)
            }
            UIColor.separator.withAlphaComponent(0.6).setStroke()
            line.stroke()

            let yText = String(format: "%.0f", ceiling * step) as NSString
            yText.draw(at: CGPoint(x: area.maxX + 6, y: y - 6), withAttributes: labelAttrs)
        }

        let column = area.width / CGFloat(max(1, spends.count))
        let dark = traitCollection.userInterfaceStyle == .dark
        let topColor = (dark ? UIColor(red: 0.62, green: 0.74, blue: 0.98, alpha: 1) : UIColor(red: 0.29, green: 0.45, blue: 0.84, alpha: 1)).cgColor
        let bottomColor = (dark ? UIColor(red: 0.40, green: 0.55, blue: 0.90, alpha: 1) : AppTheme.tintColor).cgColor
        let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                  colors: [topColor, bottomColor] as CFArray,
                                  locations: [0, 1])

        let strideCount = max(1, Int(ceil(Double(spends.count) / 4.5)))
        let calendar = Calendar.current

        for (index, item) in spends.enumerated() {
            let x = area.minX + CGFloat(index) * column
            let isSelected = selectedIndex == index
            if isSelected {
                let cursor = UIBezierPath()
                let cx = x + column * 0.5
                cursor.move(to: CGPoint(x: cx, y: area.minY - 4))
                cursor.addLine(to: CGPoint(x: cx, y: area.maxY))
                cursor.lineWidth = 1
                cursor.setLineDash([2.5, 2.5], count: 2, phase: 0)
                AppTheme.interactiveTint.withAlphaComponent(0.65).setStroke()
                cursor.stroke()
            }
            if index.isMultiple(of: strideCount) {
                let vLine = UIBezierPath()
                vLine.move(to: CGPoint(x: x, y: area.minY))
                vLine.addLine(to: CGPoint(x: x, y: area.maxY))
                vLine.lineWidth = 0.5
                vLine.setLineDash([2, 3], count: 2, phase: 0)
                UIColor.separator.withAlphaComponent(0.4).setStroke()
                vLine.stroke()

                let m = calendar.component(.month, from: item.date)
                let d = calendar.component(.day, from: item.date)
                let dateText = "\(m)月\(d)日" as NSString
                dateText.draw(at: CGPoint(x: x, y: area.maxY + 6), withAttributes: labelAttrs)
            }

            let height = area.height * CGFloat(item.spend / max(1, ceiling))
            if height > 0, let gradient {
                let bar = CGRect(x: x + column * 0.14, y: area.maxY - max(3, height), width: max(3, column * 0.72), height: max(3, height))
                let barPath = UIBezierPath(roundedRect: bar, cornerRadius: min(3, bar.width / 2))
                context.saveGState()
                if selectedIndex != nil && !isSelected { context.setAlpha(0.42) }
                barPath.addClip()
                context.drawLinearGradient(gradient, start: CGPoint(x: bar.midX, y: bar.minY),
                                           end: CGPoint(x: bar.midX, y: bar.maxY), options: [])
                context.restoreGState()
            }
        }
    }
}
