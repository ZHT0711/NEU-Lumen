#if DEBUG && targetEnvironment(simulator)
// Compiled only after appending to the original copied ProfileView.swift.
@MainActor
func makeHapticsAboutController(environment: AppEnvironment) -> UIViewController {
    ProfileSettingsController(environment: environment, page: .about)
}

@MainActor
func hapticsAboutControls(_ controller: UIViewController) -> (CampusHapticExperienceView, CampusMechanicalDialView)? {
    (controller as? ProfileSettingsController)?.hapticsValidationControls
}

extension ProfileSettingsController {
    var hapticsValidationControls: (CampusHapticExperienceView, CampusMechanicalDialView)? {
        guard let heart = heartbeatExperience, let dial = mechanicalDial else { return nil }
        return (heart, dial)
    }
}
#else
#error("Disposable haptics validation requires DEBUG and an iOS simulator")
#endif
