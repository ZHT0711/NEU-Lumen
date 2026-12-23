import UIKit

/// The ocean starts on presentation. The heartbeat always requires a tap.
final class CampusHapticExperienceView: UIView {
    /// Reveal the host's accompanying content on an explicit start, never on stop or appearance.
    var onReveal: (() -> Void)?

    private let experience: CampusHapticExperience
    private let haptics = CampusHapticPlayer()
    private let actionButton = UIButton(type: .system)
    private let statusLabel = UILabel()
    private let waves = OceanWavePreview()
    private var sessionID: UUID?
    private var pendingOceanPlayback = false
    private var startup: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var capabilityNote: String?
    private var playbackRevision: UInt = 0

    init(_ experience: CampusHapticExperience) {
        self.experience = experience
        super.init(frame: .zero)
        backgroundColor = experience == .ocean ? UIColor.white.withAlphaComponent(0.08) : .secondarySystemGroupedBackground
        layer.cornerRadius = 22
        layer.cornerCurve = .continuous
        accessibilityIdentifier = experience == .ocean ? "experience.ocean" : "experience.heartbeat"

        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: experience == .ocean ? "waveform" : "heart.fill")
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(
            pointSize: experience == .ocean ? 22 : 17, weight: .medium)
        if experience == .heartbeat {
            config.imagePlacement = .leading
            config.imagePadding = 6
            config.imageColorTransformer = UIConfigurationColorTransformer { _ in .systemPink }
            config.baseForegroundColor = .label
            config.contentInsets = .init(top: 6, leading: 8, bottom: 6, trailing: 8)
        } else {
            config.imagePlacement = .top
            config.imagePadding = 10
            config.baseForegroundColor = .white
            config.contentInsets = .init(top: 12, leading: 12, bottom: 12, trailing: 12)
        }
        actionButton.configuration = config
        actionButton.isAccessibilityElement = true
        actionButton.accessibilityTraits.insert(.button)
        actionButton.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        actionButton.titleLabel?.adjustsFontForContentSizeCategory = true
        actionButton.titleLabel?.numberOfLines = 0
        actionButton.titleLabel?.textAlignment = .center
        let minimumHeight = actionButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        // A hidden arranged subview gets a required zero-height constraint from UIStackView.
        if experience == .ocean { minimumHeight.priority = UILayoutPriority(999) }
        minimumHeight.isActive = true
        actionButton.accessibilityIdentifier = experience == .ocean ? "experience.ocean.toggle" : "experience.heartbeat.toggle"
        actionButton.addAction(UIAction { [weak self] _ in self?.toggle() }, for: .primaryActionTriggered)

        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.numberOfLines = 0
        statusLabel.textAlignment = .center
        statusLabel.textColor = .secondaryLabel
        statusLabel.isHidden = true
        let items: [UIView] = experience == .ocean ? [waves, actionButton] : [actionButton, statusLabel]
        let stack = UIStackView(arrangedSubviews: items)
        stack.axis = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: experience == .ocean ? 16 : 4),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: experience == .ocean ? -18 : -4)
        ])
        waves.heightAnchor.constraint(equalToConstant: 72).isActive = true
        updateButton()
        if experience == .ocean {
            for name in [UIScene.didActivateNotification, UIApplication.didBecomeActiveNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(startPendingOcean), name: name, object: nil)
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(suspendPlayback),
            name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(suspendPlayback),
            name: UIApplication.didEnterBackgroundNotification, object: nil)
        for name in [UIScene.willDeactivateNotification, UIScene.didEnterBackgroundNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(sceneSuspended(_:)), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(motionPreferenceChanged),
            name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { nil }
    deinit { NotificationCenter.default.removeObserver(self) }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stop() }
    }

    /// Called before navigation/dismissal as well as on detachment and app deactivation.
    func stop() {
        pendingOceanPlayback = false
        stopPlayback()
    }

    func playOceanOnAppearance() {
        guard experience == .ocean, sessionID == nil else { return }
        // On cold launch the page may appear before the scene and app are both active.
        pendingOceanPlayback = true
        startPendingOcean()
    }

    @objc private func startPendingOcean() {
        guard pendingOceanPlayback else { return }
        toggle()
    }

    private func toggle() {
        if sessionID != nil { stop(); return }
        guard experience == .heartbeat || pendingOceanPlayback,
              window?.windowScene?.activationState == .foregroundActive,
              UIApplication.shared.applicationState == .active else { return }
        pendingOceanPlayback = false
        let revision = playbackRevision
        if experience == .heartbeat { onReveal?() }
        // The callback may navigate, detach, or explicitly stop us. Do not revive that request.
        guard revision == playbackRevision,
              window?.windowScene?.activationState == .foregroundActive,
              UIApplication.shared.applicationState == .active else { return }
        let identity = UUID()
        sessionID = identity
        capabilityNote = nil
        updateButton()
        deadline = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard !Task.isCancelled, self?.sessionID == identity else { return }
            self?.stopPlayback()
        }
        startup = Task { @MainActor [weak self, haptics = self.haptics, experience = self.experience] in
            guard self?.sessionID == identity, !Task.isCancelled else { return }
            let availability = await haptics.play(experience) { [weak self] in
                guard self?.sessionID == identity else { return }
                self?.stopPlayback()
            }
            guard let self, self.sessionID == identity, !Task.isCancelled else { return }
            self.startup = nil
            self.beginPreview(availability, identity: identity)
        }
    }

    private func beginPreview(_ availability: CampusHapticPlayer.Availability, identity: UUID) {
        deadline?.cancel()
        deadline = nil
        switch availability {
        case .cancelled:
            stopPlayback()
            return
        case .playing:
            break
        case .unsupported:
            capabilityNote = "当前设备不支持此触觉，仅显示视觉体验。"
        case .unavailable:
            capabilityNote = "触觉暂时不可用，仅显示视觉体验。"
        }
        if experience == .heartbeat, let capabilityNote {
            statusLabel.text = capabilityNote
            statusLabel.isHidden = false
            if UIAccessibility.isVoiceOverRunning {
                UIAccessibility.post(notification: .announcement, argument: capabilityNote)
            }
        }
        layoutIfNeeded()
        startAnimations()
        let duration = experience.duration
        deadline = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(duration)) } catch { return }
            guard !Task.isCancelled, self?.sessionID == identity else { return }
            self?.stopPlayback()
        }
    }

    private func stopPlayback() {
        playbackRevision &+= 1
        guard sessionID != nil else { return }
        sessionID = nil
        startup?.cancel()
        startup = nil
        deadline?.cancel()
        deadline = nil
        haptics.stop()
        waves.stop()
        actionButton.imageView?.layer.removeAnimation(forKey: "simulated-heartbeat")
        updateButton()
        statusLabel.isHidden = true
        statusLabel.text = nil
        capabilityNote = nil
    }

    private func updateButton() {
        let playing = sessionID != nil
        var config = actionButton.configuration
        actionButton.isHidden = experience == .ocean && !playing
        config?.title = experience == .ocean ? "停止海浪" : (playing ? "停止心跳" : "感受心跳")
        config?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = UIFont.preferredFont(forTextStyle: .headline)
            return attributes
        }
        actionButton.configuration = config
        actionButton.accessibilityLabel = config?.title
        actionButton.accessibilityValue = playing ? "播放中" : "已停止"
        actionButton.accessibilityHint = playing ? "立即停止触觉和动画" : "播放六组模拟心跳，非真实心率"
    }

    private func startAnimations() {
        waves.stop()
        actionButton.imageView?.layer.removeAnimation(forKey: "simulated-heartbeat")
        guard sessionID != nil, !UIAccessibility.isReduceMotionEnabled else { return }
        if experience == .ocean {
            waves.play()
        } else {
            let animation = CAKeyframeAnimation(keyPath: "transform.scale")
            animation.values = experience.heartScaleEnvelope.map { NSNumber(value: $0.value) }
            animation.keyTimes = experience.heartScaleEnvelope.map { NSNumber(value: $0.time / experience.cycleDuration) }
            animation.duration = experience.cycleDuration
            animation.repeatCount = Float(experience.cycles)
            animation.calculationMode = .linear
            actionButton.imageView?.layer.add(animation, forKey: "simulated-heartbeat")
        }
    }

    @objc private func suspendPlayback() { stop() }
    @objc private func sceneSuspended(_ notification: Notification) {
        guard let scene = notification.object as? UIScene, scene === window?.windowScene else { return }
        stop()
    }
    @objc private func motionPreferenceChanged() {
        // Do not restart either timeline mid-session; motion can resume on the next tap.
        waves.stop()
        actionButton.imageView?.layer.removeAnimation(forKey: "simulated-heartbeat")
    }
}

/// Core Animation only: no per-frame timers, motion sensors, or continually redrawn canvas.
private final class OceanWavePreview: UIView {
    private let envelopeLayer = CALayer()
    private let ribbons = (0..<3).map { _ in CAShapeLayer() }

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        layer.addSublayer(envelopeLayer)
        for (index, ribbon) in ribbons.enumerated() {
            ribbon.fillColor = UIColor.clear.cgColor
            ribbon.strokeColor = UIColor.white.withAlphaComponent(0.8 - Double(index) * 0.2).cgColor
            ribbon.lineWidth = index == 0 ? 2 : 1.4
            ribbon.lineCap = .round
            envelopeLayer.addSublayer(ribbon)
        }
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        envelopeLayer.frame = bounds
        for (index, ribbon) in ribbons.enumerated() {
            ribbon.frame = CGRect(x: 0, y: 0, width: bounds.width * 2, height: bounds.height)
            let path = UIBezierPath()
            for step in 0...100 {
                let x = bounds.width * 2 * Double(step) / 100
                let phase = (x / bounds.width) * 2 * .pi + Double(index) * 0.7
                let y = bounds.midY + sin(phase) * (bounds.height * (0.20 - Double(index) * 0.025))
                if step == 0 { path.move(to: CGPoint(x: x, y: y)) }
                else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
            ribbon.path = path.cgPath
        }
        CATransaction.commit()
    }

    func play() {
        stop()
        guard bounds.width > 0, !UIAccessibility.isReduceMotionEnabled else { return }
        let experience = CampusHapticExperience.ocean
        let rise = CAKeyframeAnimation(keyPath: "transform.scale.y")
        rise.values = CampusHapticExperience.oceanEnvelope.map { NSNumber(value: 0.35 + $0.value * 0.65) }
        rise.keyTimes = CampusHapticExperience.oceanEnvelope.map { NSNumber(value: $0.time / experience.cycleDuration) }
        rise.duration = experience.cycleDuration
        rise.repeatCount = Float(experience.cycles)
        rise.calculationMode = .linear
        envelopeLayer.add(rise, forKey: "wave-envelope")
        for ribbon in ribbons {
            let drift = CABasicAnimation(keyPath: "transform.translation.x")
            drift.fromValue = 0
            drift.toValue = -bounds.width
            drift.duration = experience.cycleDuration
            drift.repeatCount = Float(experience.cycles)
            drift.timingFunction = CAMediaTimingFunction(name: .linear)
            ribbon.add(drift, forKey: "wave-drift")
        }
    }

    func stop() {
        envelopeLayer.removeAnimation(forKey: "wave-envelope")
        for ribbon in ribbons { ribbon.removeAnimation(forKey: "wave-drift") }
    }
}
