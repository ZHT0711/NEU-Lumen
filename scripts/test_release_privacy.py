"""Release privacy boundaries. Source checks are not WebKit or device validation."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "NEU-Lumen"


class ReleasePrivacyContracts(unittest.TestCase):
    def test_repository_and_webdav_share_verified_owner(self):
        store = (APP / "Core/Persistence/PlannerEventStore.swift").read_text()
        repository = (APP / "Core/Services/PortalRepository.swift").read_text()
        backup = (APP / "Features/Profile/WebDAVBackupView.swift").read_text()
        self.assertNotIn('appendingPathComponent("planner-events.json")', store)
        self.assertIn('appendingPathComponent(owner, isDirectory: true)', store)
        self.assertIn('SHA256.hash', store)
        self.assertIn('self?.planner.activate(account: nil)', repository.split('onSessionScopeInvalidated =', 1)[1])
        self.assertIn('planner.activate(account: session.phase == .loggedIn ? sid : nil)', repository)
        self.assertNotIn('PlannerEventStore.shared', repository + backup)
        self.assertEqual(backup.count('planner.isActive(for: scope.account)'), 2)
        self.assertIn('backup(for: scope).encoded()', backup)
        self.assertIn('restore(backup, for: scope)', backup)

    def test_stale_editor_cannot_save_into_another_session(self):
        repository = (APP / "Core/Services/PortalRepository.swift").read_text()
        editor = repository.split("func plannerEventWriter()", 1)[1].split("private var currentAccountKey", 1)[0]
        self.assertLess(editor.index("let context = requestContext"), editor.index("return { [weak self]"))
        self.assertLess(editor.index("self.isCurrent(context)"), editor.index("self.planner.add(event)"))
        self.assertIn("self.planner.isActive(for: context.account)", editor)
        details = (APP / "Features/Schedule/CourseDetails.swift").read_text()
        self.assertIn("nameField.text = nil", details.split("case .sessionChanged:", 1)[1].split("case .storageUnavailable:", 1)[0])
        io_failure = details.split("case .storageUnavailable:", 1)[1].split("private func close()", 1)[0]
        self.assertNotIn("close()", io_failure)
        self.assertIn("present(alert", io_failure)
        for source in ["Features/Schedule/ScheduleView.swift", "Features/Services/NativeAgendaView.swift"]:
            view = (APP / source).read_text()
            add = view.split("private func addEvent()", 1)[1].split("private func ", 1)[0]
            self.assertLess(add.index("guard let writeEvent = repo.plannerEventWriter()"), add.index("AddEventController"))
            self.assertIn('title: "账号尚未就绪"', add)

    def test_native_prompts_name_only_initiating_top_level_web_origin(self):
        web = (APP / "Features/Web/PortalWebView.swift").read_text()
        dialog = web.split('private func dialogTitle(for frame:', 1)[1]
        self.assertIn('guard frame.isMainFrame', dialog)
        self.assertIn('frame.securityOrigin', dialog)
        self.assertIn('origin.port', dialog)
        self.assertNotIn('webView.url?.host', dialog)
        self.assertEqual(dialog.count('guard let title = dialogTitle(for: frame)'), 3)
        self.assertIn('completionHandler(false); return', dialog)
        self.assertIn('completionHandler(nil); return', dialog)
        self.assertIn('self?.acceptsPageAction(page) == true', dialog)
        handoff = web.split('let destinations = ["tel"', 1)[1].split('private func routedDestination', 1)[0]
        self.assertIn('dialogTitle(for: navigationAction.sourceFrame)', handoff)
        self.assertIn('UIAlertAction(title: "取消"', handoff)
        self.assertLess(handoff.index('UIAlertAction(title: "打开"'), handoff.index('UIApplication.shared.open(url)'))

    def test_simulator_publication_fixture_uses_its_synthetic_planner_owner(self):
        fixture = (ROOT / "scripts/prepare_ui_validation.py").read_text()
        seed = fixture.split("func seedUIValidation()", 1)[1].split("func verifyLiveActivityPublication()", 1)[0]
        self.assertLess(seed.index("loadedForSID = session.user"), seed.index("planner.activate(account: loadedForSID)"))
        check = fixture.split("func verifyLiveActivityPublication()", 1)[1]
        self.assertLess(check.index("try require(planner.add(event)"), check.index("Future manual event depends on"))
        launch = fixture.split('contains("--live-activity-data-checks")', 1)[1].split("return", 1)[0]
        self.assertLess(launch.index("environment.repository.seedUIValidation()"),
                        launch.index("environment.repository.verifyLiveActivityPublication()"))

    def test_native_planner_account_lifecycle(self):
        compiler = shutil.which('swiftc')
        if not compiler:
            self.skipTest('Swift compiler unavailable; account fixture not executed')
        sources = ['Core/Support/JSONHelpers.swift', 'Core/Models/PortalModels.swift',
                   'Core/Models/CourseModels.swift', 'Core/Models/HolidayRules.swift',
                   'Core/Models/SystemAgendaReadPolicy.swift', 'Core/Models/TimetableSemester.swift', 'Core/Services/Semester.swift',
                   'Core/Persistence/PlannerEventStore.swift']
        with tempfile.TemporaryDirectory(prefix='lumen-privacy-') as directory:
            executable = Path(directory) / 'planner'
            subprocess.run([compiler, '-swift-version', '5', '-parse-as-library', '-warnings-as-errors',
                            *[str(APP / source) for source in sources],
                            str(ROOT / 'Tests/PlannerPrivacy/main.swift'), '-o', str(executable)], check=True)
            subprocess.run([str(executable)], check=True)


if __name__ == '__main__':
    unittest.main()
