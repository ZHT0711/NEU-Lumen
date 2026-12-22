// python3 scripts/test_cg_assignments.py
import Foundation

// PortalBrowser decodes the WebKit payload before either sync path replaces the saved report.
let failed: [String: Any] = ["id": "A", "loaded": false, "problems": []]
let warning = "实验一：HTTP 503，请在网页核对"
do {
    _ = try CGAssignmentReport.decode(["assignments": [failed], "warnings": [warning]])
    preconditionFailure("A failed single assignment must not replace the previous report with an empty sync")
} catch let error as NetworkError {
    precondition(error.message.contains("503"))
}

let first = ["id": "1", "title": "排序", "statusText": "完全正确"]
let second = ["id": "2", "title": "查找", "statusText": "未提交"]
let partial: [String: Any] = ["id": "B", "loaded": false, "problems": [first]]
let empty: [String: Any] = ["id": "C", "loaded": true, "expectedCount": 0, "problems": []]
let mixed: [String: Any] = ["id": "D", "loaded": true, "expectedCount": 2, "problems": [first, second]]
let report = try CGAssignmentReport.decode(["assignments": [failed, partial, empty, mixed], "warnings": [warning]])
precondition(report.assignments.map(\.id) == ["A", "B", "C", "D"] && report.warnings == [warning])
precondition(report.assignments.map(\.loaded) == [false, false, true, true])
precondition(report.assignments.map(\.hasAllProblems) == [false, false, true, true])
precondition(report.assignments[1].completedCount == 1 && !report.assignments[1].isComplete)
precondition(report.assignments[2].problemCount == 0 && !report.assignments[2].isComplete)
precondition(report.assignments[3].problems.map(\.status) == [.complete, .notSubmitted])
let saved = try JSONDecoder().decode(CGAssignmentReport.self, from: JSONEncoder().encode(report))
precondition(saved.assignments == report.assignments && saved.warnings == report.warnings)
var swapped = first
swapped["detailID"] = "replacement"
let single: [String: Any] = ["id": "D", "loaded": true, "problems": [swapped]]
let reread = try CGAssignmentReport.decode(["assignments": [single]])
let changed = reread.assignments[0].preservingCoverage(from: saved.assignments[3])
precondition(!changed.hasAllProblems && changed.problems.count == 1 && changed.problems[0].detailID == "replacement",
             "New detail IDs can reuse both a question number and a title")
let reloaded = try JSONDecoder().decode(CGAssignment.self, from: JSONEncoder().encode(changed))
precondition(reloaded == changed && reloaded.hasPendingEvidence)
var legacy = saved.assignments[3]
legacy.expectedProblemCount = 3
let restored = try JSONDecoder().decode(CGAssignment.self, from: JSONEncoder().encode(legacy))
precondition(restored.loaded && !restored.hasAllProblems && restored.problemCount == 3)
for row in [partial, empty] {
    let single = try CGAssignmentReport.decode(["assignments": [row]])
    precondition(single.assignments.count == 1, "Retain real partial data and explicit zero counts")
}
for extra in [first, ["title": "缺编号"], ["id": " ", "statusText": "完全正确"]] {
    let payload: [String: Any] = ["id": "A", "loaded": true, "problems": [first, extra]]
    let decoded = try CGAssignmentReport.decode(["assignments": [payload]])
    let row = try JSONDecoder().decode(CGAssignment.self, from: JSONEncoder().encode(decoded.assignments[0]))
    precondition(!row.problems.isEmpty && !row.hasAllProblems && !row.isComplete, "Incomplete or duplicate identities must not confirm a read")
}
for text in ["未完全正确", "不完全正确", "得分：100 完全正确 未提交", "完全正确 结果待公布",
             "共有测试数据 9999999999999999999999999 测试数据1 完全正确",
             "共有测试数据：2 测试数据1 完全正确 测试数据1 完全正确", "测试数据1 完全正确 测试数据2",
             "测试数据1 完全正确 测试数据2 等待测评"] {
    let problem = CGProblem(id: "p", title: "排序", url: nil, statusText: text)
    precondition(problem.status != .complete, text)
}
let verified = CGProblem(id: "p", title: "排序", url: nil,
    statusText: "共有测试数据：2 测试数据1 完全正确 测试数据2 完全正确 详细")
precondition(verified.status == .complete && verified.testResults.count == 2)
for heading in ["共有测试数据 2", "共有测试数据：2", "共有测试数据\n: 2"] {
    let line = "测试数据 1\n完全正确"
    let all = CGProblem(id: "p", title: "排序", url: nil, statusText: "😀 \(heading)\n\(line)\n测试数据2 完全正确\n详细")
    precondition(all.testResults == [line, "测试数据2 完全正确"] && all.status == .complete, heading)
    let duplicate = CGProblem(id: "p", title: "排序", url: nil, statusText: "\(heading)\n\(line)\n测试数据01 完全正确")
    precondition(duplicate.testResults.count == 2 && duplicate.status == .submitted, "Duplicate test numbers are not coverage")
    let missing = CGProblem(id: "p", title: "排序", url: nil, statusText: "\(heading)\n\(line)")
    precondition(missing.testResults == [line] && missing.status == .submitted)
}
let one = CGAssignment(id: "A", title: "实验一", url: nil, deadlineText: "2026-1-2 9:01", late: false,
                       history: false, loaded: true, problems: [verified], expectedProblemCount: 1)
precondition(one.deadline == ISO8601DateFormatter().date(from: "2026-01-02T01:01:00Z") && one.deadline != nil)
var inconsistent = report.assignments[3]
inconsistent.expectedProblemCount = 1
precondition(!inconsistent.hasAllProblems, "More rows than published can be duplicate links")

func restoredSummary(_ rows: [CGAssignment]) throws -> LiveActivityAssignments {
    let bytes = try JSONEncoder().encode(CGAssignmentReport(assignments: rows, warnings: []))
    let cache = try JSONDecoder().decode(CGAssignmentReport.self, from: bytes)
    return LiveActivityAssignments(cg: cache, reports: [:])
}
var retained = one
retained.retained = true
for rows in [[retained], [restored], [inconsistent], [report.assignments[1]], [report.assignments[2]]] {
    let summary = try restoredSummary(rows)
    precondition(summary.partialPlatforms == [.cg] && summary.confirmedIDs.isEmpty && summary.progress == nil)
    precondition(summary.completedCount == 0 && summary.pendingText == nil, "An unread assignment cannot confirm completion")
}
var cachedPending = report.assignments[3]
cachedPending.retained = true
let previous = try restoredSummary([cachedPending])
precondition(previous.pendingText == "1+" && previous.pending.first?.retained == true && previous.confirmedIDs.isEmpty)
let recovered = try restoredSummary([one])
precondition(recovered.confirmedIDs == ["cg.A"] && recovered.progress == 1 && recovered.pendingText == "0")
let noKnownPending = try restoredSummary([one, report.assignments[1]])
guard noKnownPending.pendingText == nil && noKnownPending.completedCount == 1 && noKnownPending.hasUnreadData else {
    print("A complete item next to an unread assignment must not indicate a finished list")
    exit(1)
}
print("CG report passed: partial/zero, status conflicts, deadlines, cached coverage and verified recovery")
