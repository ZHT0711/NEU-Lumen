import Observation
import UIKit

/// 首页仪表盘：账户速览、今日课表、常用应用和校园资讯。
final class CampusHomeController: CampusListController {
    override var playsGenericActionSelectionFeedback: Bool { false }

    private let environment: AppEnvironment
    private let sceneState: CampusSceneState
    private let tabScrollActivity: TabBarScrollActivity
    private let select: (AppTab) -> Void
    private let courseDetails: @MainActor (CourseOccurrence) -> UIViewController
    private let showToday: @MainActor () -> Void
    private let tabBarRequest: @MainActor (Bool, UUID) -> Void
    private let favoritesGrid = CampusHomeFavoritesGrid()
    private var showsCampusData = false
    private var accountEpoch: UUID?
    private var renderedQuickCount = 4
    private var lastUnreadCount = 0
    private var refreshTask: Task<Void, Never>?
    private var clockTask: Task<Void, Never>?
    private var repo: PortalRepository { environment.repository }
    private var quickServiceCount: Int {
        get { UserDefaults.standard.object(forKey: "lumen.home.quickServiceCount") as? Int ?? 4 }
        set {
            UserDefaults.standard.set(newValue, forKey: "lumen.home.quickServiceCount")
            render()
        }
    }

    private var campusInk: UIColor { AppTheme.interactiveTint.resolvedColor(with: traitCollection) }

    private lazy var remindersButton = UIBarButtonItem(image: UIImage(systemName: "bell"),
        primaryAction: UIAction { [weak self] _ in
            self?.environment.pendingActivityURL = URL(string: "neulumen://activity/reminders")
        })
    private lazy var refreshButton: UIBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "arrow.clockwise"),
        primaryAction: UIAction { [weak self] _ in
            self?.startRefresh(force: true)
        })

    init(environment: AppEnvironment, sceneState: CampusSceneState, scrollActivity: TabBarScrollActivity,
         tabBarRequest: @escaping @MainActor (Bool, UUID) -> Void, select: @escaping (AppTab) -> Void,
         courseDetails: @escaping @MainActor (CourseOccurrence) -> UIViewController,
         showToday: @escaping @MainActor () -> Void) {
        self.environment = environment
        self.sceneState = sceneState
        self.tabScrollActivity = scrollActivity
        self.tabBarRequest = tabBarRequest
        self.select = select
        self.courseDetails = courseDetails
        self.showToday = showToday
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
        let titleLabel = UILabel()
        titleLabel.text = navigationItem.title
        titleLabel.font = AppTheme.font(.headline, weight: .semibold)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.adjustsFontSizeToFitWidth = true
        titleLabel.minimumScaleFactor = 0.8
        titleLabel.textAlignment = .center
        titleLabel.accessibilityTraits = .header
        titleLabel.isUserInteractionEnabled = true
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(openUniversityPortal))
        doubleTap.numberOfTapsRequired = 2
        titleLabel.addGestureRecognizer(doubleTap)
        titleLabel.accessibilityCustomActions = [UIAccessibilityCustomAction(name: "打开学校门户") { [weak self] _ in
            self?.openUniversityPortal()
            return self != nil
        }]
        navigationItem.titleView = titleLabel
        navigationItem.largeTitleDisplayMode = .never
        remindersButton.accessibilityLabel = "提醒与通知"
        refreshButton.accessibilityLabel = "刷新首页"
        navigationItem.rightBarButtonItems = [refreshButton, remindersButton]
        tableView.contentInset.bottom = 16
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (controller: CampusHomeController, _) in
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
        Task { @MainActor [weak self] in
            guard let self else { return }
            let next = HomeQuickServiceCount.normalized(self.quickServiceCount)
            guard next != self.renderedQuickCount else { return }
            self.render()
        }
    }

    private func observe() {
        let (epoch, sections, loading, count) = withObservationTracking {
            (environment.session.requestEpoch, self.sections(at: Date()), repo.homeState == .loading,
             environment.reminders.unreadCount)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        refreshButton.isEnabled = !loading
        let bellImage = UIImage(systemName: count > 0 ? "bell.badge.fill" : "bell")
        if let bellImage, (count > 0) != (lastUnreadCount > 0), !UIAccessibility.isReduceMotionEnabled {
            remindersButton.setSymbolImage(bellImage, contentTransition: .replace)
        } else {
            remindersButton.image = bellImage
        }
        lastUnreadCount = count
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

    private func deadlines(at date: Date) -> CampusListSection? {
        guard repo.hasCurrentLiveActivityAccount else { return nil }
        let epoch = environment.session.requestEpoch
        let summary = repo.assignmentOverview(at: date)
        let soon = summary.source.groups(at: date).soon
        guard !soon.isEmpty else { return nil }
        var rows: [CampusListRow] = []
        if let digest = repo.intelligenceDigest(for: .assignments) {
            rows.append(digestRow(title: "临期作业提醒", digest: digest))
        }
        rows += soon.prefix(2).map { item in
            .text(item.title, detail: summary.detail(item), icon: "checklist", hint: "定位到\(item.platform)作业",
                  action: { [weak self] in
                      guard let self, self.environment.session.requestEpoch == epoch else { return }
                      self.environment.pendingActivityURL = item.target.url
                  })
        }
        return CampusListSection(title: "72 小时内截止 · \(soon.count) 项", icon: "clock",
            footer: summary.caption, headerActionTitle: "全部待办", headerAction: { [weak self] in
                guard let self, self.environment.session.requestEpoch == epoch else { return }
                self.environment.pendingActivityURL = URL(string: "neulumen://activity/learning")
            }, rows: rows)
    }

    private func openCodePortal() { open(.web(repo.ecodeEntryURL)) }

    @objc private func openUniversityPortal() {
        guard navigationController?.topViewController === self, presentedViewController == nil,
              accountEpoch == environment.session.requestEpoch, let portal = URL(string: CampusPortalOrigin.base) else { return }
        open(.web(portal))
    }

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
        let week = Semester.displayWeekNumber(containing: date)
        let semester: String
        if week < 1 || week > Semester.totalWeeks { semester = "校园时光 · 假期中" }
        else { semester = Semester.isExamWeek(week) ? "第 \(week) 周 · 考试周" : "第 \(week) 教学周" }
        let calendarDate = date.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).month().day().weekday(.wide))
        let campus = repo.campus
        // During a transition both the outgoing and incoming cell can be visible.
        // Give each cell its own surface so mounting one never empties the other.
        let header: CampusListRow = .custom(plainBackground: true) { [weak self] in
            let card = CampusHomeHeader(
                openPortal: { [weak self] in self?.openCodePortal() },
                openCode: { [weak self] in self?.open(.ecode) }
            )
            card.update(campus: campus, greeting: greeting, date: calendarDate, semester: semester)
            return card
        }
        var sections = [CampusListSection(rows: [header])]
        if repo.usedOfflineFallback {
            sections.append(CampusListSection(rows: [
                .text("门户接口不可用，以下为离线演示数据", icon: "wifi.slash", tint: .systemOrange)
            ]))
        }
        sections.append(todaySection)
        if let deadlines = deadlines(at: date) { sections.append(deadlines) }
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
                    return .value(card.name, value: card.value, monospaced: true, action: { [weak self] in self?.open(.web(url)) })
                }
            }
            sections.append(CampusListSection(title: "校园数据", icon: "chart.bar.doc.horizontal", rows: rows))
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
        case .loading: rows.append(.custom { CampusSkeletonRow(caption: "正在读取今日课表…", lines: 2) })
        case .failed(let message): rows.append(.text("今日课表读取失败", detail: message, icon: "exclamationmark.triangle", tint: .systemOrange))
        case .partial(let message):
            rows.append(.text("课表未完整同步，以下可能为部分或上次结果", detail: message, icon: "exclamationmark.triangle", tint: .systemOrange))
        case .loaded: break
        }
        if timeline.isEmpty && status == .loaded {
            rows.append(.text("今天暂无已读取的课表安排", icon: "cup.and.saucer.fill"))
        }
        let epoch = environment.session.requestEpoch
        rows += timeline.map { occurrence in
            .custom { [weak self] in
                CampusHomeCourseRow(occurrence: occurrence) { [weak self] in
                    guard let self, self.environment.session.requestEpoch == epoch,
                          self.presentedViewController == nil else { return }
                    self.present(self.courseDetails(occurrence), animated: true)
                }
            }
        }
        return CampusListSection(
            title: "今日课表",
            icon: "clock",
            headerActionTitle: "查看课表",
            headerAction: { [weak self] in self?.showToday() },
            rows: rows
        )
    }

    private var quickAppsSection: CampusListSection {
        let count = HomeQuickServiceCount.normalized(quickServiceCount)
        renderedQuickCount = count
        let favorites = Array(repo.favorites.apps(in: repo.apps).prefix(count))
        var rows: [CampusListRow] = []
        if favorites.isEmpty {
            rows.append(.text("添加常用应用", icon: "plus", action: { [weak self] in self?.editFavorites() }))
        } else {
            favoritesGrid.update(apps: favorites) { [weak self] app in self?.open(app) }
            rows.append(.customView(favoritesGrid))
        }
        let sizes = [4, 8].map { option in
            UIAction(title: "\(option) 个常用应用", state: option == count ? .on : .off) { [weak self] _ in
                guard let self, HomeQuickServiceCount.normalized(self.quickServiceCount) != option else { return }
                self.quickServiceCount = option
                UISelectionFeedbackGenerator.campusSelection(in: self.view).selectionChanged()
            }
        }
        let menu = UIMenu(children: [
            UIMenu(title: "显示数量", options: .displayInline, children: sizes),
            UIAction(title: "编辑常用应用", image: UIImage(systemName: "star")) { [weak self] _ in self?.editFavorites() },
            UIAction(title: "全部服务", image: UIImage(systemName: "square.grid.2x2")) { [weak self] _ in self?.select(.services) }
        ])
        return CampusListSection(
            title: "常用应用",
            icon: "square.grid.2x2",
            headerSymbol: "ellipsis",
            headerMenu: menu,
            rows: rows
        )
    }

    private var todosSection: CampusListSection {
        let rows: [CampusListRow] = repo.todos.prefix(2).map { todo in
            .custom { [weak self] in
                CampusHomeTodoRow(todo: todo) { [weak self] in self?.openWeb(todo.url) }
            }
        }
        return CampusListSection(
            title: "办事动态",
            icon: "checklist",
            headerActionTitle: "全部",
            headerAction: { [weak self] in self?.open(.nativeService(.affairs)) },
            rows: rows
        )
    }

    private var newsSection: CampusListSection {
        var rows: [CampusListRow] = []
        if let digest = repo.intelligenceDigest(for: .news) {
            rows.append(digestRow(title: "要闻速览", digest: digest))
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
        return CampusListSection(
            title: "校园资讯",
            icon: "newspaper",
            headerActionTitle: "更多",
            headerAction: { [weak self] in self?.open(.nativeService(.news)) },
            rows: rows
        )
    }

    private func digestRow(title: String, digest: CampusIntelligenceStore.Digest) -> CampusListRow {
        .custom {
            CampusHomeDigestView(title: title, text: digest.text,
                                 caption: digest.caption + " · Apple 智能生成，请以原始信息为准")
        }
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

/// 还原原版 SwiftUI 首页顶部品牌问候卡（26pt 连续圆角、柔和斜向底纹、书法字标与校训留白）。
private final class CampusHomeCardSurface: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }
    var gradient: CAGradientLayer { layer as! CAGradientLayer }
}

private final class CampusHomeHeader: UIView {
    private let shadowContainer = UIView()
    private let cardSurface = CampusHomeCardSurface()
    private let borderLayer = CALayer()
    private let landmark = CAShapeLayer()
    private let emblemView = UIImageView()
    private let calligraphyView = UIImageView()
    private let englishLabel = UILabel()
    private let foundingLabel = UILabel()
    private let headlineLabel = UILabel()
    private let dateLabel = UILabel()
    private let semesterLabel = UILabel()
    private let mottoView = UIImageView()
    private var currentCampus: Campus = .nanhu
    private let openPortal: () -> Void
    private let openCode: () -> Void

    init(openPortal: @escaping () -> Void, openCode: @escaping () -> Void) {
        self.openPortal = openPortal
        self.openCode = openCode
        super.init(frame: .zero)
        backgroundColor = .clear

        shadowContainer.backgroundColor = .clear
        shadowContainer.layer.shadowColor = AppTheme.accentDeepColor.cgColor
        shadowContainer.layer.shadowOffset = CGSize(width: 0, height: 4)
        shadowContainer.layer.shadowRadius = 12
        shadowContainer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(shadowContainer)

        cardSurface.layer.cornerRadius = 26
        cardSurface.layer.cornerCurve = .continuous
        cardSurface.clipsToBounds = true
        cardSurface.translatesAutoresizingMaskIntoConstraints = false
        shadowContainer.addSubview(cardSurface)

        cardSurface.gradient.startPoint = CGPoint(x: 0, y: 0)
        cardSurface.gradient.endPoint = CGPoint(x: 1, y: 1)
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (header: CampusHomeHeader, _) in
            header.applyPalette()
        }

        landmark.fillColor = UIColor.clear.cgColor
        landmark.lineCap = .round
        landmark.lineJoin = .round
        landmark.lineWidth = 1.15
        cardSurface.layer.addSublayer(landmark)

        borderLayer.cornerRadius = 26
        borderLayer.cornerCurve = .continuous
        borderLayer.borderWidth = 0.65
        cardSurface.layer.addSublayer(borderLayer)

        emblemView.image = UIImage(named: "NEUEmblemDark")?.withRenderingMode(.alwaysTemplate)
        emblemView.contentMode = .scaleAspectFit
        emblemView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            emblemView.widthAnchor.constraint(equalToConstant: 42),
            emblemView.heightAnchor.constraint(equalToConstant: 42)
        ])

        // Exact NEUCalligraphy proportions from NEUCalligraphy.swift: width = 88, scale = 88 / 215
        let wordWidth: CGFloat = 88
        let scale = wordWidth / 215.0
        let wordHeight = 83.0 * scale
        let wordmark = UIView()
        wordmark.clipsToBounds = true
        wordmark.translatesAutoresizingMaskIntoConstraints = false
        calligraphyView.image = UIImage(named: "NEULogo")?.withRenderingMode(.alwaysTemplate)
        calligraphyView.translatesAutoresizingMaskIntoConstraints = false
        wordmark.addSubview(calligraphyView)
        NSLayoutConstraint.activate([
            wordmark.widthAnchor.constraint(equalToConstant: wordWidth),
            wordmark.heightAnchor.constraint(equalToConstant: wordHeight),
            calligraphyView.widthAnchor.constraint(equalToConstant: 309.0 * scale),
            calligraphyView.heightAnchor.constraint(equalToConstant: wordHeight),
            calligraphyView.leadingAnchor.constraint(equalTo: wordmark.leadingAnchor, constant: -94.0 * scale),
            calligraphyView.topAnchor.constraint(equalTo: wordmark.topAnchor)
        ])

        englishLabel.numberOfLines = 1
        englishLabel.adjustsFontSizeToFitWidth = true
        englishLabel.minimumScaleFactor = 0.7

        let names = UIStackView(arrangedSubviews: [wordmark, englishLabel])
        names.axis = .vertical
        names.alignment = .leading
        names.spacing = 3

        foundingLabel.text = "1923"
        foundingLabel.font = AppTheme.font(size: 15, relativeTo: .subheadline, weight: .light, design: .serif, monospacedDigits: true)
        foundingLabel.adjustsFontForContentSizeCategory = true
        foundingLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let brand = UIStackView(arrangedSubviews: [emblemView, names, UIView(), foundingLabel])
        brand.spacing = 10
        brand.alignment = .center

        headlineLabel.font = AppTheme.font(.title3, weight: .bold)
        headlineLabel.adjustsFontForContentSizeCategory = true
        headlineLabel.numberOfLines = 0

        dateLabel.font = AppTheme.font(.caption1, weight: .medium)
        dateLabel.adjustsFontForContentSizeCategory = true
        dateLabel.textColor = .label
        dateLabel.numberOfLines = 1

        semesterLabel.font = AppTheme.font(.caption2, weight: .regular)
        semesterLabel.adjustsFontForContentSizeCategory = true
        semesterLabel.textColor = .secondaryLabel
        semesterLabel.numberOfLines = 1

        let dates = UIStackView(arrangedSubviews: [dateLabel, semesterLabel])
        dates.axis = .vertical
        dates.alignment = .leading
        dates.spacing = 5

        mottoView.image = UIImage(named: "NEUMotto")?.withRenderingMode(.alwaysTemplate)
        mottoView.contentMode = .scaleAspectFit
        mottoView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            mottoView.widthAnchor.constraint(equalToConstant: 112),
            mottoView.heightAnchor.constraint(equalToConstant: 27)
        ])

        let bottomRow = UIStackView(arrangedSubviews: [dates, UIView(), mottoView])
        bottomRow.alignment = .bottom
        bottomRow.spacing = 12

        let stack = UIStackView(arrangedSubviews: [brand, headlineLabel, bottomRow])
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        cardSurface.addSubview(stack)

        NSLayoutConstraint.activate([
            shadowContainer.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            shadowContainer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            shadowContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            shadowContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            cardSurface.topAnchor.constraint(equalTo: shadowContainer.topAnchor),
            cardSurface.bottomAnchor.constraint(equalTo: shadowContainer.bottomAnchor),
            cardSurface.leadingAnchor.constraint(equalTo: shadowContainer.leadingAnchor),
            cardSurface.trailingAnchor.constraint(equalTo: shadowContainer.trailingAnchor),
            stack.topAnchor.constraint(equalTo: cardSurface.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: cardSurface.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: cardSurface.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: cardSurface.trailingAnchor, constant: -20)
        ])

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(longPressed))
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.require(toFail: longPress)
        addGestureRecognizer(longPress)
        addGestureRecognizer(tap)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityHint = "单击打开学校页面，长按打开原生校园码"
        accessibilityIdentifier = "home.ecode"
        accessibilityCustomActions = [UIAccessibilityCustomAction(name: "原生e码通") { [weak self] _ in
            self?.openCode()
            return self != nil
        }]
    }

    required init?(coder: NSCoder) { nil }

    func update(campus: Campus, greeting: String, date: String, semester: String) {
        currentCampus = campus
        headlineLabel.text = greeting
        dateLabel.text = date
        semesterLabel.text = semester
        accessibilityLabel = "东北大学，\(campus.title)，e码通"
        accessibilityValue = [greeting, date, semester].joined(separator: "，")
        applyPalette()
        setNeedsLayout()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { applyPalette() }
    }

    private func applyPalette() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let ink = AppTheme.interactiveTint.resolvedColor(with: traitCollection)
        let dark = traitCollection.userInterfaceStyle == .dark
        let highContrast = traitCollection.accessibilityContrast == .high
        let colors = AppTheme.brandCardColors(for: traitCollection)
        cardSurface.backgroundColor = UIColor(cgColor: colors[1])
        cardSurface.gradient.colors = colors
        borderLayer.borderColor = ink.withAlphaComponent(dark ? (highContrast ? 0.36 : 0.24) : (highContrast ? 0.24 : 0.14)).cgColor
        shadowContainer.layer.shadowOpacity = dark ? 0 : 0.055
        landmark.strokeColor = ink.withAlphaComponent(dark ? 0.20 : 0.14).cgColor

        emblemView.tintColor = ink
        calligraphyView.tintColor = ink
        foundingLabel.textColor = ink.withAlphaComponent(dark ? 0.36 : 0.38)
        englishLabel.attributedText = NSAttributedString(
            string: "NORTHEASTERN UNIVERSITY",
            attributes: [
                .font: UIFont.systemFont(ofSize: 6.2, weight: .semibold),
                .foregroundColor: ink,
                .kern: 0.5
            ]
        )
        mottoView.tintColor = ink.withAlphaComponent(0.76)

    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let b = cardSurface.bounds
        borderLayer.frame = b
        shadowContainer.layer.shadowPath = UIBezierPath(roundedRect: shadowContainer.bounds, cornerRadius: 26).cgPath
        let art = CGRect(
            x: 0,
            y: 0,
            width: b.width * (currentCampus == .hunnan ? 0.84 : 0.78),
            height: b.height * 0.85
        )
        landmark.frame = art.offsetBy(
            dx: b.width * (currentCampus == .hunnan ? 0.15 : 0.31),
            dy: b.height * 0.25
        )
        landmark.path = CampusLandmarkArt(campus: currentCampus).cgPath(in: art)
        CATransaction.commit()
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        setPressed(true)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        setPressed(false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        setPressed(false)
    }

    private func setPressed(_ pressed: Bool) {
        let scale: CGFloat = pressed ? 0.985 : 1
        let alpha: CGFloat = pressed ? 0.90 : 1
        if UIAccessibility.isReduceMotionEnabled {
            cardSurface.alpha = alpha
        } else {
            UIView.animate(withDuration: 0.15, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.shadowContainer.transform = CGAffineTransform(scaleX: scale, y: scale)
                self.cardSurface.alpha = alpha
            }
        }
    }

    override func accessibilityActivate() -> Bool {
        tapped()
        return true
    }

    @objc private func tapped() {
        openPortal()
    }

    @objc private func longPressed(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        openCode()
    }
}

private final class CampusHomeCourseRow: UIControl {
    private let action: () -> Void

    init(occurrence: CourseOccurrence, action: @escaping () -> Void) {
        self.action = action
        super.init(frame: .zero)
        let slot = occurrence.slot
        let isExam = slot.kind == "exam"
        let accent = isExam ? UIColor.systemRed : UIColor(AppTheme.courseColor(for: slot.name))

        let startLabel = UILabel()
        startLabel.text = TimetableClock.hm(slot.startMinutes)
        startLabel.font = AppTheme.font(.caption1, weight: .medium, monospacedDigits: true)
        startLabel.adjustsFontForContentSizeCategory = true
        startLabel.textColor = .label

        let endLabel = UILabel()
        endLabel.text = TimetableClock.hm(slot.endMinutes)
        endLabel.font = AppTheme.font(.caption2, weight: .regular, monospacedDigits: true)
        endLabel.adjustsFontForContentSizeCategory = true
        endLabel.textColor = .secondaryLabel

        let times = UIStackView(arrangedSubviews: [startLabel, endLabel])
        times.axis = .vertical
        times.alignment = .center
        times.spacing = 2
        times.widthAnchor.constraint(equalToConstant: 46).isActive = true

        let bar = UIView()
        bar.backgroundColor = accent
        bar.layer.cornerRadius = 2
        bar.layer.cornerCurve = .continuous
        bar.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            bar.widthAnchor.constraint(equalToConstant: 4),
            bar.heightAnchor.constraint(equalToConstant: 36)
        ])

        let titleLabel = UILabel()
        titleLabel.text = slot.name
        titleLabel.font = AppTheme.font(.subheadline, weight: .bold)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 1

        var titleItems: [UIView] = [titleLabel]
        if isExam {
            let examTag = UILabel()
            examTag.text = "  考试  "
            examTag.font = AppTheme.font(.caption2, weight: .semibold)
            examTag.textColor = .systemRed
            examTag.backgroundColor = UIColor.systemRed.withAlphaComponent(0.12)
            examTag.layer.cornerRadius = 6
            examTag.layer.cornerCurve = .continuous
            examTag.clipsToBounds = true
            examTag.heightAnchor.constraint(greaterThanOrEqualToConstant: 17).isActive = true
            examTag.setContentCompressionResistancePriority(.required, for: .horizontal)
            titleItems.append(examTag)
        }
        if occurrence.isOngoing {
            let ongoingPill = UILabel()
            ongoingPill.text = "  ● 进行中  "
            ongoingPill.font = .systemFont(ofSize: 9.5, weight: .bold)
            ongoingPill.textColor = .white
            ongoingPill.backgroundColor = .systemGreen
            ongoingPill.layer.cornerRadius = 8
            ongoingPill.layer.cornerCurve = .continuous
            ongoingPill.clipsToBounds = true
            ongoingPill.heightAnchor.constraint(equalToConstant: 17).isActive = true
            ongoingPill.setContentCompressionResistancePriority(.required, for: .horizontal)
            titleItems.append(ongoingPill)
        }
        titleItems.append(UIView())

        let titleRow = UIStackView(arrangedSubviews: titleItems)
        titleRow.alignment = .center
        titleRow.spacing = 6

        let roomLabel = UILabel()
        roomLabel.text = slot.room.isEmpty ? "教室待定" : slot.room
        roomLabel.font = AppTheme.font(.caption1, weight: .regular)
        roomLabel.adjustsFontForContentSizeCategory = true
        roomLabel.textColor = .secondaryLabel
        roomLabel.numberOfLines = 1

        let info = UIStackView(arrangedSubviews: [titleRow, roomLabel])
        info.axis = .vertical
        info.spacing = 3

        let row = UIStackView(arrangedSubviews: [times, bar, info])
        row.alignment = .center
        row.spacing = 12
        row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14)
        ])

        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = slot.name
        accessibilityHint = "打开安排详情"
        accessibilityValue = [
            "\(TimetableClock.hm(slot.startMinutes))–\(TimetableClock.hm(slot.endMinutes))",
            slot.room,
            isExam ? "考试" : "",
            occurrence.isOngoing ? "进行中" : ""
        ].filter { !$0.isEmpty }.joined(separator: "，")
        addTarget(self, action: #selector(trigger), for: .touchUpInside)
    }

    required init?(coder: NSCoder) { nil }

    override var isHighlighted: Bool {
        didSet { backgroundColor = isHighlighted ? .tertiarySystemFill : .clear }
    }

    override func accessibilityActivate() -> Bool {
        trigger()
        return true
    }

    @objc private func trigger() {
        action()
    }
}

private final class CampusHomeTodoRow: UIControl {
    private let open: () -> Void

    init(todo: TodoItem, open: @escaping () -> Void) {
        self.open = open
        super.init(frame: .zero)

        let title = UILabel()
        title.text = todo.title
        title.font = AppTheme.font(.subheadline, weight: .semibold)
        title.adjustsFontForContentSizeCategory = true
        title.numberOfLines = 1

        let percent = UILabel()
        percent.text = "\(todo.percent)%"
        percent.font = AppTheme.font(.caption1, weight: .bold, design: .rounded, monospacedDigits: true)
        percent.textColor = AppTheme.interactiveTint
        percent.setContentCompressionResistancePriority(.required, for: .horizontal)

        let topRow = UIStackView(arrangedSubviews: [title, UIView(), percent])
        topRow.alignment = .center
        topRow.spacing = 8

        let progress = UIProgressView(progressViewStyle: .default)
        progress.progress = Float(min(100, max(0, todo.percent))) / 100.0
        progress.progressTintColor = AppTheme.interactiveTint
        progress.trackTintColor = .tertiarySystemFill

        let detail = UILabel()
        detail.text = [todo.instance, todo.node].filter { !$0.isEmpty }.joined(separator: " · ")
        detail.font = AppTheme.font(.caption2, weight: .regular)
        detail.adjustsFontForContentSizeCategory = true
        detail.textColor = .secondaryLabel
        detail.numberOfLines = 1

        let stack = UIStackView(arrangedSubviews: [topRow, progress, detail])
        stack.axis = .vertical
        stack.spacing = 6
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 11),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -11),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16)
        ])

        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = todo.title
        accessibilityValue = "\(todo.node)，\(todo.percent)%"
        addTarget(self, action: #selector(activate), for: .touchUpInside)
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
        open()
    }
}

private final class CampusHomeDigestView: UIView {
    private let washView = UIView()
    private let accentBar = UIView()
    private let accentGradient = CAGradientLayer()
    private let aiChip = UILabel()

    init(title: String, text: String, caption: String) {
        super.init(frame: .zero)

        washView.isUserInteractionEnabled = false
        washView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(washView)

        accentBar.layer.cornerRadius = 1.5
        accentBar.layer.cornerCurve = .continuous
        accentBar.clipsToBounds = true
        accentBar.translatesAutoresizingMaskIntoConstraints = false
        accentGradient.colors = [UIColor.systemIndigo.cgColor, AppTheme.tintColor.cgColor]
        accentGradient.startPoint = CGPoint(x: 0.5, y: 0)
        accentGradient.endPoint = CGPoint(x: 0.5, y: 1)
        accentBar.layer.addSublayer(accentGradient)
        addSubview(accentBar)

        let sparkle = UIImageView(image: UIImage(systemName: "sparkles",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)))
        sparkle.tintColor = AppTheme.interactiveTint
        sparkle.contentMode = .scaleAspectFit
        sparkle.widthAnchor.constraint(equalToConstant: 16).isActive = true

        let heading = UILabel()
        heading.text = title
        heading.font = AppTheme.font(.subheadline, weight: .semibold)
        heading.adjustsFontForContentSizeCategory = true
        heading.textColor = AppTheme.interactiveTint

        aiChip.text = "  智能速览  "
        aiChip.font = AppTheme.font(.caption2, weight: .semibold)
        aiChip.adjustsFontForContentSizeCategory = true
        aiChip.textColor = AppTheme.interactiveTint
        aiChip.layer.cornerRadius = 7
        aiChip.layer.cornerCurve = .continuous
        aiChip.clipsToBounds = true
        aiChip.heightAnchor.constraint(greaterThanOrEqualToConstant: 18).isActive = true
        aiChip.setContentCompressionResistancePriority(.required, for: .horizontal)

        let headerRow = UIStackView(arrangedSubviews: [sparkle, heading, UIView(), aiChip])
        headerRow.alignment = .center
        headerRow.spacing = 6

        let body = UILabel()
        body.text = text
        body.font = AppTheme.font(.subheadline, weight: .regular)
        body.adjustsFontForContentSizeCategory = true
        body.textColor = .label
        body.numberOfLines = 0

        let foot = UILabel()
        foot.text = caption
        foot.font = AppTheme.font(.caption2, weight: .regular)
        foot.adjustsFontForContentSizeCategory = true
        foot.textColor = .secondaryLabel
        foot.numberOfLines = 0

        let stack = UIStackView(arrangedSubviews: [headerRow, body, foot])
        stack.axis = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            washView.topAnchor.constraint(equalTo: topAnchor),
            washView.bottomAnchor.constraint(equalTo: bottomAnchor),
            washView.leadingAnchor.constraint(equalTo: leadingAnchor),
            washView.trailingAnchor.constraint(equalTo: trailingAnchor),
            accentBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            accentBar.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            accentBar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
            accentBar.widthAnchor.constraint(equalToConstant: 3),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
            stack.leadingAnchor.constraint(equalTo: accentBar.trailingAnchor, constant: 11),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16)
        ])
        isAccessibilityElement = true
        accessibilityLabel = title + "：" + text
        accessibilityValue = caption
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: CampusHomeDigestView, _) in
            view.updateAppearance()
        }
        updateAppearance()
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        accentGradient.frame = accentBar.bounds
        CATransaction.commit()
    }

    private func updateAppearance() {
        let dark = traitCollection.userInterfaceStyle == .dark
        washView.backgroundColor = AppTheme.interactiveTint.withAlphaComponent(dark ? 0.11 : 0.05)
        aiChip.backgroundColor = AppTheme.interactiveTint.withAlphaComponent(dark ? 0.22 : 0.11)
        accentGradient.colors = [
            (dark ? UIColor(red: 0.62, green: 0.60, blue: 0.98, alpha: 1) : UIColor.systemIndigo).cgColor,
            AppTheme.interactiveTint.resolvedColor(with: traitCollection).cgColor
        ]
    }
}

private final class CampusHomeFavoritesGrid: UIStackView {
    private var tiles: [FavoriteAppTile] = []
    private var currentIDs: [String] = []
    private var onOpen: ((PortalApp) -> Void)?

    init() {
        super.init(frame: .zero)
        axis = .vertical
        spacing = 12
        isLayoutMarginsRelativeArrangement = true
        directionalLayoutMargins = .init(top: 14, leading: 10, bottom: 14, trailing: 10)
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(apps: [PortalApp], open: @escaping (PortalApp) -> Void) {
        onOpen = open
        let ids = apps.map { "\($0.id)|\($0.name)|\($0.iconUrl)" }
        guard ids != currentIDs else { return }
        currentIDs = ids

        while tiles.count < apps.count {
            tiles.append(FavoriteAppTile())
        }
        arrangedSubviews.forEach { removeArrangedSubview($0); $0.removeFromSuperview() }

        for start in stride(from: 0, to: apps.count, by: 4) {
            let row = UIStackView()
            row.distribution = .fillEqually
            row.alignment = .top
            row.spacing = 8
            let slice = apps.dropFirst(start).prefix(4)
            for (offset, app) in slice.enumerated() {
                let tile = tiles[start + offset]
                tile.configure(app: app) { [weak self] in self?.onOpen?(app) }
                row.addArrangedSubview(tile)
            }
            for _ in row.arrangedSubviews.count..<4 {
                row.addArrangedSubview(UIView())
            }
            addArrangedSubview(row)
        }
    }
}

private final class FavoriteAppTile: UIControl {
    private let iconBadge = CampusAppIconBadge(size: 44)
    private let nameLabel = UILabel()
    private var onTap: (() -> Void)?

    init() {
        super.init(frame: .zero)
        nameLabel.font = AppTheme.font(.caption1, weight: .medium)
        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.textColor = .label
        nameLabel.textAlignment = .center
        nameLabel.numberOfLines = 2

        let stack = UIStackView(arrangedSubviews: [iconBadge, nameLabel])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 7
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 76),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -2),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2)
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
        addTarget(self, action: #selector(activate), for: .touchUpInside)
    }

    required init?(coder: NSCoder) { nil }

    func configure(app: PortalApp, action: @escaping () -> Void) {
        onTap = action
        nameLabel.text = app.name
        accessibilityLabel = app.name
        iconBadge.configure(app: app)
    }

    override var isHighlighted: Bool {
        didSet {
            let scale: CGFloat = isHighlighted ? 0.96 : 1
            let alpha: CGFloat = isHighlighted ? 0.80 : 1
            if UIAccessibility.isReduceMotionEnabled {
                self.alpha = alpha
            } else {
                UIView.animate(withDuration: 0.14, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                    self.transform = CGAffineTransform(scaleX: scale, y: scale)
                    self.alpha = alpha
                }
            }
        }
    }

    override func accessibilityActivate() -> Bool {
        activate()
        return true
    }

    @objc private func activate() {
        onTap?()
    }
}

private final class CampusHomeNewsButton: UIControl {
    private let open: () -> Void

    init(item: NewsItem, data: Data?, open: @escaping () -> Void, loadThumbnail: @escaping () async -> Void) {
        self.open = open
        super.init(frame: .zero)
        let title = UILabel()
        title.text = item.title
        title.font = AppTheme.font(.footnote, weight: .semibold)
        title.adjustsFontForContentSizeCategory = true
        title.numberOfLines = 2

        let details = UILabel()
        details.text = [item.category, item.date].filter { !$0.isEmpty }.joined(separator: " · ")
        details.font = AppTheme.font(.caption2, weight: .regular)
        details.adjustsFontForContentSizeCategory = true
        details.textColor = .secondaryLabel
        details.numberOfLines = 1

        let labels = UIStackView(arrangedSubviews: [title, details])
        labels.axis = .vertical
        labels.spacing = 4

        let decoded = data.flatMap { $0.isEmpty ? nil : UIImage(data: $0) }
        let image = UIImageView(image: decoded)
        image.contentMode = decoded == nil ? .center : .scaleAspectFill
        image.backgroundColor = AppTheme.interactiveTint.withAlphaComponent(0.06)
        image.tintColor = AppTheme.interactiveTint.withAlphaComponent(0.50)
        image.clipsToBounds = true
        image.layer.cornerRadius = 10
        image.layer.cornerCurve = .continuous
        if decoded == nil {
            image.image = UIImage(systemName: "newspaper",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium))
        }
        let stack = UIStackView(arrangedSubviews: [labels, image])
        stack.spacing = 12
        stack.alignment = .center
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            image.widthAnchor.constraint(equalToConstant: 88),
            image.heightAnchor.constraint(equalToConstant: 64),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14)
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
        open()
    }
}
