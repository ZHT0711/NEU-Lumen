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
        guard showingCredits, let credits, !credits.isHidden, let window = credits.window,
              let (heart, dial) = hapticsValidationControls, let prompt = heartbeatPrompt,
              aboutHeader?.arrangedSubviews == [prompt, heart, credits, dial] else { return false }
        return window.bounds.intersects(credits.convert(credits.bounds, to: window))
    }
    var hapticsValidationControls: (CampusHapticExperienceView, CampusMechanicalDialView)? {
        guard let heart = heartbeatExperience, let dial = mechanicalDial,
              let prompt = heartbeatPrompt, prompt.text == "喜欢我的项目吗", !prompt.isHidden,
              let window = prompt.window, heart.window === window,
              window.bounds.intersects(prompt.convert(prompt.bounds, to: window)) else { return nil }
        if !showingCredits {
            guard let aboutBrand, aboutHeader?.arrangedSubviews == [aboutBrand, prompt, heart, dial],
                  credits?.superview == nil else { return nil }
        }
        return (heart, dial)
    }
}
#else
#error("Disposable haptics validation requires DEBUG and an iOS simulator")
#endif
