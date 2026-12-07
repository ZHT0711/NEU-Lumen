import UIKit
import CoreHaptics

/// A local, silent tactile toy. It never changes system settings or persists its position.
final class CampusMechanicalDialView: UIView {
    var onInteractionBegan: (() -> Void)?
    var rotationGesture: UIPanGestureRecognizer { dial.rotationGesture }

    private let dial = CampusDialControl()
    private let headingLabel = UILabel()
    private let valueLabel = UILabel()
    private let footnoteLabel = UILabel()
    private let feedbackSwitch = UISwitch()
    private let decreaseButton = UIButton(type: .system)
    private let increaseButton = UIButton(type: .system)
    private let supportsHaptics = CHHapticEngine.capabilitiesForHardware().supportsHaptics
    private var feedback: UISelectionFeedbackGenerator?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .secondarySystemGroupedBackground
        layer.cornerRadius = 22
        layer.cornerCurve = .continuous
        accessibilityIdentifier = "experience.mechanicalDial"

        headingLabel.text = "机械拨轮"
        headingLabel.font = .preferredFont(forTextStyle: .headline)
        headingLabel.adjustsFontForContentSizeCategory = true
        headingLabel.numberOfLines = 0
        headingLabel.textAlignment = .center
        headingLabel.accessibilityTraits.insert(.header)
        valueLabel.font = UIFontMetrics(forTextStyle: .title2).scaledFont(
            for: .monospacedDigitSystemFont(ofSize: 24, weight: .semibold))
        valueLabel.adjustsFontForContentSizeCategory = true
        valueLabel.numberOfLines = 0
        valueLabel.textAlignment = .center
        valueLabel.isAccessibilityElement = false // The adjustable dial announces this value.
        footnoteLabel.font = .preferredFont(forTextStyle: .footnote)
        footnoteLabel.adjustsFontForContentSizeCategory = true
        footnoteLabel.textColor = .secondaryLabel
        footnoteLabel.numberOfLines = 0
        footnoteLabel.textAlignment = .center
        footnoteLabel.accessibilityIdentifier = "experience.mechanicalDial.note"

        configureStepButton(decreaseButton, title: "−", label: "减少一档", identifier: "decrease")
        configureStepButton(increaseButton, title: "+", label: "增加一档", identifier: "increase")
        decreaseButton.addTarget(self, action: #selector(decrease), for: .touchUpInside)
        increaseButton.addTarget(self, action: #selector(increase), for: .touchUpInside)
        let valueRow = UIStackView(arrangedSubviews: [decreaseButton, valueLabel, increaseButton])
        valueRow.spacing = 12
        valueRow.alignment = .center

        let switchLabel = UILabel()
        switchLabel.text = "跨档触感"
        switchLabel.font = .preferredFont(forTextStyle: .body)
        switchLabel.adjustsFontForContentSizeCategory = true
        switchLabel.numberOfLines = 0
        switchLabel.isAccessibilityElement = false
        feedbackSwitch.isOn = supportsHaptics
        feedbackSwitch.isEnabled = supportsHaptics
        feedbackSwitch.accessibilityLabel = "跨档触感"
        feedbackSwitch.accessibilityHint = "仅控制本页临时触感，不改变档位或系统设置"
        feedbackSwitch.accessibilityIdentifier = "experience.mechanicalDial.haptics"
        feedbackSwitch.setContentHuggingPriority(.required, for: .horizontal)
        feedbackSwitch.setContentCompressionResistancePriority(.required, for: .horizontal)
        feedbackSwitch.addTarget(self, action: #selector(feedbackPreferenceChanged), for: .valueChanged)
        let switchRow = UIStackView(arrangedSubviews: [switchLabel, feedbackSwitch])
        switchRow.spacing = 12
        switchRow.alignment = .center
        feedbackSwitch.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true

        let dialHolder = UIView()
        dial.translatesAutoresizingMaskIntoConstraints = false
        dialHolder.addSubview(dial)
        let preferredWidth = dial.widthAnchor.constraint(equalTo: dialHolder.widthAnchor)
        preferredWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            preferredWidth,
            dial.widthAnchor.constraint(lessThanOrEqualTo: dialHolder.widthAnchor),
            dial.widthAnchor.constraint(lessThanOrEqualToConstant: 240),
            dial.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            dial.heightAnchor.constraint(equalTo: dial.widthAnchor),
            dial.centerXAnchor.constraint(equalTo: dialHolder.centerXAnchor),
            dial.topAnchor.constraint(equalTo: dialHolder.topAnchor),
            dial.bottomAnchor.constraint(equalTo: dialHolder.bottomAnchor)
        ])
        let stack = UIStackView(arrangedSubviews: [headingLabel, dialHolder, valueRow, switchRow, footnoteLabel])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -18)
        ])
        accessibilityElements = [headingLabel, dial, decreaseButton, increaseButton, feedbackSwitch, footnoteLabel]
        dial.onInteractionBegan = { [weak self] in self?.onInteractionBegan?() }
        dial.onChange = { [weak self] change in
            self?.updateValue()
            self?.playFeedback(for: change)
        }
        dial.onTrackingEnded = { [weak self] in self?.feedback = nil }
        updateValue()
        updateFootnote()

        for name in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(applicationSuspended), name: name, object: nil)
        }
        for name in [UIScene.willDeactivateNotification, UIScene.didEnterBackgroundNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(sceneSuspended(_:)), name: name, object: nil)
        }
    }

    required init?(coder: NSCoder) { nil }
    deinit { NotificationCenter.default.removeObserver(self) }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // Also invalidate on reattachment: an old touch must never resume a stopped drag.
        stop()
    }

    /// Ends tracking without changing the selected index or the page-local switch preference.
    func stop() {
        dial.stop()
        feedback = nil
    }

    private func configureStepButton(_ button: UIButton, title: String, label: String, identifier: String) {
        var config = UIButton.Configuration.tinted()
        config.title = title
        config.cornerStyle = .capsule
        button.configuration = config
        button.accessibilityLabel = label
        button.accessibilityIdentifier = "experience.mechanicalDial.\(identifier)"
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 44),
            button.heightAnchor.constraint(equalToConstant: 44)
        ])
    }

    private func updateValue() {
        valueLabel.text = "\(dial.index) / \(CampusMechanicalDial.maximumIndex)"
        decreaseButton.isEnabled = dial.index > 0
        increaseButton.isEnabled = dial.index < CampusMechanicalDial.maximumIndex
    }

    private func updateFootnote() {
        let availability: String
        if !supportsHaptics {
            availability = "此设备不支持触觉反馈，仅显示视觉体验。"
        } else if feedbackSwitch.isOn {
            availability = "仅跨档时请求轻触反馈；实际触感取决于设备与系统设置。"
        } else {
            availability = "触感已关闭，仅显示视觉体验。"
        }
        footnoteLabel.text = "沿圆周单指旋转，或点按加减，体验 0–24 档。\n" + availability + "不播放声音，不更改系统设置。"
    }

    private func playFeedback(for change: CampusMechanicalDial.Change) {
        guard change.shouldPlayFeedback, supportsHaptics, feedbackSwitch.isOn,
              window?.windowScene?.activationState == .foregroundActive,
              UIApplication.shared.applicationState == .active else { return }
        if feedback == nil { feedback = UISelectionFeedbackGenerator() }
        // Exactly one request per eligible model Change, never replay skipped ticks.
        feedback?.selectionChanged()
    }

    @objc private func decrease() { dial.step(by: -1) }
    @objc private func increase() { dial.step(by: 1) }
    @objc private func feedbackPreferenceChanged() {
        stop() // Cancels the recognizer and baseline, without resetting its index.
        updateFootnote()
    }
    @objc private func applicationSuspended() { stop() }
    @objc private func sceneSuspended(_ notification: Notification) {
        guard let scene = notification.object as? UIScene, scene === window?.windowScene else { return }
        stop()
    }
}

/// Owns one relative-angle gesture; all quantization, hysteresis and feedback timing live in the model.
private final class CampusDialControl: UIControl, UIGestureRecognizerDelegate {
    var onInteractionBegan: (() -> Void)?
    var onChange: ((CampusMechanicalDial.Change) -> Void)?
    var onTrackingEnded: (() -> Void)?
    var index: Int { model.index }
    private(set) lazy var rotationGesture: UIPanGestureRecognizer = {
        let gesture = UIPanGestureRecognizer(target: self, action: #selector(rotate(_:)))
        gesture.minimumNumberOfTouches = 1
        gesture.maximumNumberOfTouches = 1
        gesture.delegate = self
        return gesture
    }()

    private var model = CampusMechanicalDial()
    private var interactionRevision: UInt = 0
    private let bezel = CAShapeLayer()
    private let metal = CAGradientLayer()
    private let metalMask = CAShapeLayer()
    private let grooves = CAShapeLayer()
    private let face = CAGradientLayer()
    private let faceMask = CAShapeLayer()
    private let rim = CAShapeLayer()
    private let ticks = CAShapeLayer()
    private let selectedTick = CAShapeLayer()
    private let pointer = CAShapeLayer()
    private let spindle = CAShapeLayer()
    private var drawingLayers: [CALayer] {
        [bezel, metal, grooves, face, rim, ticks, selectedTick, pointer, spindle]
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        accessibilityLabel = "机械拨轮"
        accessibilityTraits = [.adjustable]
        accessibilityHint = "上下轻扫调整一档，也可沿圆周单指拖动"
        accessibilityIdentifier = "experience.mechanicalDial.control"
        addGestureRecognizer(rotationGesture)
        metal.mask = metalMask
        face.mask = faceMask
        metal.startPoint = CGPoint(x: 0.1, y: 0)
        metal.endPoint = CGPoint(x: 0.9, y: 1)
        metal.locations = [0, 0.22, 0.48, 0.7, 1]
        face.startPoint = CGPoint(x: 0.15, y: 0)
        face.endPoint = CGPoint(x: 0.85, y: 1)
        for item in drawingLayers {
            layer.addSublayer(item)
        }
        for item in [grooves, rim, ticks, selectedTick, pointer] {
            item.fillColor = UIColor.clear.cgColor
        }
        pointer.lineCap = .round
        ticks.lineCap = .round
        selectedTick.lineCap = .round
        updateAccessibilityValue()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (control: CampusDialControl, _) in
            control.setNeedsLayout()
        }
    }

    required init?(coder: NSCoder) { nil }

    private var canInteract: Bool {
        window?.windowScene?.activationState == .foregroundActive && UIApplication.shared.applicationState == .active
    }

    func stop() {
        interactionRevision &+= 1
        model.end()
        isHighlighted = false
        // Resetting the recognizer cancels its current stream, including a switch made mid-drag.
        rotationGesture.isEnabled = false
        rotationGesture.isEnabled = true
        onTrackingEnded?()
        setNeedsLayout()
    }

    func step(by offset: Int) {
        guard canInteract,
              (offset > 0 && model.index < CampusMechanicalDial.maximumIndex) || (offset < 0 && model.index > 0) else { return }
        stop()
        let revision = interactionRevision
        onInteractionBegan?()
        // A callback is allowed to stop/detach this view; never revive that interaction.
        guard revision == interactionRevision, canInteract else { return }
        if let change = model.step(by: offset, at: CACurrentMediaTime()) { apply(change) }
        onTrackingEnded?()
    }

    override func accessibilityIncrement() { step(by: 1) }
    override func accessibilityDecrement() { step(by: -1) }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer === rotationGesture else { return true }
        // A new touch on the dial during tracking must cancel before its centroid can change.
        guard !model.isDragging else { stop(); return false }
        let point = touch.location(in: self)
        let dx = point.x - bounds.midX
        let dy = point.y - bounds.midY
        let radius = min(bounds.width, bounds.height) * 0.5
        // The centre and square corners are scrolling surfaces, not rotation handles.
        return canInteract && radius > 0 && dx * dx + dy * dy <= radius * radius
            && trackingAngle(at: point) != nil
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === rotationGesture else { return true }
        return canInteract && rotationGesture.numberOfTouches == 1
            && trackingAngle(at: rotationGesture.location(in: self)) != nil
    }

    @objc private func rotate(_ gesture: UIPanGestureRecognizer) {
        if gesture.state == .began || gesture.state == .changed {
            // Cancelling, rather than pausing, prevents a remaining finger from reviving the drag.
            guard gesture.numberOfTouches == 1 else { stop(); return }
        }
        switch gesture.state {
        case .began:
            guard canInteract else { stop(); return }
            let revision = interactionRevision
            onInteractionBegan?()
            guard revision == interactionRevision, canInteract, gesture.state == .began else { return }
            let angle = trackingAngle(at: gesture.location(in: self))
            model.begin(at: angle ?? model.angle)
            if angle == nil { model.pauseTracking() }
            isHighlighted = true
            setNeedsLayout()
        case .changed:
            guard canInteract else { stop(); return }
            guard model.isDragging else { return }
            guard let angle = trackingAngle(at: gesture.location(in: self)) else {
                model.pauseTracking() // Returning from the dead zone establishes a new baseline.
                return
            }
            if let change = model.move(to: angle, at: CACurrentMediaTime()) { apply(change) }
        case .ended, .cancelled, .failed:
            model.end()
            isHighlighted = false
            onTrackingEnded?()
            setNeedsLayout()
        default:
            break
        }
    }

    private func trackingAngle(at point: CGPoint) -> Double? {
        let dx = point.x - bounds.midX
        let dy = point.y - bounds.midY
        let deadRadius = min(bounds.width, bounds.height) * 0.5 * 0.3
        guard dx * dx + dy * dy > deadRadius * deadRadius else { return nil }
        return Double(atan2(dx, -dy))
    }

    private func apply(_ change: CampusMechanicalDial.Change) {
        updateAccessibilityValue()
        setNeedsLayout()
        onChange?(change)
    }

    private func updateAccessibilityValue() {
        accessibilityValue = "第 \(model.index) 档，范围 0 到 \(CampusMechanicalDial.maximumIndex)"
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }
        // No implicit animations, including when Reduce Motion is enabled. Nothing runs at rest.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let radius = min(bounds.width, bounds.height) * 0.5
        let dark = traitCollection.userInterfaceStyle == .dark
        let accent = tintColor.resolvedColor(with: traitCollection)
        for item in drawingLayers {
            item.frame = bounds
        }
        metalMask.frame = bounds
        faceMask.frame = bounds
        func circle(_ fraction: CGFloat) -> CGPath {
            CGPath(ellipseIn: CGRect(x: center.x - radius * fraction, y: center.y - radius * fraction,
                                    width: radius * fraction * 2, height: radius * fraction * 2), transform: nil)
        }
        func point(at angle: Double, radius fraction: CGFloat) -> CGPoint {
            CGPoint(x: center.x + CGFloat(sin(angle)) * radius * fraction,
                    y: center.y - CGFloat(cos(angle)) * radius * fraction)
        }
        bezel.path = circle(0.98)
        bezel.fillColor = UIColor(white: dark ? 0.12 : 0.68, alpha: 1).cgColor
        bezel.strokeColor = UIColor(white: dark ? 0.5 : 0.85, alpha: 1).cgColor
        bezel.lineWidth = 1
        metalMask.path = circle(0.95)
        let metals: [CGFloat] = dark ? [0.65, 0.28, 0.43, 0.15, 0.51] : [0.98, 0.67, 0.92, 0.58, 0.88]
        metal.colors = metals.map { UIColor(white: $0, alpha: 1).cgColor }
        let groovePath = CGMutablePath()
        for mark in 0..<72 {
            let angle = Double(mark) * .pi * 2 / 72
            groovePath.move(to: point(at: angle, radius: 0.87))
            groovePath.addLine(to: point(at: angle, radius: 0.93))
        }
        grooves.path = groovePath
        grooves.strokeColor = UIColor(white: dark ? 0.06 : 0.4, alpha: 0.5).cgColor
        grooves.lineWidth = 1
        faceMask.path = circle(0.83)
        let faceColors: [CGFloat] = dark ? [0.24, 0.09] : [0.98, 0.78]
        face.colors = faceColors.map { UIColor(white: $0, alpha: 1).cgColor }
        rim.path = circle(0.82)
        rim.strokeColor = UIColor(white: dark ? 0.7 : 1, alpha: isHighlighted ? 0.85 : 0.45).cgColor
        rim.lineWidth = isHighlighted ? 2 : 1

        let tickPath = CGMutablePath()
        let selectedPath = CGMutablePath()
        for mark in 0...CampusMechanicalDial.maximumIndex {
            // Static scale geometry only. The model alone maps gestures to discrete positions.
            let angle = -.pi * 0.75 + Double(mark) / Double(CampusMechanicalDial.maximumIndex) * .pi * 1.5
            let inner: CGFloat = mark.isMultiple(of: 4) ? 0.63 : 0.68
            let start = point(at: angle, radius: inner)
            let end = point(at: angle, radius: 0.75)
            tickPath.move(to: start)
            tickPath.addLine(to: end)
            if mark == model.index {
                selectedPath.move(to: start)
                selectedPath.addLine(to: end)
            }
        }
        ticks.path = tickPath
        ticks.strokeColor = UIColor(white: dark ? 0.8 : 0.24, alpha: 0.8).cgColor
        ticks.lineWidth = 1.5
        selectedTick.path = selectedPath
        selectedTick.strokeColor = accent.cgColor
        selectedTick.lineWidth = 3
        let pointerPath = CGMutablePath()
        pointerPath.move(to: point(at: model.angle, radius: 0.16))
        pointerPath.addLine(to: point(at: model.angle, radius: 0.55))
        pointer.path = pointerPath
        pointer.strokeColor = accent.cgColor
        pointer.lineWidth = max(3, radius * 0.035)
        spindle.path = circle(0.11)
        spindle.fillColor = UIColor(white: dark ? 0.5 : 0.95, alpha: 1).cgColor
        spindle.strokeColor = UIColor(white: dark ? 0.1 : 0.55, alpha: 1).cgColor
        spindle.lineWidth = 1.5
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        setNeedsLayout()
    }
}
