#if DEBUG && targetEnvironment(simulator)
// Appended to the disposable copy of ProfileView.swift only.
@MainActor
func makeHapticsAboutController(environment: AppEnvironment) -> UIViewController {
    ProfileSettingsController(environment: environment, page: .about)
}

@MainActor
func hapticsAboutControls(_ controller: UIViewController) -> CampusHapticExperienceView? {
    (controller as? ProfileSettingsController)?.hapticsValidationHeart
}

@MainActor
func hapticsAcknowledgementsVisible(_ controller: UIViewController) -> Bool {
    (controller as? ProfileSettingsController)?.hapticsValidationCredits == true
}

@MainActor
func hapticsBrandVisible(_ controller: UIViewController) -> Bool {
    (controller as? ProfileSettingsController)?.hapticsValidationBrand == true
}

@MainActor
func hapticsToggleCredits(_ controller: UIViewController) {
    (controller as? ProfileSettingsController)?.hapticsValidationToggle()
}

extension ProfileSettingsController {
    func hapticsValidationToggle() { showCredits(!showingCredits) }

    var hapticsValidationHeart: CampusHapticExperienceView? {
        guard let heart = heartbeatExperience, let prompt = heartbeatPrompt,
              prompt.text == "喜欢我的项目吗", !prompt.isHidden,
              let window = prompt.window, heart.window === window, !heart.isHidden,
              let header = aboutHeader, header.arrangedSubviews.count == 3 else { return nil }
        if showingCredits {
            guard let credits, header.arrangedSubviews == [prompt, heart, credits],
                  aboutBrand?.superview == nil else { return nil }
        } else {
            guard let aboutBrand, header.arrangedSubviews == [aboutBrand, prompt, heart],
                  credits?.superview == nil else { return nil }
        }
        return heart
    }

    var hapticsValidationCredits: Bool {
        guard showingCredits, hapticsValidationHeart != nil, let credits, !credits.isHidden,
              let window = credits.window else { return false }
        return window.bounds.intersects(credits.convert(credits.bounds, to: window))
    }

    var hapticsValidationBrand: Bool {
        guard !showingCredits, hapticsValidationHeart != nil,
              let card = aboutBrand as? ProfileCampusBanner, !card.isHidden,
              let window = card.window, let stack = card.subviews.first as? UIStackView,
              stack.arrangedSubviews.compactMap({ ($0 as? UILabel)?.text }) ==
                ["NEU-Lumen", "版本 " + profileVersion, "自强不息    知行合一"] else { return false }
        return window.bounds.intersects(card.convert(card.bounds, to: window)) &&
            stack.frame.maxY <= card.bounds.maxY - 79
    }
}
#else
#error("Disposable haptics validation requires DEBUG and an iOS simulator")
#endif
