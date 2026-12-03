import SwiftUI

struct NativeServiceHost: View {
    let initial: NativeCampusService
    @Environment(AppEnvironment.self) private var environment
    @State private var selected: NativeCampusService
    @State private var originalWeb: NativeServiceWebLink?
    @State private var preview: NativeCampusService?
    @State private var showSwitcher = false
    @State private var telephoneBrowser: PortalBrowser?
    private let onBack: (() -> Void)?

    init(initial: NativeCampusService, onBack: (() -> Void)? = nil) {
        self.onBack = onBack
        self.initial = initial
        _selected = State(initialValue: initial)
    }
    var body: some View {
        GeometryReader { viewport in
            TabView(selection: $selected) {
                ForEach(NativeCampusService.allCases) { service in
                    page(for: service)
                        .listStyle(.insetGrouped)
                        .listSectionSpacing(14)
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
        case .payment:
            NativePaymentView(active: active)
                .padding(.horizontal, AppTheme.sectionCardInset)
        case .vpn:
            NativeVPNView(active: active)
                .padding(.horizontal, AppTheme.sectionCardInset)
        case .affairs: NativeAffairsView(active: active)
        case .mail: NativeMailView(active: active)
        case .news:
            NativeNewsView(active: active)
                .padding(.horizontal, AppTheme.sectionCardInset)
        case .agenda: NativeAgendaView(active: active)
        case .downloads:
            BrowserDownloadsView(store: .shared, embedded: true)
                .padding(.horizontal, AppTheme.sectionCardInset)
        case .analysis: NativeGradeAnalysisView(active: active, embedded: true)
        case .map: NativeCampusMapView(active: active)
        case .library:
            NativeLibraryView()
                .padding(.horizontal, AppTheme.sectionCardInset)
        case .telephone: NativeTelephoneView(active: active, browser: $telephoneBrowser)
        }
    }

    private var serviceTitle: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            HStack(spacing: 10) {
                if let onBack {
                    let back = Button(action: onBack) {
                        Image(systemName: "chevron.backward")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("返回")
                    .accessibilityIdentifier("services.back")

                    if #available(iOS 26.0, *) {
                        back.buttonStyle(.glass)
                    } else {
                        back.buttonStyle(.borderless)
                    }
                }
                serviceScrubber
            }
        }
    }

    @ViewBuilder private var serviceScrubber: some View {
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

struct NativeServiceWebLink: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}
