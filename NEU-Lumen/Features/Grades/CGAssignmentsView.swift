import Foundation
import UIKit

@MainActor
struct CGAssignmentRows {
    let repo: PortalRepository
    let expanded: Set<CGAssignment.ID>
    let focus: String?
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
        var result: [CampusListSection] = []
        guard let report = repo.cgReport else {
            if repo.cgState != .loading {
                rows.append(.text("首次使用请在网页完成 CG 平台登录，再点击“同步作业到学习”。登录状态会保存在本机。"))
            }
            return result + [CampusListSection(rows: rows)]
        }
        // A pending or failed refresh leaves the previous report in the repository.
        func cached(_ assignment: CGAssignment) -> Bool {
            repo.cgState != .loaded || assignment.retained == true
        }
        let current = report.assignments.filter { !$0.history }
        let read = current.filter { !cached($0) }
        let readCount = read.reduce(0) { $0 + $1.problems.count }
        let completed = read.reduce(0) { $0 + $1.completedCount }
        let updated = repo.cgUpdatedAt.map { "同步于 \($0.formatted(date: .omitted, time: .shortened))" }
        if current.isEmpty {
            rows.append(.text("未读取到当前作业", detail: report.assignments.isEmpty ? nil : "下方仅显示历史作业。"))
        } else if read.count < current.count || read.contains(where: { !$0.hasAllProblems }) {
            let cacheCount = current.filter(cached).reduce(0) { $0 + $1.problems.count }
            if readCount == 0 {
                rows.append(.text(cacheCount > 0 ? "当前进度待确认，仅有 \(cacheCount) 题缓存" : "当前作业未读到题目"))
            } else {
                let cacheNote = cacheCount > 0 ? "另有 \(cacheCount) 题来自缓存" : nil
                let detail = [cacheNote, updated].compactMap { $0 }.joined(separator: " · ")
                rows.append(.text("部分作业未读全，已读取 \(readCount) 题，完成 \(completed) 题", detail: detail.isEmpty ? nil : detail))
            }
            if repo.cgState == .loaded || repo.cgState == .idle {
                rows.append(.text("重新同步 CG 作业", icon: "arrow.clockwise", action: {
                    Task { await repo.loadCGAssignments(force: true) }
                }))
            }
        } else {
            rows.append(.text(readCount == 0 ? "暂无题目" : "已完成 \(completed) / \(readCount) 题", detail: updated))
        }
        rows += report.warnings.map { .text($0, icon: "exclamationmark.triangle", tint: .systemOrange) }
        result.append(CampusListSection(title: "CG 作业进度", rows: rows))

        var assignments: [CampusListRow] = []
        for assignment in report.assignments {
            let focused = assignment.id == focus
            let isCached = cached(assignment)
            let details = [
                focused ? "已定位" : "",
                assignment.history ? "历史作业" : "",
                progress(for: assignment, cached: isCached),
                assignment.deadlineText.isEmpty ? "截止日期未提供" : "截止 \(assignment.deadlineText)",
                assignment.late ? "平台允许补交" : ""
            ].filter { !$0.isEmpty }.joined(separator: " · ")
            let isExpanded = expanded.contains(assignment.id)
            assignments.append(.text(assignment.title, detail: details, icon: isExpanded ? "chevron.down" : "chevron.right",
                                     identifier: focused ? "learning.focusedAssignment" : nil, action: {
                toggleAssignment(assignment.id)
            }))
            if isExpanded {
                if assignment.problems.isEmpty {
                    assignments.append(.text(assignment.hasAllProblems ? "平台显示本次作业共 0 题。" : "尚未读取到题目，请打开平台核对。"))
                }
                if !assignment.hasAllProblems || isCached, let url = assignment.url {
                    assignments.append(.text("在 CG 网页核对本次作业", icon: "globe", action: { openProblem(url) }))
                }
                assignments += assignment.problems.map { problemRow($0, cached: isCached) }
            }
        }
        if !assignments.isEmpty {
            result.append(CampusListSection(title: "作业", footer: "已提交但未完全正确的题目会单独标记。展开作业可查看逐题结果。", rows: assignments))
        }
        return result
    }

    private func progress(for assignment: CGAssignment, cached: Bool) -> String {
        let count = assignment.problems.count
        if cached || !assignment.hasAllProblems {
            let coverage = count < assignment.problemCount ? "\(count)/\(assignment.problemCount)" : "\(count)"
            if cached {
                let state = assignment.retained == true || !assignment.hasAllProblems ? "未读全" : "进度待确认"
                return "上次同步数据 · \(state) · 缓存 \(coverage) 题，当时完成 \(assignment.completedCount) 题"
            }
            return "未读全 · 已读取 \(coverage) 题"
        }
        if count == 0 { return "暂无题目" }
        if assignment.isComplete && !assignment.history { return "全部完成" }
        return "\(assignment.completedCount)/\(count) 完成"
    }

    private func problemRow(_ problem: CGProblem, cached: Bool) -> CampusListRow {
        var details = [cached ? "缓存 · \(problem.statusLabel)" : problem.statusLabel]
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
