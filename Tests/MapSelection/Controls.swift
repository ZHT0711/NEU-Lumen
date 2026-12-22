import Foundation
import Observation

// Only call identifiers cross these boundaries. No real location, file, MapKit or SwiftUI work.
@propertyWrapper final class State<Value> {
    var wrappedValue: Value
    init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
}
@MainActor final class Pause {
    var pending: [CheckedContinuation<Void, Never>] = []
    func stop() async { await withCheckedContinuation { pending.append($0) } }
    func started(_ count: Int = 1) async { while pending.count < count { await Task.yield() } }
    func resume() { pending.removeFirst().resume() }
}
@MainActor enum Calls { static var opened: [String] = [] }
let MKLaunchOptionsDirectionsModeKey = "mode", MKLaunchOptionsDirectionsModeWalking = "walking"
enum Campus: CaseIterable {
    case nanhu, hunnan
    var title: String { self == .nanhu ? "南湖校区" : "浑南校区" }
    var address: String { title + "校址" }
}
struct Token { let latitude: String; let longitude = "fixture" }
final class Item {
    let name: String?
    init(_ title: String) { name = title }
    var url: URL? { URL(string: "https://example.invalid/") }
    var coordinate: Token { Token(latitude: name!) }
    var mapItem: Item { self }
    @MainActor func openInMaps(launchOptions: [String: String]) { Calls.opened.append(name!) }
}
struct CampusMapPlace {
    let item: Item
    var id: String { item.name! }
    var coordinate: Token { item.coordinate }
}
struct CampusEntranceMapPlace {
    struct Building {
        let id: String, campus: String
    }
    let building: Building, id: String, title: String
    init(_ building: String, _ gate: String, campus: String = "main") {
        self.building = Building(id: building, campus: campus)
        id = campus + building + gate
        title = building + " · " + gate + "门"
    }
    var door: Item { Item(id) }
}
@MainActor final class UIView {
    var text: String?, title: String?, onSelect: ((Int) -> Void)?, action: (() -> Void)?
    var selectedSegmentIndex = 0, isHidden = false, arrangedSubviews: [UIView] = []
    weak var parent: UIView?
    func addArrangedSubview(_ v: UIView) { v.parent = self; arrangedSubviews.append(v) }
    func removeFromSuperview() { parent?.arrangedSubviews.removeAll { $0 === self }; parent = nil }
    func resignFirstResponder() {}
    func row(_ name: String) -> UIView? {
        if text == name { return self }
        for v in arrangedSubviews { if let match = v.row(name) { return match } }
        return nil
    }
}
typealias UISearchBar = UIView
enum UIColor { case systemOrange }
@MainActor enum UIApplication {
    static let shared = UIApplicationStub()
    struct UIApplicationStub { @MainActor func open(_ url: URL) { Calls.opened.append("website") } }
}
final class CampusMapAnnotation {
    let id: String, title: String, coordinate: Token, isDoor: Bool
    init(id: String, title: String, coordinate: Token, isDoor: Bool) {
        self.id = id; self.title = title; self.coordinate = coordinate; self.isDoor = isDoor
    }
}
struct MKAnnotationView { var annotation: AnyObject? }
struct MKCoordinateRegion { init(center: Token, latitudinalMeters: Int, longitudinalMeters: Int) {} }
final class MKMapView {
    var selectedAnnotations: [AnyObject] = []
    func addAnnotations(_ values: [CampusMapAnnotation]) {}
    func removeAnnotations(_ values: [CampusMapAnnotation]) {
        selectedAnnotations.removeAll { selected in values.contains { $0 === selected } }
    }
    func showAnnotations(_ values: [CampusMapAnnotation], animated: Bool) {}
    func setRegion(_ region: MKCoordinateRegion, animated: Bool) {}
    func selectAnnotation(_ point: CampusMapAnnotation, animated: Bool) { selectedAnnotations = [point] }
    func deselectAnnotation(_ point: AnyObject, animated: Bool) { selectedAnnotations.removeAll { $0 === point } }
}
@Observable @MainActor final class Store {
    var places: [CampusMapPlace] = []
    var loading = false
    var error: String?
    var operation: Task<Void, Never>?
    var request = UUID()
    var searches: [String] = []
    func search(campus: Campus, keyword: String) async {
        cancel(); loading = true; places = []; searches.append(campus.title + keyword)
    }
}
@MainActor final class Projection {
    let pause = Pause(), datum = 0
    func resolve() async { await pause.stop() }
}
@MainActor final class MapPage {
    @Observable final class Session { var requestEpoch = UUID() }
    final class Environment { let session = Session(); var repository: Environment { self }; let campus = Campus.nanhu }
    let environment = Environment(), navigationItem = UIView(), campusSwitch = UIView(), map = MKMapView()
    let search = UISearchBar(), detail = UIView(), results = UIView(), address = UIView(), store = Store(), projection = Projection()
    var initialCampus: Campus? = .nanhu, campus = Campus.nanhu, account: UUID?
    var isActive = true, visible = true, expanded = true, searchTask: Task<Void, Never>?
    var entranceError: String?, entrances: [CampusEntranceMapPlace] = []
    var annotations: [String: CampusMapAnnotation] = [:], displayKey: [String] = []
    var selectedDoorID: String?
    func loadEntrances() {}
    func updateChipAppearance() {}
    func cardActionRow(title: String, subtitle: String? = nil, symbol: String, chevron: String = "", action: @escaping () -> Void) -> UIView {
        let row = UIView(); row.text = title; row.action = action; return row
    }
    func cardContainer(rows: [UIView]) -> UIView {
        let view = UIView(); for row in rows { view.addArrangedSubview(row) }; return view
    }
    func label(_ text: String, color: UIColor? = nil) -> UIView { let row = UIView(); row.text = text; return row }
    func openModel(entry: String) { Calls.opened.append("view " + entry) }
}
