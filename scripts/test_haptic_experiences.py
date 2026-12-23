"""Source contracts here are NOT iOS compilation, hardware or perceived-feel validation."""
from pathlib import Path
import argparse
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / 'NEU-Lumen'

class HapticExperienceContracts(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.model = (APP / 'Core/Models/CampusHapticExperience.swift').read_text()
        cls.player = (APP / 'Core/Services/CampusHapticPlayer.swift').read_text()
        cls.view = (APP / 'Components/CampusHapticExperienceView.swift').read_text()
        cls.ocean = (APP / 'Features/Profile/AquaCoreEasterEggView.swift').read_text()
        cls.profile = (APP / 'Features/Profile/ProfileView.swift').read_text()

    def test_finite_explicitly_scoped_experiences_only(self):
        self.assertIn('case ocean, heartbeat', self.model)
        self.assertIn('self == .ocean ? 2 : 6', self.model)
        for forbidden in ('HKHealthStore', 'AudioServicesPlaySystemSound', 'AVAudioPlayer', 'Timer.scheduledTimer', 'repeatForever'):
            self.assertNotIn(forbidden, self.model + self.player + self.view)

    def test_real_control_curve_not_repeated_notifications(self):
        for token in ('import CoreHaptics', '.hapticContinuous', '.hapticIntensityControl',
                      'CHHapticParameterCurve.ControlPoint', '.hapticTransient', 'experience.beats',
                      'playsHapticsOnly = true', 'supportsHaptics', 'isAutoShutdownEnabled = true'):
            self.assertIn(token, self.player)
        self.assertNotIn('UIImpactFeedbackGenerator', self.player)
        self.assertIn('let curves = (0..<experience.cycles).map', self.player)
        self.assertIn('controlPoints: CampusHapticExperience.oceanEnvelope.map', self.player)
        self.assertIn('relativeTime: Double(cycle) * experience.cycleDuration', self.player)

    def test_actual_envelope_constants_are_quiet_and_bounded(self):
        part = self.model.split('static let oceanEnvelope:', 1)[1].split('/// Deliberately', 1)[0]
        points = [(float(t), float(v)) for t, v in re.findall(r'init\(time: ([\d.]+), value: ([\d.]+)\)', part)]
        self.assertEqual(len(points), 10)
        self.assertEqual(points[0], (0, 0))
        self.assertEqual(points[-1], (6, 0))
        self.assertTrue(all(a[0] < b[0] for a, b in zip(points, points[1:])))
        self.assertEqual(max(points, key=lambda p: p[1]), (2.5, 0.82))
        self.assertTrue(all(0 <= value <= 0.82 for _, value in points))
        self.assertIn((5.2, 0), points)
        self.assertIn('cycle == 0 || index != 0', self.model)

    def test_hardware_failure_is_honest_visual_only(self):
        for token in ('case .unsupported:', 'case .unavailable:', '仅显示视觉体验', '非真实心率'):
            self.assertIn(token, self.view)
        self.assertIn('case playing, unsupported, unavailable', self.player)

    def test_ocean_starts_on_appearance_and_stops_on_departure(self):
        appearance = self.ocean.split('override func viewDidAppear(', 1)[1].split('override func ', 1)[0]
        self.assertIn('waveExperience.playOceanOnAppearance()', appearance)
        departure = self.ocean.split('override func viewWillDisappear(', 1)[1].split('override func ', 1)[0]
        self.assertIn('waveExperience.stop()', departure)
        self.assertIn('UIScene.didActivateNotification', self.view)
        self.assertIn('UIApplication.didBecomeActiveNotification', self.view)

    def test_no_initializer_playback_and_cancellable_deadline(self):
        initializer = self.view.split('init(_ experience:', 1)[1].split('required init?', 1)[0]
        self.assertNotIn('haptics.play(', initializer)
        for token in ('sessionID != nil { stop(); return }', 'Task.sleep(for: .seconds(duration))',
                      'deadline?.cancel()', 'sessionID == identity', '.foregroundActive', '.active'):
            self.assertIn(token, self.view)
        self.assertNotIn('Float.infinity', self.view)

    def test_detachment_background_navigation_and_motion(self):
        for token in ('didMoveToWindow()', 'window == nil { stop() }', 'willResignActiveNotification',
                      'reduceMotionStatusDidChangeNotification', 'isReduceMotionEnabled', 'haptics.stop()'):
            self.assertIn(token, self.view)
        self.assertIn('waveExperience.stop()', self.ocean)
        self.assertIn('heartbeatExperience?.stop()', self.profile)

    def test_stale_engine_callbacks_cannot_stop_a_new_tap(self):
        for token in ('stoppedHandler =', 'resetHandler =', 'guard session == identity',
                      'session = nil', 'engine = nil', '[weak self]'):
            self.assertIn(token, self.player)
        self.assertLess(self.player.index('session = nil'), self.player.index('oldEngine?.stop(completionHandler: nil)'))

    def test_async_start_is_cancellable_before_and_after_wait(self):
        play = self.player.split('func play(', 1)[1].split('func stop()', 1)[0]
        self.assertLess(play.index('guard !Task.isCancelled'), play.index('stop()'))
        self.assertIn('await withCheckedContinuation', play)
        self.assertIn('guard session == identity, !Task.isCancelled', play)
        self.assertIn('else { try? await engine.stop() }', play)
        self.assertNotIn('engine.stop(completionHandler: nil)', play)
        self.assertNotIn('try engine.start()', play)
        self.assertIn('startup?.cancel()', self.view)
        self.assertIn('Task.sleep(for: .seconds(2))', self.view)
        self.assertIn('UIScene.willDeactivateNotification', self.view)
        self.assertIn('UIScene.didEnterBackgroundNotification', self.view)

    def test_preserve_about_and_ocean_content_without_publicizing_entry(self):
        for token in ('ProfileIdentityView.brand()', 'CampusHapticExperienceView(.heartbeat)', 'heart.fill'):
            self.assertIn(token, self.profile + self.view)
        for token in ('UIImage(named: "AquaCore")', '探索 AquaCore', 'CampusHapticExperienceView(.ocean)',
                      'waveExperience.widthAnchor.constraint(equalTo: elements.widthAnchor)'):
            self.assertIn(token, self.ocean)
        self.assertIn('case .about: aboutPage', self.profile)

    def test_heartbeat_uses_a_compact_pink_icon_and_keeps_touch_target(self):
        for token in ('pointSize: experience == .ocean ? 22 : 17', 'config.imagePlacement = .leading',
                      'UIConfigurationColorTransformer { _ in .systemPink }', 'config.baseForegroundColor = .label',
                      'actionButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)', '"感受心跳"'):
            self.assertIn(token, self.view)
        initializer = self.view.split('init(_ experience:', 1)[1].split('required init?', 1)[0]
        self.assertIn('statusLabel.isHidden = true', initializer)
        preview = self.view.split('private func beginPreview(', 1)[1].split('private func stopPlayback(', 1)[0]
        self.assertIn('if experience == .heartbeat, let capabilityNote', preview)
        self.assertIn('statusLabel.text = capabilityNote', preview)
        stop = self.view.split('private func stopPlayback(', 1)[1].split('private func updateButton()', 1)[0]
        self.assertIn('statusLabel.isHidden = true', stop)
        self.assertIn('statusLabel.text = nil', stop)

    def test_revealing_credits_cannot_revive_a_cancelled_request(self):
        toggle = self.view.split('private func toggle()', 1)[1].split('private func beginPreview', 1)[0]
        before_callback = toggle.index('let revision = playbackRevision')
        callback = toggle.index('if experience == .heartbeat { onReveal?() }')
        after_callback = toggle.index('guard revision == playbackRevision')
        session = toggle.index('let identity = UUID()')
        self.assertLess(before_callback, callback)
        self.assertLess(callback, after_callback)
        self.assertLess(after_callback, session)
        stop = self.view.split('private func stopPlayback(', 1)[1].split('private func updateButton()', 1)[0]
        self.assertLess(stop.index('playbackRevision &+= 1'), stop.index('guard sessionID != nil'))
        self.assertIn('heartbeat.onReveal =', self.profile)

    def test_future_ci_requires_real_native_haptic_suites_in_every_mode(self):
        workflow = (ROOT / '.github/workflows/build-unsigned.yml').read_text()
        catalog = workflow.split('- name: Test categories, timetable, grades and cookies', 1)[1].split('\n      - name:', 1)[0]
        after_modes = catalog.index('(cd scripts && python3 -m unittest "${suites[@]}")')
        self.assertGreater(catalog.index('python3 scripts/test_haptic_experiences.py --require-swift -v'), after_modes)
        # Merely wiring future tests must not enable a new push-triggered feature build.
        trigger = workflow.split('\npermissions:', 1)[0]
        self.assertNotIn('feature/haptic-experiences', trigger)

    @unittest.skipUnless(shutil.which('swiftc'), 'requires swiftc; source contracts are not a native-pass claim')
    def test_native_foundation_timeline(self):
        with tempfile.TemporaryDirectory() as directory:
            binary = str(Path(directory) / 'haptics-tests')
            subprocess.run(['swiftc', '-swift-version', '5', '-warnings-as-errors', '-parse-as-library',
                            str(APP / 'Core/Models/CampusHapticExperience.swift'),
                            str(ROOT / 'Tests/Haptics/main.swift'), '-o', binary], check=True, capture_output=True, text=True)
            result = subprocess.run([binary], check=True, capture_output=True, text=True)
            self.assertIn('PASS:', result.stdout)

if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--require-swift', action='store_true',
                        help='fail rather than silently skip the native Foundation timeline')
    args, remaining = parser.parse_known_args()
    if args.require_swift and not shutil.which('swiftc'):
        parser.exit(2, 'ERROR: --require-swift needs swiftc; native haptic tests were NOT run\n')
    unittest.main(argv=[sys.argv[0], *remaining])
