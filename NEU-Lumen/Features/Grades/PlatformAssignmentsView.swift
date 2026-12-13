import Foundation
import UIKit

@MainActor
struct PlatformAssignmentRows {
    let repo: PortalRepository
    let platform: LearningPlatform
    let focus: String?
    let openPlatform: () -> Void
    let openItem: (URL) -> Void
    private var state: LoadState { repo.assignmentStates[platform] ?? .idle }
    private var courses: [LearningAssignmentSection] { repo.assignmentSections[platform] ?? [] }

    var sections: [CampusListSection] {
        var rows: [CampusListRow] = [.text("网页登录", detail: platform.title, icon: "globe", action: openPlatform)]
        switch state {
        case .loading: rows.append(.text("正在读取\(platform.title)测验与作业…", icon: "arrow.clockwise"))
        case .failed(let message):
            rows.append(.text("重试同步全部作业", detail: message, icon: "arrow.triangle.2.circlepath", action: sync))
        default:
            rows.append(.text("同步全部作业", icon: "arrow.triangle.2.circlepath", action: sync))
        }
        if let warning = repo.assignmentCacheWarning {
            rows.append(.text(warning, icon: "exclamationmark.triangle", tint: .systemOrange))
        }
        if let report = repo.assignmentReports[platform] {
            let count = courses.reduce(0) { $0 + $1.items.count }
            let completed = courses.reduce(0) { $0 + $1.completedCount }
            let updated = repo.assignmentUpdatedAt[platform].map { "同步于 \($0.formatted(date: .abbreviated, time: .shortened))" }
            rows.append(.text("\(courses.count) 门课程 · \(count) 项作业与测验",
                              detail: ["已提交或完成 \(completed) 项 · 待完成 \(count - completed) 项", updated]
                                .compactMap { $0 }.joined(separator: "\n")))
            rows += report.warnings.map { .text($0, icon: "info.circle") }
            if courses.isEmpty { rows.append(.text("本次没有读到作业或测验，请留意同步提示。")) }
        } else if state != .loading {
            rows.append(.text("首次使用请在网页登录\(platform.title)。登录状态会保存在本机，之后可直接同步。"))
        }
        var sections: [CampusListSection] = []
        sections.append(CampusListSection(rows: rows))
        sections += courses.map(courseSection)
        return sections
    }

    private func sync() {
        Task { await repo.loadAssignments(platform, force: true) }
    }

    private func courseSection(_ section: LearningAssignmentSection) -> CampusListSection {
        let course = section.course
        var rows: [CampusListRow] = [
            .text(!section.read && section.items.isEmpty ? "作业未读取" : "作业 \(section.completedCount)/\(section.items.count)")
        ]
        if platform == .chaoxing {
            if let progress = course.progress {
                let percent = progress.total > 0 ? progress.fraction.formatted(.percent.precision(.fractionLength(0))) : "暂无任务点"
                rows.append(.text("课程进度 · \(percent)", detail: "已完成 \(progress.completed) / \(progress.total) 个任务点"))
            } else {
                rows.append(.text(course.progressWarning ?? "课程进度尚未读取", tint: .systemOrange))
            }
            rows.append(.text(course.deadline.map { "课程截止 \($0.formatted(date: .abbreviated, time: .shortened))" }
                              ?? "平台未提供课程截止日期", icon: "calendar"))
        }
        if section.items.isEmpty {
            rows.append(.text(section.read ? "平台暂未发布作业。" : "该课程尚未读取，请结合同步提示核对。"))
        } else if !section.read {
            rows.append(.text("本次未读取，以下保留上次同步的数据。", tint: .systemOrange))
        }
        rows += section.items.map { item in
            let deadline = item.deadline.map { "截止 \($0.formatted(date: .abbreviated, time: .shortened))" }
                ?? (item.deadlineText.isEmpty ? "平台未提供截止日期" : item.deadlineText)
            var details = ["\(item.kind) · \(item.statusText)", deadline]
            let focused = item.id == focus
            if focused { details.insert("已定位 · " + course.title, at: 0) }
            if !item.scoreText.isEmpty { details.append("得分 \(item.scoreText)") }
            return .text(item.title, detail: details.joined(separator: "\n"),
                         icon: item.completed ? "checkmark.circle.fill" : "circle",
                         identifier: focused ? "learning.focusedAssignment" : nil,
                         tint: item.overdue ? .systemRed : nil, action: { openItem(item.url) })
        }
        return CampusListSection(title: course.title, rows: rows)
    }
}
