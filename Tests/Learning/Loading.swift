import Foundation
import Observation

// The test runner inserts the controller's observation, selection and loading code.
@MainActor final class LearningPage {
    @Observable final class Session {
        var requestEpoch = UUID()
        var account: String? = "A"
    }
    final class Environment {
        let session = Session()
        var liveActivityAccount: String? { session.account }
        var pendingLearningSection: String?
        var pendingLearningPlatform: LearningPlatform?
        var pendingAssignment: (target: AssignmentTarget, epoch: UUID)?
    }
    @Observable final class Repository {
        let session: Session
        init(_ session: Session) { self.session = session }
        var owner: String?
        var gradesState = "idle"
        var hasCurrentLiveActivityAccount: Bool { session.account != nil && session.account == owner }
        func bind() {
            guard owner != session.account else { return }
            owner = session.account
            gradesState = "idle"
            print("reset", owner ?? "pending", gradesState)
        }
        func ensureLoadedForCurrentUser() async { bind() }
        func loadGrades() async {
            guard let owner, hasCurrentLiveActivityAccount else { return }
            print("grades", owner)
            gradesState = "loaded"
        }
        func loadAssignments(_ platform: LearningPlatform) async { print("assignments", owner ?? "pending", platform.rawValue) }
        let grades = 0, gradesWarning = 0, cgState = 0, cgReport = 0, cgUpdatedAt = 0
        let assignmentCacheWarning = 0, assignmentStates = 0, assignmentSections = 0
        let assignmentReports = 0, assignmentUpdatedAt = 0, intelligenceAssignments = 0
        enum Feature { case assignments }
        func intelligenceDigest(for feature: Feature) -> Int { 0 }
    }
    let environment = Environment()
    lazy var repo = Repository(environment.session)
    struct Scene { let phase = 0 }
    let sceneState = Scene()
    var presentedViewController: LearningPage?, navigationController: LearningPage?
    func popToRootViewController(animated: Bool) {}
    func dismiss(animated: Bool) {}
    func scrollToTop() {}
    private var section = Section.grades
    var platform: LearningPlatform?, selectedSemesterID: String?, focus: String?
    var needsFocusScroll = false, expanded: Set<String> = []
    // Insert controller members here.

    private var rendered: CheckedContinuation<Void, Never>?
    func render(revealPlatform: Bool = false) {
        rendered?.resume()
        rendered = nil
    }

    private func change(_ action: () -> Void) async {
        await withCheckedContinuation { rendered = $0; action() }
        await loadTask?.value
    }

    func run() async {
        let session = environment.session
        let epoch = session.requestEpoch
        // Web login has already advanced the epoch. A is still visible until the profile returns.
        observe()
        await loadTask?.value
        selectedSemesterID = "A-term"
        await change {
            session.account = "B"
            repo.bind() // Another consumer can reset the repository before the next observation.
        }
        print("same epoch", session.requestEpoch == epoch, repo.gradesState, selectedSemesterID ?? "cleared")
        await change { repo.gradesState = "failed" }
        print("after failure", repo.gradesState)
        await change { session.account = nil }
        await change { session.account = "C" }
        print("resolved", repo.gradesState)
        await change { session.requestEpoch = UUID() }

        // A pending account may acquire its first identity without losing a new assignment route.
        await change {
            environment.pendingAssignment = (AssignmentTarget(platform: .cg, itemID: "task"), session.requestEpoch)
            session.account = nil
        }
        await change { session.account = "D" }
        print("focus", focus ?? "none", expanded.contains("task"))
        await change { session.account = "E" }
        print("new owner", focus ?? "none", expanded.isEmpty)
    }

    func runLateTask() async {
        // Change identity before the queued A task runs, with no observation to cancel it yet.
        let epoch = environment.session.requestEpoch
        loadIfNeeded(epoch: epoch)
        environment.session.account = "B"
        await loadTask?.value
        print("late A task", repo.gradesState)
        loadIfNeeded(epoch: epoch)
        await loadTask?.value
    }
}

@main struct LearningLoading {
    @MainActor static func main() async {
        await LearningPage().run()
        await LearningPage().runLateTask()
    }
}
