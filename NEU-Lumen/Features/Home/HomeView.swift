import Observation
import UIKit

/// 首页仪表盘：账户速览、今日课表、常用应用和校园资讯。
final class CampusHomeController: CampusListController {
    private let environment: AppEnvironment
    private let sceneState: CampusSceneState
    private let tabScrollActivity: TabBarScrollActivity
    private let select: (AppTab) -> Void
    private let tabBarRequest: @MainActor (Bool, UUID) -> Void
    private var showsCampusData = false
    private var accountEpoch: UUID?
    private var refreshTask: Task<Void, Never>?
    private var clockTask: Task<Void, Never>?
    private var repo: PortalRepository { environment.repository }
    private var quickServiceCount: Int {
        get { UserDefaults.standard.object(forKey: "lumen.home.quickServiceCount") as? Int ?? 4 }
        set { UserDefaults.standard.set(newValue, forKey: "lumen.home.quickServiceCount") }
    }

    private var campusInk: UIColor {
        traitCollection.userInterfaceStyle == .dark
            ? UIColor(red: 0.59, green: 0.69, blue: 0.95, alpha: 1) : AppTheme.tintColor
    }

    private lazy var remindersButton = UIBarButtonItem(image: UIImage(systemName: "bell"),
        primaryAction: UIAction { [weak self] _ in
            self?.environment.pendingActivityURL = URL(string: "neulumen://activity/reminders")
        })
    private lazy var refreshButton = UIBarButtonItem(image: UIImage(systemName: "arrow.clockwise"),
        primaryAction: UIAction { [weak self] _ in self?.startRefresh(force: true) })

    init(environment: AppEnvironment, sceneState: CampusSceneState, scrollActivity: TabBarScrollActivity,
         tabBarRequest: @escaping @MainActor (Bool, UUID) -> Void, select: @escaping (AppTab) -> Void) {
        self.environment = environment
        self.sceneState = sceneState
        self.tabScrollActivity = scrollActivity
        self.tabBarRequest = tabBarRequest
        self.select = select
        super.init()
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        refreshTask?.cancel()
        clockTask?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.title = "东大 · Lumen"
        navigationItem.largeTitleDisplayMode = .never
        remindersButton.accessibilityLabel = "提醒与通知"
        refreshButton.accessibilityLabel = "刷新首页"
        navigationItem.rightBarButtonItems = [refreshButton, remindersButton]
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (controller: CampusHomeController, _) in
            controller.render()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(defaultsChanged),
            name: UserDefaults.didChangeNotification, object: UserDefaults.standard)
        observe()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        render()
        startRefresh(force: false)
        clockTask?.cancel()
        clockTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                self?.render()
            }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        refreshTask?.cancel()
        clockTask?.cancel()
        tabScrollActivity.restore()
    }

    @objc nonisolated private func defaultsChanged() {
        Task { @MainActor [weak self] in self?.render() }
    }

    private func observe() {
        let (epoch, sections, loading, count) = withObservationTracking {
            (environment.session.requestEpoch, self.sections(at: Date()), repo.homeState == .loading,
             environment.reminders.unreadCount)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        refreshButton.isEnabled = !loading
        remindersButton.image = UIImage(systemName: count > 0 ? "bell.badge" : "bell")
        if accountEpoch != epoch {
            let previous = accountEpoch
            accountEpoch = epoch
            showsCampusData = false
            if previous != nil {
                navigationController?.presentedViewController?.dismiss(animated: false)
                navigationController?.popToRootViewController(animated: false)
                if viewIfLoaded?.window != nil { startRefresh(force: false) }
                render()
                return
            }
        }
        render(sections)
    }

    private func render() { render(sections(at: Date())) }

    private func render(_ sections: [CampusListSection]) {
        view.tintColor = campusInk
        apply(sections: sections, refresh: { [weak self] in await self?.refreshHomeData(force: true) },
              scrollActivity: tabScrollActivity)
    }

    private func startRefresh(force: Bool) {
        refreshTask?.cancel()
        refreshTask = Task { [weak self, repo] in
            await repo.ensureLoadedForCurrentUser()
            guard !Task.isCancelled else { return }
            await self?.refreshHomeData(force: force)
        }
    }

    private func openAssignments() {
        let title = repo.intelligenceAssignments.first?.platform
        environment.pendingLearningPlatform = LearningPlatform.allCases.first { $0.title == title }
        environment.pendingLearningSection = "作业"
        select(.grades)
    }

    private func openCodePortal() { open(.web(repo.ecodeEntryURL)) }

    private func editFavorites() {
        let favorites = FavoritesController(repository: repo) { [weak self] in
            self?.presentedViewController?.dismiss(animated: true)
        }
        present(UINavigationController(rootViewController: favorites), animated: true)
    }

    private func open(_ destination: AppDestination) {
        (navigationController as? CampusNavigationController)?.open(
            destination, environment: environment, sceneState: sceneState, tabBarRequest: tabBarRequest)
    }

    private func refreshHomeData(force: Bool) async {
        async let home: Void = refreshPortalHome(force: force)
        async let wallet: Void = repo.loadCardOverview(force: force)
        async let schedule: Void = repo.loadTodaySchedule(force: force)
        _ = await (home, wallet, schedule)
    }

    private func refreshPortalHome(force: Bool) async {
        if force || repo.homeState == .idle { await repo.refreshHome(force: force) }
    }


    private func sections(at date: Date) -> [CampusListSection] {
        let name = environment.session.user?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let greeting = "\(AppTheme.greeting(date))，\(name.isEmpty ? "东大人" : name)"
        let week = Semester.weekNumberOf(date)
        let semester: String
        if week < 1 || week > Semester.totalWeeks { semester = "校园时光 · 假期中" }
        else { semester = Semester.isExamWeek(week) ? "第 \(week) 周 · 考试周" : "第 \(week) 教学周" }
        let calendarDate = date.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).month().day().weekday(.wide))
        let campus = repo.campus
        let ink = campusInk
        let header: [CampusListRow] = [.custom { [weak self] in
            CampusHomeHeader(campus: campus, ink: ink, greeting: greeting, date: calendarDate, semester: semester,
                             openPortal: { [weak self] in self?.openCodePortal() }, openCode: { [weak self] in self?.open(.ecode) })
        }]
        var sections = [CampusListSection(rows: header)]
        if repo.usedOfflineFallback {
            sections.append(CampusListSection(rows: [
                .text("门户接口不可用，以下为离线演示数据", icon: "wifi.slash", tint: .systemOrange)
            ]))
        }
        sections.append(todaySection)
        if let digest = repo.intelligenceDigest(for: .assignments) {
            sections.append(CampusListSection(title: "临期作业提醒", rows: [
                digestRow(digest),
                .text("查看待完成作业", icon: "checklist", action: { [weak self] in
                    self?.openAssignments()
                })
            ]))
        }
        sections += [quickAppsSection, cardEntrySection]
        if !repo.dataCards.isEmpty {
            var rows: [CampusListRow] = [
                .text(showsCampusData ? "收起校园数据" : "查看校园数据", icon: "chart.bar.doc.horizontal", action: { [weak self] in
                    self?.showsCampusData.toggle()
                    self?.render()
                })
            ]
            if showsCampusData {
                rows += repo.dataCards.map { card in
                    let url = repo.dataCardURL(card)
                    return .text(card.name, detail: card.value, action: { [weak self] in self?.open(.web(url)) })
                }
            }
            sections.append(CampusListSection(title: "校园数据", rows: rows))
        }
        if !repo.todos.isEmpty { sections.append(todosSection) }
        sections.append(newsSection)
        return sections
    }

    private var todaySection: CampusListSection {
        let (timeline, status) = repo.todaySchedule()
        var rows: [CampusListRow] = []
        switch status {
        case .unread: rows.append(.text("今日课表尚未读取，请刷新后查看", icon: "calendar.badge.questionmark"))
        case .loading: rows.append(.text("正在读取今日课表…", icon: "arrow.clockwise"))
        case .failed(let message): rows.append(.text("今日课表读取失败", detail: message, icon: "exclamationmark.triangle"))
        case .partial(let message):
            rows.append(.text("课表未完整同步，以下可能为部分或上次结果", detail: message, icon: "exclamationmark.triangle"))
        case .loaded: break
        }
        if timeline.isEmpty && status == .loaded {
            rows.append(.text("今天暂无已读取的课表安排", icon: "cup.and.saucer.fill"))
        }
        rows += timeline.map { occurrence in
            let slot = occurrence.slot
            let times = "\(Semester.hm(slot.startMinutes))–\(Semester.hm(slot.endMinutes))"
            let detail = [times, slot.room, slot.kind == "exam" ? "考试" : "", occurrence.isOngoing ? "进行中" : ""]
                .filter { !$0.isEmpty }.joined(separator: " · ")
            return .text(slot.name, detail: detail, icon: slot.kind == "exam" ? "pencil.line" : "clock")
        }
        rows.append(.text("查看课表", icon: "calendar", action: { [weak self] in self?.select(.schedule) }))
        return CampusListSection(title: "今日课表", rows: rows)
    }

    private var quickAppsSection: CampusListSection {
        let favorites = Array(repo.favorites.apps(in: repo.apps).prefix(HomeQuickServiceCount.normalized(quickServiceCount)))
        let count = HomeQuickServiceCount.normalized(quickServiceCount)
        var rows: [CampusListRow] = []
        if favorites.isEmpty {
            rows.append(.text("添加常用应用", icon: "plus", action: { [weak self] in self?.editFavorites() }))
        } else {
            rows.append(.custom { [weak self] in CampusHomeFavorites(apps: favorites) { [weak self] in self?.open($0) } })
        }
        rows.append(.custom { [weak self] in
            CampusHomeFavorites.menu(count: count, setCount: { [weak self] in self?.quickServiceCount = $0 },
                                     edit: { [weak self] in self?.editFavorites() },
                                     all: { [weak self] in self?.select(.services) })
        })
        return CampusListSection(title: "常用应用", rows: rows)
    }

    private var todosSection: CampusListSection {
        var rows: [CampusListRow] = repo.todos.prefix(2).map { todo in
            let detail = [todo.instance, todo.node, "\(todo.percent)%"].filter { !$0.isEmpty }.joined(separator: " · ")
            return .text(todo.title, detail: detail, icon: "checklist", action: { [weak self] in self?.openWeb(todo.url) })
        }
        rows.append(.text("全部办事", action: { [weak self] in self?.open(.nativeService(.affairs)) }))
        return CampusListSection(title: "办事动态", rows: rows)
    }

    private var newsSection: CampusListSection {
        var rows: [CampusListRow] = []
        if let digest = repo.intelligenceDigest(for: .news) {
            rows.append(.text("要闻速览", icon: "sparkles"))
            rows.append(digestRow(digest))
        }
        if repo.news.isEmpty {
            rows.append(.text("资讯加载中…", icon: "newspaper"))
        }
        let repository = repo
        let revision = repository.newsRevision
        rows += repo.news.prefix(3).map { item in
            let data = repository.newsThumbnails[item.id]
            return .custom { [weak self] in
                CampusHomeNewsButton(item: item, data: data, open: { [weak self] in self?.openWeb(item.url) }) {
                    guard repository.newsRevision == revision else { return }
                    await repository.loadNewsThumbnail(item)
                }
            }
        }
        rows.append(.text("更多校园资讯", action: { [weak self] in self?.open(.nativeService(.news)) }))
        return CampusListSection(title: "校园资讯", rows: rows)
    }

    private func digestRow(_ digest: CampusIntelligenceStore.Digest) -> CampusListRow {
        .text(digest.text, detail: digest.caption + " · Apple 智能生成，请以原始信息为准")
    }

    private var cardEntrySection: CampusListSection {
        CampusListSection(rows: [
            .text("校园卡", detail: cardEntrySubtitle, icon: "creditcard.fill", identifier: "home.card", action: { [weak self] in
                self?.open(.card)
            })
        ])
    }

    private var cardEntrySubtitle: String {
        switch repo.cardState {
        case .loaded:
            var parts: [String] = []
            if let balance = repo.cardBalance {
                parts.append("余额 \(String(format: "%.2f", balance.balance)) 元")
            }
            if let net = repo.netInfo {
                parts.append("网费 \(String(format: "%.2f", net.balance)) 元")
            }
            return parts.isEmpty ? "余额 · 流水 · 网费 · 电费" : parts.joined(separator: " · ")
        case .loading:
            return "正在同步…"
        default:
            return "余额 · 流水 · 网费 · 电费"
        }
    }


    private func open(_ app: PortalApp) {
        guard let destination = AppDestination.service(app) else { return }
        open(destination)
    }

    private func openWeb(_ raw: String) {
        if let url = PortalLink.resolve(raw) { open(.web(url)) }
    }
}

private final class CampusHomeHeader: UIView {
    private let landmark = CAShapeLayer()
    private let campus: Campus
    private let openPortal: () -> Void
    private let openCode: () -> Void

    init(campus: Campus, ink: UIColor, greeting: String, date: String, semester: String,
         openPortal: @escaping () -> Void, openCode: @escaping () -> Void) {
        self.campus = campus
        self.openPortal = openPortal
        self.openCode = openCode
        super.init(frame: .zero)
        backgroundColor = ink.withAlphaComponent(0.05)
        clipsToBounds = true
        landmark.strokeColor = ink.withAlphaComponent(0.14).cgColor
        landmark.fillColor = UIColor.clear.cgColor
        landmark.lineCap = .round
        landmark.lineJoin = .round
        landmark.lineWidth = 1.1
        layer.addSublayer(landmark)

        let emblem = logo("NEUEmblem", width: 42, height: 42, ink: ink)
        let wordmark = UIView()
        wordmark.clipsToBounds = true
        let calligraphy = logo("NEULogo", width: 126, height: 34, ink: ink)
        wordmark.addSubview(calligraphy)
        NSLayoutConstraint.activate([
            wordmark.widthAnchor.constraint(equalToConstant: 88),
            wordmark.heightAnchor.constraint(equalToConstant: 34),
            calligraphy.leadingAnchor.constraint(equalTo: wordmark.leadingAnchor, constant: -38),
            calligraphy.topAnchor.constraint(equalTo: wordmark.topAnchor)
        ])
        let english = label("NORTHEASTERN UNIVERSITY", style: .caption2, color: ink)
        english.font = .systemFont(ofSize: 8, weight: .semibold)
        let names = UIStackView(arrangedSubviews: [wordmark, english])
        names.axis = .vertical
        names.alignment = .leading
        let brand = UIStackView(arrangedSubviews: [emblem, names])
        brand.spacing = 10
        brand.alignment = .center

        let headline = label(greeting, style: .title3)
        let dates = UIStackView(arrangedSubviews: [label(date, style: .subheadline), label(semester, style: .caption1, color: .secondaryLabel)])
        dates.axis = .vertical
        dates.spacing = 4
        let motto = logo("NEUMotto", width: 99, height: 27, ink: ink.withAlphaComponent(0.75))
        let dateLine = UIStackView(arrangedSubviews: [dates, motto])
        dateLine.spacing = 12
        dateLine.alignment = .bottom
        let stack = UIStackView(arrangedSubviews: [brand, headline, dateLine])
        stack.axis = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -18),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            dateLine.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(longPressed))
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.require(toFail: longPress)
        addGestureRecognizer(longPress)
        addGestureRecognizer(tap)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = "东北大学，\(campus.title)，e码通"
        accessibilityValue = [greeting, date, semester].joined(separator: "，")
        accessibilityHint = "单击打开学校页面，长按打开原生校园码"
        accessibilityIdentifier = "home.ecode"
        accessibilityCustomActions = [UIAccessibilityCustomAction(name: "原生e码通") { [weak self] _ in
            self?.openCode()
            return self != nil
        }]
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let art = CGRect(x: 0, y: 0, width: bounds.width * 0.83, height: bounds.height * 0.85)
        landmark.frame = art.offsetBy(dx: bounds.width * (campus == .hunnan ? 0.15 : 0.31), dy: bounds.height * 0.25)
        landmark.path = CampusLandmarkArt(campus: campus).cgPath(in: art)
    }

    override func accessibilityActivate() -> Bool {
        tapped()
        return true
    }

    @objc private func tapped() {
        UISelectionFeedbackGenerator().selectionChanged()
        openPortal()
    }

    @objc private func longPressed(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        openCode()
    }

    private func logo(_ name: String, width: CGFloat, height: CGFloat, ink: UIColor) -> UIImageView {
        let view = UIImageView(image: UIImage(named: name)?.withRenderingMode(.alwaysTemplate))
        view.contentMode = .scaleAspectFit
        view.tintColor = ink
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([view.widthAnchor.constraint(equalToConstant: width), view.heightAnchor.constraint(equalToConstant: height)])
        return view
    }

    private func label(_ text: String, style: UIFont.TextStyle, color: UIColor = .label) -> UILabel {
        let label = UILabel()
        label.text = text
        label.numberOfLines = 0
        label.textColor = color
        label.font = .preferredFont(forTextStyle: style)
        label.adjustsFontForContentSizeCategory = true
        return label
    }
}

private final class CampusHomeFavorites: UIStackView {
    init(apps: [PortalApp], open: @escaping (PortalApp) -> Void) {
        super.init(frame: .zero)
        axis = .vertical
        spacing = 6
        isLayoutMarginsRelativeArrangement = true
        directionalLayoutMargins = .init(top: 10, leading: 8, bottom: 10, trailing: 8)
        for start in stride(from: 0, to: apps.count, by: 4) {
            let row = UIStackView()
            row.distribution = .fillEqually
            row.spacing = 3
            for app in apps.dropFirst(start).prefix(4) {
                var configuration = UIButton.Configuration.plain()
                configuration.title = app.name
                configuration.titleAlignment = .center
                configuration.titleLineBreakMode = .byWordWrapping
                configuration.image = UIImage(systemName: "square.grid.2x2")
                configuration.imagePlacement = .top
                configuration.imagePadding = 5
                configuration.baseForegroundColor = .label
                configuration.contentInsets = .init(top: 7, leading: 2, bottom: 7, trailing: 2)
                configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                    var attributes = attributes
                    attributes.font = .preferredFont(forTextStyle: .caption1)
                    return attributes
                }
                let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in
                    UISelectionFeedbackGenerator().selectionChanged()
                    open(app)
                })
                button.titleLabel?.numberOfLines = 2
                button.heightAnchor.constraint(greaterThanOrEqualToConstant: 58).isActive = true
                if let url = ServiceIconImage.resolve(app.iconUrl) {
                    Task { [weak button] in
                        guard let image = await ServiceIconImage.load(url), let button else { return }
                        let box = CGSize(width: 34, height: 34)
                        let scale = min(box.width / max(1, image.size.width), box.height / max(1, image.size.height))
                        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                        let rendered = UIGraphicsImageRenderer(size: box).image { _ in
                            image.draw(in: CGRect(x: (box.width - size.width) / 2, y: (box.height - size.height) / 2,
                                                  width: size.width, height: size.height))
                        }
                        button.configuration?.image = rendered.withRenderingMode(.alwaysOriginal)
                    }
                }
                row.addArrangedSubview(button)
            }
            for _ in row.arrangedSubviews.count..<4 { row.addArrangedSubview(UIView()) }
            addArrangedSubview(row)
        }
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    static func menu(count: Int, setCount: @escaping (Int) -> Void, edit: @escaping () -> Void,
                     all: @escaping () -> Void) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.title = "管理常用应用"
        configuration.image = UIImage(systemName: "ellipsis.circle")
        configuration.imagePadding = 8
        let button = UIButton(configuration: configuration)
        let sizes = [4, 8].map { option in
            UIAction(title: "\(option) 个常用应用", state: option == count ? .on : .off) { _ in setCount(option) }
        }
        button.menu = UIMenu(children: [
            UIMenu(title: "显示数量", options: .displayInline, children: sizes),
            UIAction(title: "编辑常用应用", image: UIImage(systemName: "star")) { _ in edit() },
            UIAction(title: "全部服务", image: UIImage(systemName: "square.grid.2x2")) { _ in all() }
        ])
        button.showsMenuAsPrimaryAction = true
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return button
    }
}

private final class CampusHomeNewsButton: UIControl {
    private let open: () -> Void

    init(item: NewsItem, data: Data?, open: @escaping () -> Void, loadThumbnail: @escaping () async -> Void) {
        self.open = open
        super.init(frame: .zero)
        let title = UILabel()
        title.text = item.title
        title.font = .preferredFont(forTextStyle: .subheadline)
        title.adjustsFontForContentSizeCategory = true
        title.numberOfLines = 2
        let details = UILabel()
        details.text = "\(item.category) · \(item.date)"
        details.font = .preferredFont(forTextStyle: .caption2)
        details.adjustsFontForContentSizeCategory = true
        details.textColor = .secondaryLabel
        details.numberOfLines = 0
        let labels = UIStackView(arrangedSubviews: [title, details])
        labels.axis = .vertical
        labels.spacing = 4

        let image = UIImageView(image: data.flatMap { UIImage(data: $0) })
        image.contentMode = image.image == nil ? .center : .scaleAspectFill
        image.backgroundColor = AppTheme.tintColor.withAlphaComponent(0.07)
        image.tintColor = .tertiaryLabel
        image.clipsToBounds = true
        image.layer.cornerRadius = 9
        if image.image == nil { image.image = UIImage(systemName: "newspaper") }
        let stack = UIStackView(arrangedSubviews: [labels, image])
        stack.spacing = 12
        stack.alignment = .center
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            image.widthAnchor.constraint(equalToConstant: 80),
            image.heightAnchor.constraint(equalToConstant: 58),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 17),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -17)
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = item.title
        accessibilityValue = details.text
        addTarget(self, action: #selector(activate), for: .touchUpInside)
        if data == nil { Task { await loadThumbnail() } }
    }

    required init?(coder: NSCoder) { nil }

    override var isHighlighted: Bool {
        didSet { backgroundColor = isHighlighted ? .tertiarySystemFill : .clear }
    }

    override func accessibilityActivate() -> Bool {
        activate()
        return true
    }

    @objc private func activate() {
        UISelectionFeedbackGenerator().selectionChanged()
        open()
    }
}
