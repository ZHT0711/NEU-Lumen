import Foundation

@main
struct MechanicalDialChecks {
    private static let unit = Double.pi / 16

    static func main() {
        initialStateAndRelativeTracking()
        shortestArcInBothDirections()
        hysteresisAndPause()
        endpointsAndLargeJumps()
        feedbackClock()
        invalidInputsAndLifecycle()
        allDetentsAndIntegerExtremes()
        hysteresisAtEveryDetent()
        silentSamplesAndClockHighWater()
        lifecycleRebaselines()
        randomSweep()
        print("PASS: deterministic detents/Int extremes/hysteresis/high-water/lifecycle and 4 x 20,000 covered random operations; real Foundation model only")
    }

    private static func expect(_ change: CampusMechanicalDial.Change?, index: Int,
                               feedback: Bool, file: StaticString = #file, line: UInt = #line) {
        precondition(change == .init(index: index, shouldPlayFeedback: feedback),
                     "Unexpected dial change", file: file, line: line)
    }

    private static func near(_ actual: Double, _ expected: Double) {
        precondition(abs(actual - expected) < 0.000000001)
    }

    private static func initialStateAndRelativeTracking() {
        var dial = CampusMechanicalDial()
        precondition(CampusMechanicalDial.maximumIndex == 24)
        precondition(CampusMechanicalDial.minimumFeedbackInterval == 0.05)
        precondition(dial.index == 12 && !dial.isDragging)
        near(dial.angle, 0)
        precondition(dial.move(to: unit, at: 0) == nil)
        dial.begin(at: 2.1)
        precondition(dial.isDragging && dial.index == 12)
        precondition(dial.move(to: 2.1, at: 0) == nil)
        expect(dial.move(to: 2.1 + unit, at: 0), index: 13, feedback: true)
        near(dial.angle, unit)
        dial.end()
        precondition(!dial.isDragging && dial.index == 13)
        precondition(dial.move(to: -2, at: 1) == nil)
        precondition(!dial.isDragging && dial.index == 13)
        dial.begin(at: -2)
        precondition(dial.move(to: -2, at: 1) == nil)
        expect(dial.move(to: -2 - unit, at: 1), index: 12, feedback: true)

        // atan2(dx, -dy): up is zero, right is +pi/2, left is -pi/2.
        near(atan2(0.0, 1.0), 0)
        near(atan2(1.0, 0.0), .pi / 2)
        near(atan2(-1.0, 0.0), -.pi / 2)
        var clockwise = CampusMechanicalDial()
        clockwise.begin(at: atan2(0.0, 1.0))
        expect(clockwise.move(to: atan2(1.0, 0.0), at: 0), index: 20, feedback: true)
    }

    private static func shortestArcInBothDirections() {
        var right = CampusMechanicalDial()
        right.begin(at: .pi - unit / 2)
        expect(right.move(to: -.pi + unit / 2, at: 0), index: 13, feedback: true)
        expect(right.move(to: .pi - unit / 2, at: 1), index: 12, feedback: true)
        var left = CampusMechanicalDial()
        left.begin(at: -.pi + unit / 2)
        expect(left.move(to: .pi - unit / 2, at: 0), index: 11, feedback: true)
        expect(left.move(to: -.pi + unit / 2, at: 1), index: 12, feedback: true)

        var equivalent = CampusMechanicalDial()
        equivalent.begin(at: 20 * .pi)
        precondition(equivalent.move(to: -20 * .pi, at: 0) == nil)
        expect(equivalent.move(to: -20 * .pi + unit, at: 1), index: 13, feedback: true)
    }

    private static func hysteresisAndPause() {
        var dial = CampusMechanicalDial()
        dial.begin(at: 0)
        precondition(dial.move(to: 0.649 * unit, at: 0) == nil)
        expect(dial.move(to: 0.651 * unit, at: 0), index: 13, feedback: true)
        for tick in 1...40 {
            let fraction = tick.isMultiple(of: 2) ? 0.49 : 0.51
            precondition(dial.move(to: fraction * unit, at: Double(tick)) == nil)
        }
        precondition(dial.move(to: 0.351 * unit, at: 41) == nil)
        expect(dial.move(to: 0.349 * unit, at: 42), index: 12, feedback: true)
        precondition(dial.move(to: -0.649 * unit, at: 43) == nil)
        expect(dial.move(to: -0.651 * unit, at: 44), index: 11, feedback: true)
        precondition(dial.move(to: -0.351 * unit, at: 45) == nil)
        expect(dial.move(to: -0.349 * unit, at: 46), index: 12, feedback: true)

        var centre = CampusMechanicalDial()
        centre.begin(at: 0)
        expect(centre.move(to: unit, at: 0), index: 13, feedback: true)
        centre.pauseTracking()
        centre.pauseTracking()
        precondition(centre.isDragging && centre.index == 13)
        precondition(centre.move(to: -2.5, at: 1) == nil)
        expect(centre.move(to: -2.5 + unit, at: 2), index: 14, feedback: true)
        centre.end()
        centre.pauseTracking()
        precondition(centre.move(to: 1, at: 3) == nil && !centre.isDragging)
    }

    private static func endpointsAndLargeJumps() {
        var dial = CampusMechanicalDial()
        expect(dial.step(by: Int.max, at: 0), index: 24, feedback: true)
        near(dial.angle, 3 * .pi / 4)
        precondition(dial.step(by: Int.max, at: 1) == nil)
        expect(dial.step(by: Int.min, at: 2), index: 0, feedback: true)
        near(dial.angle, -3 * .pi / 4)
        precondition(dial.step(by: Int.min, at: 3) == nil)
        precondition(dial.step(by: 0, at: 4) == nil)
        expect(dial.step(by: 12, at: 5), index: 12, feedback: true)
        precondition(!dial.isDragging)

        // A many-detent move produces one Change, not an array of queued clicks.
        dial.begin(at: 0)
        expect(dial.move(to: 10 * unit, at: 6), index: 22, feedback: true)
        expect(dial.move(to: 13 * unit, at: 6.01), index: 24, feedback: false)
        var raw = 13 * unit
        for tick in 1...40 {
            raw += unit
            precondition(dial.move(to: raw, at: 7 + Double(tick)) == nil)
            precondition(dial.index == 24)
        }
        // A reversal works immediately after arbitrary endpoint overshoot.
        raw -= 0.651 * unit
        expect(dial.move(to: raw, at: 48), index: 23, feedback: true)
        expect(dial.step(by: Int.min, at: 49), index: 0, feedback: true)
        dial.end()
        dial.begin(at: 0)
        raw = 0
        for tick in 1...40 {
            raw -= unit
            precondition(dial.move(to: raw, at: 50 + Double(tick)) == nil)
            precondition(dial.index == 0)
        }
        raw += 0.651 * unit
        expect(dial.move(to: raw, at: 91), index: 1, feedback: true)
    }

    private static func feedbackClock() {
        var dial = CampusMechanicalDial()
        expect(dial.step(by: 1, at: 0), index: 13, feedback: true)
        expect(dial.step(by: 1, at: 0.01), index: 14, feedback: false)
        expect(dial.step(by: 1, at: 0.05), index: 15, feedback: true)
        expect(dial.step(by: 1, at: 0.05), index: 16, feedback: false)
        expect(dial.step(by: 1, at: 0.099), index: 17, feedback: false)
        expect(dial.step(by: 1, at: 0.1), index: 18, feedback: true)
        // No-op inputs advance the clock high-water mark, never schedule playback.
        precondition(dial.step(by: 0, at: 100) == nil)
        expect(dial.step(by: -1, at: 99), index: 17, feedback: false)
        expect(dial.step(by: -1, at: 99.9), index: 16, feedback: false)
        expect(dial.step(by: -1, at: 100), index: 15, feedback: true)

        var repeatedDrag = CampusMechanicalDial()
        repeatedDrag.begin(at: 1)
        expect(repeatedDrag.move(to: 1 + unit, at: 0), index: 13, feedback: true)
        repeatedDrag.end()
        repeatedDrag.begin(at: -1)
        expect(repeatedDrag.move(to: -1 + unit, at: 0.049), index: 14, feedback: false)
        repeatedDrag.end()
        repeatedDrag.begin(at: 2)
        expect(repeatedDrag.move(to: 2 + unit, at: 0.05), index: 15, feedback: true)
        // Advancing time alone must not replay a click that was suppressed.
        precondition(repeatedDrag.move(to: 2 + unit, at: 1) == nil)
        expect(repeatedDrag.move(to: 2, at: 0.9), index: 14, feedback: false)
        expect(repeatedDrag.move(to: 2 + unit, at: 1.1), index: 15, feedback: true)
    }

    private static func invalidInputsAndLifecycle() {
        let invalid: [Double] = [.nan, .infinity, -.infinity]
        var dial = CampusMechanicalDial()
        for value in invalid {
            dial.begin(at: value)
            precondition(!dial.isDragging && dial.index == 12)
            precondition(dial.move(to: value, at: 0) == nil)
            precondition(dial.step(by: 1, at: value) == nil)
        }
        dial.begin(at: 0)
        for value in invalid {
            dial.begin(at: value)
            precondition(dial.move(to: value, at: 0) == nil)
            precondition(dial.move(to: 3 * unit, at: value) == nil)
            precondition(dial.step(by: Int.max, at: value) == nil)
            precondition(dial.isDragging && dial.index == 12)
        }
        // Rejected samples do not move the baseline or poison the feedback clock.
        expect(dial.move(to: unit, at: 0), index: 13, feedback: true)
        dial.pauseTracking()
        precondition(dial.move(to: .nan, at: 1) == nil)
        precondition(dial.move(to: 2, at: .nan) == nil)
        precondition(dial.move(to: -2, at: 1) == nil)
        precondition(dial.index == 13)
        expect(dial.move(to: -2 + unit, at: 2), index: 14, feedback: true)
        dial.end()
        let finalIndex = dial.index
        for value in [0.0, Double.nan, Double.infinity, -Double.infinity] {
            precondition(dial.move(to: value, at: 3) == nil)
            precondition(!dial.isDragging && dial.index == finalIndex)
        }
        dial.begin(at: Double.greatestFiniteMagnitude)
        precondition(dial.move(to: Double.greatestFiniteMagnitude, at: 3) == nil)
        _ = dial.move(to: -Double.greatestFiniteMagnitude, at: 4)
        precondition((0...24).contains(dial.index) && dial.angle.isFinite)

        // A monotonic clock need not have a nonnegative epoch.
        var negativeEpoch = CampusMechanicalDial()
        expect(negativeEpoch.step(by: 1, at: -10), index: 13, feedback: true)
        expect(negativeEpoch.step(by: 1, at: -11), index: 14, feedback: false)
        expect(negativeEpoch.step(by: 1, at: -9), index: 15, feedback: true)
    }

    private static func allDetentsAndIntegerExtremes() {
        let offsets = [Int.min, Int.min + 1, -25, -1, 0, 1, 25, Int.max - 1, Int.max]
        for index in 0...CampusMechanicalDial.maximumIndex {
            var baseline = CampusMechanicalDial()
            _ = baseline.step(by: index - 12, at: -1)
            precondition(baseline.index == index && !baseline.isDragging)
            near(baseline.angle, Double(index - 12) * unit)
            for offset in offsets {
                var dial = baseline
                // Only add small offsets in the oracle: never overflow in a test.
                let target = offset >= 25 ? 24 : (offset <= -25 ? 0 : min(24, max(0, index + offset)))
                let change = dial.step(by: offset, at: 0)
                if target == index {
                    precondition(change == nil)
                } else {
                    expect(change, index: target, feedback: true)
                }
                precondition(dial.index == target && !dial.isDragging)
                near(dial.angle, Double(target - 12) * unit)
            }
        }
    }

    private static func hysteresisAtEveryDetent() {
        for index in 0...CampusMechanicalDial.maximumIndex {
            for direction in [-1, 1] where (0...24).contains(index + direction) {
                var dial = CampusMechanicalDial()
                _ = dial.step(by: index - 12, at: -1)
                dial.begin(at: 0)
                let sign = Double(direction)
                // Straddle, rather than depend on floating-point equality at .65.
                precondition(dial.move(to: sign * 0.649 * unit, at: 0) == nil)
                expect(dial.move(to: sign * 0.651 * unit, at: 1),
                       index: index + direction, feedback: true)
                precondition(dial.move(to: sign * 0.351 * unit, at: 2) == nil)
                expect(dial.move(to: sign * 0.349 * unit, at: 3), index: index, feedback: true)
            }
        }
    }

    private static func silentSamplesAndClockHighWater() {
        // Even before the first feedback, a silent zero step is a clock sample.
        var zero = CampusMechanicalDial()
        precondition(zero.step(by: 0, at: 100) == nil)
        expect(zero.step(by: 1, at: 99), index: 13, feedback: false)
        expect(zero.step(by: 1, at: 100), index: 14, feedback: true)
        // Lifecycle transitions must preserve the INPUT high-water, not just the
        // last emitted feedback timestamp. A stale change may still update UI.
        precondition(zero.step(by: 0, at: 200) == nil)
        zero.end()
        zero.begin(at: 0)
        zero.pauseTracking()
        expect(zero.step(by: 1, at: 199), index: 15, feedback: false)
        expect(zero.step(by: -1, at: 200), index: 14, feedback: true)

        var endpoint = CampusMechanicalDial()
        expect(endpoint.step(by: Int.max, at: 0), index: 24, feedback: true)
        precondition(endpoint.step(by: Int.max, at: 100) == nil)
        expect(endpoint.step(by: -1, at: 99), index: 23, feedback: false)
        expect(endpoint.step(by: -1, at: 100), index: 22, feedback: true)

        var stationary = CampusMechanicalDial()
        stationary.begin(at: 0)
        precondition(stationary.move(to: 0, at: 100) == nil)
        expect(stationary.move(to: unit, at: 99), index: 13, feedback: false)
        expect(stationary.move(to: 2 * unit, at: 100), index: 14, feedback: true)
        stationary.pauseTracking()
        precondition(stationary.move(to: -2, at: 200) == nil)
        expect(stationary.move(to: -2 + unit, at: 199), index: 15, feedback: false)
        expect(stationary.move(to: -2 + 2 * unit, at: 200), index: 16, feedback: true)
        precondition(stationary.move(to: -2 + 2 * unit, at: 300) == nil)

        // Rejected/inactive inputs, unlike valid silent samples, must NOT advance
        // the high-water or create a baseline. Include a large finite timestamp.
        for invalid in [Double.nan, .infinity, -.infinity] {
            var rejected = CampusMechanicalDial()
            precondition(rejected.move(to: unit, at: 1_000) == nil)
            rejected.begin(at: 0)
            precondition(rejected.move(to: invalid, at: 1_000) == nil)
            precondition(rejected.move(to: 8 * unit, at: invalid) == nil)
            precondition(rejected.step(by: Int.max, at: invalid) == nil)
            expect(rejected.move(to: unit, at: 0), index: 13, feedback: true)
        }
    }

    private static func lifecycleRebaselines() {
        var dial = CampusMechanicalDial()
        dial.begin(at: 0)
        precondition(dial.move(to: 0.4 * unit, at: 0) == nil)
        // Pause preserves the fractional position but discards the finger angle.
        dial.pauseTracking()
        precondition(dial.move(to: -2, at: 1) == nil)
        expect(dial.move(to: -2 + 0.3 * unit, at: 2), index: 13, feedback: true)
        dial.end()
        dial.end()
        dial.pauseTracking()
        precondition(!dial.isDragging && dial.index == 13)
        precondition(dial.move(to: 0, at: 1_000) == nil)
        dial.begin(at: 0)
        precondition(dial.move(to: 0.4 * unit, at: 3) == nil)
        // Starting a fresh drag discards sub-detent residual from the old one.
        dial.begin(at: -2)
        precondition(dial.move(to: -2 + 0.3 * unit, at: 4) == nil)
        expect(dial.move(to: -2 + 0.7 * unit, at: 5), index: 14, feedback: true)
        // A button/VO-style end + step cannot let an old move revive tracking.
        dial.end()
        expect(dial.step(by: -1, at: 6), index: 13, feedback: true)
        precondition(dial.move(to: 2, at: 7) == nil && !dial.isDragging)
        dial.begin(at: 2)
        precondition(dial.move(to: 2, at: 8) == nil)
        expect(dial.move(to: 2 - unit, at: 9), index: 12, feedback: true)
    }

    private struct Generator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state
        }
    }

    private static func randomSweep() {
        let seeds: [UInt64] = [0x4C554D454E, 0, UInt64.max, 0xD1A1]
        for seed in seeds {
            var dial = CampusMechanicalDial()
            // LCG low bits repeat in a tiny cycle. Use the high nibble AND a
            // separate operation stream: payload draws cannot starve cases.
            var operations = Generator(state: seed)
            var payload = Generator(state: seed ^ 0x9E3779B97F4A7C15)
            var operationCounts = Array(repeating: 0, count: 16)
            var activeEnds = 0
            var activePauses = 0
            var activeMoves = 0
            var idleMoves = 0
            var played = 0
            var suppressed = 0
            var lastFeedback: TimeInterval?
            var time: TimeInterval = 0
            var raw: Double = 0
            for _ in 0..<20_000 {
                time += 0.001
                let operation = Int(operations.next() >> 60)
                operationCounts[operation] += 1
                let before = dial.index
                let wasDragging = dial.isDragging
                var change: CampusMechanicalDial.Change?
                switch operation {
                case 0:
                    if wasDragging { activeEnds += 1 }
                    dial.end()
                    precondition(!dial.isDragging)
                case 1:
                    raw = Double(Int((payload.next() >> 32) % 60_001) - 30_000) / 100
                    dial.begin(at: raw)
                    precondition(dial.isDragging)
                case 2:
                    if wasDragging { activePauses += 1 }
                    dial.pauseTracking()
                    precondition(dial.isDragging == wasDragging)
                case 3:
                    change = dial.step(by: Int.max, at: time)
                case 4:
                    change = dial.step(by: Int.min, at: time)
                case 5:
                    change = dial.step(by: Int((payload.next() >> 32) % 11) - 5, at: time)
                case 6:
                    change = dial.move(to: .nan, at: time)
                    precondition(change == nil && dial.isDragging == wasDragging)
                default:
                    raw += Double(Int((payload.next() >> 32) % 2001) - 1000) / 1000
                    change = dial.move(to: raw, at: time)
                    if wasDragging {
                        activeMoves += 1
                        precondition(dial.isDragging)
                    } else {
                        idleMoves += 1
                        precondition(!dial.isDragging && dial.index == before)
                    }
                }
                precondition((0...CampusMechanicalDial.maximumIndex).contains(dial.index))
                precondition(dial.angle.isFinite && abs(dial.angle) <= 3 * .pi / 4)
                near(dial.angle, Double(dial.index - 12) * unit)
                precondition((change == nil) == (dial.index == before))
                if let change {
                    precondition(change.index == dial.index)
                    if change.shouldPlayFeedback {
                        played += 1
                        if let lastFeedback {
                            precondition(time - lastFeedback >= CampusMechanicalDial.minimumFeedbackInterval)
                        }
                        lastFeedback = time
                    } else {
                        suppressed += 1
                    }
                }
            }
            precondition(operationCounts.allSatisfy { $0 > 0 },
                         "Unexercised random operation for seed \(seed): \(operationCounts)")
            precondition(activeEnds > 0 && activePauses > 0 && activeMoves > 0 && idleMoves > 0,
                         "Missing active/idle lifecycle coverage for seed \(seed)")
            precondition(played > 0 && suppressed > 0, "Feedback coverage is vacuous")
            print("COVERAGE: seed=\(seed) operationCounts=\(operationCounts)")
        }
    }
}
