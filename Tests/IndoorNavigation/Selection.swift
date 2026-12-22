import Foundation
import Observation

// test_journey_selection.py inserts the shipped methods at the four markers below.
enum Fixtures {
    static func catalog() throws -> IndoorCatalog {
        try JSONDecoder().decode(IndoorCatalog.self, from: Data(contentsOf: URL(fileURLWithPath: "rooms.json")))
    }
    static func entrances(_ catalog: IndoorCatalog) throws -> CampusEntranceCatalog {
        let gates = catalog.buildings.flatMap { building in
            building.gates.map { CampusEntrance(buildingID: building.id, gateID: $0.id, latitude: 0,
                                               longitude: 0, approximateAccuracyMeters: 1) }
        }
        return CampusEntranceCatalog(version: 1, coordinateSystem: "fixture", fieldVerified: false, entrances: gates)
    }
}

final class Preferences {
    static var standard: Preferences { Preferences() }
    private var values: [String: String] = [:]
    func string(forKey key: String) -> String? { values[key] }
    func set(_ value: String, forKey key: String) { values[key] = value }
}

// Explicit suspension lets a superseded operation finish after its replacement.
@MainActor final class Pause {
    private var waiter: CheckedContinuation<Void, Never>?
    func hold() async { await withCheckedContinuation { waiter = $0 } }
    func started() async { while waiter == nil { await Task.yield() } }
    func resume() { waiter!.resume(); waiter = nil }
}

@MainActor final class CampusMapProjection {
    static let shared = CampusMapProjection()
    var datum = 0, pause: Pause?
    func resolve() async { if let pause { await pause.hold() } }
}

struct JourneyDoor {
    let key: String
    var mapItem: Self { self }
}
struct NetworkError: Error {
    let message: String
    static func from(_ error: Error) -> Self { Self(message: "fixture") }
}
@MainActor final class PathlyClient {
    static let shared = PathlyClient()
    var calls = 0, pause: Pause?
    func route(building: IndoorBuilding, start: String, end: String, preference: IndoorRoutePreference) async throws -> IndoorRoute {
        calls += 1
        if let pause { await pause.hold() }
        return IndoorRoute(steps: [])
    }
}
struct MKRoute { let distance = 1.0, expectedTravelTime = 1.0 }
@MainActor final class MKDirections {
    final class Request {
        enum Kind { case walking }
        var source: JourneyDoor?, destination: JourneyDoor?, transportType = Kind.walking
        var requestsAlternateRoutes = false
    }
    struct Response { let routes = [MKRoute()] }
    static var pause: Pause?
    init(request: Request) {}
    func calculate() async throws -> Response {
        if let pause = Self.pause { await pause.hold() }
        return Response()
    }
    func cancel() {}
}

// STORES

extension CampusJourneyStore {
    private func door(for point: CampusJourneyEndpoint) -> JourneyDoor? {
        guard let entrance = entranceCatalog?.entrance(buildingID: point.buildingID, gateID: point.gateID) else { return nil }
        return JourneyDoor(key: defaults.string(forKey: entrance.id) ?? entrance.id)
    }
    func refreshDoorCoordinates() {
        originDoor = door(for: origin)
        destinationDoor = door(for: destination)
    }
}

@MainActor final class Controller {
    let store: CampusJourneyStore
    var lastKey: String?, lastRevision = 0, datum = 0, visible = true, planTask: Task<Void, Never>?
    var frames: [String] = []
    init(_ store: CampusJourneyStore) {
        self.store = store
        lastKey = store.selectionKey
        lastRevision = store.selectionRevision
        observe()
    }
    func makeSections() -> String { store.preference.rawValue + (store.outdoor == nil ? " empty" : " route") }
    func apply(sections: String, refresh: Any?, scrollActivity: Any?) { frames.append(sections) }
    func updateDigest() {}
    // OBSERVE_AND_PLAN
}

final class UISearchBar { var text: String?; func resignFirstResponder() {} }
struct CampusListRow {
    let title: String, action: (() -> Void)?
    static func text(_ title: String, icon: String, action: (() -> Void)? = nil) -> Self { Self(title: title, action: action) }
}
struct CampusListSection { var title: String? = nil; let rows: [CampusListRow] }
final class List {
    var rows: [CampusListRow] = []
    func apply(sections: [CampusListSection], refresh: Any?, scrollActivity: Any?) { rows = sections.flatMap(\.rows) }
}
@MainActor final class Rooms {
    let building: IndoorBuilding, search = UISearchBar(), list = List()
    var selected = "", floor: Int?, events: [String] = []
    init(_ building: IndoorBuilding) { self.building = building }
    func show(_ text: String) { search.text = text; render() }
    func updateFloorMenu() {}
    func elevatorRows(_ level: IndoorFloor) -> [CampusListRow] { [] }
    func openReference(title: String, url: URL) {}
    func choose(_ room: IndoorRoom) { events.append(room.id) }
    func close() { events.append("close") }
    // RENDER_ROOMS
}

struct CampusMapPlace { let item: String }
@MainActor final class MKLocalSearch {
    final class Request { var naturalLanguageQuery: String?, region: String? }
    struct Response { let mapItems: [String] }
    static var pause: Pause?
    let term: String
    init(request: Request) { term = request.naturalLanguageQuery! }
    func cancel() {}
    func start() async throws -> Response {
        if let pause = Self.pause { await pause.hold() }
        return Response(mapItems: [term])
    }
}
@MainActor final class DoorPicker {
    let searchBar = UISearchBar(), region: String? = "fixture"
    var request = UUID(), loading = false, results: [CampusMapPlace] = []
    var operation: MKLocalSearch?, task: Task<Void, Never>?, error: String?
    func render() {}
    func submit(_ term: String) { searchBar.text = term; searchBarSearchButtonClicked(searchBar) }
    // SEARCH_DOOR
}

@main @MainActor struct SelectionTests {
    static var failures: [String] = []
    static func check(_ condition: Bool, _ label: String) {
        if !condition { failures.append(label) }
    }

    static func main() async throws {
        let catalog = try Fixtures.catalog()
        let doors = try Fixtures.entrances(catalog).entrances
        let gate = doors.first { $0.buildingID == "LiXueYuan" && $0.gateID.hasPrefix("G02") }!
        destinations(doors)
        await indoor(gate)
        await journey(gate)
        await search(catalog)
        if !failures.isEmpty {
            failures.forEach { print("FAIL: " + $0) }
            exit(1)
        }
        print("PASS: \(doors.count) gates, course destinations, route invalidation, cancellation and picker searches")
    }

    static func destinations(_ gates: [CampusEntrance]) {
        for (text, campus, building, room) in [
            ("浑南校区 信息 A101", "main", "XinXi", "A101"), ("南湖 信息 101", "south", "XinXiGongCheng", "101"),
            ("信息 A101", "south", "XinXi", "A101"), ("浑南 一号教学楼 Ａ１０２", "south", "BuildingOne", "A102"),
            ("浑南 1 号教学楼 A102", "main", "BuildingOne", "A102")
        ] {
            let indoor = IndoorNavigationStore(), journey = CampusJourneyStore()
            indoor.prepare(destination: text, campus: campus)
            journey.prepare(campus: campus, target: text)
            check(indoor.buildingID == building && indoor.end?.name == room, "indoor destination " + text)
            check(journey.destination.buildingID == building && journey.building(false)?.room(journey.destination.roomID)?.name == room,
                  "journey destination " + text)
        }
        let indoor = IndoorNavigationStore(), journey = CampusJourneyStore()
        indoor.prepare(destination: "未知楼 A102", campus: "south")
        journey.prepare(campus: "south", target: "未知楼 A102")
        check(indoor.endID.isEmpty && journey.destination.roomID.isEmpty, "unmatched building used a default building's room")
        let explicit = IndoorNavigationStore()
        explicit.prepare(destination: "浑南一号教学楼 A102", campus: "main")
        explicit.selectBuilding("ShengKe")
        check(explicit.endID.isEmpty, "switching buildings copied a same-number course room")
        for text in ["浑南十一号教学楼 A102", "浑南 11 号教学楼 A102", "南湖 一号教学楼 A102",
                     "浑南 信息 A101 A105", "浑南 信息 A1010", "浑南 信息 文管 A101"] {
            let location = indoor.catalog?.courseDestination(text, campus: "south")
            check(location?.roomID == nil, "ambiguous or conflicting location prefilled a room: " + text)
        }
        for gate in gates {
            indoor.start(at: gate); journey.arrive(at: gate)
            check(indoor.buildingID == gate.buildingID && indoor.startID == gate.gateID && indoor.endID.isEmpty &&
                  journey.destination.buildingID == gate.buildingID && journey.destination.gateID == gate.gateID &&
                  journey.destination.roomID == gate.gateID && journey.origin.buildingID != gate.buildingID, gate.id)
        }
    }

    static func indoor(_ gate: CampusEntrance) async {
        let store = IndoorNavigationStore()
        store.prepare(destination: "", campus: "main")
        store.start(at: gate)
        let room = store.building!.matchingRooms("101").first!
        store.select(room, forStart: false)
        let original = store.selectionKey
        store.selectBuilding(gate.buildingID)
        check(store.selectionKey == original, "same indoor building reset manual endpoints")
        store.start(at: gate); store.select(room, forStart: false)
        await store.search()
        store.start(at: gate)
        check(store.route == nil && store.endID.isEmpty, "arrival discarded end but retained old route")
        store.select(room, forStart: false); await store.search()
        store.select(room, forStart: false)
        check(store.route != nil, "same indoor room lost route")
        store.preference = .shortest
        check(store.route != nil, "same preference lost indoor route")
        store.preference = .stairs
        check(store.route == nil, "changed indoor preference did not invalidate route")
        let calls = PathlyClient.shared.calls
        let cancelled = Task { await store.search() }
        cancelled.cancel(); await cancelled.value
        check(calls == PathlyClient.shared.calls && !store.loading, "cancelled indoor task started a new request")
        let pause = Pause()
        PathlyClient.shared.pause = pause
        let pending = Task { await store.search() }
        await pause.started()
        store.select(room, forStart: false); store.selectBuilding(gate.buildingID)
        check(store.loading, "same room or building cancelled a pending request")
        store.selectCampus("south")
        pause.resume(); await pending.value
        PathlyClient.shared.pause = nil
        check(store.route == nil && !store.loading && store.campus == "south", "late indoor route after campus switch")
    }

    static func journey(_ gate: CampusEntrance) async {
        let defaults = Preferences(), store = CampusJourneyStore(defaults: defaults)
        store.prepare(campus: "main", target: "")
        store.arrive(at: gate); store.selectRoom(store.origin.gateID, start: true)
        await store.plan()
        let key = store.selectionKey
        store.selectGate(gate.gateID, start: false)
        check(store.outdoor != nil, "same gate discarded journey")
        await store.plan(); store.selectRoom(gate.gateID, start: false)
        check(store.outdoor != nil, "same room discarded journey")
        await store.plan(); store.selectBuilding(gate.buildingID, start: false)
        check(store.outdoor != nil && store.selectionKey == key, "same building discarded journey or changed gate")
        store.arrive(at: gate)
        defaults.set("updated", forKey: gate.id)
        store.selectBuilding(gate.buildingID, start: false)
        check(store.destinationDoor?.key == "updated" && store.destination.gateID == gate.gateID && store.outdoor == nil,
              "same building must refresh an externally changed saved gate without selecting gate A")
        store.arrive(at: gate)
        await store.plan()
        let observer = Controller(store)
        store.preference = .elevator
        while observer.frames.count < 2 { await Task.yield() }
        check(observer.frames[1] == "FORCE_ELEVATOR empty", "new preference rendered the old route")
        await observer.planTask?.value
        check(store.outdoor != nil, "changed preference did not replan")
        let count = observer.frames.count
        store.swap(); store.swap()
        while observer.frames.count == count { await Task.yield() }
        await observer.planTask?.value
        check(store.outdoor != nil, "coalesced double swap left no route")
        let resolver = CampusMapProjection(), other = CampusJourneyStore(projection: resolver)
        other.prepare(campus: "main", target: "")
        other.selectRoom(other.building(true)!.matchingRooms("101").first!.id, start: true)
        other.selectRoom(other.destination.gateID, start: false)
        let wait = Pause(); resolver.pause = wait
        let old = Task { await other.plan() }
        await wait.started()
        old.cancel(); other.clear(); resolver.pause = nil
        let network = Pause(); MKDirections.pause = network
        let new = Task { await other.plan() }
        await network.started()
        other.selectGate(other.origin.gateID, start: true)
        other.selectRoom(other.destination.roomID, start: false)
        check(other.loading, "reselecting a gate or room cancelled the walking request")
        let calls = PathlyClient.shared.calls
        wait.resume(); await old.value
        check(other.loading && PathlyClient.shared.calls == calls, "cancelled resolver reset replacement or invoked client")
        network.resume(); await new.value; MKDirections.pause = nil
        check(other.outdoor != nil && !other.loading, "replacement route lost after cancelled resolver returned")
        let blocked = Pause(); resolver.pause = blocked
        let obsolete = Task { await other.plan() }
        await blocked.started()
        other.swap()
        blocked.resume(); await obsolete.value
        check(other.outdoor == nil && !other.loading, "plan silently switched endpoints during resolution")
        resolver.pause = nil
        let slow = Pause(); MKDirections.pause = slow
        let request = Task { await other.plan() }
        await slow.started()
        other.selectGate(other.building(false)!.gates[1].id, start: false)
        slow.resume(); await request.value; MKDirections.pause = nil
        check(other.outdoor == nil && !other.loading && other.arrival == nil, "old walking response survived gate change")
    }

    static func search(_ catalog: IndoorCatalog) async {
        for building in catalog.buildings {
            let picker = Rooms(building)
            picker.show("不存在的房间999999")
            check(picker.list.rows.map(\.title) == ["查看楼门平面图", "暂无匹配地点"], "no results " + building.id)
        }
        let rooms = Rooms(catalog.buildings.first { $0.id == "LiXueYuan" }!)
        rooms.show(" b门 ")
        rooms.list.rows.first { $0.title == "B门" }?.action?()
        check(rooms.events == ["G02_g1_1_S", "close"], "choose matching gate before dismissal")
        rooms.floor = 1; rooms.show("B门")
        check(rooms.list.rows.last?.title == "暂无匹配地点", "floor filter hid the empty state")
        let picker = DoorPicker()
        picker.submit("南湖"); await picker.task?.value
        check(picker.results.map(\.item) == ["南湖"], "initial search")
        picker.submit("   "); await picker.task?.value
        check(picker.results.isEmpty && picker.error == nil, "blank search kept stale results")
        let pause = Pause(); MKLocalSearch.pause = pause
        picker.submit("教学楼"); await pause.started()
        let old = picker.task!
        picker.submit("  "); await picker.task?.value
        pause.resume(); await old.value; MKLocalSearch.pause = nil
        check(!picker.loading && picker.operation == nil && picker.results.isEmpty, "blank query left a pending search")
        let slow = Pause(); MKLocalSearch.pause = slow
        picker.submit("旧地点"); await slow.started()
        let stale = picker.task!
        MKLocalSearch.pause = nil
        picker.submit(" 新地点 "); await picker.task?.value
        slow.resume(); await stale.value
        check(picker.results.map(\.item) == ["新地点"] && !picker.loading, "late search replaced current results")
        picker.searchBar.text = ""
        picker.searchBar(picker.searchBar, textDidChange: "")
        check(picker.results.isEmpty && !picker.loading && picker.operation == nil, "clear button kept old results")
    }
}
