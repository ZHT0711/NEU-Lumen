import Foundation

/// Shared timing for tactile output and its visual preview. No health data or randomness.
enum CampusHapticExperience: String, CaseIterable, Sendable {
    case ocean, heartbeat

    struct Point: Equatable, Sendable {
        let time: TimeInterval
        let value: Float
    }

    struct Beat: Equatable, Sendable {
        let time: TimeInterval
        let intensity: Float
        let sharpness: Float
    }

    var cycleDuration: TimeInterval { self == .ocean ? 6 : 0.86 }
    var cycles: Int { self == .ocean ? 2 : 6 }
    var duration: TimeInterval { cycleDuration * Double(cycles) }

    /// A rising swell, a rounded crest, then a longer retreat and a quiet interval.
    static let oceanEnvelope: [Point] = [
        .init(time: 0, value: 0), .init(time: 0.45, value: 0.06),
        .init(time: 1.2, value: 0.24), .init(time: 2.0, value: 0.58),
        .init(time: 2.5, value: 0.82), .init(time: 3.0, value: 0.52),
        .init(time: 3.8, value: 0.22), .init(time: 4.7, value: 0.04),
        .init(time: 5.2, value: 0), .init(time: 6.0, value: 0)
    ]

    /// Deliberately quiet; dynamic intensity multiplies the event's 0.30 ceiling.
    var intensityEnvelope: [Point] {
        guard self == .ocean else { return [] }
        return (0..<cycles).flatMap { cycle in
            Self.oceanEnvelope.enumerated().compactMap { index, point -> Point? in
                // Keep one control point, not duplicate times, at cycle boundaries.
                guard cycle == 0 || index != 0 else { return nil }
                return Point(time: Double(cycle) * cycleDuration + point.time, value: point.value)
            }
        }
    }

    /// A fixed illustrative double beat, not a measured or diagnostic heart rhythm.
    var beats: [Beat] {
        guard self == .heartbeat else { return [] }
        return (0..<cycles).flatMap { cycle in
            let start = Double(cycle) * cycleDuration
            return [Beat(time: start, intensity: 0.32, sharpness: 0.22),
                    Beat(time: start + 0.17, intensity: 0.19, sharpness: 0.12)]
        }
    }

    var heartScaleEnvelope: [Point] {
        [.init(time: 0, value: 1), .init(time: 0.06, value: 1.16),
         .init(time: 0.14, value: 1), .init(time: 0.21, value: 1.08),
         .init(time: 0.32, value: 1), .init(time: cycleDuration, value: 1)]
    }
}
