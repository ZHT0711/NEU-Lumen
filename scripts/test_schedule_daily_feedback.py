"""Source contracts for timetable UI entry points; no claim about physical playback."""
from pathlib import Path
import unittest

SCHEDULE = Path(__file__).resolve().parents[1] / "NEU-Lumen/Features/Schedule"
VIEW = (SCHEDULE / "ScheduleView.swift").read_text()
SETTINGS = (SCHEDULE / "ScheduleSettingsSheet.swift").read_text()


class TimetableFeedbackContracts(unittest.TestCase):
    def test_week_controls_share_a_single_selection_boundary(self):
        for command in (".previous", ".next", ".today", ".select(target)"):
            self.assertIn(f"changeWeek({command})", VIEW)
        self.assertIn("self?.changeWeek($0)", VIEW)
        action = VIEW.split("private func changeWeek(", 1)[1].split("private func ", 1)[0]
        guard = action.index("guard newOffset != weekOffset else { return }")
        assign = action.index("weekOffset = newOffset")
        tick = action.index(".selectionChanged()")
        self.assertLess(guard, assign)
        self.assertLess(assign, tick)
        self.assertLess(tick, action.index("startWeekLoad()"))
        # Includes refresh, lifecycle/reload and the course-block tap handler.
        self.assertEqual(VIEW.count(".selectionChanged()"), 1)

    def test_today_uses_offset_zero_even_if_header_is_from_last_week(self):
        action = VIEW.split("private func changeWeek(", 1)[1].split("private func ", 1)[0]
        self.assertIn("case .today: 0", action)
        self.assertIn("case .previous: weekOffset - 1", action)
        self.assertIn("case .next: weekOffset + 1", action)
        self.assertIn("case .select(let target): target - currentWeekNumber", action)
        self.assertIn("primaryAction: UIAction { _ in changeWeek(.today) }", VIEW)

    def test_only_a_successfully_applied_calibration_change_confirms(self):
        self.assertIn('button("保存学期校准")', SETTINGS)
        self.assertIn("self?.saveSemester()", SETTINGS)
        action = SETTINGS.split("private func saveSemester()", 1)[1].split("private func ", 1)[0]
        before, result = action.split("if settings.save(configuration) {", 1)
        success, failure = result.split("} else {", 1)
        self.assertIn("let changed = configuration != settings.configuration", before)
        self.assertIn("if changed { confirmSemesterSave() }", success)
        self.assertIn("feedback.notificationOccurred(.success)", SETTINGS)
        self.assertIn("message.text", success)
        self.assertIn("message.text", failure)
        self.assertNotIn("confirmSemesterSave()", failure)
        self.assertEqual(SETTINGS.count("notificationOccurred("), 1)


if __name__ == "__main__":
    unittest.main()
