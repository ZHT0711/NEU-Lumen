#if DEBUG && targetEnvironment(simulator)
// Disposable simulator validation only. Not a replacement screen or a release source.
import Foundation
import SwiftUI
import UIKit
import CoreHaptics

@MainActor
private enum HapticsValidationMount {
    static weak var navigation: UINavigationController?
}

@MainActor
struct HapticValidationPage: UIViewControllerRepresentable {
    let screen: String
    @Environment(AppEnvironment.self) private var environment

    func makeUIViewController(context: Context) -> UINavigationController {
        let root: UIViewController
        switch screen {
        case "haptics-ocean": root = AquaCoreEasterEggController()
        default: root = makeHapticsAboutController(environment: environment)
        }
        let navigation = CampusNavigationController(rootViewController: root)
        if ProcessInfo.processInfo.arguments.contains("--haptics-ax") {
            navigation.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
            root.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        }
        HapticsValidationMount.navigation = navigation
        return navigation
    }

    func updateUIViewController(_ controller: UINavigationController, context: Context) { }
}

@MainActor
private func heartIsIdle(_ heart: CampusHapticExperienceView) -> Bool {
    !heart.hapticsValidationPlaying && heart.hapticsValidationTasksCleared &&
        heart.hapticsValidationAnimationCount == 0 && heart.hapticsValidationStatus.isEmpty
}

@MainActor
private func heartbeatButton(in view: UIView) -> UIButton? {
    if let button = view as? UIButton, button.accessibilityIdentifier == "experience.heartbeat.toggle" {
        return button
    }
    for child in view.subviews {
        if let button = heartbeatButton(in: child) { return button }
    }
    return nil
}

@MainActor
private func buttonIsReachable(_ button: UIButton) -> Bool {
    guard let window = button.window, button.isEnabled, button.bounds.height >= 44,
          button.bounds.width >= 44 else { return false }
    let center = CGPoint(x: button.bounds.midX, y: button.bounds.midY)
    let hit = window.hitTest(button.convert(center, to: window), with: nil)
    return hit === button || hit?.isDescendant(of: button) == true
}

private struct HapticsValidationFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@MainActor
func verifyHapticsMounted(screen: String) throws {
    guard let navigation = HapticsValidationMount.navigation,
          let root = navigation.topViewController, root.isViewLoaded,
          let window = root.view.window, window.windowScene != nil,
          root.view.bounds.width > 0, root.view.bounds.height > 0 else {
        throw HapticsValidationFailure(message: "Actual haptics controller is not mounted")
    }
    navigation.view.layoutIfNeeded()
    root.view.layoutIfNeeded()
    if screen == "haptics-ocean" {
        guard let ocean = root as? AquaCoreEasterEggController,
              ocean.hapticsValidationOcean.window === window,
              ocean.hapticsValidationOcean.hapticsValidationPlaying,
              ocean.hapticsValidationOcean.hapticsValidationOceanStopVisible,
              UIAccessibility.isReduceMotionEnabled || ocean.hapticsValidationOcean.hapticsValidationAnimationCount > 0 else {
            throw HapticsValidationFailure(message: "Ocean did not start on appearance with a visible stop control")
        }
    } else {
        guard let heart = hapticsAboutControls(root), heart.window === window,
              heartIsIdle(heart), hapticsBrandVisible(root) else {
            throw HapticsValidationFailure(message: "Actual ProfileSettingsController(.about) missing or not idle")
        }
        if screen == "haptics-credits" {
            hapticsToggleCredits(root)
            navigation.view.layoutIfNeeded()
            root.view.layoutIfNeeded()
            guard root.title == "鸣谢", hapticsAcknowledgementsVisible(root),
                  hapticsAboutControls(root) === heart, heartIsIdle(heart) else {
                throw HapticsValidationFailure(message: "Credits did not open silently on the actual page")
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--haptics-ax"),
           heart.traitCollection.preferredContentSizeCategory != .accessibilityExtraExtraExtraLarge {
            throw HapticsValidationFailure(message: "AX trait did not reach the actual heartbeat control")
        }
    }
    // Ocean starts through the real appearance lifecycle, even for the optional preview.
    if screen == "haptics-about", ProcessInfo.processInfo.arguments.contains("--haptics-preview"),
       let heart = hapticsAboutControls(root) {
        heart.hapticsValidationPress()
    }
}

@MainActor
func verifyHapticsPreviewRunning(screen: String) throws {
    guard ProcessInfo.processInfo.arguments.contains("--haptics-preview"),
          screen == "haptics-about" || screen == "haptics-ocean" else { return }
    let root = HapticsValidationMount.navigation?.topViewController
    let experience: CampusHapticExperienceView?
    if let ocean = root as? AquaCoreEasterEggController {
        experience = ocean.hapticsValidationOcean
    } else if let root, let heart = hapticsAboutControls(root) {
        experience = heart
    } else { experience = nil }
    guard let experience, experience.hapticsValidationPlaying,
          UIAccessibility.isReduceMotionEnabled || experience.hapticsValidationAnimationCount > 0 else {
        throw HapticsValidationFailure(message: "Explicit preview did not start the real visual animation")
    }
}

@MainActor
func runHapticsUIKitChecks() async throws {
    let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    let marker = folder.appendingPathComponent("haptics-checks.txt")
    let evidence = folder.appendingPathComponent("haptics-evidence.json")
    let supports = CHHapticEngine.capabilitiesForHardware().supportsHaptics
    var cases: [[String: Any]] = []
    var cleanupExperiences: [CampusHapticExperienceView] = []
    defer {
        cleanupExperiences.forEach { $0.stop() }
    }
    func record(_ name: String, _ passed: Bool, _ observed: [String: Any]) throws {
        cases.append(["name": name, "passed": passed, "observations": observed,
                      "interaction": "programmatic UIKit controls and navigation; no OS touch injection"])
        if !passed { throw HapticsValidationFailure(message: name + " " + String(describing: observed)) }
    }
    // A failed start belongs to the existing stop case; never add a success case
    // or proceed with an idle control and call a no-op a successful cancellation.
    func requireStarted(_ name: String, _ active: Bool, _ before: [String: Any]) throws {
        if !active { try record(name, false, ["phase": "start_precondition", "before": before]) }
    }
    func persist(_ passed: Bool, _ detail: String) throws {
        let document: [String: Any] = [
            "schema_version": 1, "platform": "iOS simulator", "physical_haptics_verified": false,
            "supports_haptics": supports, "cases": cases,
            "os_touch_automation": false, "voiceover_gesture_automation": false,
            "source": "actual UIKit controllers and production controls in disposable simulator copy",
            "result": passed ? "PASS" : "FAIL", "detail": detail]
        let data = try JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: evidence, options: .atomic)
        try ((passed ? "PASS: " : "FAIL: ") + detail).write(to: marker, atomically: true, encoding: .utf8)
    }
    do {
        for _ in 0..<32 {
            if UIApplication.shared.applicationState == .active,
               HapticsValidationMount.navigation?.view.window?.windowScene?.activationState == .foregroundActive { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        try verifyHapticsMounted(screen: "haptics-checks")
        guard let navigation = HapticsValidationMount.navigation,
              let about = navigation.topViewController,
              let heart = hapticsAboutControls(about),
              let scene = navigation.view.window?.windowScene else {
            throw HapticsValidationFailure(message: "Mounted actual about controller has no controls/scene")
        }
        cleanupExperiences.append(heart)
        try record("manual_start_no_autoplay", heartIsIdle(heart) && hapticsBrandVisible(about),
                   ["heart": heart.hapticsValidationObservation, "brand": hapticsBrandVisible(about)])

        let durations = try CampusHapticPlayer.hapticsValidationPatternDurations()
        try record("actual_corehaptics_pattern_construction", durations.values.allSatisfy { $0 > 0 && $0 <= 12.01 },
                   ["pattern_durations": durations, "engine_start_requested": false])

        heart.hapticsValidationPress()
        try await Task.sleep(for: .milliseconds(350))
        guard about.title == "鸣谢", hapticsAcknowledgementsVisible(about) else {
            throw HapticsValidationFailure(message: "Heartbeat did not enter the acknowledgements page")
        }
        let heartStarted = heart.hapticsValidationObservation
        let heartAnimationCount = heart.hapticsValidationAnimationCount
        let heartReduceMotion = UIAccessibility.isReduceMotionEnabled
        try record("heartbeat_start_and_capability_visual", heart.hapticsValidationPlaying &&
                   (heartReduceMotion || heartAnimationCount > 0) &&
                   (supports || heart.hapticsValidationStatus.contains("不支持")),
                   heartStarted.merging(["reduce_motion": heartReduceMotion,
                                         "animation_count": heartAnimationCount]) { _, current in current })
        heart.hapticsValidationPress()
        let heartStopped = heart.hapticsValidationObservation
        try await Task.sleep(for: .milliseconds(400))
        try record("heartbeat_explicit_stop_no_revive", !heart.hapticsValidationPlaying &&
                   heart.hapticsValidationAnimationCount == 0 && heart.hapticsValidationTasksCleared,
                   ["immediately_after_stop": heartStopped, "after_400ms": heart.hapticsValidationObservation])

        try record("credits_stay_visible_after_stop", hapticsAcknowledgementsVisible(about) &&
                   heartIsIdle(heart) && heart.hapticsValidationObservation["accessibility_value"] as? String == "已停止",
                   ["title": about.title ?? "", "heart": heart.hapticsValidationObservation])
        hapticsToggleCredits(about)
        try await Task.sleep(for: .milliseconds(200))
        try record("credits_return_restores_brand", hapticsBrandVisible(about) && !hapticsAcknowledgementsVisible(about) &&
                   hapticsAboutControls(about) === heart && heartIsIdle(heart),
                   ["brand": hapticsBrandVisible(about), "heart": heart.hapticsValidationObservation])
        hapticsToggleCredits(about)
        try await Task.sleep(for: .milliseconds(200))
        try record("credits_navigation_without_playback", about.title == "鸣谢" &&
                   hapticsAcknowledgementsVisible(about) && hapticsAboutControls(about) === heart && heartIsIdle(heart),
                   ["title": about.title ?? "", "heart": heart.hapticsValidationObservation])
        heart.hapticsValidationPress()
        try await Task.sleep(for: .milliseconds(200))
        let beforeCreditsReturn = heart.hapticsValidationObservation
        try requireStarted("credits_return_stops_playback", heart.hapticsValidationPlaying &&
                           hapticsAcknowledgementsVisible(about), beforeCreditsReturn)
        hapticsToggleCredits(about)
        try await Task.sleep(for: .milliseconds(300))
        try record("credits_return_stops_playback", heartIsIdle(heart) && hapticsBrandVisible(about),
                   ["before": beforeCreditsReturn, "after": heart.hapticsValidationObservation])

        // No suspension before the second press: the startup task must still be pending.
        heart.hapticsValidationPress()
        let beforeEarlyStop = heart.hapticsValidationObservation
        try requireStarted("heartbeat_cancel_during_startup", heart.hapticsValidationPlaying &&
                           !heart.hapticsValidationTasksCleared, beforeEarlyStop)
        heart.hapticsValidationPress()
        try await Task.sleep(for: .milliseconds(300))
        try record("heartbeat_cancel_during_startup", heartIsIdle(heart),
                   ["before": beforeEarlyStop, "after": heart.hapticsValidationObservation])

        heart.hapticsValidationPress()
        let beforeRestart = heart.hapticsValidationObservation
        try requireStarted("heartbeat_immediate_restart", heart.hapticsValidationPlaying, beforeRestart)
        heart.hapticsValidationPress()
        let cancelled = heartIsIdle(heart)
        heart.hapticsValidationPress()
        try await Task.sleep(for: .milliseconds(350))
        try record("heartbeat_immediate_restart", cancelled && heart.hapticsValidationPlaying &&
                   (UIAccessibility.isReduceMotionEnabled || heart.hapticsValidationAnimationCount > 0) &&
                   heart.hapticsValidationObservation["accessibility_value"] as? String == "播放中",
                   ["before": beforeRestart, "cancelled": cancelled, "after": heart.hapticsValidationObservation])
        heart.stop()

        let oldHeartCallback = heart.onReveal
        var callbackInvoked = false
        heart.onReveal = { [weak heart] in callbackInvoked = true; heart?.stop() }
        heart.hapticsValidationPress()
        heart.onReveal = oldHeartCallback
        try await Task.sleep(for: .milliseconds(150))
        try record("explicit_stop_inside_callback_not_revived", callbackInvoked && heartIsIdle(heart),
                   ["callback_invoked": callbackInvoked, "heart": heart.hapticsValidationObservation])

        let notifications: [(String, Notification.Name, Any?)] = [
            ("application_resign_active", UIApplication.willResignActiveNotification, nil),
            ("application_background", UIApplication.didEnterBackgroundNotification, nil),
            ("scene_deactivate", UIScene.willDeactivateNotification, scene),
            ("scene_background", UIScene.didEnterBackgroundNotification, scene)]
        for (name, notification, object) in notifications {
            heart.hapticsValidationPress()
            try await Task.sleep(for: .milliseconds(100))
            let heartBeforeNotification = heart.hapticsValidationObservation
            try requireStarted(name + "_stops", heart.hapticsValidationPlaying, ["heart": heartBeforeNotification])
            NotificationCenter.default.post(name: notification, object: object)
            let heartAfterNotification = heart.hapticsValidationObservation
            let stoppedHeart = !heart.hapticsValidationPlaying && heart.hapticsValidationTasksCleared &&
                heart.hapticsValidationAnimationCount == 0
            try await Task.sleep(for: .milliseconds(150))
            try record(name + "_stops", stoppedHeart && heartIsIdle(heart),
                       ["notification_posted_programmatically": notification.rawValue,
                        "scene_identity_matches_window": (object as? UIScene) === scene,
                        "before": heartBeforeNotification, "after_notification": heartAfterNotification,
                        "after": heart.hapticsValidationObservation])
        }

        heart.hapticsValidationPress()
        let heartbeatBegin = Date()
        let heartbeatStarted = heart.hapticsValidationPlaying
        try await Task.sleep(for: .seconds(CampusHapticExperience.heartbeat.duration * 0.5))
        let heartbeatMidpoint = heart.hapticsValidationPlaying
        try await Task.sleep(for: .seconds(CampusHapticExperience.heartbeat.duration * 0.5 + 0.5))
        try record("heartbeat_finite_timeline", heartbeatStarted && heartbeatMidpoint && !heart.hapticsValidationPlaying &&
                   heart.hapticsValidationTasksCleared && heart.hapticsValidationAnimationCount == 0,
                   ["elapsed_seconds": Date().timeIntervalSince(heartbeatBegin),
                    "playing_at_midpoint": heartbeatMidpoint,
                    "expected_seconds": CampusHapticExperience.heartbeat.duration,
                    "final": heart.hapticsValidationObservation])

        guard let button = heartbeatButton(in: heart) else {
            throw HapticsValidationFailure(message: "Missing heartbeat button")
        }
        navigation.view.layoutIfNeeded()
        about.view.layoutIfNeeded()
        try record("heartbeat_geometry_and_accessibility", buttonIsReachable(button) && button.isAccessibilityElement &&
                   button.accessibilityTraits.contains(.button) && button.configuration?.title == "感受心跳" &&
                   button.accessibilityValue == "已停止" && button.accessibilityHint?.isEmpty == false,
                   ["height": Double(button.bounds.height), "width": Double(button.bounds.width),
                    "is_element": button.isAccessibilityElement, "button_trait": button.accessibilityTraits.contains(.button),
                    "hint": button.accessibilityHint ?? "", "title": button.configuration?.title ?? "",
                    "hit": buttonIsReachable(button), "heart": heart.hapticsValidationObservation])

        heart.hapticsValidationPress()
        try await Task.sleep(for: .milliseconds(100))
        let aboutBeforeNavigation = heart.hapticsValidationObservation
        try requireStarted("actual_navigation_stops_about_and_starts_ocean",
                           heart.hapticsValidationPlaying, aboutBeforeNavigation)
        let oceanController = AquaCoreEasterEggController()
        navigation.pushViewController(oceanController, animated: false)
        navigation.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(250))
        let ocean = oceanController.hapticsValidationOcean
        cleanupExperiences.append(ocean)
        let aboutAfterPlaybackNavigation: [String: Any] = ["heart": heart.hapticsValidationObservation,
                                                           "ocean": ocean.hapticsValidationObservation]
        let aboutPlaybackStoppedByNavigation = heartIsIdle(heart) && ocean.hapticsValidationPlaying &&
            ocean.hapticsValidationOceanStopVisible && ocean.window != nil
        let aboutNavigationCase = "actual_navigation_stops_about_and_starts_ocean"
        if !aboutPlaybackStoppedByNavigation {
            try record(aboutNavigationCase, false,
                       ["before": aboutBeforeNavigation, "after": aboutAfterPlaybackNavigation])
        }
        ocean.hapticsValidationPress()
        try await Task.sleep(for: .milliseconds(250))
        let oceanAfterStop = ocean.hapticsValidationObservation
        if !ocean.hapticsValidationOceanIdle {
            try record(aboutNavigationCase, false,
                       ["before": aboutAfterPlaybackNavigation, "after_stop": oceanAfterStop])
        }
        _ = navigation.popViewController(animated: false)
        navigation.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(250))
        guard navigation.topViewController === about, hapticsAcknowledgementsVisible(about), heartIsIdle(heart) else {
            throw HapticsValidationFailure(message: "Returning from ocean lost the credits page or resumed playback")
        }
        hapticsToggleCredits(about)
        try await Task.sleep(for: .milliseconds(200))
        guard hapticsBrandVisible(about) else {
            throw HapticsValidationFailure(message: "Could not return to about before ocean re-entry")
        }
        navigation.pushViewController(oceanController, animated: false)
        navigation.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(250))
        try record("actual_navigation_stops_about_and_starts_ocean", aboutPlaybackStoppedByNavigation &&
                   heartIsIdle(heart) && ocean.hapticsValidationPlaying &&
                   ocean.hapticsValidationOceanStopVisible && ocean.window != nil,
                   ["before": aboutBeforeNavigation, "after": aboutAfterPlaybackNavigation,
                    "after_stop": oceanAfterStop, "reentry": ocean.hapticsValidationObservation])
        let oceanAnimationCount = ocean.hapticsValidationAnimationCount
        let oceanReduceMotion = UIAccessibility.isReduceMotionEnabled
        try record("ocean_unsupported_visual_fallback", ocean.hapticsValidationPlaying &&
                   (oceanReduceMotion || oceanAnimationCount > 0) &&
                   (supports || ocean.hapticsValidationCapability.contains("不支持")),
                   ["supports_haptics": supports, "physical_output_claimed": false,
                    "reduce_motion": oceanReduceMotion, "animation_count": oceanAnimationCount,
                    "actual": ocean.hapticsValidationObservation])
        let oceanBegin = Date()
        try await Task.sleep(for: .seconds(CampusHapticExperience.ocean.duration * 0.5))
        let oceanMidpoint = ocean.hapticsValidationPlaying
        try await Task.sleep(for: .seconds(CampusHapticExperience.ocean.duration * 0.5 + 0.5))
        try record("ocean_finite_timeline", oceanMidpoint && ocean.hapticsValidationOceanIdle,
                   ["elapsed_after_start_observation_seconds": Date().timeIntervalSince(oceanBegin),
                    "playing_at_midpoint": oceanMidpoint,
                    "expected_seconds": CampusHapticExperience.ocean.duration,
                    "final": ocean.hapticsValidationObservation])
        func reenterOcean() async throws {
            guard navigation.popViewController(animated: false) === oceanController else {
                throw HapticsValidationFailure(message: "Expected ocean before re-entry")
            }
            try await Task.sleep(for: .milliseconds(150))
            navigation.pushViewController(oceanController, animated: false)
            navigation.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(250))
        }
        try await reenterOcean()
        let oceanBeforeScene = ocean.hapticsValidationObservation
        try requireStarted("ocean_scene_stop", ocean.hapticsValidationPlaying, oceanBeforeScene)
        NotificationCenter.default.post(name: UIScene.willDeactivateNotification, object: scene)
        let stoppedAtDeactivation = ocean.hapticsValidationOceanIdle
        NotificationCenter.default.post(name: UIScene.didActivateNotification, object: scene)
        try await Task.sleep(for: .milliseconds(150))
        try record("ocean_scene_stop", stoppedAtDeactivation && ocean.hapticsValidationOceanIdle,
                   ["before": oceanBeforeScene, "stopped_at_deactivation": stoppedAtDeactivation,
                    "after": ocean.hapticsValidationObservation])
        try await reenterOcean()
        let oceanBeforeNavigation = ocean.hapticsValidationObservation
        try requireStarted("ocean_navigation_stop_and_about_return", ocean.hapticsValidationPlaying,
                           oceanBeforeNavigation)
        let popped = navigation.popViewController(animated: false)
        navigation.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(250))
        try record("ocean_navigation_stop_and_about_return", popped === oceanController &&
                   navigation.topViewController === about && ocean.hapticsValidationOceanIdle &&
                   ocean.window == nil && hapticsBrandVisible(about) && heartIsIdle(heart),
                   ["before": oceanBeforeNavigation, "after": ocean.hapticsValidationObservation,
                    "brand": hapticsBrandVisible(about), "heart": heart.hapticsValidationObservation])
        about.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        about.view.setNeedsLayout()
        about.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(250))
        var ancestor = button.superview
        while let view = ancestor {
            if let scroll = view as? UIScrollView {
                scroll.scrollRectToVisible(button.convert(button.bounds, to: scroll), animated: false)
                break
            }
            ancestor = view.superview
        }
        about.view.layoutIfNeeded()
        try record("real_container_ax_trait", button.traitCollection.preferredContentSizeCategory ==
                   .accessibilityExtraExtraExtraLarge && buttonIsReachable(button) && heartIsIdle(heart) &&
                   button.titleLabel?.adjustsFontForContentSizeCategory == true,
                   ["category": button.traitCollection.preferredContentSizeCategory.rawValue,
                    "height": Double(button.bounds.height), "hit": buttonIsReachable(button),
                    "heart": heart.hapticsValidationObservation])
        // No running visual sessions remain when either marker is written.
        heart.stop()
        ocean.stop()
        try persist(true, "\(cases.count) actual UIKit haptics cases; simulator visual fallback; no physical haptic claim")
    } catch {
        if cases.last?["passed"] as? Bool != false {
            cases.append(["name": "execution_error", "passed": false, "error": error.localizedDescription])
        }
        try? persist(false, error.localizedDescription)
        throw error
    }
}
#else
#error("Disposable haptics validation requires DEBUG and an iOS simulator")
#endif
