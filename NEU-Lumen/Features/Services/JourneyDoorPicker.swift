import MapKit
import Observation
import UIKit

final class JourneyDoorPickerController: UIViewController, UISearchBarDelegate, MKMapViewDelegate {
    private let building: IndoorBuilding
    private let gate: String
    private var presets: [JourneyDoor]
    private let reset: () -> Void
    private let choose: (JourneyDoor) -> Void
    private let searchBar = UISearchBar()
    private let map = MKMapView()
    private let selected = UILabel()
    private let status = UIStackView()
    private var door: JourneyDoor?
    private var results: [CampusMapPlace] = []
    private var region: MKCoordinateRegion?
    private var operation: MKLocalSearch?
    private var task: Task<Void, Never>?
    private var request = UUID()
    private var loading = false
    private var error: String?
    private var datum = CampusMapProjection.shared.datum
    private lazy var confirm = UIBarButtonItem(title: "使用此位置",
        primaryAction: UIAction { [weak self] _ in self?.accept() })

    init(building: IndoorBuilding, gate: String, existing: JourneyDoor?, presets: [JourneyDoor],
         reset: @escaping () -> Void, choose: @escaping (JourneyDoor) -> Void) {
        self.building = building
        self.gate = gate
        self.presets = presets
        self.reset = reset
        self.choose = choose
        door = existing
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    deinit { task?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "楼门位置"
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel,
            primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        navigationItem.rightBarButtonItem = confirm
        view.backgroundColor = .systemGroupedBackground
        buildContent()
        observeDatum()
        if let door {
            let nearby = MKCoordinateRegion(center: door.coordinate, latitudinalMeters: 450, longitudinalMeters: 450)
            region = nearby
            map.setRegion(nearby, animated: false)
        } else { startSearch() }
        render()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        cancelSearch()
        render()
    }

    private func buildContent() {
        let heading = label(building.campusName + " · " + building.name + " · " + gate, style: .headline)
        heading.textColor = .label
        let explanation = label("已按 Pathly 楼门图预置各入口。可放大地图点按微调；预置位置为图上配准，楼门开放情况以现场为准。")
        map.delegate = self
        map.showsScale = true
        map.showsCompass = true
        map.heightAnchor.constraint(equalToConstant: 330).isActive = true
        map.layer.cornerRadius = 16
        map.clipsToBounds = true
        map.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(mapTapped)))

        searchBar.placeholder = "搜索建筑或附近地标"
        searchBar.text = "东北大学 " + building.campusName + " " + building.name
        searchBar.searchBarStyle = .minimal
        searchBar.autocorrectionType = .no
        searchBar.delegate = self
        selected.font = .preferredFont(forTextStyle: .caption1)
        selected.adjustsFontForContentSizeCategory = true
        selected.textColor = .secondaryLabel
        selected.numberOfLines = 0
        status.axis = .vertical
        status.spacing = 8

        let resetButton = button("恢复这个楼门的预置位置", symbol: "arrow.counterclockwise") { [weak self] in
            self?.reset()
            self?.dismiss(animated: true)
        }
        var views: [UIView] = [heading, explanation, searchBar, map, selected, resetButton, status]
        if let url = building.gateImageURL {
            views.append(button("对照 Pathly 楼门平面图", symbol: "door.left.hand.open") { [weak self] in
                guard let self else { return }
                let reference = IndoorMapDisplayController(title: self.building.name + " · 楼门", source: .reference(url))
                self.navigationController?.pushViewController(reference, animated: true)
            })
        }
        let content = UIStackView(arrangedSubviews: views)
        content.axis = .vertical
        content.spacing = 12
        content.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .interactive
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(content)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: safe.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            content.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            content.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            content.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -16),
            content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
        ])
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        searchBar.resignFirstResponder()
        startSearch()
    }

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        guard loading || !results.isEmpty || error != nil else { return }
        cancelSearch()
        results = []
        error = nil
        render()
    }

    @objc private func mapTapped(_ gesture: UITapGestureRecognizer) {
        let coordinate = map.convert(gesture.location(in: map), toCoordinateFrom: map)
        guard CLLocationCoordinate2DIsValid(coordinate) else { return }
        door = JourneyDoor(name: building.name + " · " + gate, coordinate: coordinate)
        render()
    }

    func mapView(_ mapView: MKMapView, viewFor annotation: any MKAnnotation) -> MKAnnotationView? {
        let active = (annotation as? MKPointAnnotation)?.subtitle == "已选"
        let id = active ? "ChosenDoor" : "ReferenceDoor"
        let marker = mapView.dequeueReusableAnnotationView(withIdentifier: id) as? MKMarkerAnnotationView
            ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: id)
        marker.annotation = annotation
        marker.markerTintColor = active ? .systemBlue : .systemGray
        return marker
    }

    private func accept() {
        guard let door else { return }
        choose(door)
        dismiss(animated: true)
    }

    private func observeDatum() {
        let newest = withObservationTracking { CampusMapProjection.shared.datum } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeDatum() }
        }
        guard newest != datum else { return }
        if let door {
            let point = CampusGeoPoint(latitude: door.coordinate.latitude, longitude: door.coordinate.longitude)
                .converted(from: datum, to: newest)
            let coordinate = CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude)
            self.door = JourneyDoor(name: door.name, coordinate: coordinate, approximateAccuracyMeters: door.approximateAccuracyMeters)
            map.setRegion(MKCoordinateRegion(center: coordinate, latitudinalMeters: 450, longitudinalMeters: 450), animated: false)
        }
        presets = presets.map { preset in
            let point = CampusGeoPoint(latitude: preset.coordinate.latitude, longitude: preset.coordinate.longitude)
                .converted(from: datum, to: newest)
            return JourneyDoor(name: preset.name, coordinate: CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude),
                               approximateAccuracyMeters: preset.approximateAccuracyMeters)
        }
        datum = newest
        cancelSearch()
        results = []
        error = nil
        region = nil
        render()
    }

    private func render() {
        confirm.isEnabled = door != nil
        selected.isHidden = door == nil
        if let door {
            selected.text = "选中坐标：\(door.coordinate.latitude.formatted(.number.precision(.fractionLength(5))))，\(door.coordinate.longitude.formatted(.number.precision(.fractionLength(5))))"
        }
        map.removeAnnotations(map.annotations)
        let annotations = presets.filter { $0.key != door?.key }.map { annotation($0, active: false) }
        map.addAnnotations(annotations)
        if let door { map.addAnnotation(annotation(door, active: true)) }

        status.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if loading { status.addArrangedSubview(label("正在搜索 Apple 地图…")) }
        if let error { status.addArrangedSubview(label(error, color: .systemOrange)) }
        for result in results {
            status.addArrangedSubview(button(result.item.name ?? "地图地点", symbol: "magnifyingglass") { [weak self] in
                self?.door = nil
                self?.map.setRegion(MKCoordinateRegion(center: result.coordinate, latitudinalMeters: 450, longitudinalMeters: 450), animated: true)
                self?.render()
            })
        }
    }

    private func annotation(_ door: JourneyDoor, active: Bool) -> MKPointAnnotation {
        let point = MKPointAnnotation()
        point.title = door.name
        point.subtitle = active ? "已选" : nil
        point.coordinate = door.coordinate
        return point
    }

    private func label(_ text: String, style: UIFont.TextStyle = .subheadline, color: UIColor = .secondaryLabel) -> UILabel {
        let value = UILabel()
        value.text = text
        value.font = .preferredFont(forTextStyle: style)
        value.adjustsFontForContentSizeCategory = true
        value.numberOfLines = 0
        value.textColor = color
        return value
    }

    private func button(_ title: String, symbol: String, action: @escaping () -> Void) -> UIButton {
        var style = UIButton.Configuration.tinted()
        style.title = title
        style.image = UIImage(systemName: symbol)
        style.imagePadding = 8
        style.titleLineBreakMode = .byWordWrapping
        let button = UIButton(configuration: style)
        button.contentHorizontalAlignment = .leading
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.addAction(UIAction { _ in action() }, for: .primaryActionTriggered)
        return button
    }

    private func startSearch() {
        cancelSearch()
        let term = (searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        results = []
        error = nil
        loading = !term.isEmpty
        render()
        guard !term.isEmpty else { return }
        let token = request
        task = Task { [weak self] in await self?.search(term, token: token) }
    }

    private func cancelSearch() {
        request = UUID()
        task?.cancel()
        task = nil
        operation?.cancel()
        operation = nil
        loading = false
    }

    @MainActor private func search(_ term: String, token: UUID) async {
        guard request == token, !Task.isCancelled else { return }
        defer {
            if request == token {
                loading = false
                operation = nil
                task = nil
                render()
            }
        }
        do {
            if region == nil {
                let campus: Campus = building.campus == "south" ? .hunnan : .nanhu
                let anchorQuery = MKLocalSearch.Request()
                anchorQuery.naturalLanguageQuery = "东北大学 " + campus.title + " " + campus.address
                let anchorSearch = MKLocalSearch(request: anchorQuery); operation = anchorSearch
                let response = try await anchorSearch.start()
                guard request == token, !Task.isCancelled else { return }
                if let anchor = response.mapItems.first(where: { ($0.name ?? "").contains("东北大学") }) {
                    let center = CampusMapPlace(item: anchor).coordinate
                    region = MKCoordinateRegion(center: center, latitudinalMeters: 2500, longitudinalMeters: 2500)
                    if door == nil, let region { map.setRegion(region, animated: true) }
                }
            }
            let query = MKLocalSearch.Request(); query.naturalLanguageQuery = term
            if let region { query.region = region }
            let search = MKLocalSearch(request: query); operation = search
            let response = try await search.start()
            guard request == token, !Task.isCancelled else { return }
            results = response.mapItems.map(CampusMapPlace.init)
            if results.isEmpty { error = "未找到该建筑，可更换地标关键词，或直接在地图上放大选取楼门。" }
        } catch {
            guard request == token, !Task.isCancelled else { return }
            self.error = "地图检索暂不可用，可重试；已确认的位置仍会保留。"
        }
    }
}
