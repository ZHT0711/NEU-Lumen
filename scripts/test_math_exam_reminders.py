"""Offline checks for math exam reading, confirmation and local scheduling."""
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
HERE = ROOT / "Tests/MathExamReminders"
APP = ROOT / "NEU-Lumen"
ACADEMIC = APP / "Features/Academic"


class MathExamTests(unittest.TestCase):
    def run_swift(self, fixture):
        with tempfile.TemporaryDirectory(prefix="lumen-math-") as tmp:
            source = Path(tmp) / "Probe.swift"
            binary = Path(tmp) / "math-tests"
            source.write_text(fixture, encoding="utf-8")
            models = ["AssignmentTarget", "CampusReminders", "MathExamPortal"]
            subprocess.run(["swiftc", "-swift-version", "5", "-warnings-as-errors", "-parse-as-library",
                            *(APP / f"Core/Models/{name}.swift" for name in models), source, "-o", binary], check=True)
            subprocess.run([binary], check=True, timeout=30)

    def test_store_reopen_reschedule_and_delete(self):
        # Keep the production storage schema, persistence, activation, add/remove,
        # notification reconciliation, callbacks and async invalidation checks.
        store = (APP / "Core/Services/CampusReminderStore.swift").read_text(encoding="utf-8")
        def block(start, end):
            first = store.index(start)
            return store[first:store.index(end, first)]

        fixture = (HERE / "ScheduleTests.swift").read_text(encoding="utf-8")
        fixture += "\n" + (HERE / "AuthorizationTests.swift").read_text(encoding="utf-8")
        fields = block("    static let prefix", "    init(center:")
        methods = (block("    private var storageKey:", "    func recordMail(") +
                   block("    private func persist()", "\n}\n\nprivate final class CampusReminderDelegate"))
        self.run_swift(fixture.replace("    // Store fields", fields).replace("    // Store methods", methods))

    def test_save_sequence(self):
        # Compile the production draft, including the actual asynchronous save path.
        # This harness replaces UserNotifications, persistence and the UI only.
        view = (ACADEMIC / "MathExamReminderView.swift").read_text(encoding="utf-8")
        draft = view[view.index("private struct MathReminderDraft:"):view.index("private struct MathReminderEditor:")]
        browser = (ACADEMIC / "MathExamBrowser.swift").read_text(encoding="utf-8")
        callbacks = browser[browser.index("    func webView(_ webView: WKWebView, didStart"):browser.index("    private func explain(")]
        invalidation = browser[browser.index("    private func invalidateRead()"):browser.index("    func stop()")]
        fixture = (HERE / "SaveTests.swift").read_text(encoding="utf-8")
        fixture = fixture.replace("    // Browser callbacks", callbacks + invalidation)
        self.run_swift(fixture + "\n" + draft)

    def test_browser_lifecycle(self):
        browser = (ACADEMIC / "MathExamBrowser.swift").read_text(encoding="utf-8")
        view = (ACADEMIC / "MathExamReminderView.swift").read_text(encoding="utf-8")
        for callback in ["didFailProvisionalNavigation", "didFail navigation:", "webViewWebContentProcessDidTerminate"]:
            self.assertIn(callback, browser)
        for check in ["!Task.isCancelled", "version == self.revision", "webView.url == url", "!webView.isLoading",
                      "contentWorld: .defaultClient"]:
            self.assertLess(browser.index(check, browser.index("private func read()")), browser.index("self.onRead(events)"))
        self.assertIn("WKWebsiteDataStore.nonPersistent()", view)
        self.assertIn("self.website === website", view)
        self.assertIn("self.epoch == epoch", view)
        self.assertIn(".task(id: saving)", view)


if __name__ == "__main__":
    unittest.main(verbosity=2)
