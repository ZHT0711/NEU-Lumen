import Observation

@Observable @MainActor
final class SettingsFixture: WidgetSharingSettingsAccess {
    var widgetSharingEnabled = false
    var widgetSharingError: String?
    var writes: [Bool] = []
    var identityLoads = 0

    func setWidgetSharingEnabled(_ enabled: Bool) {
        writes.append(enabled)
        widgetSharingEnabled = enabled
    }
    func ensureLoadedForCurrentUser() async { identityLoads += 1 }
}

@MainActor
func verifySettingsAccess() async {
    let owner = SettingsFixture()
    let access: any WidgetSharingSettingsAccess = owner
    precondition(access === owner)

    // Observe through precisely the erased type held by the controller, not through the fixture.
    var enabledChanged = false
    let initial = withObservationTracking {
        access.widgetSharingEnabled
    } onChange: { MainActor.assumeIsolated { enabledChanged = true } }
    precondition(!initial && !enabledChanged)
    access.setWidgetSharingEnabled(true)
    precondition(enabledChanged && access.widgetSharingEnabled && owner.writes == [true])

    var errorChanged = false
    let initialError = withObservationTracking {
        access.widgetSharingError
    } onChange: { MainActor.assumeIsolated { errorChanged = true } }
    precondition(initialError == nil && !errorChanged)
    owner.widgetSharingError = "fixture"
    precondition(errorChanged && access.widgetSharingError == "fixture")
    await access.ensureLoadedForCurrentUser()
    access.setWidgetSharingEnabled(false)
    precondition(owner.identityLoads == 1 && owner.writes == [true, false])
}
await verifySettingsAccess()
