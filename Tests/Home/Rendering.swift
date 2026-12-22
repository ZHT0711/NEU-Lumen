import Foundation

// The Python test supplies the production render branches and appearance callback.
// Keep old values between calls, as UIKit does for controls and prefetched cells.
struct IndexPath: Hashable {
    let row: Int
    let section: Int
}

final class UITableView {
    var counts = [1, 4, 5]
    var numberOfSections: Int { counts.count }
    func numberOfRows(inSection section: Int) -> Int { counts[section] }
    var indexPathsForVisibleRows: [IndexPath]? = [IndexPath(row: 0, section: 1)]
    var refreshed: [IndexPath] = []
    func reconfigureRows(at paths: [IndexPath]) { refreshed += paths }
}

final class LearningHarness {
    enum Section: Int { case assignments, grades }
    enum State { case idle, loaded, loading }
    struct Overview {
        struct Source { var hasLoadedData = true }
        let source = Source()
    }
    struct Repo {
        var hasCurrentLiveActivityAccount = true
        var gradesState = State.loaded
        var cgState = State.loaded
        var assignmentStates: [LearningPlatform: State] = [:]
        func assignmentOverview(at: Date) -> Overview { Overview() }
    }
    final class Control {
        var isHidden = false
        var isEnabled = true
        var accessibilityLabel: String?
        var selectedSegmentIndex = 0
    }
    struct CampusListSection {
        enum Row {
            case unavailable(String, symbol: String, spinning: Bool), cachedGrade
            case text(String, detail: String, icon: String)
        }
        let rows: [Row]
    }
    final class List {
        enum Position { case middle }
        var tableView: List { self }
        var sections: [CampusListSection] = []
        func apply(sections: [CampusListSection], refresh: () async -> Void, scrollActivity: Int) { self.sections = sections }
        func layoutIfNeeded() {}
        func scrollToRow(at path: IndexPath, at position: Position, animated: Bool) {}
    }
    struct Session { let requestEpoch = UUID() }
    struct Environment { let session = Session() }
    struct View { let window = 1 }
    let environment = Environment(), list = List(), scrollActivity = 0
    var focus: String?, viewIfLoaded: View?
    var needsFocusScroll = false
    func revealSelectedPlatform() { print("reveal", platform?.title ?? "待办") }
    func refresh() async {}
    func select(section: Section, platform: LearningPlatform, itemID: String, repeatSelection: Bool) {}
    func updatePlatformChips(_ source: Overview.Source) {}
    func assignmentIntelligenceSections(_ repo: Repo, select: (AssignmentTarget) -> Void) -> [CampusListSection] { [] }
    func platformSections(_ platform: LearningPlatform) -> [CampusListSection] { [] }
    func focusedRow(in sections: [CampusListSection]) -> IndexPath? { nil }
    func overviewSections(_ rows: Overview, openTask: (AssignmentTarget) -> Void) -> [CampusListSection] { [] }
    var section = Section.grades
    var platform: LearningPlatform? = .cg
    var repo = Repo()
    let sectionPicker = Control(), platformScroll = Control(), webButton = Control(), refreshButton = Control()
    let gradeSections = [CampusListSection(rows: [.cachedGrade])]

    func inspect() {
        render()
        let content: String
        switch list.sections.first?.rows.first {
        case .cachedGrade: content = "grade"
        case .unavailable(let message, _, _): content = message
        default: content = "assignments"
        }
        print(content, platformScroll.isHidden ? "hidden" : "chips", webButton.isHidden ? "hidden" : webButton.accessibilityLabel ?? "?",
              refreshButton.isEnabled, refreshButton.accessibilityLabel ?? "?")
    }
}

@main struct Rendering {
    static func main() {
        let table = UITableView()
        appearanceChanged(table)
        print("refreshed before scroll", table.refreshed.count, Set(table.refreshed).count)
        table.counts = []
        table.indexPathsForVisibleRows = nil
        table.refreshed = []
        appearanceChanged(table)
        print("empty", table.refreshed.count)

        let page = LearningHarness()
        page.inspect()
        page.repo.hasCurrentLiveActivityAccount = false
        page.inspect()
        page.section = .assignments
        page.inspect()
        page.platform = nil
        page.inspect()
        page.repo.hasCurrentLiveActivityAccount = true
        page.platform = .mooc
        page.inspect()
        page.platform = nil
        page.inspect()
        page.section = .grades
        page.inspect()
        page.repo.gradesState = .loading
        page.repo.hasCurrentLiveActivityAccount = false
        page.inspect()
    }
}
