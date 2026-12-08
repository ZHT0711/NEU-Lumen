#if DEBUG && targetEnvironment(simulator)
// Compiled only after appending to the original copied CoreHaptics player file.
extension CampusHapticPlayer {
    static func hapticsValidationPatternDurations() throws -> [String: Double] {
        ["ocean": try pattern(for: .ocean).duration,
         "heartbeat": try pattern(for: .heartbeat).duration]
    }
}
#else
#error("Disposable haptics validation requires DEBUG and an iOS simulator")
#endif
