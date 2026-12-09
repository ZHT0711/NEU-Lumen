"""Source checks for scoped haptic opt-out; not UIKit or hardware validation."""

from pathlib import Path
import unittest

APP = Path(__file__).resolve().parents[1] / "NEU-Lumen"


class DailyListFeedbackTests(unittest.TestCase):
    def test_generic_row_and_header_opt_out_is_scoped(self):
        source = (APP / "Components/CampusListPage.swift").read_text()
        self.assertIn("var playsGenericActionSelectionFeedback: Bool { true }", source)
        self.assertIn("header.configure(section: model, playsSelectionFeedback: playsGenericActionSelectionFeedback)", source)
        self.assertIn("self.playsSelectionFeedback = playsSelectionFeedback", source)
        self.assertIn("if self.playsSelectionFeedback", source)
        selection = source.split("didSelectRowAt", 1)[1].split("default:", 1)[0]
        self.assertIn("if playsGenericActionSelectionFeedback", selection)
        self.assertIn("action()", selection)
        opt_outs = [path.relative_to(APP).as_posix() for path in APP.rglob("*.swift")
                    if "override var playsGenericActionSelectionFeedback: Bool { false }" in path.read_text()]
        self.assertCountEqual(opt_outs, ["Features/Home/HomeView.swift", "Features/Schedule/ScheduleView.swift"])


if __name__ == "__main__":
    unittest.main()
