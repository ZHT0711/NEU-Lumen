"""Source contracts for timetable UI entry points; no claim about physical playback."""
from pathlib import Path
import unittest

SCHEDULE = Path(__file__).resolve().parents[1] / "NEU-Lumen/Features/Schedule"
VIEW = (SCHEDULE / "ScheduleView.swift").read_text()
SETTINGS = (SCHEDULE / "ScheduleSettingsSheet.swift").read_text()


class TimetableFeedbackContracts(unittest.TestCase):
    def test_reminder_commit_requires_confirmation_in_the_same_session(self):
        action = VIEW.split("private func openAgendaItem(", 1)[1].split("} else if let event", 1)[0]
        self.assertIn('UIAlertAction(title: "取消", style: .cancel)', action)
        confirm = action.index('UIAlertAction(title: "标记完成"')
        self.assertLess(action.index("let expectedEpoch = environment.session.requestEpoch"), confirm)
        guard = action.index("requestEpoch == expectedEpoch", confirm)
        self.assertLess(guard, action.index("completeReminder(id: item.id)"))
        self.assertEqual(action.count("completeReminder("), 1)

    def test_new_event_and_daily_list_share_the_browsed_date(self):
        self.assertIn("AddEventController(date: selectedDate", VIEW)
        self.assertIn("dailySection(snapshot, date: selectedDate", VIEW)
        self.assertIn("occurs(on: selectedDate)", VIEW)
        self.assertIn('UISegmentedControl(items: ["周课表", "日课表"])', VIEW)
        self.assertIn("UISwipeGestureRecognizer", VIEW)
        self.assertIn("self?.openCourse(", VIEW)
        self.assertIn("case .saved", VIEW)

    def test_time_line_is_behind_the_course_content(self):
        grid = VIEW.split("private final class TimetableGridView:", 1)[1]
        self.assertLess(grid.index("addSubview(nowLine)"), grid.index("day.blocks.forEach"))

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
