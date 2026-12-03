import Foundation
import UIKit

@MainActor
struct CGAssignmentRows {
    let repo: PortalRepository
    let expanded: Set<CGAssignment.ID>
    let openPlatform: () -> Void
    let toggleAssignment: (CGAssignment.ID) -> Void
    let openProblem: (URL) -> Void

    var sections: [CampusListSection] {
        var rows: [CampusListRow] = [.text("打开 CG 平台登录与同步", icon: "globe", action: openPlatform)]
        if repo.cgState == .loading { rows.append(.text("正在读取 CG 作业与完成情况…", icon: "arrow.clockwise")) }
        if case .failed(let message) = repo.cgState {
            rows.append(.text("重试同步 CG 作业", detail: message, icon: "arrow.clockwise", action: {
                Task { await repo.loadCGAssignments(force: true) }
            }))
        }
        if let warning = repo.assignmentCacheWarning {
            rows.append(.text(warning, icon: "exclamationmark.triangle", tint: .systemOrange))
        }
        var result = assignmentIntelligenceSections(repo)
        guard let report = repo.cgReport else {
            if repo.cgState != .loading {
                rows.append(.text("首次使用请在网页完成 CG 平台登录，再点击“同步作业到学习”。登录状态会保存在本机。"))
            }
            return result + [CampusListSection(rows: rows)]
        }
        let total = report.assignments.reduce(0) { $0 + $1.problemCount }
        let completed = report.assignments.reduce(0) { $0 + $1.completedCount }
        let updated = repo.cgUpdatedAt.map { "同步于 \($0.formatted(date: .omitted, time: .shortened))" }
        rows.append(.text(total == 0 ? "题目数据待同步" : "已完成 \(completed) / \(total) 题", detail: updated))
        if report.assignments.contains(where: { !$0.loaded }) {
            rows.append(.text("部分作业未读取，完成统计尚不完整", icon: "exclamationmark.triangle", tint: .systemOrange))
        }
        rows += report.warnings.map { .text($0, icon: "exclamationmark.triangle", tint: .systemOrange) }
        result.append(CampusListSection(title: "CG 作业进度", rows: rows))

        var assignments: [CampusListRow] = []
        for assignment in report.assignments {
            let details = [
                !assignment.loaded ? "未读取" : assignment.isComplete ? "全部完成" : "\(assignment.completedCount)/\(assignment.problemCount) 完成",
                assignment.deadlineText.isEmpty ? "截止日期未提供" : "截止 \(assignment.deadlineText)",
                assignment.late ? "平台允许补交" : "",
                assignment.history ? "历史作业" : ""
            ].filter { !$0.isEmpty }.joined(separator: " · ")
            let isExpanded = expanded.contains(assignment.id)
            assignments.append(.text(assignment.title, detail: details, icon: isExpanded ? "chevron.down" : "chevron.right", action: {
                toggleAssignment(assignment.id)
            }))
            if isExpanded {
                if assignment.problems.isEmpty { assignments.append(.text("尚未读取到题目，请打开平台核对。")) }
                assignments += assignment.problems.map(problemRow)
            }
        }
        if !assignments.isEmpty {
            result.append(CampusListSection(title: "作业", footer: "已提交但未完全正确的题目会单独标记。展开作业可查看逐题结果。", rows: assignments))
        }
        return result
    }

    private func problemRow(_ problem: CGProblem) -> CampusListRow {
        var details = [problem.statusLabel]
        if !problem.scoreText.isEmpty { details.append("得分 \(problem.scoreText)") }
        if !problem.submittedAt.isEmpty { details.append("最后提交 \(problem.submittedAt)") }
        details += problem.testResults
        if problem.testResults.isEmpty && !problem.statusText.isEmpty { details.append(problem.statusText) }
        let action: (() -> Void)? = problem.url.map { url in { openProblem(url) } }
        return .text(problem.title, detail: details.joined(separator: "\n"),
                     icon: problem.status == .complete ? "checkmark.circle.fill" : "circle",
                     tint: problem.status == .needsWork ? .systemOrange : nil, action: action)
    }
}

@MainActor
func assignmentIntelligenceSections(_ repository: PortalRepository) -> [CampusListSection] {
    guard let digest = repository.intelligenceDigest(for: .assignments) else { return [] }
    let rows: [CampusListRow] = [.text(digest.text, icon: "sparkles")] +
        repository.intelligenceAssignments.prefix(5).map { item in
            .text(item.title, detail: item.platform + " · 截止 " + item.deadline.formatted(date: .abbreviated, time: .shortened))
        }
    return [CampusListSection(title: "临期作业速览", footer: digest.caption + " · Apple 智能生成，请以原始信息为准", rows: rows)]
}
