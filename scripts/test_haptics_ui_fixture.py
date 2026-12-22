"""Fixture-integrity tests, not a claim of running UIKit or physical haptics."""
from pathlib import Path
import hashlib
import re
import subprocess
import sys
import tempfile
import unittest

from haptics_ui_fixture import APPENDS, FAIL_FAST, GUARD, GUARD_SUFFIX, inject

ROOT = Path(__file__).resolve().parents[1]
FIXTURES = ROOT / "Tests/Haptics"


class HapticsUIFixtureContracts(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.production = (*APPENDS.values(), "NEU-Lumen/App/NEULumenApp.swift",
                          "NEU-Lumen.xcodeproj/project.pbxproj")
        cls.before = {name: hashlib.sha256((ROOT / name).read_bytes()).hexdigest()
                      for name in cls.production}
        cls.temp = tempfile.TemporaryDirectory(prefix="lumen-haptics-ui-")
        cls.copy = Path(cls.temp.name) / "simulator"
        subprocess.run([sys.executable, str(ROOT / "scripts/prepare_ui_validation.py"), str(cls.copy)],
                       check=True, capture_output=True, text=True)
        cls.app = (cls.copy / "NEU-Lumen/App/NEULumenApp.swift").read_text()
        cls.runner = (cls.copy / "NEU-Lumen/App/HapticsUIKitValidation.swift").read_text()

    @classmethod
    def tearDownClass(cls):
        cls.temp.cleanup()

    def test_release_sources_unchanged(self):
        self.assertEqual(self.before, {name: hashlib.sha256((ROOT / name).read_bytes()).hexdigest()
                                      for name in self.production})
        self.assertFalse((ROOT / "NEU-Lumen/App/HapticsUIKitValidation.swift").exists())

    def test_probes_append_to_same_original_copied_file(self):
        for fixture, relative in APPENDS.items():
            original = (ROOT / relative).read_bytes()
            copied = (self.copy / relative).read_bytes()
            self.assertTrue(copied.startswith(original), relative)
            self.assertEqual(copied.count(b"// DISPOSABLE HAPTICS UI VALIDATION ONLY"), 1)
            self.assertTrue(copied.endswith((FIXTURES / fixture).read_bytes()), relative)

    def test_injection_preserves_crlf_probes_byte_for_byte(self):
        with tempfile.TemporaryDirectory(prefix="lumen-haptics-crlf-") as directory:
            root = Path(directory) / "source"
            destination = Path(directory) / "simulator"
            fixtures = root / "Tests/Haptics"
            fixtures.mkdir(parents=True)
            (destination / "NEU-Lumen/App").mkdir(parents=True)
            for name in (*APPENDS, "HapticsUIKitValidation.swift"):
                text = (FIXTURES / name).read_text(encoding="utf-8")
                (fixtures / name).write_bytes(text.replace("\n", "\r\n").encode("utf-8"))
            for relative in APPENDS.values():
                target = destination / relative
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(b"// copied source\n")
            inject(root, destination)
            for name, relative in APPENDS.items():
                self.assertTrue((destination / relative).read_bytes().endswith((fixtures / name).read_bytes()))
            self.assertEqual((destination / "NEU-Lumen/App/HapticsUIKitValidation.swift").read_bytes(),
                             (fixtures / "HapticsUIKitValidation.swift").read_bytes())

    def test_destinations_fail_closed(self):
        for unsafe in (ROOT, ROOT.parent, ROOT / "Tests"):
            with self.assertRaises(RuntimeError):
                inject(ROOT, unsafe)
        with tempfile.TemporaryDirectory(prefix="lumen-haptics-alias-") as directory:
            alias = Path(directory) / "alias"
            alias.symlink_to(ROOT, target_is_directory=True)
            with self.assertRaises(RuntimeError):
                inject(ROOT, alias)

    def test_duplicate_injection_fails_closed(self):
        with self.assertRaisesRegex(RuntimeError, "already installed"):
            inject(ROOT, self.copy)

    def test_debug_simulator_guards_and_non_debug_device_negative_matrix(self):
        # Structural branch checks only, NOT Swift compilation or UIKit execution.
        sources = {name: (FIXTURES / name).read_text()
                   for name in (*APPENDS, "HapticsUIKitValidation.swift")}
        sources["generated NEULumenApp.swift"] = self.app
        for name, text in sources.items():
            lines = text.strip().splitlines()
            directives = [line.strip() for line in lines
                          if line.lstrip().startswith(("#if ", "#elseif ", "#else", "#endif", "#error("))]
            with self.subTest(source=name):
                self.assertEqual(lines[0], "#if " + GUARD)
                self.assertEqual(lines[-3:], ["#else", FAIL_FAST, "#endif"])
                self.assertEqual(directives, ["#if " + GUARD, "#else", FAIL_FAST, "#endif"])
            code = "\n".join(lines[1:-3])
            for debug, simulator in ((False, True), (True, False), (False, False), (True, True)):
                with self.subTest(source=name, debug=debug, simulator=simulator):
                    selected = code if debug and simulator else "\n".join(lines[-2:-1])
                    if debug and simulator:
                        self.assertNotIn("#error", selected)
                        self.assertRegex(selected, r"\b(?:func|extension|class|struct)\b")
                    else:
                        self.assertEqual(selected, FAIL_FAST)

    def test_injection_rejects_stripped_weakened_or_escaped_guard_before_writing(self):
        with tempfile.TemporaryDirectory(prefix="lumen-haptics-guard-negative-") as directory:
            fake_root = Path(directory) / "source"
            destination = Path(directory) / "disposable"
            fixtures = fake_root / "Tests/Haptics"
            fixtures.mkdir(parents=True)
            (destination / "NEU-Lumen/App").mkdir(parents=True)
            for name in (*APPENDS, "HapticsUIKitValidation.swift"):
                (fixtures / name).write_text((FIXTURES / name).read_text())
            targets = {}
            for relative in APPENDS.values():
                target = destination / relative
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_text("// untouched copied production source\n")
                targets[target] = target.read_bytes()
            for name in (*APPENDS, "HapticsUIKitValidation.swift"):
                path = fixtures / name
                original = path.read_text()
                corruptions = {
                    "stripped": original.removeprefix("#if " + GUARD + "\n"),
                    "debug_only": original.replace("#if " + GUARD, "#if DEBUG", 1),
                    "simulator_only": original.replace("#if " + GUARD, "#if targetEnvironment(simulator)", 1),
                    "or_condition": original.replace(" && ", " || ", 1),
                    "missing_fail_fast": original.replace(GUARD_SUFFIX, "#endif\n"),
                    "early_escape": original.replace("#if " + GUARD + "\n", "#if " + GUARD + "\n#endif\n", 1),
                }
                for mutation, corrupt in corruptions.items():
                    with self.subTest(source=name, mutation=mutation):
                        path.write_text(corrupt)
                        with self.assertRaisesRegex(RuntimeError, "must require DEBUG and simulator"):
                            inject(fake_root, destination)
                        self.assertEqual(targets, {p: p.read_bytes() for p in targets})
                        self.assertFalse((destination / "NEU-Lumen/App/HapticsUIKitValidation.swift").exists())
                path.write_text(original)

    def test_routes_are_actual_controllers_and_real_dial(self):
        for route in ("haptics-about", "haptics-ocean", "haptics-dial", "haptics-checks"):
            self.assertIn('"' + route + '"', self.app)
        for actual in ("makeHapticsAboutController(environment:", "AquaCoreEasterEggController()",
                       "let dial = CampusMechanicalDialView()", "root.view.window", "--haptics-ax"):
            self.assertIn(actual, self.runner)
        self.assertIn("ProfileSettingsController(environment: environment, page: .about)",
                      (FIXTURES / "ProfileAccess.swift").read_text())
        factory = self.runner.split("func makeUIViewController", 1)[1].split("func updateUIViewController", 1)[0]
        self.assertNotIn("hapticsValidationPress()", factory)
        self.assertNotIn("hapticsValidationBeginDrag()", factory)

    def test_snapshot_marker_after_mounted_verification(self):
        marker = self.app.index('try ("PASS: screenshot page mounted "')
        self.assertLess(self.app.index("try verifyHapticsMounted(screen: screen)"), marker)
        self.assertLess(self.app.index("try await runHapticsUIKitChecks()"), marker)
        self.assertIn("else if screen.hasPrefix(\"haptics-\")", self.app)

    def test_preview_opt_in_only_after_idle_assertions(self):
        mount = self.runner.split("func verifyHapticsMounted", 1)[1].split("func verifyHapticsPreviewRunning", 1)[0]
        preview = mount.index('screen != "haptics-checks"')
        self.assertGreater(preview, mount.index('Actual ProfileSettingsController(.about) missing or not idle'))
        self.assertIn('contains("--haptics-preview")', mount[preview:])
        self.assertIn("hapticsValidationPress()", mount[preview:])
        self.assertIn("experience.hapticsValidationAnimationCount > 0", self.runner)
        self.assertLess(self.app.index("try verifyHapticsPreviewRunning(screen: screen)"),
                        self.app.index('try ("PASS: screenshot page mounted "'))

    def test_real_observation_evidence_and_failures(self):
        for required in ('"schema_version": 1', '"platform": "iOS simulator"',
                         '"physical_haptics_verified": false', '"cases": cases',
                         '"name": name, "passed": passed', '"haptics-checks.txt"',
                         '"haptics-evidence.json"', 'try persist(true,', 'try? persist(false,',
                         '"os_touch_automation": false', '"voiceover_gesture_automation": false'):
            self.assertIn(required, self.runner)
        names = re.findall(r'try record\("([^"\\]+)"', self.runner)
        self.assertGreaterEqual(len(names), 8)
        self.assertEqual(len(names), len(set(names)))
        self.assertNotIn('supports == true', self.runner)
        self.assertIn('heart.hapticsValidationStatus.contains("不支持")', self.runner)
        self.assertIn('ocean.hapticsValidationStatus.contains("不支持")', self.runner)
        self.assertEqual(self.runner.count('"playing_at_midpoint"'), 2)

    def test_stop_cases_assert_this_start_before_the_stop_and_keep_before_after(self):
        helper = self.runner.split("func requireStarted", 1)[1].split("func persist", 1)[0]
        self.assertIn('if !active { try record(name, false,', helper)
        self.assertIn('"phase": "start_precondition", "before": before', helper)
        segments = [
            ("let beforeMultitouch", 'try requireStarted("multitouch_cancels_without_revive", dial.hapticsValidationTracking',
             "dial.hapticsValidationChangeDrag(touches: 2)", "let oldCallback"),
            ("let heartBeforeNotification", 'try requireStarted(name + "_stops", heart.hapticsValidationPlaying',
             "NotificationCenter.default.post", "let dialBeforeNotification"),
            ("let dialBeforeNotification", 'try requireStarted(name + "_stops", dial.hapticsValidationTracking',
             "NotificationCenter.default.post", 'heart.hapticsValidationPress()\n        let heartbeatBegin'),
            ("let aboutBeforeNavigation", 'try requireStarted("actual_navigation_stops_about_and_ocean_is_manual",\n                           heart.hapticsValidationPlaying',
             "navigation.pushViewController", "let oceanAnimationCount"),
            ("let aboutDialBeforeNavigation", 'try requireStarted(aboutNavigationCase, navigation.topViewController === about &&\n                           dial.window != nil && dial.hapticsValidationTracking',
             "navigation.pushViewController", "let oceanAnimationCount"),
            ("let oceanBeforeScene", 'try requireStarted("ocean_scene_stop", ocean.hapticsValidationPlaying',
             "NotificationCenter.default.post", "let oceanBeforeNavigation"),
            ("let oceanBeforeNavigation", 'try requireStarted("ocean_navigation_stop_and_standalone_240pt", ocean.hapticsValidationPlaying',
             "navigation.setViewControllers", "standalone.traitOverrides"),
        ]
        for begin, required, action, end in segments:
            block = self.runner.split(begin, 1)[1].split(end, 1)[0]
            with self.subTest(precondition=required):
                self.assertIn(required, block)
                self.assertLess(block.index(required), block.index(action))
                # Negative regression: dropping this-start assertion must fail
                # the contract, not leave an idle-only stop test accepted.
                without_precondition = block.replace(required, "", 1)
                with self.assertRaises(AssertionError):
                    self.assertIn(required, without_precondition)
        for begin, end in (("let beforeMultitouch", "let oldCallback"),
                           ("for (name, notification, object) in notifications", "let heartbeatBegin"),
                           ("let aboutBeforeNavigation", "let oceanAnimationCount"),
                           ("let oceanBeforeScene", "let oceanBeforeNavigation"),
                           ("let oceanBeforeNavigation", "standalone.traitOverrides")):
            block = self.runner.split(begin, 1)[1].split(end, 1)[0]
            self.assertIn('"before":', block)
            self.assertIn('"after":', block)
        notifications = self.runner.split("for (name, notification, object) in notifications", 1)[1].split("let heartbeatBegin", 1)[0]
        self.assertIn("stoppedHeart && stoppedDial && !dial.hapticsValidationTracking", notifications)
        self.assertIn("cancelledByMultitouch &&", self.runner)
        self.assertIn("afterTwoTouches == indexBeforeMultitouch", self.runner)
        navigation = self.runner.split("let aboutBeforeNavigation", 1)[1].split("let oceanAnimationCount", 1)[0]
        self.assertLess(navigation.index("if !aboutPlaybackStoppedByNavigation"),
                        navigation.index("navigation.popViewController(animated: false)"))
        self.assertIn('"dial_navigation": ["before": aboutDialBeforeNavigation, "after": aboutAfterDialNavigation]', navigation)
        self.assertEqual(navigation.count("navigation.pushViewController(oceanController, animated: false)"), 2)

    def test_mutual_exclusion_requires_both_active_sides_before_switching(self):
        block = self.runner.split('let heartBeforeDial =', 1)[1].split('let indexBeforeDrag', 1)[0]
        first = 'try requireStarted("about_mutual_exclusion", heart.hapticsValidationPlaying,'
        second = 'try requireStarted("about_mutual_exclusion", dragStoppedHeart, afterDialStart)'
        self.assertLess(block.index(first), block.index('dial.hapticsValidationBeginDrag()'))
        self.assertLess(block.index(second), block.index('heart.hapticsValidationPress()'))
        self.assertIn('"heart_before_dial": heartBeforeDial, "after_dial_start": afterDialStart', block)
        for required in (first, second):
            with self.subTest(required=required):
                with self.assertRaises(AssertionError):
                    self.assertIn(required, block.replace(required, '', 1))

    def test_mandatory_start_cases_assert_actual_animation_or_reduce_motion(self):
        for name, prefix in (("heartbeat_start_and_capability_visual", "heart"),
                             ("ocean_unsupported_visual_fallback", "ocean")):
            block = self.runner.split('try record("' + name + '"', 1)[1].split("try record(", 1)[0]
            with self.subTest(case=name):
                required = f"({prefix}ReduceMotion || {prefix}AnimationCount > 0)"
                self.assertIn(required, block)
                self.assertIn('"reduce_motion": ' + prefix + 'ReduceMotion', block)
                self.assertIn('"animation_count": ' + prefix + 'AnimationCount', block)
                self.assertIn(f"let {prefix}AnimationCount = {prefix}.hapticsValidationAnimationCount", self.runner)
                with self.assertRaises(AssertionError):
                    self.assertIn(required, block.replace(required, "true", 1))

    def test_exact_23_success_case_names_and_interaction_source_unchanged(self):
        expected = {
            "manual_start_no_autoplay", "actual_corehaptics_pattern_construction",
            "heartbeat_start_and_capability_visual", "heartbeat_explicit_stop_no_revive",
            "dial_capability_visual_only", "switch_off_cancels_active_drag_without_revive",
            "voiceover_methods_and_plus_minus_switch_off", "about_mutual_exclusion",
            "recognizer_stop_does_not_revive", "multitouch_cancels_without_revive",
            "explicit_stop_inside_callback_not_revived", "application_resign_active_stops",
            "application_background_stops", "scene_deactivate_stops", "scene_background_stops",
            "heartbeat_finite_timeline", "real_dial_geometry_local_hit_testing",
            "actual_navigation_stops_about_and_ocean_is_manual", "ocean_unsupported_visual_fallback",
            "ocean_finite_timeline", "ocean_scene_stop", "ocean_navigation_stop_and_standalone_240pt",
            "real_container_ax_trait",
        }
        literal_names = re.findall(r'try record\("([^"\\]+)"', self.runner)
        notification_block = self.runner.split("let notifications:", 1)[1].split("for (name, notification", 1)[0]
        notification_names = [name + "_stops" for name in
                              re.findall(r'\("([^"\\]+)", (?:UIApplication|UIScene)\.', notification_block)]
        self.assertEqual(len(literal_names + notification_names), 23)
        self.assertEqual(set(literal_names + notification_names), expected)
        self.assertIn('"interaction": "programmatic UIKit control/accessibility/recognizer; no OS touch injection"', self.runner)
        self.assertIn('"source": "actual UIKit controllers and production controls in disposable simulator copy"', self.runner)

    def test_private_access_is_in_own_type_extensions(self):
        source = (FIXTURES / "DialAccess.swift").read_text()
        outer = source.split("extension CampusDialControl", 1)[0]
        for private in ("dial.model", "dial.rotate(", "dial.trackingAngle("):
            self.assertNotIn(private, outer)
        self.assertIn("extension CampusDialControl", source)
        self.assertIn("UIPanGestureRecognizer", source)
        self.assertIn("not described as an OS touch", source)
        self.assertIn("sendActions(for: .touchUpInside)", source)
        self.assertIn("dial.accessibilityIncrement()", source)


if __name__ == "__main__":
    unittest.main()
