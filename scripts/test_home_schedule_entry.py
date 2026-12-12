"""Home-to-timetable navigation contracts. Actual UIKit presentation requires the simulator."""
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[1] / "NEU-Lumen"
HOME = (ROOT / "Features/Home/HomeView.swift").read_text(encoding="utf-8")
TODAY = HOME.split("private var todaySection:", 1)[1].split("private var quickAppsSection:", 1)[0]
ASSEMBLY = (ROOT / "App/Composition/CampusTabAssembly.swift").read_text(encoding="utf-8")
TABS = (ROOT / "App/MainTabView.swift").read_text(encoding="utf-8")
DETAIL = (ROOT / "Features/Schedule/CourseDetails.swift").read_text(encoding="utf-8")


class HomeScheduleEntryTests(unittest.TestCase):
    def test_home_uses_the_display_week_including_sunday(self):
        self.assertIn("let week = Semester.displayWeekNumber(containing: date)", HOME)

    def test_each_row_opens_its_own_details_without_switching_tabs(self):
        rows = TODAY.split("rows += timeline.map", 1)[1].split("return CampusListSection(", 1)[0]
        self.assertIn("CampusHomeCourseRow(occurrence: occurrence)", rows)
        self.assertIn("self.present(self.courseDetails(occurrence), animated: true)", rows)
        self.assertNotIn("select(.schedule)", rows)
        self.assertNotIn("showToday()", rows)
        self.assertNotIn("CourseDetailController", HOME)
        self.assertIn("CourseDetailController.navigation(occurrence: occurrence, environment: environment)", ASSEMBLY)
        self.assertIn("planner.remove(id: id)", ASSEMBLY)

    def test_old_rows_cannot_open_in_a_different_account_or_over_another_sheet(self):
        self.assertIn("let epoch = environment.session.requestEpoch", TODAY)
        captured = TODAY.index("let epoch = environment.session.requestEpoch")
        rows = TODAY.index("timeline.map")
        check = TODAY.index("self.environment.session.requestEpoch == epoch")
        present = TODAY.index("self.present(")
        self.assertLess(captured, rows)
        self.assertLess(rows, check)
        self.assertLess(check, present)
        self.assertLess(TODAY.index("self.presentedViewController == nil"), present)
        self.assertLess(DETAIL.index("self.environment.session.requestEpoch == self.epoch"),
                        DETAIL.index("self.onDelete(id)"))

    def test_only_home_header_resets_the_existing_schedule_before_selecting_it(self):
        self.assertIn('headerActionTitle: "查看课表"', TODAY)
        self.assertIn("self?.showToday()", TODAY)
        home = ASSEMBLY.split("case .home:", 1)[1].split("case .schedule:", 1)[0]
        self.assertIn("[weak tabs]", home)
        self.assertIn("as? CampusScheduleController", home)
        self.assertNotIn("CampusScheduleController(", home)
        self.assertLess(home.index(".showToday()"), home.index("select(.schedule)"))
        self.assertNotIn("showToday()", TABS)


if __name__ == "__main__":
    unittest.main()
