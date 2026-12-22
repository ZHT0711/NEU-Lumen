import SwiftUI
import Observation
import UIKit

@MainActor @Observable
final class IndoorNavigationStore {
    private(set) var catalog: IndoorCatalog?
    private(set) var campus = "south"
    private(set) var buildingID = ""
    private(set) var startID = ""
    private(set) var endID = ""
    var preference = IndoorRoutePreference.shortest {
        didSet { if preference != oldValue { clearRoute() } }
    }
    private(set) var route: IndoorRoute?
    private(set) var loading = false
    private(set) var error: String?
    private var course: IndoorCatalog.CourseDestination?
    private var request = UUID()
    private var prepared = false
    private let client = PathlyClient.shared
    private let defaults = UserDefaults.standard
    var buildings: [IndoorBuilding] { catalog?.buildings.filter { $0.campus == campus } ?? [] }
    var building: IndoorBuilding? { buildings.first { $0.id == buildingID } }
    var start: IndoorRoom? { building?.room(startID) }
    var end: IndoorRoom? { building?.room(endID) }
    var selectionKey: String { [buildingID, startID, endID, preference.rawValue].joined(separator: "|") }
    var canSearch: Bool { building != nil && start != nil && end != nil && startID != endID }

    func prepare(destination: String, campus: String) {
        guard !prepared else { return }
        do {
            let loaded = try IndoorCatalog.bundled()
            catalog = loaded
            course = loaded.courseDestination(destination, campus: campus)
            self.campus = course?.campus ?? campus
            let saved = defaults.string(forKey: "lumen.pathly.building." + self.campus)
            let named = buildings.first { $0.id == course?.buildingID }
            if let selected = named ?? buildings.first(where: { $0.id == saved }) ?? buildings.first { selectBuilding(selected.id) }
            prepared = true
        } catch { self.error = IndoorNavigationError.catalog.localizedDescription }
    }
    func selectCampus(_ value: String) {
        guard campus != value else { return }
        campus = value
        let saved = defaults.string(forKey: "lumen.pathly.building." + campus)
        selectBuilding(buildings.first(where: { $0.id == saved })?.id ?? buildings.first?.id ?? "")
    }
    func start(at entrance: CampusEntrance) {
        guard let target = catalog?.buildings.first(where: { $0.id == entrance.buildingID }),
              let gate = target.gates.first(where: { $0.id == entrance.gateID }) else { return }
        campus = target.campus
        selectBuilding(target.id)
        select(gate, forStart: true)
        if !endID.isEmpty { clearRoute(); endID = "" }
    }
    func selectBuilding(_ value: String) {
        guard buildingID != value, let building = buildings.first(where: { $0.id == value }) else { return }
        clearRoute()
        buildingID = value; startID = ""; endID = ""
        defaults.set(building.id, forKey: "lumen.pathly.building." + campus)
        let savedStart = defaults.string(forKey: "lumen.pathly.start." + building.id) ?? ""
        let savedEnd = defaults.string(forKey: "lumen.pathly.end." + building.id) ?? ""
        if building.room(savedStart) != nil { startID = savedStart }
        if let course {
            if course.buildingID == building.id { endID = course.roomID ?? "" }
        } else if building.room(savedEnd) != nil { endID = savedEnd }
    }
    func select(_ room: IndoorRoom, forStart: Bool) {
        guard (forStart ? startID : endID) != room.id, building?.room(room.id) != nil else { return }
        clearRoute()
        if forStart { startID = room.id } else { endID = room.id }
    }
    func swap() { let previous = startID; startID = endID; endID = previous; clearRoute() }
    func cancel() { request = UUID(); loading = false }
    func clearRoute() { cancel(); route = nil; error = nil }
    func search() async {
        guard !Task.isCancelled else { return }
        guard let building, canSearch else { error = IndoorNavigationError.endpoints.localizedDescription; return }
        let token = UUID(); request = token
        let start = startID, end = endID, selected = preference
        loading = true; error = nil; route = nil
        defer { if request == token { loading = false } }
        do {
            let result = try await client.route(building: building, start: start, end: end, preference: selected)
            guard request == token, !Task.isCancelled else { return }
            route = result
            defaults.set(start, forKey: "lumen.pathly.start." + building.id)
            defaults.set(end, forKey: "lumen.pathly.end." + building.id)
        } catch {
            guard request == token, !Task.isCancelled else { return }
            self.error = (error as? IndoorNavigationError)?.localizedDescription ?? IndoorNavigationError.unavailable.localizedDescription
        }
    }
}

struct IndoorNavigationView: View {
    var destination = ""
    var entrance: CampusEntrance?
    @Environment(AppEnvironment.self) private var environment
    @State private var showJourney = false

    var body: some View {
        IndoorNavigationPage(environment: environment, destination: destination, entrance: entrance) { showJourney = true }
            .navigationTitle("楼内导航")
            .navigationBarTitleDisplayMode(.inline)
            .hidesCampusTabBar()
            .navigationDestination(isPresented: $showJourney) { CampusJourneyView(destination: destination) }
    }
}

private struct IndoorNavigationPage: UIViewControllerRepresentable {
    let environment: AppEnvironment
    let destination: String
    let entrance: CampusEntrance?
    let openJourney: () -> Void

    func makeUIViewController(context: Context) -> IndoorNavigationController {
        IndoorNavigationController(environment: environment, destination: destination, entrance: entrance, openJourney: openJourney)
    }

    func updateUIViewController(_ controller: IndoorNavigationController, context: Context) {
        controller.openJourney = openJourney
    }
}

final class IndoorNavigationController: CampusListController {
    private let environment: AppEnvironment
    private let destination: String
    private let entrance: CampusEntrance?
    private let store = IndoorNavigationStore()
    private var searchTask: Task<Void, Never>?
    private var routeSectionIndex: Int?
    private var showedRoute = false
    var openJourney: () -> Void

    init(environment: AppEnvironment, destination: String = "", entrance: CampusEntrance? = nil, openJourney: @escaping () -> Void) {
        self.environment = environment
        self.destination = destination
        self.entrance = entrance
        self.openJourney = openJourney
        super.init()
    }

    required init?(coder: NSCoder) { nil }

    deinit { searchTask?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.title = "楼内导航"
        navigationItem.largeTitleDisplayMode = .never
        store.prepare(destination: destination, campus: environment.repository.campus == .hunnan ? "south" : "main")
        if let entrance { store.start(at: entrance) }
        observe()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        searchTask?.cancel()
        store.cancel()
    }

    private func observe() {
        let sections = withObservationTracking { makeSections() } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        apply(sections: sections, refresh: nil, scrollActivity: nil)
        if let index = routeSectionIndex, !showedRoute, viewIfLoaded?.window != nil {
            tableView.scrollToRow(at: IndexPath(row: 0, section: index), at: .top, animated: true)
        }
        showedRoute = routeSectionIndex != nil
    }

    private func makeSections() -> [CampusListSection] {
        var sections: [CampusListSection] = []
        if !destination.isEmpty { sections.append(CampusListSection(title: "课程地点", rows: [.text(destination)])) }
        let campus = store.campus
        let buildings = store.buildings
        let building = store.building
        sections.append(CampusListSection(title: "校区与教学楼", rows: [
            .custom { [weak self] in self?.campusControl(campus) ?? UIView() },
            .menu("教学楼", icon: "building.2", value: building?.name ?? "请选择",
                  options: buildings.map { ($0.id, $0.name) }, selectedID: building?.id ?? "") { [weak self] id in
                self?.updateSelection { $0.selectBuilding(id) }
            }
        ]))
        let canSwap = store.start != nil || store.end != nil
        let swap: (() -> Void)? = canSwap ? { [weak self] in
            self?.updateSelection { $0.swap() }
        } : nil
        var points = [pointRow(forStart: true), pointRow(forStart: false),
                      .text("交换起终点", icon: "arrow.up.arrow.down", action: swap)]
        if store.start != nil, store.startID == store.endID {
            points.append(.text("起点与终点相同，请调整一个地点。"))
        }
        sections.append(CampusListSection(title: "起点与终点", rows: points))

        let preference = store.preference
        let start: (() -> Void)? = store.canSearch && !store.loading ? { [weak self] in self?.startSearch() } : nil
        var actions: [CampusListRow] = [
            .custom { [weak self] in self?.preferenceControl(preference) ?? UIView() },
            .text(store.loading ? "正在规划路线…" : "规划楼内路线", icon: "figure.walk", action: start)
        ]
        if let error = store.error { actions.append(.text(error, icon: "exclamationmark.triangle", tint: .systemOrange)) }
        sections.append(CampusListSection(title: "路线偏好", footer: "请选择你所在的起点。楼层图和寻路服务由 Pathly 提供。", rows: actions))

        routeSectionIndex = nil
        if let route = store.route {
            let first = route.steps.first { !$0.isVertical }?.id
            let last = route.steps.last { !$0.isVertical }?.id
            var rows: [CampusListRow] = [route.modelRow(from: self)]
            if route.usesElevator {
                rows.append(.text("路线包含电梯，高峰时可改选“避开电梯”重新规划。", icon: "arrow.up.arrow.down.square"))
            }
            rows += route.steps.map { step in
                if step.isVertical {
                    return .text(step.title, icon: step.elevator ? "arrow.up.arrow.down.square" : "stairs")
                }
                return .custom { [weak self] in
                    IndoorRouteCardView(step: step, first: first == step.id, last: last == step.id) { [weak self] image in
                        self?.present(IndoorMapDisplayController.navigation(title: step.title, source: .rendered(image)), animated: true)
                    }
                }
            }
            if !rows.isEmpty {
                routeSectionIndex = sections.count
                sections.append(CampusListSection(title: "导航路线 · \(route.steps.count) 段", rows: rows))
            }
        }
        sections.append(CampusListSection(title: "跨建筑出行", rows: [
            .text("规划跨楼路线", icon: "figure.walk", action: { [weak self] in self?.openJourney() }),
            .text("Pathly 原站", icon: "link", action: {
                if let url = URL(string: "https://pathly.top/user/user-path") { UIApplication.shared.open(url) }
            })
        ]))
        return sections
    }

    private func campusControl(_ campus: String) -> UIView {
        let picker = CampusSegmentedControl(titles: ["南湖校区", "浑南校区"], label: "校区")
        picker.selectedSegmentIndex = campus == "main" ? 0 : 1
        picker.onSelect = { [weak self] index in
            self?.updateSelection { $0.selectCampus(index == 0 ? "main" : "south") }
        }
        return padded(picker)
    }

    private func preferenceControl(_ current: IndoorRoutePreference) -> UIView {
        let choices = IndoorRoutePreference.allCases
        let picker = CampusSegmentedControl(titles: choices.map(\.title), label: "路线偏好")
        picker.selectedSegmentIndex = choices.firstIndex(of: current) ?? 0
        picker.onSelect = { [weak self] index in
            guard let self, choices.indices.contains(index) else { return }
            self.updateSelection { $0.preference = choices[index] }
        }
        return padded(picker)
    }

    private func padded(_ control: UIView) -> UIView {
        let row = UIStackView(arrangedSubviews: [control])
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = .init(top: 8, leading: 16, bottom: 8, trailing: 16)
        return row
    }

    private func pointRow(forStart: Bool) -> CampusListRow {
        let room = forStart ? store.start : store.end
        let building = store.building
        let detail = room.map { item in
            [item.title, building?.floorName(for: item) ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        } ?? "请选择"
        let action: (() -> Void)? = building == nil ? nil : { [weak self] in self?.openPicker(forStart: forStart) }
        return .value(forStart ? "起点" : "终点", value: detail,
                      icon: forStart ? "location.circle" : "mappin.circle", monospaced: false, action: action)
    }

    private func updateSelection(_ change: (IndoorNavigationStore) -> Void) {
        let previous = store.selectionKey
        change(store)
        if previous != store.selectionKey { searchTask?.cancel() }
    }

    private func startSearch() {
        searchTask?.cancel()
        searchTask = Task { [store] in await store.search() }
    }

    private func openPicker(forStart: Bool) {
        guard let building = store.building else { return }
        let page = IndoorPointPickerController(building: building, selected: forStart ? store.startID : store.endID, forStart: forStart) {
            [weak self] room in
            guard self?.store.buildingID == building.id else { return }
            self?.updateSelection { $0.select(room, forStart: forStart) }
        }
        present(UINavigationController(rootViewController: page), animated: true)
    }
}

final class IndoorPointPickerController: UIViewController, UISearchBarDelegate {
    private let building: IndoorBuilding
    private let selected: String
    private let forStart: Bool
    private let list = CampusListController()
    private let search = UISearchBar()
    private let floorMenu = UIButton(type: .system)
    private var floor: Int?
    var choose: (IndoorRoom) -> Void
    var onClose: (() -> Void)?

    init(building: IndoorBuilding, selected: String, forStart: Bool, choose: @escaping (IndoorRoom) -> Void) {
        self.building = building
        self.selected = selected
        self.forStart = forStart
        self.choose = choose
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.title = building.name + (forStart ? " · 起点" : " · 终点")
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel,
            primaryAction: UIAction { [weak self] _ in self?.close() })
        view.backgroundColor = .systemGroupedBackground
        search.placeholder = "搜索教室、楼门或电梯"
        search.searchBarStyle = .minimal
        search.autocorrectionType = .no
        search.delegate = self
        floorMenu.contentHorizontalAlignment = .leading
        floorMenu.showsMenuAsPrimaryAction = true
        floorMenu.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true

        addChild(list)
        let content = UIStackView(arrangedSubviews: [search, floorMenu, list.view])
        content.axis = .vertical
        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            content.topAnchor.constraint(equalTo: safe.topAnchor),
            content.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
        ])
        list.didMove(toParent: self)
        render()
    }

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) { render() }
    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) { searchBar.resignFirstResponder() }

    private func render() {
        updateFloorMenu()
        var sections: [CampusListSection] = []
        if let url = building.gateImageURL {
            sections.append(CampusListSection(rows: [
                .text("查看楼门平面图", icon: "door.left.hand.open", action: { [weak self] in
                    guard let self else { return }
                    self.openReference(title: self.building.name + " · 楼门平面图", url: url)
                })
            ]))
        }
        let referenceCount = sections.count
        let query = (search.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        for level in building.floors where floor == nil || level.id == floor {
            let rooms = level.uniqueRooms.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
            guard !rooms.isEmpty else { continue }
            var rows = elevatorRows(level)
            rows += rooms.map { room in
                let symbol = room.id == selected ? "checkmark" : room.isGate ? "door.left.hand.open" :
                    room.isElevator ? "arrow.up.arrow.down.square" : "mappin"
                return .text(room.title, icon: symbol, action: { [weak self] in
                    self?.choose(room)
                    self?.close()
                })
            }
            sections.append(CampusListSection(title: level.name, rows: rows))
        }
        if sections.count == referenceCount {
            sections.append(CampusListSection(rows: [.text("暂无匹配地点", icon: "magnifyingglass")]))
        }
        list.apply(sections: sections, refresh: nil, scrollActivity: nil)
    }

    private func updateFloorMenu() {
        let options: [(Int?, String)] = [(nil, "全部楼层")] + building.floors.map { ($0.id, $0.name) }
        var style = UIButton.Configuration.plain()
        style.title = options.first { $0.0 == floor }?.1
        style.image = UIImage(systemName: "line.3.horizontal.decrease.circle")
        style.imagePadding = 8
        floorMenu.configuration = style
        floorMenu.accessibilityLabel = "楼层"
        floorMenu.accessibilityValue = style.title
        floorMenu.menu = UIMenu(options: .singleSelection, children: options.map { id, name in
            UIAction(title: name, state: floor == id ? .on : .off) { [weak self] _ in
                self?.floor = id
                self?.render()
            }
        })
    }

    private func elevatorRows(_ level: IndoorFloor) -> [CampusListRow] {
        let references = building.elevatorReferences(on: level)
        if references.count == 1, let reference = references.first {
            return [.text("查看本层电梯位置", icon: "arrow.up.arrow.down.square", action: { [weak self] in
                guard let self else { return }
                self.openReference(title: self.building.name + " · " + level.name + "电梯", url: reference.url)
            })]
        }
        if references.isEmpty { return [] }
        return [.custom { [weak self] in
            guard let self else { return UIView() }
            var style = UIButton.Configuration.plain()
            style.title = "查看本层电梯位置"
            style.image = UIImage(systemName: "arrow.up.arrow.down.square")
            style.imagePadding = 8
            let button = UIButton(configuration: style)
            button.contentHorizontalAlignment = .leading
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            button.showsMenuAsPrimaryAction = true
            button.menu = UIMenu(children: references.map { image in
                UIAction(title: image.id + " 区电梯位置") { [weak self] _ in
                    guard let self else { return }
                    self.openReference(title: self.building.name + " · " + image.id + "区电梯", url: image.url)
                }
            })
            return button
        }]
    }

    private func openReference(title: String, url: URL) {
        search.resignFirstResponder()
        present(IndoorMapDisplayController.navigation(title: title, source: .reference(url)), animated: true)
    }

    private func close() {
        if let onClose { onClose() } else { dismiss(animated: true) }
    }
}
