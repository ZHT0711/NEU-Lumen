import Foundation

// Only the UIKit types and the repository boundary are stand-ins. The rows and CG models are production code.
struct UIMenu {}
struct UIView {}
struct UIColor { static let systemOrange = UIColor() }

@MainActor final class PortalRepository {
    var cgReport: CGAssignmentReport?
    var cgState: LoadState = .loaded
    var cgUpdatedAt: Date? = Date()
    var assignmentCacheWarning: String?
    func loadCGAssignments(force: Bool) async {}
}

@main @MainActor struct CGProgressTests {
    static func main() throws {
        let repo = PortalRepository()
        var events: [String] = []
        var failures = 0
        func work(_ id: String, _ solved: Int, _ count: Int, total: Int? = nil,
                  history: Bool = false, loaded: Bool = true) -> CGAssignment {
            let url = URL(string: "https://example.invalid/\(id)")!
            let problems = (0..<count).map { i in
                CGProblem(id: "\(id).\(i)", title: "题目\(id).\(i)", url: url.appendingPathComponent(String(i)),
                          statusText: i < solved ? "完全正确" : "未提交")
            }
            return CGAssignment(id: id, title: "作业\(id)", url: url, deadlineText: "2030-01-03 18:00",
                                late: false, history: history, loaded: loaded, problems: problems,
                                expectedProblemCount: total ?? count)
        }
        func render(_ items: [CGAssignment], expanded: Set<String> = []) -> [CampusListSection] {
            repo.cgReport = CGAssignmentReport(assignments: items, warnings: [])
            return CGAssignmentRows(repo: repo, expanded: expanded, focus: "a", openPlatform: {},
                                    toggleAssignment: { events.append("toggle " + $0) },
                                    openProblem: { events.append($0.path) }).sections
        }
        func row(_ page: [CampusListSection], _ title: String) -> String {
            for case let .text(name, detail, _, _, _, _, _, _) in page.flatMap(\.rows) where name == title {
                return detail ?? ""
            }
            return "<missing>"
        }
        func tap(_ page: [CampusListSection], _ title: String) {
            for case let .text(name, _, _, _, _, _, _, action) in page.flatMap(\.rows) where name == title {
                action?()
                return
            }
        }
        func summary(_ page: [CampusListSection]) -> String {
            page[0].rows.compactMap { item -> String? in
                guard case let .text(title, detail, _, _, _, _, _, action) = item, action == nil else { return nil }
                return title + (detail.map { " · " + $0 } ?? "")
            }.joined(separator: " | ")
        }
        func check(_ ok: Bool, _ message: String) {
            if !ok { failures += 1; print("FAIL: \(message)") }
        }

        let pending = work("a", 1, 3)
        let history = work("h", 2, 2, history: true)
        let failedHistory = work("h", 0, 0, total: 2, history: true, loaded: false)
        let current = summary(render([pending]))
        check(current.hasPrefix("已完成 1 / 3 题"), current)
        for old in [history, failedHistory] {
            let mixed = render([old, pending])
            check(summary(mixed) == current, "history changed current progress: \(summary(mixed))")
            let only = render([old])
            check(summary(only).contains("当前作业") && !summary(only).contains("完成") && !summary(only).contains("同步于"),
                  "history only: \(summary(only))")
            check(row(only, "作业h").contains("历史作业"), "missing history label")
        }
        tap(render([history]), "作业h")
        tap(render([history], expanded: ["h"]), "题目h.0")
        check(events == ["toggle h", "/h/0"], "history actions: \(events)")

        let solved = work("a", 3, 3)
        for state in [LoadState.loading, .failed("合成读取失败")] {
            repo.cgState = state
            let previous = render([solved], expanded: ["a"])
            check(summary(previous).contains("缓存") && !summary(previous).contains("已完成 3 / 3"),
                  "previous report during \(state): \(summary(previous))")
            check(row(previous, "作业a").contains("上次同步数据") && row(previous, "题目a.0").contains("缓存"),
                  "previous rows during \(state): \(row(previous, "作业a"))")
            check(row(previous, "重新同步 CG 作业") == "<missing>", "duplicate retry")
        }
        repo.cgState = .loaded
        let retained = work("a", 0, 0, total: 4, loaded: false).preservingCoverage(from: solved)
        let cache = try JSONDecoder().decode(CGAssignment.self, from: JSONEncoder().encode(retained))
        check(cache.retained == true && cache.problems.count == 3 && cache.expectedProblemCount == 4, "fixture coverage")
        let stale = render([cache, history], expanded: ["a"])
        let detail = row(stale, "作业a")
        check(summary(stale).contains("3 题缓存") && !summary(stale).contains("已读取") && !summary(stale).contains("完成 0 题"),
              "cached only: \(summary(stale))")
        check(detail.contains("上次同步数据") && detail.contains("未读全") && detail.contains("缓存 3/4 题")
              && !detail.contains("3/3 完成") && !detail.contains("全部完成"), "retained total: \(detail)")
        check(row(stale, "题目a.0").contains("缓存"), "cached question: \(row(stale, "题目a.0"))")
        check(row(stale, "重新同步 CG 作业") != "<missing>", "lost retry")
        tap(stale, "在 CG 网页核对本次作业")
        check(events.last == "/a", "lost verification link")

        let mixed = summary(render([cache, work("b", 1, 2), history]))
        check(mixed.contains("已读取 2 题，完成 1 题") && mixed.contains("3 题来自缓存"), "cache mixed with fresh: \(mixed)")
        let partial = render([work("a", 3, 3, total: 4, loaded: false), history])
        check(summary(partial).contains("已读取 3 题，完成 3 题") && !summary(partial).contains("缓存"), summary(partial))
        check(row(partial, "作业a").contains("未读全 · 已读取 3/4 题"), row(partial, "作业a"))
        let restored = render([work("a", 4, 4), history], expanded: ["a"])
        check(summary(restored).hasPrefix("已完成 4 / 4 题") && row(restored, "作业a").contains("全部完成"), summary(restored))
        check(!row(restored, "题目a.0").contains("缓存") && row(restored, "重新同步 CG 作业") == "<missing>", "stale UI after recovery")
        check(summary(render([work("a", 0, 0), history])).hasPrefix("暂无题目"), "explicit zero questions")
        if failures > 0 { exit(1) }
        print("PASS: current progress, history navigation, retained coverage, partial reads and recovery")
    }
}
