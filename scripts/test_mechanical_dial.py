"""Mechanical-dial checks, deliberately split into three evidence levels.

SourceContracts are lexical regressions, NOT Swift execution or UIKit validation.
ReferenceMathematics is an independent Python specification oracle, NOT a Python
translation certified to behave like Swift. Only NativeFoundationHarness compiles
and executes the real Swift model plus the separately owned native assertions.
No network, Xcode build, device, haptic hardware, or CI is used by this script.

Linux/offline: python3 -B scripts/test_mechanical_dial.py -v (explicit native skip)
Native gate:   python3 -B scripts/test_mechanical_dial.py --require-swift -v
The native gate fails closed when swiftc is absent; it never installs an SDK.
"""
import argparse
from dataclasses import dataclass
import math
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "NEU-Lumen"
MODEL = APP / "Core/Models/CampusMechanicalDial.swift"
VIEW = APP / "Components/CampusMechanicalDialView.swift"
NATIVE = ROOT / "Tests/MechanicalDial/main.swift"
SWIFTC = shutil.which("swiftc")
MAXIMUM_INDEX = 24
MINIMUM_FEEDBACK_INTERVAL = 0.05
LOWER = -3 * math.pi / 4
UPPER = 3 * math.pi / 4
STEP = (UPPER - LOWER) / MAXIMUM_INDEX
# A reference-only Schmitt band; the product may choose another positive band.
REFERENCE_HYSTERESIS = STEP * 0.15


def swift_code(path):
    """Remove comments before lexical checks, so comments cannot satisfy them."""
    source = path.read_text(encoding="utf-8")
    return re.sub(r"/\*.*?\*/|//[^\n]*", "", source, flags=re.S)


def method(source, name):
    match = re.search(r"\bfunc\s+" + re.escape(name) + r"\s*\([^)]*\)[^{]*\{", source)
    if not match:
        raise AssertionError("missing method: " + name)
    depth, start = 1, match.end()
    for position in range(start, len(source)):
        depth += (source[position] == "{") - (source[position] == "}")
        if depth == 0:
            return source[start:position]
    raise AssertionError("unbalanced method: " + name)


def scalar(source, name):
    match = re.search(r"\bstatic\s+let\s+" + re.escape(name)
                      + r"\s*(?::\s*[\w.]+)?\s*=\s*([0-9]+(?:\.[0-9]+)?|\.[0-9]+)\b", source)
    if not match:
        raise AssertionError("expected auditable literal constant: " + name)
    return float(match.group(1))


def wrap_delta(current, previous):
    if not all(map(math.isfinite, (current, previous))):
        return None
    # Reduce operands first so a pair of enormous finite angles cannot overflow.
    # atan2 is bounded even at the principal-angle seam. No unbounded loop.
    difference = math.remainder(current, math.tau) - math.remainder(previous, math.tau)
    return math.atan2(math.sin(difference), math.cos(difference))


def point_angle(x, y, radius):
    """Screen coordinates: zero is top; center/equality dead-zone is excluded."""
    if not all(map(math.isfinite, (x, y, radius))) or radius < 0:
        return None
    if math.hypot(x, y) <= radius:
        return None
    return math.atan2(x, -y)


@dataclass(frozen=True)
class ReferenceChange:
    index: int
    should_play_feedback: bool


class ReferenceDial:
    """Independent policy oracle, not evidence about the Swift implementation.

    `angle` is this oracle's continuous accumulator, NOT Swift's public quantized
    pointer angle. Hysteresis equality tie-breaking is deliberately not compared
    across languages; actual Swift boundaries belong to the native assertions.
    """
    def __init__(self):
        self.index = MAXIMUM_INDEX // 2
        self.angle = 0.0
        self.dragging = False
        self.previous_angle = None
        self.last_observed_time = None
        self.last_feedback_time = None

    def begin(self, angle):
        if math.isfinite(angle):
            self.dragging = True
            self.previous_angle = angle

    def pause(self):
        self.previous_angle = None

    def end(self):
        self.dragging = False
        self.previous_angle = None
        # Do NOT reset feedback timing: repeated begin must not bypass 20 Hz.

    def _time(self, now):
        if not math.isfinite(now):
            return False
        self.last_observed_time = (now if self.last_observed_time is None
                                   else max(now, self.last_observed_time))
        return True

    def _change(self, index, now):
        if index == self.index:
            return None
        self.index = index
        feedback = (now >= self.last_observed_time
                    and (self.last_feedback_time is None
                         or now - self.last_feedback_time >= MINIMUM_FEEDBACK_INTERVAL))
        if feedback:
            self.last_feedback_time = now
        return ReferenceChange(index, feedback)

    def move(self, angle, now):
        if not self.dragging or not math.isfinite(angle) or not self._time(now):
            return None
        if self.previous_angle is None:
            self.previous_angle = angle
            return None
        delta = wrap_delta(angle, self.previous_angle)
        if delta is None:
            return None
        self.previous_angle = angle
        self.angle = min(UPPER, max(LOWER, self.angle + delta))
        index = self.index
        while index < MAXIMUM_INDEX and self.angle > LOWER + (index + 0.5) * STEP + REFERENCE_HYSTERESIS:
            index += 1
        while index > 0 and self.angle < LOWER + (index - 0.5) * STEP - REFERENCE_HYSTERESIS:
            index -= 1
        return self._change(index, now)

    def step(self, offset, now):
        if not self._time(now):
            return None
        index = min(MAXIMUM_INDEX, max(0, self.index + offset))
        self.angle = LOWER + index * STEP
        self.previous_angle = None
        return self._change(index, now)


class ReferenceMathematics(unittest.TestCase):
    """Offline math/spec assertions; none execute Swift or UIKit."""
    def test_geometry_has_25_positions_and_270_degree_sweep(self):
        self.assertEqual(MAXIMUM_INDEX + 1, 25)
        self.assertAlmostEqual(UPPER - LOWER, 1.5 * math.pi)
        self.assertAlmostEqual(LOWER + 12 * STEP, 0)

    def test_principal_seam_is_small_both_directions(self):
        epsilon = 1e-5
        self.assertAlmostEqual(wrap_delta(-math.pi + epsilon, math.pi - epsilon), 2 * epsilon)
        self.assertAlmostEqual(wrap_delta(math.pi - epsilon, -math.pi + epsilon), -2 * epsilon)

    def test_wrapping_multiple_turns_is_bounded(self):
        for turns in range(-100, 101):
            with self.subTest(turns=turns):
                self.assertAlmostEqual(wrap_delta(turns * 2 * math.pi + 0.2, 0.1), 0.1, places=11)

    def test_nonfinite_angles_are_rejected(self):
        for value in (math.nan, math.inf, -math.inf):
            with self.subTest(value=value):
                self.assertIsNone(wrap_delta(value, 0))
                dial = ReferenceDial()
                dial.begin(value)
                self.assertFalse(dial.dragging)
                self.assertIsNone(dial.move(value, 0))
                self.assertEqual(dial.index, 12)

    def test_huge_finite_angle_subtraction_cannot_overflow(self):
        delta = wrap_delta(1e308, -1e308)
        self.assertTrue(math.isfinite(delta))
        self.assertLessEqual(abs(delta), math.pi)

    def test_top_is_zero_and_clockwise_is_positive(self):
        self.assertAlmostEqual(point_angle(0, -40, 12), 0)
        self.assertAlmostEqual(point_angle(40, 0, 12), math.pi / 2)
        self.assertAlmostEqual(point_angle(-40, 0, 12), -math.pi / 2)

    def test_center_dead_zone_includes_exact_boundary(self):
        for x, y in ((0, 0), (12, 0), (0, -12), (3, 4)):
            self.assertIsNone(point_angle(x, y, 12))
        self.assertIsNotNone(point_angle(12.00001, 0, 12))

    def test_nonfinite_points_and_invalid_radius_rejected(self):
        for point in ((math.nan, 0, 12), (0, math.inf, 12), (0, 0, -1)):
            self.assertIsNone(point_angle(*point))

    def test_initial_state_is_center_and_idle(self):
        dial = ReferenceDial()
        self.assertEqual((dial.index, dial.angle, dial.dragging), (12, 0, False))
        self.assertIsNone(dial.move(1, 0))

    def test_begin_does_not_snap_or_emit_change(self):
        dial = ReferenceDial()
        self.assertIsNone(dial.begin(math.pi))
        self.assertIsNone(dial.move(math.pi, 0))
        self.assertEqual((dial.index, dial.angle), (12, 0))

    def test_seam_drag_cannot_jump_multiple_detents(self):
        dial = ReferenceDial()
        dial.begin(math.pi - 0.01)
        self.assertIsNone(dial.move(-math.pi + 0.01, 0))
        self.assertAlmostEqual(dial.angle, 0.02)
        self.assertEqual(dial.index, 12)

    def test_hysteresis_holds_boundary_jitter(self):
        dial = ReferenceDial()
        dial.begin(0)
        for count, angle in enumerate((STEP / 2 - 0.001, STEP / 2 + 0.001) * 30):
            self.assertIsNone(dial.move(angle, count / 20))
        self.assertEqual(dial.index, 12)

    def test_hysteresis_requires_reverse_band_crossing(self):
        dial = ReferenceDial()
        dial.begin(0)
        self.assertEqual(dial.move(STEP * 0.7, 0).index, 13)
        self.assertIsNone(dial.move(STEP * 0.49, 1))
        self.assertEqual(dial.move(STEP * 0.3, 2).index, 12)

    def test_end_disallows_move_without_new_begin(self):
        dial = ReferenceDial()
        dial.begin(0)
        dial.end()
        for count in range(10):
            self.assertIsNone(dial.move(count / 2, count))
        self.assertEqual((dial.index, dial.angle, dial.dragging), (12, 0, False))

    def test_pause_reanchors_without_center_jump(self):
        dial = ReferenceDial()
        dial.begin(0)
        dial.pause()
        self.assertIsNone(dial.move(2, 0))
        self.assertEqual(dial.angle, 0)
        self.assertEqual(dial.move(2 + STEP, 1).index, 13)

    def test_endpoints_clamp_and_reverse_without_windup(self):
        for sign, endpoint in ((1, 24), (-1, 0)):
            with self.subTest(sign=sign):
                dial = ReferenceDial()
                dial.begin(0)
                dial.move(sign * 2, 0)
                dial.move(sign * 3, 1)
                dial.move(sign * 4, 2)
                self.assertEqual(dial.index, endpoint)
                self.assertEqual(dial.move(sign * (4 - STEP), 3).index, endpoint - sign)

    def test_multidetent_move_has_only_one_change(self):
        dial = ReferenceDial()
        dial.begin(0)
        change = dial.move(6 * STEP, 0)
        self.assertIsInstance(change, ReferenceChange)
        self.assertEqual(change.index, 18)
        self.assertTrue(change.should_play_feedback)
        self.assertIsNone(dial.move(6 * STEP, 10))

    def test_step_clamps_huge_offsets_without_queue(self):
        dial = ReferenceDial()
        self.assertEqual(dial.step(10 ** 100, 0).index, 24)
        self.assertIsNone(dial.step(1, 1))
        self.assertEqual(dial.step(-(10 ** 100), 2).index, 0)
        self.assertIsNone(dial.step(-1, 3))

    def test_zero_offset_never_feedbacks(self):
        dial = ReferenceDial()
        self.assertIsNone(dial.step(0, 0))
        self.assertIsNone(dial.last_feedback_time)

    def test_rate_boundary_and_no_deferred_catchup(self):
        dial = ReferenceDial()
        self.assertTrue(dial.step(1, 0).should_play_feedback)
        self.assertFalse(dial.step(1, 0.049999).should_play_feedback)
        self.assertTrue(dial.step(1, 0.05).should_play_feedback)
        self.assertIsNone(dial.step(0, 2))

    def test_repeated_begin_end_does_not_bypass_rate(self):
        dial = ReferenceDial()
        self.assertTrue(dial.step(1, 0).should_play_feedback)
        for now in (0.001, 0.01, 0.049):
            dial.begin(0)
            dial.end()
            self.assertFalse(dial.step(1, now).should_play_feedback)
        self.assertTrue(dial.step(1, 0.05).should_play_feedback)

    def test_backward_clock_cannot_reenable_feedback(self):
        dial = ReferenceDial()
        dial.step(1, 10)
        change = dial.step(1, 9)
        self.assertEqual(change.index, 14)
        self.assertFalse(change.should_play_feedback)
        self.assertEqual(dial.last_feedback_time, 10)
        self.assertFalse(dial.step(1, 10.01).should_play_feedback)

    def test_nonfinite_time_cannot_poison_later_feedback(self):
        for now in (math.nan, math.inf, -math.inf):
            dial = ReferenceDial()
            self.assertIsNone(dial.step(1, now))
            self.assertEqual(dial.index, 12)
            self.assertTrue(dial.step(1, 0).should_play_feedback)

    def test_long_dense_sequence_never_exceeds_twenty_hertz(self):
        dial = ReferenceDial()
        timestamps = []
        for tick in range(2001):
            now = tick / 1000
            change = dial.step(1 if tick % 2 == 0 else -1, now)
            if change.should_play_feedback:
                timestamps.append(now)
        self.assertTrue(all(b - a >= 0.05 for a, b in zip(timestamps, timestamps[1:])))
        self.assertLessEqual(len(timestamps), 41)

    def test_all_indices_have_finite_bounded_angles(self):
        for index in range(25):
            dial = ReferenceDial()
            dial.step(index - 12, 0)
            self.assertEqual(dial.index, index)
            self.assertTrue(math.isfinite(dial.angle))
            self.assertTrue(LOWER <= dial.angle <= UPPER)

    def test_reference_geometry_agrees_with_available_swift_literals(self):
        if not MODEL.exists():
            self.skipTest("model not yet written; independent reference still runs")
        source = swift_code(MODEL)
        self.assertEqual(scalar(source, "maximumIndex"), MAXIMUM_INDEX)
        self.assertEqual(scalar(source, "minimumFeedbackInterval"), MINIMUM_FEEDBACK_INTERVAL)


class SourceContracts(unittest.TestCase):
    """Lexical alarms only; passing does not certify runtime behavior or UIKit."""
    @classmethod
    def setUpClass(cls):
        # Missing promised files are failures, not silently omitted coverage.
        cls.model = swift_code(MODEL)
        cls.view = swift_code(VIEW)
        cls.profile = swift_code(APP / "Features/Profile/ProfileView.swift")
        cls.heartbeat = swift_code(APP / "Components/CampusHapticExperienceView.swift")

    def test_model_is_foundation_only(self):
        imports = re.findall(r"^\s*import\s+(\w+)", self.model, re.M)
        self.assertEqual(imports, ["Foundation"])
        self.assertIn("struct CampusMechanicalDial", self.model)

    def test_public_state_and_change_shape(self):
        for name in ("index", "angle", "isDragging"):
            self.assertRegex(self.model, r"\bvar\s+" + name + r"\b")
        self.assertRegex(self.model, r"\bindex\s*:\s*Int\s*=\s*12\b")
        self.assertRegex(self.model, r"\bstruct\s+Change\b")
        self.assertRegex(self.model, r"\bshouldPlayFeedback\s*:\s*Bool\b")
        for name in ("begin", "pauseTracking", "move", "step", "end"):
            self.assertTrue(method(self.model, name).strip())

    def test_literal_feedback_and_index_limits(self):
        self.assertEqual(scalar(self.model, "maximumIndex"), 24)
        self.assertEqual(scalar(self.model, "minimumFeedbackInterval"), 0.05)

    def test_move_has_lifecycle_and_nonfinite_input_guards(self):
        body = method(self.model, "move")
        self.assertRegex(body, r"guard\s+isDragging\b")
        self.assertIn("angle.isFinite", body)
        self.assertIn("time.isFinite", body)
        self.assertIn("time.isFinite", method(self.model, "step"))
        self.assertIn("angle.isFinite", method(self.model, "begin"))

    def test_pause_and_end_clear_pointer_baseline(self):
        self.assertIn("previousAngle = nil", method(self.model, "pauseTracking"))
        body = method(self.model, "end")
        self.assertIn("isDragging = false", body)
        self.assertIn("previousAngle = nil", body)

    def test_begin_end_cannot_reset_rate_clocks(self):
        for name in ("begin", "end", "pauseTracking"):
            body = method(self.model, name)
            self.assertNotRegex(body, r"(?:lastFeedbackTime|latestInputTime)\s*=")
        self.assertIn("time < latestInputTime", method(self.model, "record"))
        self.assertIn("clockIsMonotonic", method(self.model, "change"))
        self.assertIn("Self.minimumFeedbackInterval", method(self.model, "change"))

    def test_model_seam_hysteresis_and_bounded_offset_are_explicit(self):
        self.assertIn("truncatingRemainder", self.model)
        move = method(self.model, "move")
        self.assertRegex(move, r"delta\s*>\s*\.pi")
        self.assertRegex(move, r"delta\s*<\s*-\.pi")
        self.assertIn("Self.hysteresis", move)
        self.assertIn("position = min", move)
        step = method(self.model, "step")
        self.assertLess(step.index("boundedOffset"), step.index("index + boundedOffset"))

    def test_no_timer_audio_persistence_or_feedback_queue_in_new_sources(self):
        for token in ("Timer", "CADisplayLink", "DispatchQueue", "asyncAfter", "Task {",
                      "Task.sleep", "AVAudioPlayer", "AudioServices", "UserDefaults",
                      "FileManager", "UIImpactFeedbackGenerator", "UINotificationFeedbackGenerator"):
            with self.subTest(token=token):
                self.assertNotIn(token, self.model + self.view)
        self.assertNotRegex(self.model + self.view, r"\b(?:while|repeat)\b")

    def test_view_external_control_and_single_finger_recognizer(self):
        for token in ("onInteractionBegan", "UIPanGestureRecognizer", "rotationGesture", "func stop()"):
            self.assertIn(token, self.view)
        self.assertRegex(self.view, r"maximumNumberOfTouches\s*=\s*1\b")
        self.assertRegex(self.view, r"minimumNumberOfTouches\s*=\s*1\b")
        # The recognizer is installed on the dial UIControl, NOT the whole page.
        self.assertIn("addGestureRecognizer(rotationGesture)", self.view)

    def test_view_delegate_rejects_new_touch_and_requires_single_finger_begin(self):
        # Lexical safety alarms only: actual UIKit touch delivery is NOT exercised.
        control = self.view.split("private final class CampusDialControl", 1)[1]
        self.assertIn("UIGestureRecognizerDelegate", control)
        self.assertRegex(control, r"\.delegate\s*=\s*self\b")
        receive = method(control, "gestureRecognizer")
        self.assertIn("=== rotationGesture", receive)
        self.assertRegex(receive, r"guard\s+!model\.isDragging\s+else\s*\{[^}]*stop\(\)[^}]*return false")
        self.assertIn("override func gestureRecognizerShouldBegin(", control)
        begin = method(control, "gestureRecognizerShouldBegin")
        for token in ("=== rotationGesture", "canInteract", "trackingAngle("):
            self.assertIn(token, begin)
        self.assertRegex(begin, r"numberOfTouches\s*==\s*1\b")
        rotate = method(control, "rotate")
        # Check the shared began/changed guard, not a brittle full method string.
        single_touch_guard = rotate.split("switch gesture.state", 1)[0]
        self.assertIn(".began", single_touch_guard)
        self.assertIn(".changed", single_touch_guard)
        self.assertRegex(single_touch_guard, r"guard\s+gesture\.numberOfTouches\s*==\s*1\s+else\s*\{[^}]*stop\(\)[^}]*return")

    def test_view_touch_admission_excludes_center_and_square_corners(self):
        receive = method(self.view, "gestureRecognizer")
        for token in ("touch.location(in:", "bounds.midX", "bounds.midY", "canInteract", "trackingAngle("):
            self.assertIn(token, receive)
        self.assertRegex(receive, r"radius\s*>\s*0\b")
        # Accept squared or hypot geometry without freezing whitespace or a full method.
        compact = re.sub(r"\s+", "", receive)
        self.assertRegex(compact, r"(?:dx\*dx\+dy\*dy<=radius\*radius|hypot\(dx,dy\)<=radius)")
        tracking = method(self.view, "trackingAngle")
        self.assertRegex(tracking, r"\bdeadRadius\s*=.*(?:0\.3|\.3)\b")
        self.assertIn("return nil", tracking)

    def test_view_has_visual_only_capability_and_explicit_switch(self):
        for token in ("supportsHaptics", "UISwitch", "UISelectionFeedbackGenerator", "selectionChanged()"):
            self.assertIn(token, self.view)
        self.assertIn("shouldPlayFeedback", self.view)
        self.assertEqual(self.view.count("selectionChanged()"), 1)
        self.assertIn("仅", self.view)

    def test_accessibility_adjustment_and_step_input_exist(self):
        for token in (".adjustable", "accessibilityIncrement", "accessibilityDecrement", "accessibilityValue", ".step("):
            self.assertIn(token, self.view)

    def test_view_filters_app_and_own_scene_lifecycle(self):
        for token in (".foregroundActive", ".active", "willResignActiveNotification",
                      "willDeactivateNotification", "didEnterBackgroundNotification", "notification.object",
                      "===", "window?.windowScene", "didMoveToWindow"):
            self.assertIn(token, self.view)
        for state in (".ended", ".cancelled", ".failed"):
            self.assertIn(state, self.view)
        # The public stop forwards to the private control's cancellation path.
        self.assertIn("dial.stop()", method(self.view, "stop"))
        control = self.view.split("private final class CampusDialControl", 1)[1]
        stop = method(control, "stop")
        self.assertIn("model.end()", stop)
        self.assertIn("rotationGesture.isEnabled = false", stop)
        self.assertIn("rotationGesture.isEnabled = true", stop)

    def test_view_dead_zone_reanchors_instead_of_jumping(self):
        self.assertIn("pauseTracking()", self.view)
        tracking = method(self.view, "trackingAngle")
        self.assertIn("atan2(dx, -dy)", tracking)
        compact = re.sub(r"\s+", "", tracking)
        self.assertRegex(compact, r"(?:dx\*dx\+dy\*dy>deadRadius\*deadRadius|hypot\(dx,dy\)>deadRadius)")
        self.assertIn("return nil", tracking)

    def test_about_placement_and_bidirectional_weak_mutual_stop(self):
        compact = re.sub(r"\s+", " ", self.profile)
        self.assertIn("[ProfileIdentityView.brand(), heartbeat, dial]", compact)
        self.assertIn("dial.onInteractionBegan = { [weak heartbeat] in heartbeat?.stop() }", compact)
        self.assertIn("heartbeat.onPlaybackRequested = { [weak dial] in dial?.stop() }", compact)
        self.assertIn("mechanicalDial?.stop()", method(self.profile, "viewWillDisappear"))

    def test_table_scroll_waits_for_dial_local_gesture(self):
        self.assertIn("tableView.panGestureRecognizer.require(toFail: dial.rotationGesture)", self.profile)
        self.assertIn("addGestureRecognizer(rotationGesture)", self.view)
        # No simultaneous recognition override defeats the explicit failure order.
        self.assertNotIn("shouldRecognizeSimultaneouslyWith", self.view)

    def test_feedback_is_guarded_and_only_emitted_for_model_changes(self):
        play = method(self.view, "playFeedback")
        request = play.index("selectionChanged()")
        for gate in ("change.shouldPlayFeedback", "supportsHaptics", "feedbackSwitch.isOn",
                     ".foregroundActive", ".active", "return"):
            self.assertLess(play.index(gate), request)
        self.assertEqual(self.view.count("apply(change)"), 2)
        self.assertIn("if let change = model.move", self.view)
        self.assertIn("if let change = model.step", self.view)

    def test_switch_off_and_stop_release_generator_without_synthetic_click(self):
        preference = method(self.view, "feedbackPreferenceChanged")
        self.assertIn("stop()", preference)
        self.assertNotIn("selectionChanged", preference)
        self.assertIn("feedback = nil", method(self.view, "stop"))
        self.assertIn("dial.onTrackingEnded = { [weak self] in self?.feedback = nil }", self.view)

    def test_stopped_or_reentrant_gesture_cannot_revive_model(self):
        control = self.view.split("private final class CampusDialControl", 1)[1]
        rotate = method(control, "rotate")
        self.assertIn("guard model.isDragging else { return }", rotate)
        self.assertIn("revision == interactionRevision", rotate)
        self.assertIn("gesture.state == .began", rotate)
        self.assertIn("interactionRevision &+= 1", method(control, "stop"))
        self.assertIn("revision == interactionRevision", method(control, "step"))

    def test_tracking_end_path_does_not_emit_a_final_click(self):
        rotate = method(self.view, "rotate")
        ending = rotate.split("case .ended, .cancelled, .failed:", 1)[1].split("default:", 1)[0]
        self.assertIn("model.end()", ending)
        self.assertIn("onTrackingEnded?()", ending)
        self.assertNotIn("apply(", ending)
        self.assertNotIn(".move(", ending)
        self.assertNotIn(".step(", ending)

    def test_heartbeat_mutual_stop_occurs_after_foreground_guard_before_session(self):
        toggle = method(self.heartbeat, "toggle")
        callback = toggle.index("onPlaybackRequested?()")
        self.assertLess(toggle.index(".foregroundActive"), callback)
        self.assertLess(toggle.index(".active"), callback)
        self.assertLess(callback, toggle.index("sessionID = identity"))


class NativeGateContracts(unittest.TestCase):
    """Exercise CLI failure/skip policy, never pretend a compiler is installed."""
    def run_without_swift(self, *options):
        with tempfile.TemporaryDirectory(prefix="mechanical-dial-no-swift-") as directory:
            environment = os.environ.copy()
            environment["PATH"] = directory
            return subprocess.run(
                [sys.executable, "-B", str(Path(__file__).resolve()), *options,
                 "NativeFoundationHarness", "-v"],
                env=environment, capture_output=True, text=True, timeout=30)

    def test_require_swift_is_an_error_not_a_successful_skip(self):
        result = self.run_without_swift("--require-swift")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("ERROR: --require-swift needs swiftc", result.stderr)
        self.assertIn("native Swift tests were NOT run", result.stderr)
        self.assertNotIn("OK (skipped=", result.stderr)

    def test_offline_mode_reports_native_skip_explicitly(self):
        result = self.run_without_swift()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("swiftc unavailable", result.stderr)
        self.assertIn("Ran 1 test", result.stderr)
        self.assertIn("OK (skipped=1)", result.stderr)
        self.assertNotIn("PASS:", result.stdout)


class NativeFoundationHarness(unittest.TestCase):
    """The ONLY tests here that execute actual Swift; no UIKit/hardware claim."""
    @unittest.skipUnless(SWIFTC,
                         "swiftc unavailable: Swift behavior and UIKit are NOT validated")
    def test_real_model_and_owned_native_assertions_with_zero_warnings(self):
        self.assertTrue(MODEL.is_file(), "missing actual Swift model")
        self.assertTrue(NATIVE.is_file(), "missing separately owned native assertions")
        with tempfile.TemporaryDirectory(prefix="mechanical-dial-") as directory:
            binary = str(Path(directory) / "mechanical-dial-tests")
            compile_result = subprocess.run(
                [SWIFTC, "-swift-version", "5", "-warnings-as-errors", "-parse-as-library",
                 str(MODEL), str(NATIVE), "-o", binary],
                capture_output=True, text=True, timeout=90)
            self.assertEqual(compile_result.returncode, 0,
                             compile_result.stdout + compile_result.stderr)
            result = subprocess.run([binary], capture_output=True, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("PASS:", result.stdout)
            print(result.stdout.strip())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("--require-swift", action="store_true")
    options, remaining = parser.parse_known_args()
    if options.require_swift and not SWIFTC:
        raise SystemExit("ERROR: --require-swift needs swiftc; native Swift tests were NOT run")
    unittest.main(argv=[sys.argv[0], *remaining], verbosity=2)
