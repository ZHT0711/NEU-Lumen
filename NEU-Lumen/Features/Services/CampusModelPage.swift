import MapKit
import SwiftUI

private struct CampusViewport: UIViewRepresentable {
    let mesh: CampusMesh
    let scene: CampusModelCanvas.Scene
    let select: ([String]) -> Void

    func makeUIView(context: Context) -> CampusModelCanvas {
        CampusModelCanvas(mesh: mesh, scene: scene)
    }

    func updateUIView(_ view: CampusModelCanvas, context: Context) {
        view.select = select
        view.show(scene)
    }
}

/// Keep touch handling on the model separate from scrolling the controls.
private struct ModelLayout<Stage: View, Controls: View>: View {
    @ViewBuilder let stage: () -> Stage
    @ViewBuilder let controls: () -> Controls

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height
            let layout = wide ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 12))
            layout {
                stage()
                    .frame(width: wide ? geo.size.width * 0.55 : nil,
                           height: wide ? nil : geo.size.height * 0.55)
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        controls()
                        Text("单指拖动旋转和俯仰，双指平移或缩放。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .background(Color(uiColor: .systemGroupedBackground))
    }
}

struct CampusModelPage: View {
    @Environment(\.dismiss) private var dismiss
    @State private var campus: Campus
    @State private var selected: String?
    @State private var sharedBuildings: [CampusEntranceMapPlace] = []
    @State private var walkingID: UUID?
    let entries: [CampusEntranceMapPlace]
    private let models: [Campus: CampusMesh]
    private let resolveMap: @MainActor () async -> Void

    init(campus: Campus, entries: [CampusEntranceMapPlace], selected: String?, resolveMap: @escaping @MainActor () async -> Void) {
        self.entries = entries
        self.resolveMap = resolveMap
        _campus = State(initialValue: campus)
        _selected = State(initialValue: selected)
        models = Campus.allCases.reduce(into: [:]) { result, value in
            result[value] = try? CampusMeshResources.load(campus: value)
        }
    }

    private var local: [CampusEntranceMapPlace] {
        entries.filter { $0.building.campus == (campus == .hunnan ? "south" : "main") }
    }

    private var buildings: [CampusEntranceMapPlace] {
        var seen = Set<String>()
        return local.filter { seen.insert($0.building.id).inserted }
    }

    private func select(_ id: String?) {
        guard id == nil || local.contains(where: { $0.id == id }) else { return }
        sharedBuildings = []
        guard selected != id else { return }
        walkingID = nil
        selected = id
    }

    private func selectBuilding(_ place: CampusEntranceMapPlace) {
        guard local.first(where: { $0.id == selected })?.building.id != place.building.id else { return }
        select(place.id)
    }

    private func requestWalk(to entry: CampusEntranceMapPlace) {
        guard walkingID == nil, sharedBuildings.isEmpty, selected == entry.id,
              local.contains(where: { $0.id == entry.id }) else { return }
        walkingID = UUID()
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("校区", selection: $campus) {
                    ForEach(Campus.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .onChange(of: campus) { _, _ in select(nil) }
                ModelLayout {
                    VStack(spacing: 5) {
                        if let mesh = models[campus], !local.isEmpty {
                            CampusViewport(mesh: mesh, scene: .site(campus, local, selected)) { keys in
                                if keys.count == 1 { select(keys.first) }
                                else {
                                    walkingID = nil
                                    sharedBuildings = local.filter { keys.contains($0.id) }
                                }
                            }
                            .id(campus)
                            .confirmationDialog("此处有多座教学楼，请选择", isPresented: Binding(
                                get: { !sharedBuildings.isEmpty }, set: { if !$0 { sharedBuildings = [] } }
                            ), titleVisibility: .visible) {
                                ForEach(sharedBuildings) { place in
                                    Button(place.building.name) { select(place.id) }
                                }
                            }
                        } else {
                            ContentUnavailableView("模型暂不可用", systemImage: "cube", description: Text("请返回校园地图或更新应用。"))
                        }
                        Text("[© OpenStreetMap 贡献者](https://www.openstreetmap.org/copyright) · [ODbL 1.0](https://opendatacommons.org/licenses/odbl/1-0/) · [模型来源](https://github.com/ZHT0711/NEU-Lumen/tree/main/data/campus-3d)")
                            .font(.caption2)
                            .multilineTextAlignment(.center)
                    }
                } controls: {
                    choices
                    Text("蓝色为可选教学楼，橙色屋顶为当前选择。模型高度为示意值，楼门位置未经实测，请核对现场标识。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("3D 校园")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { walkingID = nil; dismiss() } } }
            .onDisappear { walkingID = nil }
            .task(id: walkingID) { [request = walkingID] in
                guard let request, walkingID == request else { return }
                // Returning to the same door must never revive a previous tap.
                defer { if walkingID == request { walkingID = nil } }
                guard !Task.isCancelled, let entry = selected else { return }
                await resolveMap()
                guard !Task.isCancelled, walkingID == request, selected == entry,
                      let place = local.first(where: { $0.id == entry }) else { return }
                place.door.mapItem.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking])
            }
        }
    }

    @ViewBuilder private var choices: some View {
        let entry = local.first { $0.id == selected }
        HStack {
            Menu {
                Button("全校区") { select(nil) }
                ForEach(buildings) { place in
                    Button(place.building.name) { selectBuilding(place) }
                }
            } label: {
                Label(entry?.building.name ?? "选择教学楼", systemImage: "building.2")
            }
            if let entry {
                Menu {
                    ForEach(local.filter { $0.building.id == entry.building.id }) { gate in
                        Button(gate.building.room(gate.entrance.gateID)?.title ?? "入口") { select(gate.id) }
                    }
                } label: {
                    Label(entry.building.room(entry.entrance.gateID)?.title ?? "入口", systemImage: "door.left.hand.open")
                }
                Spacer()
                Button("全景") { select(nil) }
            }
        }
        .buttonStyle(.bordered)
        if let entry {
            VStack(alignment: .leading, spacing: 10) {
                Text(entry.title + " · 参考误差约 \(Int(entry.entrance.approximateAccuracyMeters)) 米")
                    .font(.headline)
                if entry.building.id == "CaiLiao" {
                    Text("材料馆暂无建筑轮廓，图中只显示楼门。").font(.footnote)
                } else if ["ZiDongHua", "LiXueYuan"].contains(entry.building.id) {
                    Text("Pathly 中自动化实验室与理学院 A 门共用位置，请核对楼门图。").font(.footnote)
                }
                NavigationLink {
                    IndoorNavigationView(entrance: entry.entrance)
                } label: {
                    Label("从此门规划楼内路线", systemImage: "stairs").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                HStack {
                    Button { requestWalk(to: entry) } label: {
                        Label("步行到此门", systemImage: "figure.walk")
                    }.disabled(walkingID != nil)
                    Spacer()
                    NavigationLink {
                        CampusJourneyView(entrance: entry.entrance)
                    } label: {
                        Label("跨楼前往", systemImage: "arrow.triangle.turn.up.right.diamond")
                    }
                }
                .buttonStyle(.bordered)
            }
            .padding(14)
            .background(.background, in: RoundedRectangle(cornerRadius: 16))
        } else {
            Text("点按楼名或蓝色楼体选楼，再选择入口。")
                .font(.headline)
        }
    }
}

private struct IndoorModelPage: View {
    @Environment(\.dismiss) private var dismiss
    let route: IndoorRoute
    let stack: IndoorRouteStack
    let plate: CampusMesh?
    @State private var focus: Int?
    @State private var images: [Int: UIImage] = [:]
    @State private var missing = false

    init(route: IndoorRoute) {
        self.route = route
        stack = IndoorRouteStack(route: route)
        plate = try? CampusMeshResources.load()
    }

    var body: some View {
        NavigationStack {
            ModelLayout {
                if let plate {
                    CampusViewport(mesh: plate, scene: .route(stack, images, focus)) { keys in
                        if let key = keys.first { focus = Int(key) }
                    }
                } else {
                    ContentUnavailableView("楼板模型不可用", systemImage: "cube", description: Text("请返回查看原楼层图。"))
                }
            } controls: {
                Button { focus = nil } label: {
                    Label("查看完整路线", systemImage: "square.3.layers.3d")
                }
                .buttonStyle(.bordered)
                .disabled(focus == nil)
                ForEach(route.steps) { step in
                    if step.isVertical {
                        Label(step.title, systemImage: step.elevator ? "arrow.up.arrow.down.square" : "stairs")
                            .foregroundStyle(.secondary)
                    } else {
                        Button { focus = step.id } label: {
                            Label("\(step.id + 1) · " + step.title, systemImage: focus == step.id ? "checkmark.circle.fill" : "map")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.bordered)
                    }
                }
                if missing {
                    Text("部分楼层图暂不可用，已保留路线点位。请按现场标识核对。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Text("绿点为起点，红点为终点。按 Pathly 各段原图展示，图幅和朝向可能不同，虚线仅表示换层关系。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .navigationTitle("3D 楼内路线")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .task(id: focus) { await loadPlans() }
        }
    }

    private func loadPlans() async {
        let visible = stack.plans.filter { focus == nil || $0.id == focus }
        let requested = Array(visible.prefix(6))
        images = images.filter { pair in requested.contains { $0.id == pair.key } }
        missing = visible.count > requested.count
        for step in requested where images[step.id] == nil {
            guard !Task.isCancelled, let url = step.imageURL else { return }
            let source = await IndoorMapImage.load(url)
            guard !Task.isCancelled else { return }
            guard let source else { missing = true; continue }
            let preview = await source.byPreparingThumbnail(ofSize: CGSize(width: 1280, height: 1280))
            guard !Task.isCancelled else { return }
            images[step.id] = preview ?? source
        }
    }
}

extension IndoorRoute {
    @MainActor func modelRow(from presenter: UIViewController) -> CampusListRow {
        .text("查看 3D 楼内路线", icon: "square.3.layers.3d", action: { [weak presenter] in
            let page = UIHostingController(rootView: IndoorModelPage(route: self))
            page.modalPresentationStyle = .fullScreen
            presenter?.present(page, animated: true)
        })
    }
}
