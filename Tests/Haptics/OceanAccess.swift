#if DEBUG && targetEnvironment(simulator)
// Compiled only after appending to the original copied ocean controller file.
extension AquaCoreEasterEggController {
    var hapticsValidationOcean: CampusHapticExperienceView { waveExperience }
}
#else
#error("Disposable haptics validation requires DEBUG and an iOS simulator")
#endif
