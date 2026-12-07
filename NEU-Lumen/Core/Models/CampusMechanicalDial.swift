import Foundation

/// A bounded, relative dial. Angles use screen coordinates: atan2(dx, -dy).
/// The caller owns the centre dead zone, gesture lifecycle and feedback hardware.
struct CampusMechanicalDial {
    static let maximumIndex = 24
    static let minimumFeedbackInterval: TimeInterval = 0.05

    struct Change: Equatable, Sendable {
        let index: Int
        let shouldPlayFeedback: Bool
    }

    private(set) var index: Int = 12
    private(set) var isDragging = false

    /// Pointer rotation clockwise from twelve o'clock, in radians (-135...135°).
    var angle: Double { Double(index - 12) * Self.radiansPerStep }

    private static let radiansPerStep = Double.pi / 16
    private static let hysteresis = 0.65
    private var previousAngle: Double?
    private var position: Double = 12
    // Both clocks survive end/begin; repeatedly touching cannot bypass the limiter.
    private var latestInputTime: TimeInterval?
    private var lastFeedbackTime: TimeInterval?

    mutating func begin(at angle: Double) {
        guard angle.isFinite else { return }
        isDragging = true
        previousAngle = Self.normalized(angle)
        position = Double(index)
    }

    /// Keep the gesture active, but require a fresh baseline after the dead zone.
    mutating func pauseTracking() {
        previousAngle = nil
    }

    mutating func move(to angle: Double, at time: TimeInterval) -> Change? {
        guard isDragging, angle.isFinite, time.isFinite else { return nil }
        let clockIsMonotonic = record(time: time)
        let currentAngle = Self.normalized(angle)
        guard let previousAngle else {
            self.previousAngle = currentAngle
            return nil
        }
        self.previousAngle = currentAngle
        var delta = currentAngle - previousAngle
        if delta > .pi { delta -= 2 * .pi }
        if delta < -.pi { delta += 2 * .pi }

        // Clamp the continuous position, not just the displayed index: no stored
        // overshoot that must be unwound before a reversal can move the dial.
        position = min(Double(Self.maximumIndex), max(0, position + delta / Self.radiansPerStep))
        var next = index
        if position >= Double(index) + Self.hysteresis {
            next = Int(floor(position - Self.hysteresis)) + 1
        } else if position <= Double(index) - Self.hysteresis {
            next = Int(ceil(position + Self.hysteresis)) - 1
        }
        return change(to: min(Self.maximumIndex, max(0, next)), at: time,
                      clockIsMonotonic: clockIsMonotonic)
    }

    /// Accessibility / +/- input; safe even for Int.min and Int.max, without begin.
    mutating func step(by offset: Int, at time: TimeInterval) -> Change? {
        guard time.isFinite else { return nil }
        let clockIsMonotonic = record(time: time)
        let boundedOffset = offset > 0 ? min(offset, Self.maximumIndex - index) : max(offset, -index)
        let next = index + boundedOffset
        guard next != index else { return nil }
        position = Double(next)
        return change(to: next, at: time, clockIsMonotonic: clockIsMonotonic)
    }

    /// Used for both completion and cancellation; the selected detent is retained.
    mutating func end() {
        isDragging = false
        previousAngle = nil
        position = Double(index)
    }

    private static func normalized(_ angle: Double) -> Double {
        var result = angle.truncatingRemainder(dividingBy: 2 * .pi)
        if result > .pi { result -= 2 * .pi }
        if result < -.pi { result += 2 * .pi }
        return result
    }

    /// A regressing clock may still update the dial, but cannot request feedback.
    /// Keep a high-water mark so subsequent stale timestamps cannot replay clicks.
    private mutating func record(time: TimeInterval) -> Bool {
        if let latestInputTime, time < latestInputTime { return false }
        latestInputTime = time
        return true
    }

    private mutating func change(to next: Int, at time: TimeInterval,
                                 clockIsMonotonic: Bool) -> Change? {
        guard next != index else { return nil }
        index = next
        var shouldPlayFeedback = false
        if clockIsMonotonic {
            if let lastFeedbackTime {
                shouldPlayFeedback = time - lastFeedbackTime >= Self.minimumFeedbackInterval
            } else {
                shouldPlayFeedback = true
            }
        }
        if shouldPlayFeedback { lastFeedbackTime = time }
        // One value per update, never a loop of per-detent hardware requests.
        return Change(index: next, shouldPlayFeedback: shouldPlayFeedback)
    }
}
