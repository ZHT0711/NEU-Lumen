import SwiftUI

struct NativeServicesCarousel: View {
    let services: [NativeCampusService]
    var searching = false
    let open: (NativeCampusService) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var illustrationInk: Color {
        colorScheme == .dark ? Color(red: 0.59, green: 0.69, blue: 0.95) : AppTheme.accent
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            ForEach(searching ? ["服务"] : NativeCampusService.groups, id: \.self) { group in
                let items = services.filter { searching || $0.group == group }
                if !items.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(group).font(.headline)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 260 : 148), spacing: 12)], spacing: 12) {
                            ForEach(items) { service in
                                Button { open(service) } label: {
                                    VStack(alignment: .leading, spacing: 10) {
                                        Label(service.title, systemImage: service.symbol)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        Text(service.subtitle)
                                            .font(.caption).foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
                                    .padding(14)
                                    .background(alignment: .bottomTrailing) {
                                        NativeServiceCardArt(service: service)
                                            .stroke(illustrationInk.opacity(contrast == .increased ? 0.07 : 0.16),
                                                    style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
                                            .frame(width: 120, height: 96).padding(.trailing, 4)
                                            .accessibilityHidden(true).allowsHitTesting(false)
                                    }
                                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
                                    .clipShape(RoundedRectangle(cornerRadius: 18))
                                    .contentShape(RoundedRectangle(cornerRadius: 18))
                                }
                                .buttonStyle(.lumenPress)
                                .accessibilityElement(children: .combine)
                                .accessibilityIdentifier("services.native." + service.rawValue)
                            }
                        }
                    }
                }
            }
        }
    }
}

struct NativeServiceHost: View {
    let initial: NativeCampusService
    @Environment(AppEnvironment.self) private var environment
    @State private var selected: NativeCampusService
    @State private var originalWeb: NativeServiceWebLink?
    @State private var preview: NativeCampusService?
    @State private var showSwitcher = false
    @State private var telephoneBrowser: PortalBrowser?
    init(initial: NativeCampusService) {
        self.initial = initial
        _selected = State(initialValue: initial)
    }
    var body: some View {
        GeometryReader { viewport in
            TabView(selection: $selected) {
                ForEach(NativeCampusService.allCases) { service in
                    page(for: service)
                        .frame(width: viewport.size.width, height: viewport.size.height)
                        .background(Color(.systemGroupedBackground))
                        .clipped()
                        .tag(service)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(width: viewport.size.width, height: viewport.size.height)
            .clipped()
        }
        .background(Color(.systemGroupedBackground))
        .overlay(alignment: .top) {
            if let preview {
                Label(preview.title, systemImage: preview.symbol)
                    .font(.headline).padding(.horizontal, 20).padding(.vertical, 12)
                    .background(.regularMaterial, in: Capsule()).padding(.top, 12)
                    .allowsHitTesting(false).accessibilityAddTraits(.updatesFrequently)
            }
        }
        .navigationTitle("").navigationBarTitleDisplayMode(.inline)
        .toolbarRole(.editor)
        .toolbar {
            if #available(iOS 26.0, *) {
                serviceTitle.sharedBackgroundVisibility(.hidden)
            } else {
                serviceTitle
            }
            if selected.hasSchoolPage { ToolbarItem(placement: .topBarTrailing) {
                Button("学校原站", systemImage: "globe") {
                    originalWeb = NativeServiceWebLink(url: selected.entryURL(apps: environment.repository.apps))
                }
                .labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("打开\(selected.title)学校原站")
                .accessibilityIdentifier("services.school-web")
            } }
        }
        .onDisappear {
            guard let telephoneBrowser else { return }
            telephoneBrowser.close()
            Task { await telephoneBrowser.saveSession() }
        }
        .onChange(of: environment.session.requestEpoch) { _, _ in
            telephoneBrowser?.close()
            telephoneBrowser = nil
        }
        .sheet(item: $originalWeb) { link in NavigationStack { PortalWebViewScreen(url: link.url) } }
        .sheet(isPresented: $showSwitcher) {
            NativeServiceSwitcherPanel(selected: selected) { service in
                selected = service
                preview = nil
                showSwitcher = false
            }
        }
    }

    @ViewBuilder private func page(for service: NativeCampusService) -> some View {
        let active = selected == service
        switch service {
        case .academic: AcademicCenterView(active: active, embedded: true)
        case .payment: NativePaymentView(active: active)
        case .vpn: NativeVPNView(active: active)
        case .affairs: NativeAffairsView(active: active)
        case .mail: NativeMailView(active: active)
        case .news: NativeNewsView(active: active)
        case .agenda: NativeAgendaView(active: active)
        case .downloads: BrowserDownloadsView(store: .shared, embedded: true)
        case .analysis: NativeGradeAnalysisView(active: active, embedded: true)
        case .map: NativeCampusMapView(active: active)
        case .library: NativeLibraryView()
        case .telephone: NativeTelephoneView(active: active, browser: $telephoneBrowser)
        }
    }

    private var serviceTitle: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            NativeServiceScrubber(selected: $selected, preview: $preview) { showSwitcher = true }
        }
    }
}

private struct NativeServiceScrubber: View {
    @Binding var selected: NativeCampusService
    @Binding var preview: NativeCampusService?
    let openSwitcher: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var dragging = false
    @State private var opening = 0
    private let services = NativeCampusService.allCases
    private var visible: NativeCampusService { preview ?? selected }
    var body: some View {
        Button {
            opening += 1
            openSwitcher()
        } label: {
            GeometryReader { geometry in
                VStack(alignment: .leading, spacing: 4) {
                    ViewThatFits(in: .horizontal) {
                        Text(visible.title).font(.headline).fixedSize()
                        Image(systemName: visible.symbol).font(.headline)
                    }
                    let visibleIndex = services.firstIndex(of: visible) ?? 0
                    HStack(spacing: 2) {
                        ForEach(services.indices, id: \.self) { index in
                            let distance = abs(index - visibleIndex)
                            let lift = dragging && !reduceMotion ? CGFloat(max(0, 3 - distance)) : 0
                            Capsule().fill(Color.blue.opacity(distance == 0 ? 1 : 0.18 + Double(lift) * 0.09))
                                .frame(maxWidth: .infinity)
                                .frame(height: (distance == 0 ? 4 : 3) + lift * 1.5)
                                .offset(y: -lift)
                        }
                    }
                    .frame(height: 4)
                    .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.72), value: visibleIndex)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.17), value: dragging)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .highPriorityGesture(LongPressGesture(minimumDuration: 0.3).sequenced(before: DragGesture(minimumDistance: 0))
                        .updating($dragging) { value, state, _ in
                            if case .second(true, _) = value { state = true }
                        }
                        .onChanged { value in
                            if case .second(true, let drag) = value {
                                preview = drag.map { service(at: $0.location.x, width: geometry.size.width) } ?? selected
                            }
                        }
                        .onEnded { value in
                            if case .second(true, let drag?) = value {
                                selected = service(at: drag.location.x, width: geometry.size.width)
                            }
                            preview = nil
                        })
            }
        }.buttonStyle(.plain)
        .frame(width: 120, height: 44, alignment: .leading)
        .contentShape(Rectangle())
        .onChange(of: dragging) { _, active in if !active { preview = nil } }
        .sensoryFeedback(.selection, trigger: visible)
        .sensoryFeedback(.impact(weight: .light, intensity: 0.55), trigger: opening)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("原生服务切换")
        .accessibilityValue(visible.title + "，\((services.firstIndex(of: visible) ?? 0) + 1)/\(services.count)")
        .accessibilityHint("点按打开服务面板；也可左右滑动页面，或长按指示条并左右拖动切换")
        .accessibilityIdentifier("services.scrubber")
        .accessibilityAdjustableAction { direction in
            let index = services.firstIndex(of: selected) ?? 0
            switch direction {
            case .increment: selected = services[min(index + 1, services.count - 1)]
            case .decrement: selected = services[max(index - 1, 0)]
            @unknown default: break
            }
        }
    }
    private func service(at x: CGFloat, width: CGFloat) -> NativeCampusService {
        services[NativeServicePosition.index(at: Double(x), width: Double(width), count: services.count)]
    }
}

struct NativeServiceWebLink: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}
