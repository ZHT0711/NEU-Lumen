// UI access to widget sharing preferences. The repository remains the only state owner.
@MainActor
protocol WidgetSharingSettingsAccess: AnyObject {
    var widgetSharingEnabled: Bool { get }
    var widgetSharingError: String? { get }
    func setWidgetSharingEnabled(_ enabled: Bool)
    func ensureLoadedForCurrentUser() async
}
