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

@MainActor
func hapticsAcknowledgementsVisible(_ controller: UIViewController) -> Bool {
    (controller as? ProfileSettingsController)?.hapticsValidationCredits == true
}

extension ProfileSettingsController {
    var hapticsValidationCredits: Bool {
        showingCredits && credits?.window != nil && credits?.isHidden == false && credits?.prompt.text == "喜欢我的项目吗"
    }
    var hapticsValidationControls: (CampusHapticExperienceView, CampusMechanicalDialView)? {
        guard let heart = heartbeatExperience, let dial = mechanicalDial else { return nil }
        return (heart, dial)
    }
}
#else
#error("Disposable haptics validation requires DEBUG and an iOS simulator")
#endif
