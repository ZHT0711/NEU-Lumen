import Foundation

@main
struct HapticTimelineChecks {
    static func main() {
        let ocean = CampusHapticExperience.ocean
        let heart = CampusHapticExperience.heartbeat
        precondition(ocean.duration == 12 && ocean.cycles == 2)
        precondition(abs(heart.duration - 5.16) < 0.000001 && heart.cycles == 6)
        precondition(CampusHapticExperience.allCases.count == 2)
        // The real Core Haptics player uses one short curve per cycle, not this flattened preview.
        let cyclePoints = CampusHapticExperience.oceanEnvelope
        precondition(cyclePoints.count == 10)
        precondition(cyclePoints.first == .init(time: 0, value: 0))
        precondition(cyclePoints.last == .init(time: ocean.cycleDuration, value: 0))
        for pair in zip(cyclePoints, cyclePoints.dropFirst()) { precondition(pair.0.time < pair.1.time) }
        for cycle in 0..<ocean.cycles {
            let start = Double(cycle) * ocean.cycleDuration
            precondition(cyclePoints.allSatisfy {
                $0.time.isFinite && $0.value.isFinite && $0.time >= 0
                    && start + $0.time <= ocean.duration && (0...0.82).contains($0.value)
            })
        }
        let points = ocean.intensityEnvelope
        precondition(points.count == 19)
        precondition(points.first == .init(time: 0, value: 0))
        precondition(points.last == .init(time: 12, value: 0))
        for pair in zip(points, points.dropFirst()) { precondition(pair.0.time < pair.1.time) }
        precondition(points.allSatisfy { $0.time >= 0 && $0.time <= ocean.duration && (0...0.82).contains($0.value) })
        for cycle in 0..<ocean.cycles {
            let start = Double(cycle) * ocean.cycleDuration
            precondition(points.contains(.init(time: start + 2.5, value: 0.82)))
            precondition(points.contains(.init(time: start + 5.2, value: 0)))
            precondition(points.contains(.init(time: start + 6, value: 0)))
        }
        let beats = heart.beats
        precondition(beats.count == 12 && ocean.beats.isEmpty && heart.intensityEnvelope.isEmpty)
        for cycle in 0..<heart.cycles {
            let first = beats[cycle * 2], second = beats[cycle * 2 + 1]
            precondition(abs(first.time - Double(cycle) * heart.cycleDuration) < 0.000001)
            precondition(abs(second.time - first.time - 0.17) < 0.000001)
            precondition(first.intensity == 0.32 && second.intensity == 0.19)
            precondition(first.sharpness == 0.22 && second.sharpness == 0.12)
            precondition(first.intensity > second.intensity && first.sharpness > second.sharpness)
            precondition(second.time < heart.duration && second.intensity > 0)
        }
        for pair in zip(beats, beats.dropFirst()) { precondition(pair.0.time < pair.1.time) }
        precondition(beats.allSatisfy {
            $0.time.isFinite && $0.time >= 0 && $0.time < heart.duration
                && $0.intensity.isFinite && (0...0.32).contains($0.intensity)
                && $0.sharpness.isFinite && (0...0.22).contains($0.sharpness)
        })
        let scales = heart.heartScaleEnvelope
        precondition(scales.first == .init(time: 0, value: 1))
        precondition(scales.last == .init(time: heart.cycleDuration, value: 1))
        precondition(scales.filter { $0.value > 1 }.count == 2)
        precondition(scales.allSatisfy { (1...1.16).contains($0.value) })
        for pair in zip(scales, scales.dropFirst()) { precondition(pair.0.time < pair.1.time) }
        print("PASS: finite ocean envelope, quiet intervals, double-beat timing and matching visual scales")
    }
}
