#if DEBUG && targetEnvironment(simulator)
// Compiled only after appending to the original copied dial file.
// This recognizer supplies programmatic input to the REAL rotate(_:) implementation.
// It is deliberately not described as an OS touch or accessibility gesture.
private final class HapticsValidationPan: UIPanGestureRecognizer {
    var validationState: UIGestureRecognizer.State = .possible
    var validationPoint = CGPoint.zero
    var validationTouches = 1
    override var state: UIGestureRecognizer.State {
        get { validationState }
        set { validationState = newValue }
    }
    override var numberOfTouches: Int { validationTouches }
    override func location(in view: UIView?) -> CGPoint { validationPoint }
}

extension CampusMechanicalDialView {
    var hapticsValidationIndex: Int { dial.index }
    var hapticsValidationTracking: Bool { dial.hapticsValidationTracking }
    var hapticsValidationFeedbackAbsent: Bool { feedback == nil }
    var hapticsValidationObservation: [String: Any] {
        ["index": dial.index, "tracking": dial.hapticsValidationTracking,
         "feedback_allocated": feedback != nil, "switch_on": feedbackSwitch.isOn,
         "switch_enabled": feedbackSwitch.isEnabled, "note": footnoteLabel.text ?? "",
         "accessibility_value": dial.accessibilityValue ?? "",
         "dial_width": Double(dial.bounds.width), "dial_height": Double(dial.bounds.height),
         "content_size_category": traitCollection.preferredContentSizeCategory.rawValue]
    }
    func hapticsValidationIncrement() { dial.accessibilityIncrement() }
    func hapticsValidationDecrement() { dial.accessibilityDecrement() }
    func hapticsValidationPlus() { increaseButton.sendActions(for: .touchUpInside) }
    func hapticsValidationMinus() { decreaseButton.sendActions(for: .touchUpInside) }
    func hapticsValidationSwitchOff() {
        feedbackSwitch.setOn(false, animated: false)
        feedbackSwitch.sendActions(for: .valueChanged)
    }
    func hapticsValidationBeginDrag() {
        let gesture = HapticsValidationPan()
        gesture.validationState = .began
        gesture.validationPoint = CGPoint(x: dial.bounds.midX, y: dial.bounds.height * 0.1)
        dial.hapticsValidationRotate(gesture)
    }
    func hapticsValidationChangeDrag(touches: Int = 1) {
        let gesture = HapticsValidationPan()
        gesture.validationState = .changed
        gesture.validationTouches = touches
        gesture.validationPoint = CGPoint(x: dial.bounds.width * 0.9, y: dial.bounds.midY)
        dial.hapticsValidationRotate(gesture)
    }
    func hapticsValidationGeometry() -> [String: Any] {
        layoutIfNeeded()
        let center = CGPoint(x: dial.bounds.midX, y: dial.bounds.midY)
        let rim = CGPoint(x: dial.bounds.midX, y: dial.bounds.height * 0.1)
        let minusCenter = CGPoint(x: decreaseButton.bounds.midX, y: decreaseButton.bounds.midY)
        let plusCenter = CGPoint(x: increaseButton.bounds.midX, y: increaseButton.bounds.midY)
        let minusHit = hitTest(decreaseButton.convert(minusCenter, to: self), with: nil)
        let plusHit = hitTest(increaseButton.convert(plusCenter, to: self), with: nil)
        return ["width": Double(dial.bounds.width), "height": Double(dial.bounds.height),
                "center_dead_zone": dial.hapticsValidationAngle(at: center) == nil,
                "rim_accepts_angle": dial.hapticsValidationAngle(at: rim) != nil,
                "rim_hits_real_control": dial.hitTest(rim, with: nil) === dial,
                "minus_hit": minusHit === decreaseButton || (minusHit?.isDescendant(of: decreaseButton) ?? false),
                "plus_hit": plusHit === increaseButton || (plusHit?.isDescendant(of: increaseButton) ?? false),
                "minus_width": Double(decreaseButton.bounds.width), "minus_height": Double(decreaseButton.bounds.height),
                "plus_width": Double(increaseButton.bounds.width), "plus_height": Double(increaseButton.bounds.height),
                "minimum_touches": rotationGesture.minimumNumberOfTouches,
                "maximum_touches": rotationGesture.maximumNumberOfTouches,
                "adjustable": dial.accessibilityTraits.contains(.adjustable)]
    }
}

extension CampusDialControl {
    var hapticsValidationTracking: Bool { model.isDragging }
    func hapticsValidationRotate(_ gesture: UIPanGestureRecognizer) { rotate(gesture) }
    func hapticsValidationAngle(at point: CGPoint) -> Double? { trackingAngle(at: point) }
}
#else
#error("Disposable haptics validation requires DEBUG and an iOS simulator")
#endif
