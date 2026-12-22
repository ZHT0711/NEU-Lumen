// Stand in for the web page and its controls. The runner inserts the production
// controller's learning sync, session checks and repository methods.
@MainActor private final class LearningPage {
    let environment: Context
    let browser = PortalBrowser()
    struct Request {
        let cgMode: Bool
        let learningPlatform: LearningPlatform?
    }
    let request: Request

    init(_ environment: Context, _ platform: LearningPlatform) {
        self.environment = environment
        request = Request(cgMode: platform == .cg, learningPlatform: platform == .cg ? nil : platform)
        browser.learningScopeIsCurrent = environment.repository.learningSyncValidator()
    }

    // Learning controller methods

    func sync() async -> Bool {
        do { try await syncCurrentMode(); return true }
        catch { return false }
    }
}

extension RefreshTests {
    static func checkLearningWebSync() async {
        PortalBrowser.cg = .init(assignments: [row("web")], warnings: [])
        for platform in LearningPlatform.allCases {
            for transition in ["stable", "switch", "switchBack", "relogin", "cancel"] {
                events.removeAll()
                let context = Context(), page = LearningPage(context, platform), callback = Callback()
                page.browser.webRead = callback
                let read = Task { await page.sync() }
                await until { callback.waiting != nil }
                if transition == "switch" || transition == "switchBack" {
                    // Profile resolution can change the account without changing the session epoch.
                    context.session.user = .init(sid: "B")
                    await context.repository.ensureLoadedForCurrentUser()
                    if transition == "switchBack" {
                        context.session.user = .init(sid: "A")
                        await context.repository.ensureLoadedForCurrentUser()
                    }
                } else if transition == "relogin" {
                    context.session.requestEpoch = UUID()
                    await context.repository.ensureLoadedForCurrentUser()
                } else if transition == "cancel" { read.cancel() }
                callback.resume()
                let accepted = await read.value
                check(accepted == (transition == "stable") && Array(events) == (accepted ? ["cache-A"] : []),
                      "late web sync for \(platform) after \(transition)")
                if !accepted {
                    check(context.repository.cgReport == nil && context.repository.assignmentReports.isEmpty,
                          "an obsolete web read replaced the loaded account's report")
                }
            }
        }
        events.removeAll()
        let context = Context(), page = LearningPage(context, .cg)
        check(await page.sync(), "first web read should apply")
        let archive = CGAssignment(id: "archive", title: "历史作业", url: nil, deadlineText: "", late: false,
                                   history: true, loaded: true, problems: row("archive").problems)
        PortalBrowser.cg = .init(assignments: [archive], warnings: [])
        check(await page.sync() == false && Array(events) == ["cache-A"], "archive-only sync must not write a cache")
        check(context.repository.cgState == .failed(CGAssignmentReport.missingCurrentMessage),
              "show the previous web report as cached")
        events.removeAll()
    }
}
