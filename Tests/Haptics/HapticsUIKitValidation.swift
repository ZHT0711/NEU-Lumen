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
        case "haptics-dial": root = HapticsStandaloneDialController()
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

private final class HapticsStandaloneDialController: UIViewController {
    let dial = CampusMechanicalDialView()
    override func viewDidLoad() {
        super.viewDidLoad()
        title = "机械拨轮"
        view.backgroundColor = .systemGroupedBackground
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        dial.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(dial)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            dial.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 20),
            dial.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -20),
            dial.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            dial.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            dial.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40)
        ])
    }
    override func viewWillDisappear(_ animated: Bool) {
        dial.stop()
        super.viewWillDisappear(animated)
    }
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
              !ocean.hapticsValidationOcean.hapticsValidationPlaying,
              ocean.hapticsValidationOcean.hapticsValidationAnimationCount == 0 else {
            throw HapticsValidationFailure(message: "Actual ocean page missing or started without input")
        }
    } else if screen == "haptics-dial" {
        guard let standalone = root as? HapticsStandaloneDialController,
              standalone.dial.window === window,
              standalone.dial.hapticsValidationIndex == 12,
              !standalone.dial.hapticsValidationTracking else {
            throw HapticsValidationFailure(message: "Actual standalone dial missing or not idle")
        }
        let size = standalone.dial.hapticsValidationGeometry()
        guard let width = size["width"] as? Double, abs(width - 240) < 1 else {
            throw HapticsValidationFailure(message: "Standalone real dial did not lay out at 240pt")
        }
        if ProcessInfo.processInfo.arguments.contains("--haptics-ax"),
           standalone.dial.traitCollection.preferredContentSizeCategory != .accessibilityExtraExtraExtraLarge {
            throw HapticsValidationFailure(message: "AX trait did not reach the real UIKit dial")
        }
    } else {
        guard let (heart, dial) = hapticsAboutControls(root), heart.window === window,
              dial.window === window, !heart.hapticsValidationPlaying,
              heart.hapticsValidationAnimationCount == 0, dial.hapticsValidationIndex == 12 else {
            throw HapticsValidationFailure(message: "Actual ProfileSettingsController(.about) missing or not idle")
        }
    }
    // Optional evidence-only preview: an explicit fixture flag sends the real control action.
    // The five mandatory screenshot launches omit this flag and remain idle.
    if screen != "haptics-checks", ProcessInfo.processInfo.arguments.contains("--haptics-preview") {
        if let ocean = root as? AquaCoreEasterEggController {
            ocean.hapticsValidationOcean.hapticsValidationPress()
        } else if let (heart, _) = hapticsAboutControls(root) {
            heart.hapticsValidationPress()
        }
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
    } else if let root, let (heart, _) = hapticsAboutControls(root) {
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
    var cleanupDials: [CampusMechanicalDialView] = []
    defer {
        cleanupExperiences.forEach { $0.stop() }
        cleanupDials.forEach { $0.stop() }
    }
    func record(_ name: String, _ passed: Bool, _ observed: [String: Any]) throws {
        cases.append(["name": name, "passed": passed, "observations": observed,
                      "interaction": "programmatic UIKit control/accessibility/recognizer; no OS touch injection"])
        if !passed { throw HapticsValidationFailure(message: name) }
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
              let (heart, dial) = hapticsAboutControls(about),
              let scene = navigation.view.window?.windowScene else {
            throw HapticsValidationFailure(message: "Mounted actual about controller has no controls/scene")
        }
        cleanupExperiences.append(heart)
        cleanupDials.append(dial)
        try record("manual_start_no_autoplay", !heart.hapticsValidationPlaying &&
                   heart.hapticsValidationAnimationCount == 0 && heart.hapticsValidationTasksCleared &&
                   !dial.hapticsValidationTracking && dial.hapticsValidationFeedbackAbsent,
                   ["heart": heart.hapticsValidationObservation, "dial": dial.hapticsValidationObservation])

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

        dial.hapticsValidationSwitchOff()
        let dialVisual = dial.hapticsValidationObservation
        try record("dial_capability_visual_only", supports ||
                   ((dialVisual["note"] as? String)?.contains("不支持") == true &&
                    dialVisual["switch_enabled"] as? Bool == false), dialVisual)
        dial.hapticsValidationBeginDrag()
        let trackingBeforeSwitch = dial.hapticsValidationTracking
        let indexBeforeSwitch = dial.hapticsValidationIndex
        dial.hapticsValidationSwitchOff()
        dial.hapticsValidationChangeDrag()
        try record("switch_off_cancels_active_drag_without_revive", trackingBeforeSwitch &&
                   !dial.hapticsValidationTracking && dial.hapticsValidationIndex == indexBeforeSwitch &&
                   dial.hapticsValidationFeedbackAbsent, dial.hapticsValidationObservation)
        let startIndex = dial.hapticsValidationIndex
        dial.hapticsValidationIncrement()
        let incremented = dial.hapticsValidationIndex
        dial.hapticsValidationDecrement()
        let decremented = dial.hapticsValidationIndex
        dial.hapticsValidationPlus()
        let plus = dial.hapticsValidationIndex
        dial.hapticsValidationMinus()
        try record("voiceover_methods_and_plus_minus_switch_off", incremented == startIndex + 1 &&
                   decremented == startIndex && plus == startIndex + 1 &&
                   dial.hapticsValidationIndex == startIndex && dial.hapticsValidationFeedbackAbsent,
                   ["initial": startIndex, "increment": incremented, "decrement": decremented,
                    "plus": plus, "final": dial.hapticsValidationObservation,
                    "note": "Invokes accessibility methods, not a running VoiceOver gesture"])

        heart.hapticsValidationPress()
        try await Task.sleep(for: .milliseconds(150))
        let heartBeforeDial = heart.hapticsValidationObservation
        try requireStarted("about_mutual_exclusion", heart.hapticsValidationPlaying,
                           ["heart_before_dial": heartBeforeDial])
        dial.hapticsValidationBeginDrag()
        let dragStoppedHeart = !heart.hapticsValidationPlaying && dial.hapticsValidationTracking
        let afterDialStart: [String: Any] = ["heart": heart.hapticsValidationObservation,
                                             "dial": dial.hapticsValidationObservation]
        try requireStarted("about_mutual_exclusion", dragStoppedHeart, afterDialStart)
        heart.hapticsValidationPress()
        try await Task.sleep(for: .milliseconds(150))
        try record("about_mutual_exclusion", dragStoppedHeart && heart.hapticsValidationPlaying &&
                   !dial.hapticsValidationTracking,
                   ["heart_before_dial": heartBeforeDial, "after_dial_start": afterDialStart,
                    "dial_start_stopped_heart": dragStoppedHeart, "heart": heart.hapticsValidationObservation,
                    "dial": dial.hapticsValidationObservation])
        heart.stop()

        let indexBeforeDrag = dial.hapticsValidationIndex
        dial.hapticsValidationBeginDrag()
        let recognizerBegan = dial.hapticsValidationTracking
        dial.hapticsValidationChangeDrag()
        let moved = dial.hapticsValidationIndex
        dial.stop()
        dial.hapticsValidationChangeDrag()
        try record("recognizer_stop_does_not_revive", recognizerBegan && moved != indexBeforeDrag &&
                   !dial.hapticsValidationTracking && dial.hapticsValidationIndex == moved,
                   ["index_before_drag": indexBeforeDrag, "index_before_late_change": moved,
                    "input": "synthetic UIPan subclass invokes real production rotate action; not OS touch",
                    "after_late_change": dial.hapticsValidationObservation])
        dial.hapticsValidationBeginDrag()
        let beforeMultitouch = dial.hapticsValidationObservation
        let indexBeforeMultitouch = dial.hapticsValidationIndex
        try requireStarted("multitouch_cancels_without_revive", dial.hapticsValidationTracking, beforeMultitouch)
        dial.hapticsValidationChangeDrag(touches: 2)
        let afterMultitouch = dial.hapticsValidationObservation
        let cancelledByMultitouch = !dial.hapticsValidationTracking
        let afterTwoTouches = dial.hapticsValidationIndex
        dial.hapticsValidationChangeDrag()
        try record("multitouch_cancels_without_revive", cancelledByMultitouch &&
                   afterTwoTouches == indexBeforeMultitouch && !dial.hapticsValidationTracking &&
                   dial.hapticsValidationIndex == afterTwoTouches && dial.hapticsValidationFeedbackAbsent,
                   ["before": beforeMultitouch, "after_cancel": afterMultitouch,
                    "after": dial.hapticsValidationObservation])

        let oldCallback = dial.onInteractionBegan
        let beforeCallback = dial.hapticsValidationIndex
        dial.onInteractionBegan = { [weak dial] in dial?.stop() }
        dial.hapticsValidationPlus()
        dial.onInteractionBegan = oldCallback
        let dialCancelled = dial.hapticsValidationIndex == beforeCallback
        let oldHeartCallback = heart.onPlaybackRequested
        heart.onPlaybackRequested = { [weak heart] in heart?.stop() }
        heart.hapticsValidationPress()
        heart.onPlaybackRequested = oldHeartCallback
        try await Task.sleep(for: .milliseconds(150))
        try record("explicit_stop_inside_callback_not_revived", dialCancelled && !heart.hapticsValidationPlaying,
                   ["dial_index_unchanged": dialCancelled, "heart": heart.hapticsValidationObservation])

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
            // The real about-page controls are mutually exclusive: exercise the
            // dial separately so starting it cannot mask a heart notification bug.
            dial.hapticsValidationBeginDrag()
            let dialBeforeNotification = dial.hapticsValidationObservation
            try requireStarted(name + "_stops", dial.hapticsValidationTracking,
                               ["heart": heartBeforeNotification, "dial": dialBeforeNotification])
            NotificationCenter.default.post(name: notification, object: object)
            let dialAfterNotification = dial.hapticsValidationObservation
            let stoppedDial = !dial.hapticsValidationTracking
            let index = dial.hapticsValidationIndex
            dial.hapticsValidationChangeDrag()
            try record(name + "_stops", stoppedHeart && stoppedDial && !dial.hapticsValidationTracking &&
                       dial.hapticsValidationIndex == index && dial.hapticsValidationFeedbackAbsent,
                       ["notification_posted_programmatically": notification.rawValue,
                        "scene_identity_matches_window": (object as? UIScene) === scene,
                        "before": ["heart": heartBeforeNotification, "dial": dialBeforeNotification],
                        "after_notification": ["heart": heartAfterNotification, "dial": dialAfterNotification],
                        "after": ["heart": heart.hapticsValidationObservation, "dial": dial.hapticsValidationObservation]])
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

        let geometry = dial.hapticsValidationGeometry()
        let hitKeys = ["center_dead_zone", "rim_accepts_angle", "rim_hits_real_control", "minus_hit", "plus_hit", "adjustable"]
        try record("real_dial_geometry_local_hit_testing", hitKeys.allSatisfy { geometry[$0] as? Bool == true } &&
                   (geometry["minimum_touches"] as? Int) == 1 && (geometry["maximum_touches"] as? Int) == 1 &&
                   (geometry["minus_height"] as? Double ?? 0) >= 44 && (geometry["plus_height"] as? Double ?? 0) >= 44,
                   geometry)

        heart.hapticsValidationPress()
        try await Task.sleep(for: .milliseconds(100))
        let aboutBeforeNavigation: [String: Any] = ["heart": heart.hapticsValidationObservation,
                                                    "dial": dial.hapticsValidationObservation]
        try requireStarted("actual_navigation_stops_about_and_ocean_is_manual",
                           heart.hapticsValidationPlaying, aboutBeforeNavigation)
        let oceanController = AquaCoreEasterEggController()
        navigation.pushViewController(oceanController, animated: false)
        navigation.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(250))
        let ocean = oceanController.hapticsValidationOcean
        cleanupExperiences.append(ocean)
        let aboutAfterPlaybackNavigation: [String: Any] = ["heart": heart.hapticsValidationObservation,
                                                           "dial": dial.hapticsValidationObservation,
                                                           "ocean": ocean.hapticsValidationObservation]
        let aboutPlaybackStoppedByNavigation = !heart.hapticsValidationPlaying &&
            heart.hapticsValidationTasksCleared && heart.hapticsValidationAnimationCount == 0 &&
            !dial.hapticsValidationTracking && !ocean.hapticsValidationPlaying &&
            ocean.hapticsValidationAnimationCount == 0 && ocean.window != nil
        let aboutNavigationCase = "actual_navigation_stops_about_and_ocean_is_manual"
        // Fail before returning/starting the dial: its mutual-exclusion callback
        // must not hide a broken playback stop on the first navigation.
        if !aboutPlaybackStoppedByNavigation {
            try record(aboutNavigationCase, false,
                       ["before": aboutBeforeNavigation, "after": aboutAfterPlaybackNavigation])
        }
        _ = navigation.popViewController(animated: false)
        navigation.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(250))
        dial.hapticsValidationBeginDrag()
        let aboutDialBeforeNavigation = dial.hapticsValidationObservation
        try requireStarted(aboutNavigationCase, navigation.topViewController === about &&
                           dial.window != nil && dial.hapticsValidationTracking, aboutDialBeforeNavigation)
        navigation.pushViewController(oceanController, animated: false)
        navigation.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(250))
        let aboutAfterDialNavigation: [String: Any] = ["heart": heart.hapticsValidationObservation,
                                                       "dial": dial.hapticsValidationObservation,
                                                       "ocean": ocean.hapticsValidationObservation]
        try record("actual_navigation_stops_about_and_ocean_is_manual", aboutPlaybackStoppedByNavigation &&
                   !heart.hapticsValidationPlaying && heart.hapticsValidationTasksCleared &&
                   heart.hapticsValidationAnimationCount == 0 && !dial.hapticsValidationTracking &&
                   dial.hapticsValidationFeedbackAbsent && !ocean.hapticsValidationPlaying &&
                   ocean.hapticsValidationAnimationCount == 0 && ocean.window != nil,
                   ["before": aboutBeforeNavigation, "after": aboutAfterPlaybackNavigation,
                    "dial_navigation": ["before": aboutDialBeforeNavigation, "after": aboutAfterDialNavigation]])
        ocean.hapticsValidationPress()
        try await Task.sleep(for: .milliseconds(250))
        let oceanAnimationCount = ocean.hapticsValidationAnimationCount
        let oceanReduceMotion = UIAccessibility.isReduceMotionEnabled
        try record("ocean_unsupported_visual_fallback", ocean.hapticsValidationPlaying &&
                   (oceanReduceMotion || oceanAnimationCount > 0) &&
                   (supports || ocean.hapticsValidationStatus.contains("不支持")),
                   ["supports_haptics": supports, "physical_output_claimed": false,
                    "reduce_motion": oceanReduceMotion, "animation_count": oceanAnimationCount,
                    "actual": ocean.hapticsValidationObservation])
        let oceanBegin = Date()
        try await Task.sleep(for: .seconds(CampusHapticExperience.ocean.duration * 0.5))
        let oceanMidpoint = ocean.hapticsValidationPlaying
        try await Task.sleep(for: .seconds(CampusHapticExperience.ocean.duration * 0.5 + 0.5))
        try record("ocean_finite_timeline", oceanMidpoint && !ocean.hapticsValidationPlaying &&
                   ocean.hapticsValidationTasksCleared && ocean.hapticsValidationAnimationCount == 0,
                   ["elapsed_after_start_observation_seconds": Date().timeIntervalSince(oceanBegin),
                    "playing_at_midpoint": oceanMidpoint,
                    "expected_seconds": CampusHapticExperience.ocean.duration,
                    "final": ocean.hapticsValidationObservation])
        ocean.hapticsValidationPress()
        try await Task.sleep(for: .milliseconds(150))
        let oceanBeforeScene = ocean.hapticsValidationObservation
        try requireStarted("ocean_scene_stop", ocean.hapticsValidationPlaying, oceanBeforeScene)
        NotificationCenter.default.post(name: UIScene.willDeactivateNotification, object: scene)
        try record("ocean_scene_stop", !ocean.hapticsValidationPlaying && ocean.hapticsValidationTasksCleared &&
                   ocean.hapticsValidationAnimationCount == 0,
                   ["before": oceanBeforeScene, "after": ocean.hapticsValidationObservation])
        ocean.hapticsValidationPress()
        try await Task.sleep(for: .milliseconds(150))
        let oceanBeforeNavigation = ocean.hapticsValidationObservation
        try requireStarted("ocean_navigation_stop_and_standalone_240pt", ocean.hapticsValidationPlaying,
                           oceanBeforeNavigation)
        let standalone = HapticsStandaloneDialController()
        cleanupDials.append(standalone.dial)
        navigation.setViewControllers([standalone], animated: false)
        navigation.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(250))
        standalone.view.layoutIfNeeded()
        let standaloneGeometry = standalone.dial.hapticsValidationGeometry()
        try record("ocean_navigation_stop_and_standalone_240pt", !ocean.hapticsValidationPlaying &&
                   ocean.hapticsValidationTasksCleared && ocean.hapticsValidationAnimationCount == 0 &&
                   standalone.dial.window != nil && !standalone.dial.hapticsValidationTracking &&
                   abs((standaloneGeometry["width"] as? Double ?? 0) - 240) < 1 &&
                   abs((standaloneGeometry["height"] as? Double ?? 0) - 240) < 1,
                   ["before": oceanBeforeNavigation,
                    "after": ["ocean": ocean.hapticsValidationObservation, "dial": standalone.dial.hapticsValidationObservation],
                    "dial": standaloneGeometry])
        standalone.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        standalone.view.setNeedsLayout()
        standalone.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(250))
        try record("real_container_ax_trait", standalone.dial.traitCollection.preferredContentSizeCategory ==
                   .accessibilityExtraExtraExtraLarge, standalone.dial.hapticsValidationObservation)
        // No running visual sessions remain when either marker is written.
        heart.stop()
        ocean.stop()
        standalone.dial.stop()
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
