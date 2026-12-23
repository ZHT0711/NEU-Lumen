import Foundation

/// One read of the existing reports and their timestamps, with a common clock for all rows.
struct AssignmentOverview {
    let source: LiveActivityAssignments
    let now: Date
    let states: [LearningPlatform: LoadState]
    let dates: [LearningPlatform: Date]

    func coverage(_ platform: LearningPlatform) -> LiveActivityAssignments.Coverage {
        source.coverage(platform, state: states[platform] ?? .idle, updatedAt: dates[platform], now: now)
    }

    private func label(_ status: LiveActivityAssignments.Coverage) -> String {
        switch status {
        case .missing: "未同步"
        case .syncing: "同步中"
        case .failed(let hasCache): hasCache ? "同步失败，显示缓存" : "同步失败"
        case .partial: "部分未读取"
        case .cached: "仅有缓存"
        case .synced: "已同步"
        }
    }

    var caption: String {
        let platforms = LearningPlatform.allCases
        let complete = platforms.filter { coverage($0) == .synced }.count
        return "完整同步 \(complete)/\(platforms.count) 个平台" + (complete == platforms.count ? "" : " · 仅统计已读取的作业")
    }

    func platformDetail(_ platform: LearningPlatform) -> String {
        let time = dates[platform].map { "上次同步 " + $0.formatted(date: .abbreviated, time: .shortened) }
        return [label(coverage(platform)), time].compactMap { $0 }.joined(separator: " · ")
    }

    func detail(_ item: LiveActivityAssignments.Item, includeDate: Bool = true) -> String {
        let status = coverage(item.source)
        var details = [item.platform, item.courseTitle].filter { !$0.isEmpty }
        let overdue = item.deadline.map { $0 <= now } ?? false
        if let deadline = item.deadline {
            let time = deadline.formatted(date: includeDate ? .abbreviated : .omitted, time: .shortened)
            if includeDate { details.append((overdue ? "已截止 " : "截止 ") + time) }
            else { details.insert(time + (overdue ? " 已截止" : " 截止"), at: 0) }
        } else {
            details.append("截止时间未知")
        }
        if item.retained { details.append("上次同步数据") }
        else if status != .synced { details.append(label(status)) }
        return details.joined(separator: " · ")
    }
}
