import SwiftUI

struct ShenyangLifeView: View {
    @Environment(\.openURL) private var openURL
    @State private var origin: Campus?
    @State private var search: String
    @State private var error = false

    init(campus: Campus, search: String) {
        _origin = State(initialValue: campus)
        _search = State(initialValue: search)
    }

    private var word: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var unifiedMaps: Bool {
        if #available(iOS 18.4, *) { return true }
        return false
    }

    var body: some View {
        let matches = ShenyangLife.matches(word)
        let nearby = ShenyangLife.conveniences.filter { word.isEmpty || $0.localizedCaseInsensitiveContains(word) }
        let transit = ShenyangLife.matchingResources(word)
        List {
            Section {
                Picker("出发地", selection: $origin) {
                    ForEach(Campus.allCases) { campus in Text(campus.title).tag(Optional(campus)) }
                    Text("当前位置").tag(nil as Campus?)
                }
                .pickerStyle(.segmented)
                if !nearby.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 86), spacing: 8)], spacing: 10) {
                        ForEach(nearby, id: \.self) { keyword in
                            Button {
                                open(ShenyangLife.nearby(keyword, campus: origin))
                            } label: {
                                Text(keyword).font(.subheadline.weight(.medium))
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .background(AppTheme.accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
                            }.buttonStyle(.borderless).accessibilityHint("在地图中查找附近的" + keyword)
                        }
                    }.padding(.vertical, 4)
                }
            } header: {
                Text("从哪里出发")
            } footer: {
                Text("周边搜索与路线在 Apple 地图中打开。选择校区时，从校址出发。")
            }
            if !transit.isEmpty {
                Section("交通查询") {
                    ForEach(transit) { source in
                        Button { open(source.url) } label: {
                            HStack {
                                Label(source.name, systemImage: source.icon)
                                Spacer()
                                Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            if matches.isEmpty && nearby.isEmpty && transit.isEmpty {
                ContentUnavailableView.search(text: word)
                Button("在地图中搜索附近的“\(word)”") { open(ShenyangLife.nearby(String(word.prefix(80)), campus: origin)) }
            }
            ForEach(ShenyangLife.Group.allCases) { group in
                let places = matches.filter { $0.group == group }
                if !places.isEmpty {
                    Section(group.rawValue) {
                        ForEach(places) { place in placeMenu(place) }
                    }
                }
            }
            if !matches.isEmpty {
                Section {
                    Text("地点可离线查找。出发前请查看场馆、交通运营方的最新公告，确认开放和预约安排。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("沈阳生活")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "地点、区域或用途")
        .alert("暂时无法打开链接", isPresented: $error) { Button("好", role: .cancel) {} }
    }

    private func placeMenu(_ place: ShenyangLife.Place) -> some View {
        Menu {
            Button("公交与地铁路线", systemImage: "bus") {
                open(place.directions(from: origin, walking: false, unified: unifiedMaps))
            }
            Button("步行路线", systemImage: "figure.walk") {
                open(place.directions(from: origin, walking: true, unified: unifiedMaps))
            }
            Button("在地图中查看", systemImage: "map") { open(place.location) }
            Button("查看官方信息", systemImage: "safari") { open(place.source) }
        } label: {
            HStack(spacing: 14) {
                Image(systemName: place.group.icon).font(.title3).frame(width: 26)
                VStack(alignment: .leading, spacing: 4) {
                    Text(place.name).foregroundStyle(.primary)
                    Text(place.address).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "arrow.triangle.turn.up.right.circle").font(.title2)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .accessibilityHint("查看路线和官方信息")
    }

    private func open(_ url: URL) {
        openURL(url) { accepted in if !accepted { error = true } }
    }
}
