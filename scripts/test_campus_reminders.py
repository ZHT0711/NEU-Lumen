"""Notification policy execution and background registration source contracts."""
from pathlib import Path
import argparse
import plistlib
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]

class CampusReminderTests(unittest.TestCase):
    def test_background_registration_matches_bundle(self):
        info = plistlib.loads((ROOT/'NEU-Lumen/Info.plist').read_bytes())
        source = (ROOT/'NEU-Lumen/Core/Services/CampusBackgroundRefresh.swift').read_text(encoding='utf-8')
        app = (ROOT/'NEU-Lumen/App/NEULumenApp.swift').read_text(encoding='utf-8')
        self.assertEqual(info['BGTaskSchedulerPermittedIdentifiers'], ['edu.neu.lumen.refresh'])
        self.assertIn('fetch', info['UIBackgroundModes'])
        for key in ['BGTaskScheduler.shared.register', 'refresh.expirationHandler', 'operation.cancel()', 'setTaskCompleted',
                    'request.earliestBeginDate', 'schedule()', 'session.requestEpoch == epoch', 'saved.user.isSameAccount(as: user)']:
            self.assertIn(key, source)
        self.assertIn('NEULumenApp: UIResponder, UIApplicationDelegate', app)
        self.assertIn('backgroundDelegate.application(application, didFinishLaunchingWithOptions: options)', app)
        self.assertFalse(info['UIApplicationSceneManifest']['UIApplicationSupportsMultipleScenes'])

    def test_scene_drives_learning_refresh(self):
        app = ROOT / 'NEU-Lumen'
        root = (app / 'App/CampusRootController.swift').read_text(encoding='utf-8')
        coordinator = (app / 'Features/Services/CampusReminderView.swift').read_text(encoding='utf-8')
        environment = (app / 'App/Composition/AppEnvironment.swift').read_text(encoding='utf-8')
        self.assertIn('backgroundRefresh.configure(environment: self)', environment)
        self.assertIn('CampusReminderCoordinator()', root)
        self.assertIn(r'.environment(\.scenePhase, sceneState.phase)', root)
        transition = root.split('private func move(to phase:', 1)[1].split('private func observeSession', 1)[0]
        self.assertLess(transition.index('persistWebSession()'), transition.index('environment.backgroundRefresh.schedule()'))
        foreground = coordinator.split('environment.backgroundRefresh.run(foreground: true)', 1)[0].rsplit('.task(id:', 1)[1]
        self.assertIn('learning)', foreground)
        learning_key = coordinator.split('private struct LearningLoad:', 1)[1].split('}', 1)[0]
        self.assertNotIn('CampusReminderPreferences', learning_key)
        self.assertIn('store.preferences.background && store.preferences.backgroundLearning', coordinator)
        self.assertIn('foreground', foreground)
        self.assertIn('backgroundLearning', foreground)
        self.assertNotIn('preferences.enabled', foreground)
        self.assertNotIn('authorized', foreground)
        # The identity task suspends while activating notifications. Cancel readers at the scene change itself.
        switch = root.split('if previousState?.sessionEpoch != state.sessionEpoch', 1)[1].split('\n        }', 1)[0]
        self.assertIn('environment.backgroundRefresh.cancelObsoleteWork()', switch)

    def test_notification_mutations_are_account_scoped(self):
        source = (ROOT/'NEU-Lumen/Core/Services/CampusReminderStore.swift').read_text(encoding='utf-8')
        for key in ['account == accountKey', 'generation == epoch', 'request == token', 'removePendingNotificationRequests',
                    'removeDeliveredNotifications', 'preferences.detailsOnLockScreen', 'UNCalendarNotificationTrigger',
                    'UNNotificationAction(identifier: "SNOOZE_10"', 'restoring = true']:
            self.assertIn(key, source)
        self.assertNotIn('registerForRemoteNotifications', source)

    def test_learning_refresh_is_read_only_and_independent_of_notifications(self):
        background = (ROOT / "NEU-Lumen/Core/Services/CampusBackgroundRefresh.swift").read_text(encoding="utf-8")
        browser = (ROOT / "NEU-Lumen/Features/Web/PortalWebView.swift").read_text(encoding="utf-8")
        self.assertIn("activity != nil || remindersEnabled || learningEnabled", background)
        loop = background.split("for platform in plan.platforms {", 1)[1].split("if remindersEnabled,", 1)[0]
        self.assertIn("loadAssignments(platform, force: true, background: true)", loop)
        self.assertNotIn("store.authorized", loop)
        self.assertIn("store.preferences.backgroundLearning", loop)
        current = background.split("let isCurrent:", 1)[1].split("await store.activate", 1)[0]
        for guard in ["session.requestEpoch == epoch", "environment.liveActivityAccount == account", "store.accountKey == owner"]:
            self.assertIn(guard, current)
        self.assertLess(loop.index("guard isCurrent()"), loop.index("await repository.loadAssignments"))
        self.assertGreater(loop.rindex("guard isCurrent()"), loop.index("await repository.loadAssignments"))
        start = browser.split("func startSavedLearning", 1)[1].split("func start(_ url", 1)[0]
        self.assertIn("filter(platform.ownsCookie)", start)
        self.assertIn("== snapshot", start)
        self.assertNotIn("useLearningProfile", start)
        finish = browser.split("didFinish navigation:", 1)[1].split("private func recoverCampusLoginIfNeeded", 1)[0]
        self.assertLess(finish.index("guard savedLearningSnapshot == nil"), finish.index("recoverCampusLoginIfNeeded()"))

    def test_actual_foundation_policy(self):
        swift = shutil.which('swiftc')
        if not swift: self.skipTest('Swift compiler unavailable on this host')
        with tempfile.TemporaryDirectory(prefix='lumen-reminders-') as temporary:
            binary = Path(temporary)/'reminder-tests'
            subprocess.run([swift, '-swift-version', '5', '-warnings-as-errors',
                            str(ROOT/'NEU-Lumen/Core/Models/AssignmentTarget.swift'),
                            str(ROOT/'NEU-Lumen/Core/Models/MathExamPortal.swift'),
                            str(ROOT/'NEU-Lumen/Core/Models/CampusReminders.swift'), str(ROOT/'Tests/Notifications/main.swift'),
                            '-o', str(binary)], check=True)
            subprocess.run([str(binary)], check=True)

    def test_background_refresh_events(self):
        """Run the scheduler and repository's assignment paths with suspended, offline readers."""
        swift = shutil.which('swiftc')
        if not swift: self.skipTest('Swift compiler unavailable on this host')
        core = ROOT / 'NEU-Lumen/Core'
        scheduler = (core / 'Services/CampusBackgroundRefresh.swift').read_text(encoding='utf-8')
        repository = (core / 'Services/PortalRepository.swift').read_text(encoding='utf-8')
        fixture = (ROOT / 'Tests/BackgroundRefresh/RefreshTests.swift').read_text(encoding='utf-8')
        lifecycle = (ROOT / 'Tests/BackgroundRefresh/Lifecycle.swift').read_text(encoding='utf-8')
        page = (ROOT / 'Tests/BackgroundRefresh/LearningWebSync.swift').read_text(encoding='utf-8')
        web = (ROOT / 'NEU-Lumen/Features/Web/PortalWebView.swift').read_text(encoding='utf-8')
        session = (core / 'Services/SessionStore.swift').read_text(encoding='utf-8')
        wait = session.index('    func waitForRecovery() async {')
        fixture = fixture.replace('// Session recovery wait', session[wait:session.index('\n    }', wait) + 6])

        def section(start, end):
            first = repository.index(start)
            return repository[first:repository.index(end, first)]

        # Keep actual request tokens, recovery decisions, network reads and writeback.
        # Substitute only the surrounding app/OS services and disk/network I/O.
        sync = web[web.index('    private func syncCurrentMode()'):web.index('        } else if request.cardMode {', web.index('    private func syncCurrentMode()'))]
        validate = web[web.index('    private func validateSync('):web.index('    private func toolsMenu(')]
        page = page.replace('    // Learning controller methods', sync + '        }\n    }\n' + validate)
        fixture = fixture.replace('// Repository account checks', section('    private var requestContext:', '    /// Bind a presented') +
                                  section('    private var currentAccountKey:', '    private var appsLoaded'))
        fixture = fixture.replace('// Assignment fields', section('    private(set) var cgReport:', '    private(set) var campusOverride:'))
        fixture = fixture.replace('// Assignment reset', section('        cgRequestID = UUID()', '        cardBalance = nil'))
        fixture = fixture.replace('// Assignment methods', section('    @discardableResult\n    func loadCGAssignments(', '    private func saveAssignmentCache()') +
                                  section('    func assignmentOverview(', '    private var activityAssignmentsReadAt:'))
        fixture = fixture.replace('// Recovery decisions', section('        func interrupted(', '        if interrupted(homeState)') +
                                  section('        if interrupted(cgState)', '        let tasks = work'))
        with tempfile.TemporaryDirectory(prefix='lumen-refresh-') as temporary:
            source = Path(temporary) / 'Refresh.swift'
            binary = Path(temporary) / 'refresh-tests'
            learning = (core / 'Models/LearningAssignments.swift').read_text(encoding='utf-8')
            activity = (core / 'Models/LiveActivityData.swift').read_text(encoding='utf-8')
            assignments = activity[activity.index('struct LiveActivityAssignments {'):activity.index('struct LiveActivityAcademic {')]
            identity = activity[activity.index('    static func accountMatches('):activity.index('    /// Unlike teaching-week')]
            policy = 'enum LiveActivityDataPolicy {\n' + identity + '}\n'
            source.write_text('\n'.join([fixture, lifecycle, page, learning, assignments, policy, scheduler[scheduler.index('/// Registration'):]]), encoding='utf-8')
            models = ['AssignmentTarget', 'AssignmentOverview', 'CampusReminders', 'CGAssignments']
            subprocess.run([swift, '-swift-version', '5', '-warnings-as-errors', '-parse-as-library',
                            core / 'Networking/NetworkError.swift', core / 'Support/LoadState.swift', core / 'Models/DataReliability.swift',
                            *(core / f'Models/{name}.swift' for name in models), source, '-o', binary], check=True)
            subprocess.run([str(binary)], check=True, timeout=30)

if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--require-swift', action='store_true')
    args = parser.parse_args()
    if args.require_swift and not shutil.which('swiftc'): raise SystemExit('Swift notification policy checks require swiftc')
    result = unittest.TextTestRunner(verbosity=2).run(unittest.defaultTestLoader.loadTestsFromTestCase(CampusReminderTests))
    raise SystemExit(0 if result.wasSuccessful() else 1)
