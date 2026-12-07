import CoreHaptics
import Foundation

/// One finite, silent session owned by a visible view; never an app-wide repeating motor.
@MainActor
final class CampusHapticPlayer {
    enum Availability { case playing, unsupported, unavailable, cancelled }

    private var engine: CHHapticEngine?
    private var player: (any CHHapticPatternPlayer)?
    private var session: UUID?
    private var interruption: (() -> Void)?

    /// The visual timer owns normal completion, including the quiet end of a double beat.
    /// Hardware interruptions stop the visual session as well; the next tap builds a new engine.
    func play(_ experience: CampusHapticExperience, interrupted: @escaping () -> Void) async -> Availability {
        guard !Task.isCancelled else { return .cancelled }
        stop()
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return .unsupported }
        let identity = UUID()
        session = identity
        interruption = interrupted
        do {
            let engine = try CHHapticEngine()
            engine.playsHapticsOnly = true
            engine.isAutoShutdownEnabled = true
            engine.stoppedHandler = { [weak self] _ in
                Task { @MainActor [weak self] in self?.interrupt(identity) }
            }
            engine.resetHandler = { [weak self] in
                // Do not resume an effect after an interruption without a new explicit tap.
                Task { @MainActor [weak self] in self?.interrupt(identity) }
            }
            self.engine = engine
            let pattern = try Self.pattern(for: experience)
            let startError: Error? = await withCheckedContinuation { continuation in
                engine.start { error in continuation.resume(returning: error) }
            }
            guard session == identity, !Task.isCancelled else {
                // A late start completion must stop only its old engine, never a newer tap.
                if session == identity { stop() }
                else { engine.stop(completionHandler: nil) }
                return .cancelled
            }
            if let startError { throw startError }
            let player = try engine.makePlayer(with: pattern)
            self.player = player
            try player.start(atTime: CHHapticTimeImmediate)
            return .playing
        } catch {
            stop()
            return .unavailable
        }
    }

    func stop() {
        // Invalidate before stop callbacks can arrive, including callbacks from an older tap.
        session = nil
        interruption = nil
        let oldEngine = engine
        engine = nil
        try? player?.stop(atTime: CHHapticTimeImmediate)
        player = nil
        oldEngine?.stop(completionHandler: nil)
    }

    private func interrupt(_ identity: UUID) {
        guard session == identity else { return }
        let callback = interruption
        stop()
        callback?()
    }

    private static func pattern(for experience: CampusHapticExperience) throws -> CHHapticPattern {
        switch experience {
        case .ocean:
            let continuous = CHHapticEvent(eventType: .hapticContinuous, parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.30),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.12)
            ], relativeTime: 0, duration: experience.duration)
            // Separate short curves keep control-point counts small and each cycle explicit.
            let curves = (0..<experience.cycles).map { cycle in
                CHHapticParameterCurve(parameterID: .hapticIntensityControl,
                    controlPoints: CampusHapticExperience.oceanEnvelope.map {
                        CHHapticParameterCurve.ControlPoint(relativeTime: $0.time, value: $0.value)
                    }, relativeTime: Double(cycle) * experience.cycleDuration)
            }
            return try CHHapticPattern(events: [continuous], parameterCurves: curves)
        case .heartbeat:
            let events = experience.beats.map { beat in
                CHHapticEvent(eventType: .hapticTransient, parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: beat.intensity),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: beat.sharpness)
                ], relativeTime: beat.time)
            }
            return try CHHapticPattern(events: events, parameters: [])
        }
    }
}
