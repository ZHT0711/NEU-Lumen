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

struct CampusEntranceMapPlace: Identifiable {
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
        error = nil
        places = []
    }

    func search(campus: Campus, keyword: String) async {
        cancel()
        let token = request
        loading = true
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
    private let projection = CampusMapProjection.shared
    private let map = MKMapView()
    private let search = UISearchBar()
    private let campusSwitch = CampusSegmentedControl(titles: Campus.allCases.map(\.title), label: "校区")
    private let address = UILabel()
    private let detail = UIStackView()
    private let results = UIStackView()
    private var chipButtons: [(title: String, button: UIButton)] = []
    private var campus: Campus
    private var isActive: Bool
    private var visible = false
    private var account: UUID?
    private var searchTask: Task<Void, Never>?
    private var entrances: [CampusEntranceMapPlace] = []
    private var entranceError: String?
    private var annotations: [String: CampusMapAnnotation] = [:]
    private var displayKey: [String] = []
    private var selectedDoorID: String?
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
        view.tintColor = AppTheme.interactiveTint
        buildContent()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (controller: CampusMapController, _) in
            controller.updateChipAppearance()
        }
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
        let epoch = withObservationTracking {
            _ = (store.loading, store.error, store.places, projection.datum)
            return environment.session.requestEpoch
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        if account != epoch {
            account = epoch
            campus = initialCampus ?? environment.repository.campus
            search.text = nil
            campusSwitch.selectedSegmentIndex = Campus.allCases.firstIndex(of: campus) ?? 0
            renderSelectedDoor(nil)
            for pin in map.selectedAnnotations { map.deselectAnnotation(pin, animated: false) }
            load()
            return
        }
        refreshAnnotations(store.places)
        renderResults()
    }

    private func resetSearch() {
        searchTask?.cancel()
        store.cancel()
        updateChipAppearance()
        refreshAnnotations(store.places)
        renderResults()
    }

    private func load() {
        address.text = campus.address
        if initialCampus != nil { navigationItem.title = campus.title }
        // Invalidate the old buttons before the shared resolver can suspend.
        if isActive && visible { loadEntrances() }
        resetSearch()
        guard isActive, visible else { return }
        search.resignFirstResponder()
        let target = campus, keyword = search.text ?? ""
        searchTask = Task { [weak self, store, projection] in
            guard !Task.isCancelled else { return }
            await projection.resolve()
            guard !Task.isCancelled, self?.canInteract == true else { return }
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
        resetSearch()
    }

    private func buildContent() {
        let navCard = cardContainer(rows: [
            cardActionRow(title: "3D 校园", subtitle: "旋转模型、选择楼门并衔接楼内路线", symbol: "cube") { [weak self] in
                self?.openModel()
            },
            cardActionRow(title: "楼内导航", subtitle: "Pathly · 查教室、找楼梯与电梯", symbol: "building.2.crop.circle") { [weak self] in
                self?.openIndoor?()
            },
            cardActionRow(title: "跨楼路线", subtitle: "楼内 + Apple 地图步行衔接", symbol: "point.topleft.down.to.point.bottomright.curvepath") { [weak self] in
                self?.openJourney?()
            }
        ])

        campusSwitch.onSelect = { [weak self] index in
            guard let self, Campus.allCases.indices.contains(index), self.campus != Campus.allCases[index] else { return }
            self.campus = Campus.allCases[index]
            self.load()
        }

        address.text = campus.address
        address.font = AppTheme.font(.caption1, weight: .regular)
        address.adjustsFontForContentSizeCategory = true
        address.numberOfLines = 0
        address.textColor = .secondaryLabel

        search.placeholder = "搜索教学楼、食堂或地点"
        search.searchBarStyle = .minimal
        search.autocorrectionType = .no
        search.delegate = self

        var findConfig = UIButton.Configuration.plain()
        findConfig.title = "搜索"
        findConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = AppTheme.font(.subheadline, weight: .semibold)
            return out
        }
        let find = UIButton(configuration: findConfig, primaryAction: UIAction { [weak self] _ in
            UISelectionFeedbackGenerator().selectionChanged()
            self?.load()
        })
        find.heightAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
        find.setContentCompressionResistancePriority(.required, for: .horizontal)
        let searchRow = UIStackView(arrangedSubviews: [search, find])
        searchRow.alignment = .center
        searchRow.spacing = 2
        let keywords = keywordList()

        let mapConfig = MKStandardMapConfiguration(elevationStyle: .realistic)
        map.preferredConfiguration = mapConfig
        map.delegate = self
        map.showsCompass = true
        map.showsScale = true
        map.layer.cornerRadius = 20
        map.layer.cornerCurve = .continuous
        map.clipsToBounds = true
        map.heightAnchor.constraint(equalToConstant: 268).isActive = true
        map.accessibilityLabel = "校园地图"

        detail.axis = .vertical
        detail.spacing = 8
        detail.isHidden = true
        results.axis = .vertical
        results.spacing = 10

        let content = UIStackView(arrangedSubviews: [navCard, campusSwitch, address, searchRow, keywords, map, detail, results])
        content.axis = .vertical
        content.spacing = 10
        content.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.keyboardDismissMode = .interactive
        scroll.contentInset.bottom = 44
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
            content.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 12),
            content.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
        ])
    }

    private func openModel(entry: String? = nil) {
        loadEntrances()
        let model = CampusModelPage(campus: campus, entries: entrances, selected: entry,
                                    resolveMap: projection.resolve).environment(environment)
        let page = UIHostingController(rootView: model)
        page.modalPresentationStyle = .fullScreen
        present(page, animated: true)
    }

    private func keywordList() -> UIScrollView {
        chipButtons = ["校区", "教学楼", "食堂", "图书馆", "体育馆"].map { title in
            let button = UIButton(type: .system)
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
            button.addAction(UIAction { [weak self] _ in
                UISelectionFeedbackGenerator().selectionChanged()
                self?.search.text = title == "校区" ? "" : title
                self?.load()
            }, for: .primaryActionTriggered)
            return (title, button)
        }
        updateChipAppearance()
        let row = UIStackView(arrangedSubviews: chipButtons.map(\.button))
        row.spacing = 8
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

    private func updateChipAppearance() {
        let current = (search.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        for (title, button) in chipButtons {
            let active = (title == "校区" && current.isEmpty) || current == title
            var style = AppTheme.actionButton(prominent: active)
            style.title = title
            style.cornerStyle = .capsule
            style.contentInsets = .init(top: 7, leading: 14, bottom: 7, trailing: 14)
            style.baseBackgroundColor = active ? AppTheme.tintColor : .secondarySystemGroupedBackground
            style.baseForegroundColor = active ? .white : .label
            style.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = AppTheme.font(.footnote, weight: active ? .semibold : .medium)
                return out
            }
            button.configuration = style
            button.accessibilityTraits = active ? [.button, .selected] : .button
        }
    }

    private func cardContainer(rows: [UIView]) -> UIView {
        let card = UIView()
        AppTheme.styleSectionCard(card)
        card.clipsToBounds = true

        let stack = UIStackView()
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        for (index, item) in rows.enumerated() {
            stack.addArrangedSubview(item)
            if index < rows.count - 1 {
                let dividerWrap = UIView()
                let line = UIView()
                line.backgroundColor = .separator.withAlphaComponent(0.45)
                line.translatesAutoresizingMaskIntoConstraints = false
                dividerWrap.addSubview(line)
                NSLayoutConstraint.activate([
                    line.heightAnchor.constraint(equalToConstant: 0.5),
                    line.leadingAnchor.constraint(equalTo: dividerWrap.leadingAnchor, constant: 56),
                    line.trailingAnchor.constraint(equalTo: dividerWrap.trailingAnchor),
                    line.topAnchor.constraint(equalTo: dividerWrap.topAnchor),
                    line.bottomAnchor.constraint(equalTo: dividerWrap.bottomAnchor)
                ])
                stack.addArrangedSubview(dividerWrap)
            }
        }
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor)
        ])
        return card
    }

    private func cardActionRow(title: String, subtitle: String? = nil, symbol: String, chevron: String = "chevron.right",
                               action: @escaping () -> Void) -> UIControl {
        let row = MapCardRowControl(action: action)
        let badge = UIImageView(image: CampusSymbolBadge.image(symbol: symbol, tint: nil, traits: traitCollection))
        badge.contentMode = .scaleAspectFit
        badge.widthAnchor.constraint(equalToConstant: 29).isActive = true
        badge.heightAnchor.constraint(equalToConstant: 29).isActive = true

        let titleLabel = UILabel()
        titleLabel.text = title
        titleLabel.font = AppTheme.font(.subheadline, weight: subtitle == nil ? .medium : .semibold)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 0

        let textGroup: UIView
        if let subtitle, !subtitle.isEmpty {
            let subLabel = UILabel()
            subLabel.text = subtitle
            subLabel.font = AppTheme.font(.caption1, weight: .regular)
            subLabel.adjustsFontForContentSizeCategory = true
            subLabel.textColor = .secondaryLabel
            subLabel.numberOfLines = 0
            let v = UIStackView(arrangedSubviews: [titleLabel, subLabel])
            v.axis = .vertical
            v.spacing = 2.5
            textGroup = v
        } else {
            textGroup = titleLabel
        }

        let arrow = UIImageView(image: UIImage(systemName: chevron,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)))
        arrow.tintColor = .tertiaryLabel
        arrow.setContentCompressionResistancePriority(.required, for: .horizontal)

        let h = UIStackView(arrangedSubviews: [badge, textGroup, UIView(), arrow])
        h.alignment = .center
        h.spacing = 12
        h.isUserInteractionEnabled = false
        h.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(h)
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
            h.topAnchor.constraint(equalTo: row.topAnchor, constant: 11),
            h.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -11),
            h.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 14),
            h.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -14)
        ])
        row.accessibilityLabel = title
        row.accessibilityValue = subtitle
        return row
    }

    private func label(_ text: String, color: UIColor = .secondaryLabel) -> UILabel {
        let label = UILabel()
        label.text = text
        label.textColor = color
        label.font = AppTheme.font(.caption1, weight: .regular)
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
        // A late place result must not detach the user's selected door or its callout.
        let previous = annotations
        let previousKeys = Set(displayKey)
        displayKey = key
        annotations = Dictionary(zip(points, key).map { point, identity in
            let retained = previousKeys.contains(identity) ? previous[point.id] : nil
            return (point.id, retained ?? point)
        }, uniquingKeysWith: { first, _ in first })
        map.removeAnnotations(previous.values.filter { annotations[$0.id] !== $0 })
        map.addAnnotations(annotations.values.filter { previous[$0.id] !== $0 })
        if let selectedDoorID, let door = annotations[selectedDoorID], door.isDoor {
            if previous[selectedDoorID] !== door { map.selectAnnotation(door, animated: false) }
            return
        }
        if points.count == 1, let point = points.first {
            map.setRegion(MKCoordinateRegion(center: point.coordinate, latitudinalMeters: 650, longitudinalMeters: 650), animated: false)
        } else if !points.isEmpty { map.showAnnotations(Array(annotations.values), animated: false) }
        renderSelectedDoor(nil)
    }

    private var canInteract: Bool { visible && isActive && account == environment.session.requestEpoch }

    private func isCurrent(_ place: CampusMapPlace) -> Bool {
        canInteract && store.places.contains { $0.item === place.item }
    }

    private func focus(_ id: String) {
        guard canInteract, let annotation = annotations[id] else { return }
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
        marker.markerTintColor = point.isDoor ? AppTheme.tintColor : .systemOrange
        marker.glyphImage = UIImage(systemName: point.isDoor ? "door.left.hand.open" : "mappin")
        marker.canShowCallout = true
        return marker
    }

    func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
        guard canInteract, let point = view.annotation as? CampusMapAnnotation, annotations[point.id] === point else { return }
        renderSelectedDoor(point.isDoor ? point.id : nil)
    }

    func mapView(_ mapView: MKMapView, didDeselect view: MKAnnotationView) {
        guard let point = view.annotation as? CampusMapAnnotation, annotations[point.id] === point,
              point.id == selectedDoorID else { return }
        let selected = mapView.selectedAnnotations.first as? CampusMapAnnotation
        renderSelectedDoor(selected?.isDoor == true ? selected?.id : nil)
    }

    private func renderSelectedDoor(_ id: String?) {
        detail.arrangedSubviews.forEach { $0.removeFromSuperview() }
        selectedDoorID = nil
        guard let id, let place = visibleEntrances.first(where: { $0.id == id }) else { detail.isHidden = true; return }
        selectedDoorID = id
        detail.isHidden = false
        detail.addArrangedSubview(cardContainer(rows: [
            cardActionRow(title: place.title, subtitle: "预置入口 · 点按在 Apple 地图开启步行导航", symbol: "figure.walk") { [weak self] in
                guard let self, self.canInteract, self.selectedDoorID == id else { return }
                place.door.mapItem.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking])
            },
            cardActionRow(title: "在 3D 校园查看此入口", symbol: "cube") { [weak self] in
                guard let self, self.canInteract, self.selectedDoorID == id else { return }
                self.openModel(entry: id)
            }
        ]))
    }

    private func renderResults() {
        results.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let entrances = visibleEntrances
        var doorRows: [UIView] = [
            cardActionRow(
                title: "已标注 \(entrances.count) 个楼门",
                symbol: "door.left.hand.open",
                chevron: expanded ? "chevron.up" : "chevron.down"
            ) { [weak self] in
                guard let self else { return }
                self.expanded.toggle()
                self.renderResults()
            }
        ]
        if expanded {
            doorRows += entrances.map { place in
                cardActionRow(title: place.title, symbol: "mappin.and.ellipse") { [weak self] in self?.focus(place.id) }
            }
        }
        results.addArrangedSubview(cardContainer(rows: doorRows))

        results.addArrangedSubview(label("蓝色为按 Pathly 楼门图与公开地图配准的预置入口，尚未现场实测。建筑轮廓 © OpenStreetMap 贡献者；材料馆参考 Esri World Imagery。"))
        if let entranceError { results.addArrangedSubview(label(entranceError, color: .systemOrange)) }
        if store.loading { results.addArrangedSubview(label("正在搜索校园地点…")) }
        if let error = store.error {
            results.addArrangedSubview(label(error, color: .systemOrange))
            results.addArrangedSubview(cardContainer(rows: [
                cardActionRow(title: "重新搜索", symbol: "arrow.clockwise") { [weak self] in self?.load() }
            ]))
        } else if !store.loading && store.places.isEmpty && entrances.isEmpty {
            results.addArrangedSubview(label("暂无匹配地点，可更换关键词或校区重试。"))
        }

        if !store.places.isEmpty {
            var placeRows: [UIView] = []
            for place in store.places {
                placeRows.append(cardActionRow(title: place.item.name ?? "校园地点", subtitle: "定位到地图中心", symbol: "mappin.and.ellipse") { [weak self] in
                    guard let self, self.isCurrent(place) else { return }
                    self.focus(place.id)
                })
                placeRows.append(cardActionRow(title: "步行导航 · " + (place.item.name ?? "校园地点"), symbol: "figure.walk", chevron: "arrow.up.right") { [weak self] in
                    guard self?.isCurrent(place) == true else { return }
                    place.item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking])
                })
                if let url = place.item.url {
                    placeRows.append(cardActionRow(title: "地点网站", symbol: "link", chevron: "arrow.up.right") { [weak self] in
                        guard self?.isCurrent(place) == true else { return }
                        UIApplication.shared.open(url)
                    })
                }
            }
            results.addArrangedSubview(cardContainer(rows: placeRows))
        }

        results.addArrangedSubview(cardContainer(rows: [
            cardActionRow(title: "地图数据来源与许可", symbol: "link", chevron: "arrow.up.right") {
                if let url = URL(string: "https://www.openstreetmap.org/copyright") { UIApplication.shared.open(url) }
            }
        ]))
        results.addArrangedSubview(label("地点由系统地图实时检索，结果范围为所选校区附近。步行导航在系统地图中打开。"))
    }
}

private final class MapCardRowControl: UIControl {
    private let run: () -> Void

    init(action: @escaping () -> Void) {
        self.run = action
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityTraits = .button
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
        UISelectionFeedbackGenerator().selectionChanged()
        run()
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
