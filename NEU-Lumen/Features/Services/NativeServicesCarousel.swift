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
            let scrubber = NativeServiceScrubber(selected: $selected, preview: $preview) { showSwitcher = true }
                .frame(width: 120, height: 44, alignment: .leading)
            if #available(iOS 17.5, *) {
                scrubber
            } else {
                scrubber
                    .sensoryFeedback(.selection, trigger: preview ?? selected)
                    .sensoryFeedback(.impact(weight: .light, intensity: 0.55), trigger: showSwitcher) { _, showing in showing }
            }
        }
    }
}

struct NativeServiceWebLink: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}
