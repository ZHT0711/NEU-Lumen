import SwiftUI
import MapKit
import Observation
import UIKit

struct CampusMapPlace: Identifiable {
    let item: MKMapItem
    var coordinate: CLLocationCoordinate2D {
        if #available(iOS 26.0, *) { return item.location.coordinate }
        else { return item.placemark.coordinate }
    }
    var id: String { "\(item.name ?? "")|\(coordinate.latitude)|\(coordinate.longitude)" }
}

private struct CampusEntranceMapPlace: Identifiable {
    let building: IndoorBuilding
    let entrance: CampusEntrance
    var id: String { entrance.id }
    var title: String { building.name + " · " + (building.room(entrance.gateID)?.title ?? "楼门") }
    @MainActor var door: JourneyDoor {
        JourneyDoor(name: title, coordinate: CampusMapProjection.shared.coordinate(latitude: entrance.latitude, longitude: entrance.longitude),
                    approximateAccuracyMeters: entrance.approximateAccuracyMeters)
    }
}

@MainActor @Observable
final class CampusMapStore {
    private(set) var places: [CampusMapPlace] = []
    private(set) var loading = false
    private(set) var error: String?
    private var operation: MKLocalSearch?
    private var request = UUID()
    private var anchors: [String: MKMapItem] = [:]

    func cancel() {
        request = UUID()
        operation?.cancel()
        operation = nil
        loading = false
    }

    func search(campus: Campus, keyword: String) async {
        cancel()
        let token = request
        loading = true
        error = nil
        places = []
        defer { if request == token { loading = false } }
        do {
            let anchor: MKMapItem
            if let cached = anchors[campus.rawValue] { anchor = cached }
            else {
                let query = MKLocalSearch.Request()
                query.naturalLanguageQuery = "东北大学 " + campus.title + " " + campus.address
                let search = MKLocalSearch(request: query)
                operation = search
                let response = try await search.start()
                guard request == token, !Task.isCancelled else { return }
                guard let match = response.mapItems.first(where: { ($0.name ?? "").contains("东北大学") }) else {
                    throw NetworkError(message: "地图暂未返回该校区，请稍后重试")
                }
                anchor = match
                anchors[campus.rawValue] = match
            }
            guard request == token, !Task.isCancelled else { return }
            let center = CampusMapPlace(item: anchor).coordinate
            let term = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
            if term.isEmpty { places = [CampusMapPlace(item: anchor)]; return }
            let query = MKLocalSearch.Request()
            query.naturalLanguageQuery = "东北大学 " + campus.title + " " + term
            query.region = MKCoordinateRegion(center: center, latitudinalMeters: 3500, longitudinalMeters: 3500)
            let search = MKLocalSearch(request: query)
            operation = search
            let response = try await search.start()
            guard request == token, !Task.isCancelled else { return }
            let origin = CLLocation(latitude: center.latitude, longitude: center.longitude)
            var seen = Set<String>()
            places = response.mapItems.map(CampusMapPlace.init).filter { place in
                let location = CLLocation(latitude: place.coordinate.latitude, longitude: place.coordinate.longitude)
                return location.distance(from: origin) <= 5000 && seen.insert(place.id).inserted
            }
        } catch {
            guard request == token, !Task.isCancelled else { return }
            self.error = NetworkError.from(error).message
        }
    }
}

struct NativeCampusMapView: View {
    var active = true
    var initialCampus: Campus?
    @Environment(AppEnvironment.self) private var environment
    @State private var destination: Destination?

    private enum Destination: Hashable { case indoor, journey }

    var body: some View {
        Page(environment: environment, active: active, campus: initialCampus,
             indoor: { destination = .indoor }, journey: { destination = .journey })
            .navigationDestination(item: $destination) { destination in
                switch destination {
                case .indoor: IndoorNavigationView()
                case .journey: CampusJourneyView()
                }
            }
    }

    private struct Page: UIViewControllerRepresentable {
        let environment: AppEnvironment
        let active: Bool
        let campus: Campus?
        let indoor: () -> Void
        let journey: () -> Void

        func makeUIViewController(context: Context) -> CampusMapController {
            CampusMapController(environment: environment, active: active, initialCampus: campus)
        }

        func updateUIViewController(_ controller: CampusMapController, context: Context) {
            controller.openIndoor = indoor
            controller.openJourney = journey
            controller.setActive(active)
        }
    }
}

final class CampusMapController: UIViewController, UISearchBarDelegate, MKMapViewDelegate {
    private let environment: AppEnvironment
    private let initialCampus: Campus?
    private let store = CampusMapStore()
    private let map = MKMapView()
    private let search = UISearchBar()
    private let campusSwitch = CampusSegmentedControl(titles: Campus.allCases.map(\.title), label: "校区")
    private let address = UILabel()
    private let detail = UIStackView()
    private let results = UIStackView()
    private var campus: Campus
    private var isActive: Bool
    private var visible = false
    private var account: UUID?
    private var searchTask: Task<Void, Never>?
    private var entrances: [CampusEntranceMapPlace] = []
    private var entranceError: String?
    private var annotations: [String: CampusMapAnnotation] = [:]
    private var displayKey: [String] = []
    private var expanded = false
    var openIndoor: (() -> Void)?
    var openJourney: (() -> Void)?

    init(environment: AppEnvironment, active: Bool = true, initialCampus: Campus? = nil) {
        self.environment = environment
        self.initialCampus = initialCampus
        isActive = active
        campus = initialCampus ?? environment.repository.campus
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    deinit { searchTask?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.title = initialCampus?.title ?? "校园地图"
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = .systemGroupedBackground
        buildContent()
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
        searchTask?.cancel()
        store.cancel()
    }

    func setActive(_ active: Bool) {
        guard isActive != active else { return }
        isActive = active
        if active { load() }
        else { searchTask?.cancel(); store.cancel() }
    }

    private var visibleEntrances: [CampusEntranceMapPlace] {
        let term = (search.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return entrances.filter { $0.building.campus == (campus == .hunnan ? "south" : "main") &&
            (term.isEmpty || term == "教学楼" || $0.title.localizedStandardContains(term)) }
    }

    private func observe() {
        let (epoch, places) = withObservationTracking {
            _ = (store.loading, store.error, CampusMapProjection.shared.datum)
            return (environment.session.requestEpoch, store.places)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        if account != epoch {
            account = epoch
            campus = initialCampus ?? environment.repository.campus
            search.text = nil
            campusSwitch.selectedSegmentIndex = Campus.allCases.firstIndex(of: campus) ?? 0
            address.text = campus.address
            load()
        }
        refreshAnnotations(places)
        renderResults()
    }

    private func load() {
        guard isActive, visible else { return }
        search.resignFirstResponder()
        let target = campus, keyword = search.text ?? ""
        searchTask?.cancel()
        searchTask = Task { [weak self, store] in
            await CampusMapProjection.shared.resolve()
            guard let self, !Task.isCancelled else { return }
            self.loadEntrances()
            self.refreshAnnotations(store.places)
            self.renderResults()
            await store.search(campus: target, keyword: keyword)
        }
    }

    private func loadEntrances() {
        guard entrances.isEmpty else { return }
        do {
            let catalog = try IndoorCatalog.bundled()
            let locations = try CampusEntranceCatalog.bundled(catalog: catalog)
            entrances = locations.entrances.compactMap { entrance in
                catalog.buildings.first(where: { $0.id == entrance.buildingID }).map {
                    CampusEntranceMapPlace(building: $0, entrance: entrance)
                }
            }
            entranceError = nil
        } catch { entranceError = "预置楼门暂未能读取，可重新打开页面或更新应用。" }
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) { load() }

    func searchBar(_ searchBar: UISearchBar, textDidChange text: String) {
        refreshAnnotations(store.places)
        renderResults()
    }

    private func buildContent() {
        let indoor = button("楼内导航", subtitle: "Pathly · 查教室、找楼梯与电梯", icon: "building.2.crop.circle") { [weak self] in self?.openIndoor?() }
        let journey = button("跨楼路线 · 楼内 + Apple 地图步行", icon: "point.topleft.down.to.point.bottomright.curvepath") {
            [weak self] in self?.openJourney?()
        }
        campusSwitch.onSelect = { [weak self] index in
            guard let self, Campus.allCases.indices.contains(index) else { return }
            self.campus = Campus.allCases[index]
            self.address.text = self.campus.address
            self.load()
        }

        address.text = campus.address
        address.font = .preferredFont(forTextStyle: .footnote)
        address.adjustsFontForContentSizeCategory = true
        address.numberOfLines = 0
        address.textColor = .secondaryLabel
        search.placeholder = "搜索教学楼、食堂或地点"
        search.searchBarStyle = .minimal
        search.autocorrectionType = .no
        search.delegate = self
        let find = button("搜索", icon: "magnifyingglass") { [weak self] in self?.load() }
        let searchRow = UIStackView(arrangedSubviews: [search, find])
        searchRow.alignment = .center
        searchRow.spacing = 4
        find.setContentCompressionResistancePriority(.required, for: .horizontal)
        let keywords = keywordList()

        map.delegate = self
        map.showsCompass = true
        map.showsScale = true
        map.layer.cornerRadius = 18
        map.clipsToBounds = true
        map.heightAnchor.constraint(equalToConstant: 280).isActive = true
        map.accessibilityLabel = "校园地图"
        for stack in [detail, results] {
            stack.axis = .vertical
            stack.spacing = 8
        }

        let content = UIStackView(arrangedSubviews: [indoor, journey, campusSwitch, address, searchRow, keywords, map, detail, results])
        content.axis = .vertical
        content.spacing = 12
        content.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.keyboardDismissMode = .interactive
        view.addSubview(scroll)
        scroll.addSubview(content)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: safe.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            content.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            content.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            content.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -16),
            content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
        ])
    }

    private func keywordList() -> UIScrollView {
        let choices = ["校区", "教学楼", "食堂", "图书馆", "体育馆"].map { title in
            button(title) { [weak self] in
                self?.search.text = title == "校区" ? "" : title
                self?.load()
            }
        }
        let row = UIStackView(arrangedSubviews: choices)
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            row.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            row.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            scroll.heightAnchor.constraint(equalTo: row.heightAnchor)
        ])
        return scroll
    }

    private func button(_ title: String, subtitle: String? = nil, icon: String? = nil, action: @escaping () -> Void) -> UIButton {
        var style = UIButton.Configuration.tinted()
        style.title = title
        style.subtitle = subtitle
        style.image = icon.flatMap { UIImage(systemName: $0) }
        style.imagePadding = 8
        style.titleLineBreakMode = .byWordWrapping
        let button = UIButton(configuration: style)
        button.contentHorizontalAlignment = .leading
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.addAction(UIAction { _ in action() }, for: .primaryActionTriggered)
        return button
    }

    private func label(_ text: String, color: UIColor = .secondaryLabel) -> UILabel {
        let label = UILabel()
        label.text = text
        label.textColor = color
        label.font = .preferredFont(forTextStyle: .footnote)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        return label
    }

    private func refreshAnnotations(_ places: [CampusMapPlace]) {
        let doors = visibleEntrances.map { place in
            CampusMapAnnotation(id: place.id, title: place.title, coordinate: place.door.coordinate, isDoor: true)
        }
        let points = doors + places.map { place in
            CampusMapAnnotation(id: place.id, title: place.item.name ?? "校园地点", coordinate: place.coordinate, isDoor: false)
        }
        let key = points.map { "\($0.id)|\($0.coordinate.latitude)|\($0.coordinate.longitude)" }
        guard key != displayKey else { return }
        displayKey = key
        map.removeAnnotations(Array(annotations.values))
        annotations = Dictionary(points.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        map.addAnnotations(Array(annotations.values))
        if points.count == 1, let point = points.first {
            map.setRegion(MKCoordinateRegion(center: point.coordinate, latitudinalMeters: 650, longitudinalMeters: 650), animated: false)
        } else if !points.isEmpty { map.showAnnotations(Array(annotations.values), animated: false) }
        renderSelectedDoor(nil)
    }

    private func focus(_ id: String) {
        guard let annotation = annotations[id] else { return }
        map.setRegion(MKCoordinateRegion(center: annotation.coordinate, latitudinalMeters: 500, longitudinalMeters: 500), animated: true)
        map.selectAnnotation(annotation, animated: true)
        renderSelectedDoor(annotation.isDoor ? id : nil)
    }

    func mapView(_ mapView: MKMapView, viewFor annotation: any MKAnnotation) -> MKAnnotationView? {
        guard let point = annotation as? CampusMapAnnotation else { return nil }
        let identifier = point.isDoor ? "door" : "place"
        let marker = mapView.dequeueReusableAnnotationView(withIdentifier: identifier) as? MKMarkerAnnotationView
            ?? MKMarkerAnnotationView(annotation: point, reuseIdentifier: identifier)
        marker.annotation = point
        marker.markerTintColor = point.isDoor ? .systemBlue : .systemOrange
        marker.glyphImage = UIImage(systemName: point.isDoor ? "door.left.hand.open" : "mappin")
        marker.canShowCallout = true
        return marker
    }

    func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
        if let point = view.annotation as? CampusMapAnnotation { renderSelectedDoor(point.isDoor ? point.id : nil) }
    }

    func mapView(_ mapView: MKMapView, didDeselect view: MKAnnotationView) {
        let selected = mapView.selectedAnnotations.first as? CampusMapAnnotation
        renderSelectedDoor(selected?.isDoor == true ? selected?.id : nil)
    }

    private func renderSelectedDoor(_ id: String?) {
        detail.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard let id, let place = visibleEntrances.first(where: { $0.id == id }) else { detail.isHidden = true; return }
        detail.isHidden = false
        detail.addArrangedSubview(label(place.title, color: .label))
        detail.addArrangedSubview(label("预置入口 · 可在跨楼路线中微调"))
        detail.addArrangedSubview(button("步行到这个楼门", icon: "figure.walk") {
            place.door.mapItem.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking])
        })
    }

    private func renderResults() {
        results.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let entrances = visibleEntrances
        results.addArrangedSubview(button("已标注 \(entrances.count) 个楼门", icon: expanded ? "chevron.down" : "chevron.right") {
            [weak self] in
            guard let self else { return }
            self.expanded.toggle()
            self.renderResults()
        })
        if expanded {
            for place in entrances {
                results.addArrangedSubview(button(place.title, icon: "mappin.and.ellipse") { [weak self] in self?.focus(place.id) })
            }
        }
        results.addArrangedSubview(label("蓝色为按 Pathly 楼门图与公开地图配准的预置入口，尚未现场实测。建筑轮廓 © OpenStreetMap 贡献者；材料馆参考 Esri World Imagery。"))
        results.addArrangedSubview(button("地图数据来源与许可", icon: "link") {
            if let url = URL(string: "https://www.openstreetmap.org/copyright") { UIApplication.shared.open(url) }
        })
        if let entranceError { results.addArrangedSubview(label(entranceError, color: .systemOrange)) }
        if store.loading { results.addArrangedSubview(label("正在搜索校园地点…")) }
        if let error = store.error {
            results.addArrangedSubview(label(error, color: .systemOrange))
            results.addArrangedSubview(button("重新搜索", icon: "arrow.clockwise") { [weak self] in self?.load() })
        } else if !store.loading && store.places.isEmpty && entrances.isEmpty {
            results.addArrangedSubview(label("暂无匹配地点，可更换关键词或校区重试。"))
        }
        for place in store.places {
            results.addArrangedSubview(button(place.item.name ?? "校园地点", icon: "mappin.and.ellipse") { [weak self] in self?.focus(place.id) })
            results.addArrangedSubview(button("步行导航", icon: "figure.walk") {
                place.item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking])
            })
            if let url = place.item.url {
                results.addArrangedSubview(button("地点网站", icon: "link") { UIApplication.shared.open(url) })
            }
        }
        results.addArrangedSubview(label("地点由系统地图实时检索，结果范围为所选校区附近。步行导航在系统地图中打开。"))
    }
}

private final class CampusMapAnnotation: NSObject, MKAnnotation {
    let id: String
    let title: String?
    let coordinate: CLLocationCoordinate2D
    let isDoor: Bool

    init(id: String, title: String, coordinate: CLLocationCoordinate2D, isDoor: Bool) {
        self.id = id
        self.title = title
        self.coordinate = coordinate
        self.isDoor = isDoor
    }
}
