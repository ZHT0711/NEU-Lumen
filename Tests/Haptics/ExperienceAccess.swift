#if DEBUG && targetEnvironment(simulator)
// Compiled only after appending to the original copied experience file.
extension CampusHapticExperienceView {
    var hapticsValidationPlaying: Bool { sessionID != nil }
    var hapticsValidationStatus: String { statusLabel.text ?? "" }
    var hapticsValidationCapability: String { capabilityNote ?? "" }
    var hapticsValidationOceanStopVisible: Bool {
        statusLabel.superview == nil && actionButton.window != nil && !actionButton.isHidden && actionButton.isEnabled &&
            actionButton.configuration?.title == "停止海浪" && actionButton.bounds.height >= 44
    }
    var hapticsValidationOceanIdle: Bool {
        !hapticsValidationPlaying && hapticsValidationTasksCleared && hapticsValidationAnimationCount == 0 &&
            actionButton.isHidden && !pendingOceanPlayback
    }
    var hapticsValidationTasksCleared: Bool { startup == nil && deadline == nil }
    var hapticsValidationAnimationCount: Int {
        (actionButton.imageView?.layer.animationKeys()?.count ?? 0) + waves.hapticsValidationAnimationCount
    }
    var hapticsValidationButtonHeight: CGFloat { actionButton.bounds.height }
    var hapticsValidationObservation: [String: Any] {
        ["playing": hapticsValidationPlaying, "status": hapticsValidationStatus,
         "button_title": actionButton.configuration?.title ?? "", "button_hidden": actionButton.isHidden,
         "capability": hapticsValidationCapability, "pending_ocean": pendingOceanPlayback,
         "accessibility_value": actionButton.accessibilityValue ?? "",
         "animation_count": hapticsValidationAnimationCount,
         "tasks_cleared": hapticsValidationTasksCleared,
         "mounted": window != nil, "duration_seconds": experience.duration]
    }
    func hapticsValidationPress() {
        actionButton.sendActions(for: .primaryActionTriggered)
    }
}

extension OceanWavePreview {
    var hapticsValidationAnimationCount: Int {
        (envelopeLayer.animationKeys()?.count ?? 0) + ribbons.reduce(0) { $0 + ($1.animationKeys()?.count ?? 0) }
    }
}
#else
#error("Disposable haptics validation requires DEBUG and an iOS simulator")
#endif
