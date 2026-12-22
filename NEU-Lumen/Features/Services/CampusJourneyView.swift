import SwiftUI
import MapKit
import Observation
import UIKit

struct JourneyDoor {
    let name: String
    let coordinate: CLLocationCoordinate2D
    var approximateAccuracyMeters: Double? = nil
    var key: String { "\(coordinate.latitude)|\(coordinate.longitude)" }
    var mapItem: MKMapItem {
        let item: MKMapItem
        if #available(iOS 26.0, *) {
            item = MKMapItem(location: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude), address: nil)
        } else { item = MKMapItem(placemark: MKPlacemark(coordinate: coordinate)) }
        item.name = name
        return item
    }
}

@MainActor @Observable
final class CampusJourneyStore {
    private(set) var catalog: IndoorCatalog?
    private(set) var entranceCatalog: CampusEntranceCatalog?
    private(set) var origin = CampusJourneyEndpoint()
    private(set) var destination = CampusJourneyEndpoint()
    private(set) var originDoor: JourneyDoor?
    private(set) var destinationDoor: JourneyDoor?
    var preference = IndoorRoutePreference.shortest {
        didSet { if preference != oldValue { invalidateSelection() } }
    }
    private(set) var selectionRevision = 0
    private(set) var departure: IndoorRoute?
    private(set) var arrival: IndoorRoute?
    private(set) var outdoor: MKRoute?
    private(set) var loading = false
    private(set) var progress = ""
    private(set) var error: String?
    private var request = UUID()
    private var directions: MKDirections?
    private let defaults: UserDefaults
    private let client = PathlyClient.shared
    private let projection: CampusMapProjection
    init(defaults: UserDefaults = .standard, projection: CampusMapProjection? = nil) {
        self.defaults = defaults
        self.projection = projection ?? .shared
    }
    var buildings: [IndoorBuilding] { catalog?.buildings ?? [] }
    func building(_ start: Bool) -> IndoorBuilding? {
        buildings.first { $0.id == (start ? origin.buildingID : destination.buildingID) }
    }
    var selectionKey: String {
        "\(origin)|\(destination)|\(originDoor?.key ?? "")|\(destinationDoor?.key ?? "")|\(preference.rawValue)"
    }
    var canPlan: Bool {
        guard let first = building(true), let last = building(false) else { return false }
        return first.id != last.id && origin.valid(in: first) && destination.valid(in: last) && originDoor != nil && destinationDoor != nil
    }
    func prepare(campus: String, target: String) {
        guard catalog == nil else { return }
        do {
            let loaded = try IndoorCatalog.bundled()
            let entrances = try CampusEntranceCatalog.bundled(catalog: loaded)
            catalog = loaded
            entranceCatalog = entrances
            let local = buildings.filter { $0.campus == campus }
            let course = loaded.courseDestination(target, campus: campus)
            let endID: String?
            if let course { endID = course.buildingID }
            else { endID = local.dropFirst().first?.id ?? buildings.last?.id }
            let start = local.first(where: { $0.id != endID }) ?? buildings.first
            if let start { selectBuilding(start.id, start: true) }
            if let endID {
                selectBuilding(endID, start: false)
                if let room = course?.roomID { selectRoom(room, start: false) }
            }
        } catch { self.error = IndoorNavigationError.catalog.localizedDescription }
    }
    func selectBuilding(_ id: String, start: Bool) {
        guard let building = buildings.first(where: { $0.id == id }) else { return }
        let current = start ? origin : destination
        if current.buildingID == id {
            // Reload a changed saved location without resetting the room or gate.
            updateDoor(door(for: current), start: start)
            return
        }
        invalidateSelection()
        let point = CampusJourneyEndpoint(buildingID: id, roomID: "", gateID: building.gates.first?.id ?? "")
        if start { origin = point; originDoor = door(for: point) } else { destination = point; destinationDoor = door(for: point) }
    }
    func arrive(at entrance: CampusEntrance) {
        guard let target = buildings.first(where: { $0.id == entrance.buildingID }),
              target.gates.contains(where: { $0.id == entrance.gateID }) else { return }
        if building(true)?.campus != target.campus || origin.buildingID == target.id,
           let other = buildings.first(where: { $0.campus == target.campus && $0.id != target.id }) {
            selectBuilding(other.id, start: true)
        }
        selectBuilding(target.id, start: false)
        selectGate(entrance.gateID, start: false)
        selectRoom(entrance.gateID, start: false)
    }
    func selectRoom(_ id: String, start: Bool) {
        guard (start ? origin : destination).roomID != id, building(start)?.room(id) != nil else { return }
        invalidateSelection()
        if start { origin.roomID = id } else { destination.roomID = id }
    }
    func selectGate(_ id: String, start: Bool) {
        guard (start ? origin : destination).gateID != id, building(start)?.room(id)?.isGate == true else { return }
        invalidateSelection()
        if start { origin.gateID = id; originDoor = door(for: origin) }
        else { destination.gateID = id; destinationDoor = door(for: destination) }
    }
    private func updateDoor(_ door: JourneyDoor?, start: Bool) {
        if (start ? originDoor : destinationDoor)?.key != door?.key { invalidateSelection() }
        if start { originDoor = door } else { destinationDoor = door }
    }
    func setDoor(_ door: JourneyDoor, start: Bool) {
        guard CLLocationCoordinate2DIsValid(door.coordinate) else { return }
        updateDoor(door, start: start)
        let point = start ? origin : destination
        let saved: [String: Any] = ["latitude": door.coordinate.latitude, "longitude": door.coordinate.longitude,
                                    "coordinateSystem": projection.datum.rawValue]
        defaults.set(saved, forKey: doorKey(point))
    }
    private func doorKey(_ point: CampusJourneyEndpoint) -> String { "lumen.pathly.confirmedDoor." + point.buildingID + "." + point.gateID }
    private func door(for point: CampusJourneyEndpoint) -> JourneyDoor? {
        savedDoor(for: point) ?? presetDoor(for: point)
    }
    func presetDoor(for point: CampusJourneyEndpoint) -> JourneyDoor? {
        guard let entrance = entranceCatalog?.entrance(buildingID: point.buildingID, gateID: point.gateID),
              let building = buildings.first(where: { $0.id == point.buildingID }), let gate = building.room(point.gateID) else { return nil }
        return JourneyDoor(name: building.name + " · " + gate.title,
                           coordinate: projection.coordinate(latitude: entrance.latitude, longitude: entrance.longitude),
                           approximateAccuracyMeters: entrance.approximateAccuracyMeters)
    }
    func presetDoors(in building: IndoorBuilding) -> [JourneyDoor] {
        building.gates.compactMap { presetDoor(for: CampusJourneyEndpoint(buildingID: building.id, gateID: $0.id)) }
    }
    func resetDoor(start: Bool) {
        let point = start ? origin : destination
        defaults.removeObject(forKey: doorKey(point))
        updateDoor(presetDoor(for: point), start: start)
    }
    func refreshDoorCoordinates() {
        updateDoor(door(for: origin), start: true)
        updateDoor(door(for: destination), start: false)
    }
    private func savedDoor(for point: CampusJourneyEndpoint) -> JourneyDoor? {
        guard let saved = defaults.dictionary(forKey: doorKey(point)), let latitude = saved["latitude"] as? Double,
              let longitude = saved["longitude"] as? Double, let building = buildings.first(where: { $0.id == point.buildingID }),
              let gate = building.room(point.gateID) else { return nil }
        // v174 could persist an untouched WGS84 preset without a datum tag.
        // Recognize only that exact legacy value; preserve genuinely adjusted pins.
        if saved["coordinateSystem"] == nil,
           let preset = entranceCatalog?.entrance(buildingID: point.buildingID, gateID: point.gateID),
           abs(latitude - preset.latitude) < 1e-8, abs(longitude - preset.longitude) < 1e-8 {
            return presetDoor(for: point)
        }
        let coordinate: CLLocationCoordinate2D
        if let rawDatum = saved["coordinateSystem"] as? String, let datum = CampusMapDatum(rawValue: rawDatum) {
            coordinate = projection.coordinate(latitude: latitude, longitude: longitude, from: datum)
        } else {
            coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        }
        guard CLLocationCoordinate2DIsValid(coordinate) else { return nil }
        return JourneyDoor(name: building.name + " · " + gate.title, coordinate: coordinate)
    }
    func swap() {
        invalidateSelection()
        let point = origin, door = originDoor
        origin = destination; originDoor = destinationDoor
        destination = point; destinationDoor = door
    }
    func cancel() { request = UUID(); directions?.cancel(); directions = nil; loading = false }
    func clear() { cancel(); departure = nil; arrival = nil; outdoor = nil; error = nil }
    private func invalidateSelection() {
        // Two edits can coalesce into the same selectionKey after the old route was cleared.
        selectionRevision &+= 1
        clear()
    }
    func plan() async {
        guard !Task.isCancelled, canPlan else { return }
        let pending = request, previousDatum = projection.datum
        await projection.resolve()
        guard !Task.isCancelled, request == pending else { return }
        if projection.datum != previousDatum { refreshDoorCoordinates() }
        guard canPlan, let first = building(true), let last = building(false),
              let from = originDoor, let to = destinationDoor else { return }
        clear()
        let token = request, a = origin, b = destination, selectedPreference = preference
        loading = true
        defer { if request == token { loading = false; directions = nil } }
        do {
            progress = "规划起点楼内路线…"
            var firstLeg: IndoorRoute?
            if let leg = try a.indoorLeg(in: first, departing: true) {
                firstLeg = try await client.route(building: first, start: leg.start, end: leg.end, preference: selectedPreference)
            }
            guard request == token, !Task.isCancelled else { return }
            progress = "读取 Apple 地图步行路线…"
            let query = MKDirections.Request()
            query.source = from.mapItem; query.destination = to.mapItem; query.transportType = .walking
            query.requestsAlternateRoutes = true
            let operation = MKDirections(request: query); directions = operation
            let response = try await operation.calculate()
            guard request == token, !Task.isCancelled else { return }
            guard let index = CampusWalkingRoutePolicy.shortestIndex(response.routes.map { ($0.distance, $0.expectedTravelTime) }) else {
                throw NetworkError(message: "Apple 地图暂未提供两处楼门之间的步行路线，可调整定位或在地图 App 中选择其他出行方式。")
            }
            let route = response.routes[index]
            progress = "规划终点楼内路线…"
            var finalLeg: IndoorRoute?
            if let leg = try b.indoorLeg(in: last, departing: false) {
                finalLeg = try await client.route(building: last, start: leg.start, end: leg.end, preference: selectedPreference)
            }
            guard request == token, !Task.isCancelled else { return }
            departure = firstLeg; outdoor = route; arrival = finalLeg
        } catch {
            guard request == token, !Task.isCancelled else { return }
            self.error = progress.replacingOccurrences(of: "…", with: "") + "未完成：" + NetworkError.from(error).message
        }
    }
    func openMaps() {
        guard let originDoor, let destinationDoor else { return }
        MKMapItem.openMaps(with: [originDoor.mapItem, destinationDoor.mapItem],
                          launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking])
    }
}

struct CampusJourneyView: View {
    var destination = ""
    var entrance: CampusEntrance?

    var body: some View {
        CampusJourneyPage(destination: destination, entrance: entrance)
            .navigationTitle("跨楼路线")
            .navigationBarTitleDisplayMode(.inline)
            .hidesCampusTabBar()
    }
}

private struct CampusJourneyPage: UIViewControllerRepresentable {
    let destination: String
    let entrance: CampusEntrance?
    @Environment(AppEnvironment.self) private var environment

    func makeUIViewController(context: Context) -> CampusJourneyController {
        CampusJourneyController(environment: environment, destination: destination, entrance: entrance)
    }

    func updateUIViewController(_ controller: CampusJourneyController, context: Context) {}
}

final class CampusJourneyController: CampusListController {
    private struct DigestKey: Equatable {
        let selection: String
        let distance: CLLocationDistance?
        let preferences: CampusIntelligencePreferences
        let available: Bool
    }

    private let environment: AppEnvironment
    private let destination: String
    private let entrance: CampusEntrance?
    private let store = CampusJourneyStore()
    private var prepareTask: Task<Void, Never>?
    private var planTask: Task<Void, Never>?
    private var lastKey: String?
    private var lastRevision = 0
    private var digestKey: DigestKey?
    private var datum = CampusMapProjection.shared.datum
    private var visible = false

    init(environment: AppEnvironment, destination: String = "", entrance: CampusEntrance? = nil) {
        self.environment = environment
        self.destination = destination
        self.entrance = entrance
        super.init()
        hidesBottomBarWhenPushed = true
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        prepareTask?.cancel()
        planTask?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.title = "跨楼路线"
        navigationItem.largeTitleDisplayMode = .never
        observe()
        prepareTask = Task { [weak self] in
            await CampusMapProjection.shared.resolve()
            guard let self, !Task.isCancelled else { return }
            store.prepare(campus: environment.repository.campus == .hunnan ? "south" : "main", target: destination)
            if let entrance { store.arrive(at: entrance) }
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        visible = true
        if store.outdoor == nil && store.canPlan && !store.loading { plan() }
        updateDigest()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        visible = false
        planTask?.cancel()
        store.cancel()
        digestKey = nil
        environment.repository.intelligence.clear(.journey)
    }

    private func observe() {
        let (nextDatum, revision, key, sections) = withObservationTracking {
            (CampusMapProjection.shared.datum, store.selectionRevision, store.selectionKey, makeSections())
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        if datum != nextDatum {
            datum = nextDatum
            store.refreshDoorCoordinates()
            if store.selectionRevision != revision { return }
        }
        if lastKey != key || lastRevision != revision {
            lastKey = key
            lastRevision = revision
            plan()
        }
        updateDigest()
        apply(sections: sections, refresh: nil, scrollActivity: nil)
    }

    private func updateDigest() {
        let intelligence = environment.repository.intelligence
        let route = store.outdoor
        let key = DigestKey(selection: store.selectionKey, distance: route?.distance,
                            preferences: intelligence.preferences, available: intelligence.available)
        guard visible, key != digestKey else { return }
        digestKey = key
        guard let route else { intelligence.clear(.journey); return }
        let facts = ["起点": store.originDoor?.name ?? "", "终点": store.destinationDoor?.name ?? "",
                     "室外距离": "\(Int(route.distance.rounded())) 米",
                     "室外用时": "约 \(max(1, Int(ceil(route.expectedTravelTime / 60)))) 分钟",
                     "说明": "室外返回方案中距离最短，时间不包含楼内步行和候梯",
                     "步行指引": route.steps.prefix(12).map { String($0.instructions.prefix(100)) }.joined(separator: "；")]
        let input = CampusIntelligenceInput(feature: .journey, payload: CampusIntelligenceInput.encode(facts),
                                           caption: "根据 Pathly 楼内段与 Apple 地图室外段规划")
        intelligence.request(input, for: .journey)
    }

    private func plan() {
        planTask?.cancel()
        guard visible, store.canPlan else { return }
        store.clear()
        planTask = Task { [store] in
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            await store.plan()
        }
    }

    private func makeSections() -> [CampusListSection] {
        _ = environment.repository.intelligence.preferences
        let introductory = CampusListSection(rows: [
            .text("教室 → 出口 → 室外步行 → 入口 → 教室", icon: "figure.walk"),
            .text("选好两栋楼内的地点后，使用预置楼门位置衔接楼内路线和室外最短步行方案。楼门位置可在地图中微调，并保存在本机。")
        ])
        var sections = [introductory, endpoint(start: true), CampusListSection(rows: [
            .text("交换起终点", icon: "arrow.up.arrow.down", action: { [store] in store.swap() })
        ]), endpoint(start: false), planningSection]
        if let outdoor = store.outdoor {
            if let digest = environment.repository.intelligenceDigest(for: .journey) {
                sections.append(CampusListSection(title: "路线速览", footer: digest.caption + " · Apple 智能生成，请以原始信息为准",
                                                 rows: [.text(digest.text, icon: "sparkles")]))
            }
            sections += [
                indoorLeg(store.departure, title: "1 · 从起点前往出口", start: true),
                outdoorSection(outdoor),
                indoorLeg(store.arrival, title: "3 · 从入口前往终点", start: false)
            ]
        }
        return sections
    }

    private func endpoint(start: Bool) -> CampusListSection {
        let endpoint = start ? store.origin : store.destination
        let building = store.building(start)
        let door = start ? store.originDoor : store.destinationDoor
        let buildingChoices = store.buildings.map { ($0.id, $0.campusName + " · " + $0.name) }
        let gateChoices = (building?.gates ?? []).map { ($0.id, $0.title) }
        let selectRoom: (() -> Void)? = building == nil ? nil : { [weak self] in self?.chooseRoom(start) }
        let selectDoor: (() -> Void)? = building?.room(endpoint.gateID) == nil ? nil : { [weak self] in self?.chooseDoor(start) }
        let doorTitle = door == nil ? "在地图上选择楼门位置" :
            (door?.approximateAccuracyMeters != nil ? "使用预置楼门 · 可微调" : "使用自定楼门 · 可调整")
        var rows: [CampusListRow] = [
            optionRow("教学楼", icon: "building.2", options: buildingChoices, value: endpoint.buildingID) { [store] in
                store.selectBuilding($0, start: start)
            },
            .value(start ? "出发地点" : "目的地", value: building?.room(endpoint.roomID)?.title ?? "选择教室或楼门",
                   icon: "mappin.circle", monospaced: false, action: selectRoom),
            optionRow(start ? "离开建筑的出口" : "进入建筑的入口", icon: "door.left.hand.open", options: gateChoices, value: endpoint.gateID) {
                [store] in
                guard store.building(start)?.id == endpoint.buildingID else { return }
                store.selectGate($0, start: start)
            },
            .text(doorTitle, icon: "mappin.and.ellipse", action: selectDoor)
        ]
        if door?.approximateAccuracyMeters != nil {
            rows.append(.text("图上配准参考位置，尚未现场实测，可按现场情况微调。"))
        }
        if building?.id == "ZiDongHua" {
            rows.append(.text("Pathly 将该入口与理学院 A 门映射到同一位置，出发前请核对楼门图。"))
        }
        if building?.gates.isEmpty == true {
            rows.append(.text("该建筑暂无楼门点位，暂不能衔接跨楼路线。"))
        }
        return CampusListSection(title: start ? "起点建筑" : "终点建筑", rows: rows)
    }

    private func optionRow(_ title: String, icon: String? = nil, options: [(String, String)], value: String,
                           action: @escaping (String) -> Void) -> CampusListRow {
        let selected = options.first { $0.0 == value }?.1 ?? "请选择"
        return .menu(title, icon: icon, value: selected, options: options, selectedID: value, change: action)
    }

    private var planningSection: CampusListSection {
        let choices = IndoorRoutePreference.allCases
        let current = store.preference
        var rows: [CampusListRow] = [
            .custom { [weak self] in
                let control = CampusSegmentedControl(titles: choices.map(\.title), label: "楼内偏好")
                control.selectedSegmentIndex = choices.firstIndex(of: current) ?? 0
                control.onSelect = { [weak self] index in
                    guard let self, choices.indices.contains(index) else { return }
                    self.store.preference = choices[index]
                }
                let row = UIStackView(arrangedSubviews: [control])
                row.isLayoutMarginsRelativeArrangement = true
                row.directionalLayoutMargins = .init(top: 8, leading: 16, bottom: 8, trailing: 16)
                return row
            },
            .text("电梯偏好仅应用于楼内段，不能据此认定整条路线无障碍。")
        ]
        if store.origin.buildingID == store.destination.buildingID {
            rows.append(.text("起终点在同一栋楼时，请使用楼内导航。"))
        }
        let planAction: (() -> Void)? = store.canPlan && !store.loading ? { [weak self] in self?.plan() } : nil
        rows.append(.text(store.loading ? store.progress : "重新规划完整路线",
                          icon: "point.topleft.down.to.point.bottomright.curvepath", action: planAction))
        if let error = store.error { rows.append(.text(error, tint: .systemOrange)) }
        let maps: (() -> Void)? = store.originDoor != nil && store.destinationDoor != nil ? { [store] in store.openMaps() } : nil
        rows.append(.text("在 Apple 地图中规划室外段", icon: "map", action: maps))
        return CampusListSection(title: "规划出行",
            footer: "楼内图与路线由 Pathly 提供，室外路线由 Apple 地图提供。校园围栏、楼门开放和临时施工请以现场为准。", rows: rows)
    }

    private func indoorLeg(_ route: IndoorRoute?, title: String, start: Bool) -> CampusListSection {
        guard let route else {
            return CampusListSection(title: title, rows: [.text(start ? "起点就是所选出口，可直接离楼。" : "终点就是所选入口，到达楼门后结束。")])
        }
        let first = route.steps.first { !$0.isVertical }?.id
        let last = route.steps.last { !$0.isVertical }?.id
        return CampusListSection(title: title, rows: [route.modelRow(from: self)] + route.steps.map { step in
            if step.isVertical {
                return .text(step.title, icon: step.elevator ? "arrow.up.arrow.down.square" : "stairs")
            }
            return .custom { [weak self] in
                IndoorRouteCardView(step: step, first: first == step.id, last: last == step.id) { [weak self] image in
                    self?.present(IndoorMapDisplayController.navigation(title: step.title, source: .rendered(image)), animated: true)
                }
            }
        })
    }

    private func outdoorSection(_ route: MKRoute) -> CampusListSection {
        let origin = store.originDoor, destination = store.destinationDoor
        var rows: [CampusListRow] = [
            .custom { JourneyOutdoorMap(route: route, origin: origin, destination: destination) },
            .value("室外距离", value: route.distance.formatted(.number.precision(.fractionLength(0))) + " 米"),
            .value("室外预计耗时", value: "约 \(max(1, Int(ceil(route.expectedTravelTime / 60)))) 分钟"),
            .text("已选择 Apple 地图本次返回方案中距离最短的一条。"),
            .text("预计时间仅包含室外段，不含楼内步行、候梯和进出楼时间。")
        ]
        if store.building(true)?.campus != store.building(false)?.campus {
            rows.append(.text("这是跨校区行程，建议在 Apple 地图中比较公交或驾车方案。", tint: .systemOrange))
        }
        rows += route.steps.filter { !$0.instructions.isEmpty }.map { .text($0.instructions, icon: "figure.walk") }
        rows.append(.text("打开 Apple 地图导航", icon: "arrow.triangle.turn.up.right.diamond", action: { [store] in store.openMaps() }))
        return CampusListSection(title: "2 · 两栋楼之间步行", rows: rows)
    }

    private func chooseRoom(_ start: Bool) {
        guard let building = store.building(start) else { return }
        let endpoint = start ? store.origin : store.destination
        let page = IndoorPointPickerController(building: building, selected: endpoint.roomID, forStart: start) { [store] in
            guard store.building(start)?.id == building.id else { return }
            store.selectRoom($0.id, start: start)
        }
        present(UINavigationController(rootViewController: page), animated: true)
    }

    private func chooseDoor(_ start: Bool) {
        guard let building = store.building(start) else { return }
        let endpoint = start ? store.origin : store.destination
        let page = JourneyDoorPickerController(building: building, gate: building.room(endpoint.gateID)?.title ?? "楼门",
            existing: start ? store.originDoor : store.destinationDoor, presets: store.presetDoors(in: building),
            reset: { [store] in store.resetDoor(start: start) }) { [store] in store.setDoor($0, start: start) }
        present(UINavigationController(rootViewController: page), animated: true)
    }
}

private final class JourneyOutdoorMap: MKMapView, MKMapViewDelegate {
    private let line: MKPolyline
    private var fitted = false

    init(route: MKRoute, origin: JourneyDoor?, destination: JourneyDoor?) {
        line = route.polyline
        super.init(frame: .zero)
        delegate = self
        showsCompass = true
        showsScale = true
        clipsToBounds = true
        heightAnchor.constraint(equalToConstant: 280).isActive = true
        addOverlay(line)
        let points = [origin.map { ("出口 · ", $0) }, destination.map { ("入口 · ", $0) }].compactMap { $0 }
        addAnnotations(points.map { label, door in
            let point = MKPointAnnotation()
            point.title = label + door.name
            point.coordinate = door.coordinate
            return point
        })
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !fitted, bounds.width > 0, bounds.height > 0 else { return }
        fitted = true
        setVisibleMapRect(line.boundingMapRect, edgePadding: .init(top: 24, left: 24, bottom: 24, right: 24), animated: false)
    }

    func mapView(_ mapView: MKMapView, rendererFor overlay: any MKOverlay) -> MKOverlayRenderer {
        guard let route = overlay as? MKPolyline else { return MKOverlayRenderer(overlay: overlay) }
        let line = MKPolylineRenderer(polyline: route)
        line.strokeColor = .systemBlue
        line.lineWidth = 5
        return line
    }
}
