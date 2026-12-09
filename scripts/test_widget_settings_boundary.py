"""Keep the widget settings controller's existing behavior across its dependency boundary."""
import pathlib
import shutil
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
CONTRACT = ROOT / "NEU-Lumen/Core/Services/WidgetSharingSettingsAccess.swift"
VIEW = ROOT / "NEU-Lumen/Features/Profile/CampusWidgetSettingsView.swift"
BINDING = ROOT / "NEU-Lumen/App/Composition/WidgetSettingsBinding.swift"


class WidgetSettingsBoundaryTests(unittest.TestCase):
    def test_settings_use_injected_owner_and_observe_before_loading(self):
        view = VIEW.read_text(encoding="utf-8")
        self.assertNotIn("PortalRepository", view)
        self.assertIn("init(repository: any WidgetSharingSettingsAccess)", view)
        self.assertIn("self.repository = repository", view)
        binding = BINDING.read_text(encoding="utf-8")
        self.assertRegex(binding, r"extension\s+PortalRepository:\s*WidgetSharingSettingsAccess\s*\{\s*\}")
        mount = view.split("override func viewDidLoad()", 1)[1].split("private func observe()", 1)[0]
        for first, second in zip(
            ("CampusWidgetSnapshot.isSharingAvailable", "sharing.addAction", "observe()"),
            ("sharing.addAction", "observe()", "repository.ensureLoadedForCurrentUser()"),
        ):
            self.assertLess(mount.index(first), mount.index(second))
        self.assertIn("self.repository.setWidgetSharingEnabled(self.sharing.isOn)", mount)
        observe = view.split("private func observe()", 1)[1].split("override func numberOfSections", 1)[0]
        self.assertIn("(repository.widgetSharingEnabled, repository.widgetSharingError)", observe)
        self.assertIn("self?.observe()", observe)
        for first, second in (("withObservationTracking", "sharing.isOn = enabled"),
                              ("sharing.isOn = enabled", "sharingError = error"),
                              ("sharingError = error", "tableView.reloadData()")):
            self.assertLess(observe.index(first), observe.index(second))

    @unittest.skipUnless(shutil.which("swiftc"), "Swift compiler is unavailable")
    def test_exact_owner_receives_reads_writes_and_observation(self):
        with tempfile.TemporaryDirectory() as temp:
            exe = pathlib.Path(temp) / "settings"
            subprocess.run(["swiftc", "-swift-version", "5", "-warnings-as-errors", str(CONTRACT),
                            str(ROOT / "Tests/WidgetSettings/main.swift"), "-o", str(exe)], check=True)
            subprocess.run([str(exe)], check=True)


if __name__ == "__main__":
    unittest.main()
