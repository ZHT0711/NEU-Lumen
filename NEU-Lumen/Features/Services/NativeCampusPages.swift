import Observation
import SwiftUI
import UIKit

struct NativePaymentView: UIViewControllerRepresentable {
    var active = true
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.scenePhase) private var phase
    @State private var sceneState = CampusSceneState()

    func makeUIViewController(context: Context) -> NativePaymentController {
        sceneState.phase = phase
        return NativePaymentController(environment: environment, sceneState: sceneState, active: active)
    }

    func updateUIViewController(_ controller: NativePaymentController, context: Context) {
        controller.setActive(active)
        let next = phase
        guard sceneState.phase != next else { return }
        Task { @MainActor in sceneState.phase = next }
    }
}

extension PortalRepository: NativePaymentReading {}

final class NativePaymentController: CampusListController, UITextFieldDelegate, UISearchBarDelegate {
    private typealias Section = NativePaymentSection

    private let environment: AppEnvironment
    private let sceneState: CampusSceneState
    private let scope = CampusSegmentedControl(titles: ["账户", "电费", "流水"], label: "缴费分类")
    private let room = UITextField()
    private let billSearch = UISearchBar()
    private let billScope = CampusSegmentedControl(titles: PaymentBillFilter.allCases.map(\.rawValue), label: "交易类型")
    private var active: Bool
    private var visible = false
    private var section = Section.account
    private var owner: UUID?
    private var savedRoom = ""
    private var paymentBrowsers: [URL: PortalBrowser] = [:]
    private var billFilter = PaymentBillFilter.all
    private var loads: [Section: (id: UUID, task: Task<Void, Never>)] = [:]
    private var repo: PortalRepository { environment.repository }
    private var roomText: String { room.text ?? "" }
    private var hasUnsavedRoom: Bool { ElectricRoomKey.normalize(roomText) != repo.electricRoomCode }
    private var isCurrentMonth: Bool {
        let month = NativePaymentPresentation.currentMonth()
        return repo.billsYear == month.year && repo.billsMonth == month.month
    }

    init(environment: AppEnvironment, sceneState: CampusSceneState, active: Bool) {
        self.environment = environment
        self.sceneState = sceneState
        self.active = active
        super.init()
        usesServiceCards = true
    }

    required init?(coder: NSCoder) { nil }

    deinit { for load in loads.values { load.task.cancel() } }

    override func viewDidLoad() {
        super.viewDidLoad()
        scope.accessibilityIdentifier = "payment.section"
        scope.onSelect = { [weak self] index in
            guard let self, let section = Section(rawValue: index), self.section != section else { return }
            self.view.endEditing(true)
            self.section = section
            self.render()
            self.load()
        }

        room.placeholder = "房间码（3 位宿舍 + 4 位寝室）"
        room.accessibilityLabel = "宿舍房间码"
        room.borderStyle = .roundedRect
        room.keyboardType = .numbersAndPunctuation
        room.autocapitalizationType = .none
        room.autocorrectionType = .no
        room.returnKeyType = .search
        room.font = .preferredFont(forTextStyle: .body)
        room.adjustsFontForContentSizeCategory = true
        room.delegate = self
        let roomHeight = room.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        roomHeight.priority = .defaultHigh
        roomHeight.isActive = true
        room.addAction(UIAction { [weak self] _ in self?.render() }, for: .editingChanged)

        billSearch.placeholder = "搜索交易、地点、日期或金额"
        billSearch.searchBarStyle = .minimal
        billSearch.autocorrectionType = .no
        billSearch.delegate = self
        billScope.onSelect = { [weak self] index in
            let options = PaymentBillFilter.allCases
            guard let self, options.indices.contains(index) else { return }
            self.billFilter = options[index]
            self.render()
        }
        let header = UIStackView(arrangedSubviews: [scope, room, billSearch, billScope])
        header.axis = .vertical
        header.spacing = 8
        header.isLayoutMarginsRelativeArrangement = true
        header.directionalLayoutMargins = .init(top: 8, leading: 16, bottom: 8, trailing: 16)
        setHeader(AppTheme.serviceHeader(header, horizontalInset: 0))
        observe()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        visible = true
        load()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        visible = false
        cancelLoads()
    }

    func setActive(_ value: Bool) {
        guard active != value else { return }
        active = value
        if active { load() }
        else { cancelLoads(); viewIfLoaded?.endEditing(true) }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool { queryRoom(); return true }
    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) { render() }
    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) { searchBar.resignFirstResponder() }

    private func observe() {
        let (epoch, currentRoom, sections) = withObservationTracking {
            // Account, electricity and bill data may change while their segment is hidden.
            _ = (repo.cardBalance, repo.cardState, repo.cardUpdatedAt, repo.netInfo, repo.netUpdatedAt, repo.netState)
            _ = (repo.electricInfo, repo.electricState, repo.electricRoomHistory, repo.electricWarning, repo.electricUpdatedAt)
            _ = (repo.cardBills, repo.billsState, repo.billsYear, repo.billsMonth, repo.billTruncated, repo.billsWarning, repo.billsUpdatedAt)
            return (environment.session.requestEpoch, repo.hasCurrentLiveActivityAccount ? repo.electricRoomCode : "", makeSections())
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        let changed = owner != epoch
        if changed {
            if owner != nil { presentedViewController?.dismiss(animated: false) }
            cancelLoads()
            owner = epoch
            for browser in paymentBrowsers.values { browser.close() }
            paymentBrowsers = [:]
            billSearch.text = nil
            billFilter = .all
            section = .account
            room.text = currentRoom
            load()
        } else if roomText.isEmpty || ElectricRoomKey.normalize(roomText) == savedRoom {
            if roomText != currentRoom && !room.isFirstResponder { room.text = currentRoom }
        }
        savedRoom = currentRoom
        applySections(changed ? makeSections() : sections)
    }

    private func cancelLoads() {
        for load in loads.values { load.task.cancel() }
        loads.removeAll()
    }

    private func load() {
        let selected = section
        guard active, visible, let epoch = owner, loads[selected] == nil else { return }
        let id = UUID()
        let task = Task { [weak self] in
            guard let self else { return }
            defer { if self.loads[selected]?.id == id { self.loads[selected] = nil } }
            await self.refresh(selected, epoch: epoch, force: false)
        }
        loads[selected] = (id, task)
    }

    private func refresh(_ selected: Section, epoch: UUID, force: Bool) async {
        await selected.refresh(using: repo, force: force) {
            self.active && self.visible && self.section == selected && self.environment.session.requestEpoch == epoch
        }
    }

    private func render() { applySections(makeSections()) }

    private func applySections(_ sections: [CampusListSection]) {
        scope.selectedSegmentIndex = section.rawValue
        room.isHidden = section != .electricity
        billSearch.isHidden = section != .bills
        billScope.isHidden = section != .bills
        billScope.selectedSegmentIndex = PaymentBillFilter.allCases.firstIndex(of: billFilter) ?? 0
        let selected = section, epoch = environment.session.requestEpoch
        apply(sections: sections, refresh: { [weak self] in
            await self?.refresh(selected, epoch: epoch, force: true)
        }, scrollActivity: nil)
    }

    private func makeSections() -> [CampusListSection] {
        // Never render old balances, rooms or transactions while the repository binds a new session.
        guard repo.hasCurrentLiveActivityAccount else {
            return [CampusListSection(rows: [.text("等待校园账户就绪")])]
        }
        return switch section {
        case .account: accountSections
        case .electricity: [electricitySection]
        case .bills: [billsSection]
        }
    }

    private var accountSections: [CampusListSection] {
        var account: [CampusListRow] = [
            .value("校园卡余额", value: money(repo.cardBalance?.balance), icon: "creditcard.fill", valueColor: .label),
            .text("校园卡充值", icon: "creditcard.and.123", action: { [weak self] in self?.openPaymentURL(CampusPaymentEntry.cardRecharge) })
        ]
        if let subsidy = repo.cardBalance?.subsidy { account.append(.value("补助余额", value: money(subsidy))) }
        account.append(.value("网费余额", value: money(repo.netInfo?.balance), icon: "wifi"))
        if let date = repo.cardUpdatedAt { account.append(.text("校园卡更新于 " + date.formatted(date: .omitted, time: .shortened))) }
        if let date = repo.netUpdatedAt { account.append(.text("网费更新于 " + date.formatted(date: .omitted, time: .shortened))) }
        account += loadNotice(repo.cardState) + loadNotice(repo.netState)

        var network: [CampusListRow] = [
            .text("充值网费", icon: "wifi", identifier: "payment.netRecharge", hint: "打开学校网费支付页面，不使用宿舍房间码",
                  action: { [weak self] in self?.openPaymentURL(CampusPaymentEntry.netRecharge) })
        ]
        if let net = repo.netInfo { network += net.usageFacts.map { .text($0.0, detail: $0.1) } }
        else { network.append(.text("尚未读取网络用量")) }
        return [
            CampusListSection(title: "校园账户", footer: "学校页面核对缴费项目、金额并完成支付。账户余额不等同于待缴费用。", rows: account),
            CampusListSection(title: "校园网络", rows: network),
            CampusListSection(title: "缴费服务", rows: [
                .text("缴费项目", icon: "square.grid.2x2", action: { [weak self] in self?.openPayment(path: "/openApplication") }),
                .text("我的订单", icon: "list.clipboard", action: { [weak self] in self?.openPayment(path: "/orders.html") }),
                .text("缴费大厅首页", icon: "house", action: { [weak self] in self?.openPayment() })
            ])
        ]
    }

    private var electricitySection: CampusListSection {
        var rows: [CampusListRow] = []
        let history = repo.electricRoomHistory
        if !history.isEmpty { rows.append(.custom { [weak self] in self?.roomHistoryMenu(history) ?? UIView() }) }
        if let electric = repo.electricInfo, !electric.unbound {
            rows.append(.value("房间", value: electric.roomLabel ?? electric.roomNo ?? "已绑定", monospaced: false))
            let remaining = electric.remainKwh.map { $0.formatted(.number.precision(.fractionLength(0...2))) + " kWh" } ?? "未提供"
            rows.append(.value("剩余电量", value: remaining, valueColor: AppTheme.interactiveTint))
            if let time = electric.lastReadAt { rows.append(.value("抄表时间", value: time)) }
        }
        let valid = ElectricRoomKey.isValid(roomText) && (repo.electricState != .loading || hasUnsavedRoom)
        let query: (() -> Void)? = valid ? { [weak self] in self?.queryRoom() } : nil
        rows.append(.text("查询并记住房间", icon: "bolt", action: query))
        if hasUnsavedRoom {
            rows.append(.text("请先查询新房间，再去缴费。"))
            if !repo.electricRoomCode.isEmpty {
                rows.append(.text("恢复已保存的房间", action: { [weak self] in
                    guard let self else { return }
                    self.room.text = self.repo.electricRoomCode
                    self.room.resignFirstResponder()
                    self.render()
                }))
            }
        }
        rows += loadNotice(repo.electricState)
        if let warning = repo.electricWarning { rows.append(.text(warning, tint: .systemOrange)) }
        if let date = repo.electricUpdatedAt { rows.append(.text("上次成功查询 " + date.formatted(date: .abbreviated, time: .shortened))) }
        let pay: (() -> Void)? = hasUnsavedRoom ? nil : { [weak self] in
            guard let self, !self.hasUnsavedRoom else { return }
            self.openPaymentURL(CampusPaymentEntry.electricity)
        }
        rows.append(.text("缴纳电费", icon: "bolt.fill", action: pay))
        let footer = repo.electricRoomCode.isEmpty ? nil : "缴费时沿用房间码 \(repo.electricRoomCode)，学校表单仍可修改。"
        return CampusListSection(title: "宿舍电费", footer: footer, rows: rows)
    }

    private func roomHistoryMenu(_ history: [String]) -> UIButton {
        var style = UIButton.Configuration.plain()
        style.title = "最近查询房间"
        style.image = UIImage(systemName: "clock.arrow.circlepath")
        style.imagePadding = 8
        let button = UIButton(configuration: style)
        button.contentHorizontalAlignment = .leading
        button.showsMenuAsPrimaryAction = true
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.menu = UIMenu(children: history.map { code in
            UIAction(title: code) { [weak self] _ in
                self?.room.text = code
                self?.queryRoom()
            }
        })
        return button
    }

    private var billsSection: CampusListSection {
        let currentMonth = isCurrentMonth
        let busy = repo.billsState == .loading
        let month = "\(String(repo.billsYear)) 年 \(repo.billsMonth) 月"
        var rows: [CampusListRow] = [
            .custom { [weak self] in self?.monthToolbar(month, busy: busy, current: currentMonth) ?? UIView() }
        ]
        if !currentMonth {
            rows.append(.text("回到本月", icon: "calendar", action: { [repo] in
                let current = NativePaymentPresentation.currentMonth()
                Task { await repo.loadBills(year: current.year, month: current.month) }
            }))
        }
        let bills = NativePaymentPresentation.bills(repo.cardBills, matching: billSearch.text ?? "", filter: billFilter)
        if repo.billsState == .loaded && bills.isEmpty {
            rows.append(.text(repo.cardBills.isEmpty ? "该月没有流水记录" : "没有匹配的流水记录"))
        }
        rows += bills.map { bill in
            let detail = [bill.timeText, bill.station].filter { !$0.isEmpty }.joined(separator: " · ")
            return .value(bill.subject, value: money(bill.amount), detail: detail,
                          valueColor: bill.isRecharge ? .systemGreen : .label,
                          action: { [weak self] in self?.openBill(bill) })
        }
        if repo.billsState == .loaded { rows.append(.text("显示 \(bills.count) 笔，共读取 \(repo.cardBills.count) 笔")) }
        if repo.billTruncated { rows.append(.text("该月记录较多，学校本次返回可能不完整", icon: "exclamationmark.triangle", tint: .systemOrange)) }
        if let warning = repo.billsWarning { rows.append(.text(warning, tint: .systemOrange)) }
        if let date = repo.billsUpdatedAt { rows.append(.text("上次成功查询 " + date.formatted(date: .abbreviated, time: .shortened))) }
        let refresh: (() -> Void)? = busy ? nil : { [weak self] in Task { await self?.loadBills(force: true) } }
        rows.append(.text("刷新所选月份", icon: "arrow.clockwise", action: refresh))
        rows += loadNotice(repo.billsState)
        return CampusListSection(title: "校园卡月流水", rows: rows)
    }

    private func monthToolbar(_ month: String, busy: Bool, current: Bool) -> UIView {
        let label = UILabel()
        label.text = month
        label.textAlignment = .center
        label.font = .preferredFont(forTextStyle: .headline)
        label.numberOfLines = 0
        label.adjustsFontForContentSizeCategory = true
        let previous = monthButton("上个月", symbol: "chevron.left", offset: -1)
        let next = monthButton("下个月", symbol: "chevron.right", offset: 1)
        previous.isEnabled = !busy
        next.isEnabled = !busy && !current
        let row = UIStackView(arrangedSubviews: [previous, label, next])
        row.alignment = .center
        return row
    }

    private func monthButton(_ title: String, symbol: String, offset: Int) -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: symbol), for: .normal)
        button.accessibilityLabel = title
        button.widthAnchor.constraint(equalToConstant: 44).isActive = true
        button.heightAnchor.constraint(equalToConstant: 44).isActive = true
        button.addAction(UIAction { [repo] _ in Task { await repo.shiftBillsMonth(offset) } }, for: .primaryActionTriggered)
        return button
    }

    private func openBill(_ bill: CardBill) {
        let page = CampusListController()
        page.usesServiceCards = true
        page.navigationItem.title = "流水详情"
        page.navigationItem.largeTitleDisplayMode = .never
        page.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done,
            primaryAction: UIAction { [weak page] _ in page?.dismiss(animated: true) })
        var rows: [CampusListRow] = [
            .text("交易", detail: bill.subject), .text("时间", detail: bill.timeText),
            .text("金额", detail: money(bill.amount)),
            .text("交易后余额", detail: bill.balanceAfter.map { money($0) } ?? "学校未提供")
        ]
        if !bill.station.isEmpty { rows.append(.text("交易地点", detail: bill.station)) }
        if let fee = bill.fee { rows.append(.text("手续费", detail: money(fee))) }
        page.apply(sections: [CampusListSection(rows: rows)], refresh: nil, scrollActivity: nil)
        present(UINavigationController(rootViewController: page), animated: true)
    }

    private func loadNotice(_ state: LoadState) -> [CampusListRow] {
        switch state {
        case .loading: [.text("正在同步…", icon: "arrow.clockwise")]
        case .failed(let message): [.text(message, tint: .systemOrange)]
        default: []
        }
    }

    private func money(_ value: Double?) -> String { value.map { $0.formatted(.currency(code: "CNY")) } ?? "未读取" }

    private func queryRoom() {
        guard owner == environment.session.requestEpoch, ElectricRoomKey.isValid(roomText),
              repo.electricState != .loading || hasUnsavedRoom else { return }
        repo.electricRoomCode = roomText
        room.text = repo.electricRoomCode
        room.resignFirstResponder()
        Task { [repo] in await repo.loadElectric(force: true) }
    }

    private func openPayment(path: String? = nil) {
        let entry = NativeCampusService.payment.entryURL(apps: repo.apps)
        openPaymentURL(path.flatMap { URL(string: $0, relativeTo: entry)?.absoluteURL } ?? entry)
    }

    private func openPaymentURL(_ url: URL) {
        guard owner == environment.session.requestEpoch else { return }
        if paymentBrowsers[url] == nil { paymentBrowsers[url] = PortalBrowser() }
        let request = PortalBrowserRequest(url: url, nativeService: .payment, retainedBrowser: paymentBrowsers[url])
        let browser = PortalBrowserController.navigation(request: request, environment: environment, sceneState: sceneState)
        present(browser, animated: true)
    }

    private func loadBills(force: Bool = false) async {
        await repo.loadBills(year: repo.billsYear, month: repo.billsMonth, force: force)
    }
}

@MainActor @Observable
final class NativeAffairsStore {
    private(set) var items: [TodoItem] = []
    private(set) var loading = false
    private(set) var loaded = false
    private(set) var hasMore = true
    private(set) var error: String?
    private var page = 0
    private var owner: UUID?
    private var request = UUID()
    private var retryReset = true
    private(set) var updatedAt: Date?

    func bind(to epoch: UUID) {
        guard owner != epoch else { return }
        owner = epoch; request = UUID(); items = []; page = 0
        loaded = false; hasMore = true; loading = false; error = nil; updatedAt = nil
        retryReset = true
    }

    func load(session: SessionStore, reset: Bool) async {
        let epoch = session.requestEpoch
        bind(to: epoch)
        guard session.phase == .loggedIn, !loading, reset || hasMore else { return }
        let token = UUID(); request = token
        retryReset = reset
        loading = true; defer { if owner == epoch, request == token { loading = false } }
        do {
            // Refresh every loaded page as one transaction, retaining the expanded
            // list and the last successful results if any page fails.
            let first = reset ? 1 : page + 1
            let last = reset ? max(1, page) : first
            var received: [TodoItem] = []
            var finalPage = first
            var more = false
            for target in first...last {
                let rows = try await session.client.fetchTodos(page: target, pageSize: 20)
                guard owner == epoch, request == token, session.requestEpoch == epoch, !Task.isCancelled else { return }
                received += rows; finalPage = target; more = rows.count == 20
                if !more { break }
            }
            guard owner == epoch, request == token, session.requestEpoch == epoch, !Task.isCancelled else { return }
            let previous = reset ? [] : items
            var seen = Set<String>()
            items = (previous + received).filter { seen.insert($0.id).inserted }
            page = finalPage; hasMore = more; loaded = true; error = nil; updatedAt = Date()
            session.persistWebSession()
        } catch {
            guard owner == epoch, request == token, session.requestEpoch == epoch else { return }
            if !NetworkError.isCancellation(error) { self.error = NetworkError.from(error).message }
        }
    }
    func retry(session: SessionStore) async { await load(session: session, reset: retryReset) }
    func recoverAfterNetworkChange(session: SessionStore) async {
        guard error != nil || loading else { return }
        request = UUID(); loading = false
        await retry(session: session)
    }
}

struct NativeAffairsView: View {
    var active = true
    @Environment(AppEnvironment.self) private var environment
    @State private var store = NativeAffairsStore()
    @State private var query = ""
    @State private var status = "全部"
    @State private var web: NativeServiceWebLink?
    private var visible: [TodoItem] {
        store.items.filter { item in
            let complete = item.progressKnown && item.percent >= 100
            let matchesStatus = status == "全部" || (status == "已完成" ? complete : !complete)
            return matchesStatus && (query.isEmpty || (item.title + item.instance + item.node).localizedCaseInsensitiveContains(query))
        }
    }
    var body: some View {
        List {
            Section {
                NavigationLink { NativeAffairsDirectoryView() } label: { Label("办事服务中心", systemImage: "square.grid.2x2") }
            }
            Section("我的在办事项") {
                Picker("事项进度", selection: $status) {
                    Text("全部").tag("全部")
                    Text("未完成").tag("未完成")
                    Text("已完成").tag("已完成")
                }.pickerStyle(.segmented)
                TextField("搜索事项或处理节点", text: $query)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                if let error = store.error {
                    Text(error).font(.footnote).foregroundStyle(.orange)
                    Button("重新读取办事进度") { Task { await store.retry(session: environment.session) } }
                        .disabled(store.loading)
                    if !store.items.isEmpty { Text("已保留上次读取的事项和分页。 ").font(.caption).foregroundStyle(.secondary) }
                }
                if let updatedAt = store.updatedAt {
                    Text("更新于 " + updatedAt.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                }
                if store.loaded && visible.isEmpty { ContentUnavailableView("暂无匹配事项", systemImage: "checklist") }
                ForEach(visible) { item in
                    Button {
                        if let url = URL(string: item.url) { web = NativeServiceWebLink(url: url) }
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(item.title).font(.headline).foregroundStyle(.primary)
                            if !item.instance.isEmpty { Text(item.instance).font(.subheadline).foregroundStyle(.secondary) }
                            HStack { Text(item.node); Spacer(); Text(item.time) }.font(.caption).foregroundStyle(.secondary)
                            if item.progressKnown { ProgressView(value: Double(min(100, max(0, item.percent))), total: 100) }
                        }.padding(.vertical, 6)
                    }.buttonStyle(.plain)
                }
                if store.loading { ProgressView("读取办事进度…") }
                if store.hasMore && !store.loading && store.loaded {
                    Button("加载更多") { Task { await store.load(session: environment.session, reset: false) } }
                }
            }
        }
        .contentMargins(.horizontal, AppTheme.sectionCardInset, for: .scrollContent)
        .scrollDismissesKeyboard(.interactively)
        .task(id: String(active) + environment.session.requestEpoch.uuidString) {
            store.bind(to: environment.session.requestEpoch)
            if active, !store.loaded { await store.load(session: environment.session, reset: true) }
        }
        .onChange(of: environment.session.requestEpoch) { _, epoch in
            store.bind(to: epoch); query = ""; status = "全部"; web = nil
        }
        .refreshable { await store.load(session: environment.session, reset: true) }
        .onChange(of: environment.session.networkRevision) { _, _ in
            if active { Task { await store.recoverAfterNetworkChange(session: environment.session) } }
        }
        .sheet(item: $web, onDismiss: {
            if active { Task { await store.load(session: environment.session, reset: true) } }
        }) { item in NavigationStack { PortalWebViewScreen(url: item.url, nativeService: .affairs) } }
    }
}
