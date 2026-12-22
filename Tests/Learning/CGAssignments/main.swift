// swiftc NEU-Lumen/Core/Networking/NetworkError.swift NEU-Lumen/Core/Models/CGAssignments.swift Tests/Learning/CGAssignments/main.swift -o cg-tests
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
var legacy = saved.assignments[3]
legacy.expectedProblemCount = 3
let restored = try JSONDecoder().decode(CGAssignment.self, from: JSONEncoder().encode(legacy))
precondition(restored.loaded && !restored.hasAllProblems && restored.problemCount == 3)
for row in [partial, empty] {
    let single = try CGAssignmentReport.decode(["assignments": [row]])
    precondition(single.assignments.count == 1, "Retain real partial data and explicit zero counts")
}
print("CG report passed: failed sync, partial problems, verified zero, mixed status and cache round-trip")
