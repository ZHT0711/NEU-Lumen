// Simulator-only: trigger the real system expanded presentation while Settings is foreground.
import ActivityKit
import UIKit

@MainActor
func prepareSystemIsland(kind: String, manager: DynamicIslandActivityManager) async {
    let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    let ready = documents.appendingPathComponent("system-island-ready.txt")
    let sent = documents.appendingPathComponent("system-island-sent.txt")
    do {
        for _ in 0..<100 {
            if UIApplication.shared.applicationState == .active { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        for activity in Activity<NEULumenActivityAttributes>.activities { await activity.end(nil, dismissalPolicy: .immediate) }
        // Ended activities may remain in Activity.activities briefly. A unique
        // owner prevents updating the previous case instead of the new activity.
        let owner = "system-fixture." + UUID().uuidString
        try await Task.sleep(for: .seconds(1))
        var state = LiveActivityUIFixture.state(kind)
        state.title = "NEU TEST · " + state.title
        var initial = state; initial.title = "准备系统展开验证"
        manager.synchronize(.init(enabled: true, accountID: owner, campus: "合成校区",
            state: initial, isForeground: true, refreshDate: Date()))
        try await manager.settleForValidation()
        for _ in 0..<200 {
            if Activity<NEULumenActivityAttributes>.activities.contains(where: { $0.attributes.accountID == owner && $0.activityState == .active }) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard let activity = Activity<NEULumenActivityAttributes>.activities.first(where: { $0.attributes.accountID == owner && $0.activityState == .active }) else {
            throw NetworkError(message: "System island fixture did not start")
        }
        let background = UIApplication.shared.beginBackgroundTask(withName: "SystemIslandValidation", expirationHandler: {})
        let finalState = state
        Task { @MainActor in
            defer { UIApplication.shared.endBackgroundTask(background) }
            do {
                for _ in 0..<300 {
                    if UIApplication.shared.applicationState == .background { break }
                    try await Task.sleep(for: .milliseconds(50))
                }
                guard UIApplication.shared.applicationState == .background else {
                    throw NetworkError(message: "System island fixture was not backgrounded")
                }
                // Sending the update is not evidence of a rendered island. Wait until
                // the host has switched to Settings and completed a baseline capture.
                let backgroundReady = documents.appendingPathComponent("system-island-background-\(kind).txt")
                try "BACKGROUND: \(kind)".write(to: backgroundReady, atomically: true, encoding: .utf8)
                let arm = documents.appendingPathComponent("system-island-arm-\(kind).txt")
                for _ in 0..<250 {
                    if FileManager.default.fileExists(atPath: arm.path) { break }
                    try await Task.sleep(for: .milliseconds(100))
                }
                guard FileManager.default.fileExists(atPath: arm.path),
                      UIApplication.shared.applicationState == .background else {
                    throw NetworkError(message: "System capture did not arm with the app backgrounded")
                }
                guard activity.activityState == .active else { throw NetworkError(message: "System fixture selected an inactive activity") }
                var updated = finalState; updated.updatedAt = Date()
                await activity.update(ActivityContent(state: updated, staleDate: updated.freshnessDeadline, relevanceScore: 50),
                    alertConfiguration: AlertConfiguration(title: "NEU TEST", body: "模拟器系统展开验证", sound: .default))
                let evidence = "PASS: real ActivityKit background alert sent; synthetic data"
                    + "; activity=\(activity.id); active=\(activity.activityState == .active)"
                    + "; content_title_matches=\(activity.content.state.title == updated.title)"
                    + "; authorized=\(ActivityAuthorizationInfo().areActivitiesEnabled)"
                try evidence.write(to: sent, atomically: true, encoding: .utf8)
                try await Task.sleep(for: .seconds(5))
            } catch { try? ("FAIL: " + error.localizedDescription).write(to: sent, atomically: true, encoding: .utf8) }
        }
        try "READY: background the app to capture the actual system island".write(to: ready, atomically: true, encoding: .utf8)
    } catch { try? ("FAIL: " + error.localizedDescription).write(to: ready, atomically: true, encoding: .utf8) }
}
