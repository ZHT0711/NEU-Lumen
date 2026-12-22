"""Native home actions and layout contracts. Mounted UIKit checks live in the simulator fixtures."""
from pathlib import Path
import subprocess
import tempfile
import unittest


APP = Path(__file__).resolve().parents[1] / "NEU-Lumen"
HOME = (APP / "Features/Home/HomeView.swift").read_text(encoding="utf-8")
PROFILE = (APP / "Features/Profile/ProfileView.swift").read_text(encoding="utf-8")
LEARNING = (APP / "Features/Grades/GradesView.swift").read_text(encoding="utf-8")
LIST = (APP / "Components/CampusListPage.swift").read_text(encoding="utf-8")
SERVICES = (APP / "Features/Services/ServicesView.swift").read_text(encoding="utf-8")


class HomeProfileLearningTests(unittest.TestCase):
    def test_learning_loads_each_account_once_when_web_login_resolves_in_the_same_epoch(self):
        harness = (APP.parent / "Tests/Learning/Loading.swift").read_text(encoding="utf-8")
        parts = [("private enum Section:", "private let environment:"),
                 ("private var loadKey:", "private var repo:"),
                 ("private func observe()", "private func revealSelectedPlatform()"),
                 ("private func loadIfNeeded(", "private func refresh()")]
        controller = "\n".join(LEARNING[LEARNING.index(start):LEARNING.index(end)] for start, end in parts)
        harness = harness.replace("// Insert controller members here.", controller)
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory) / "Loading.swift"
            source.write_text(harness, encoding="utf-8")
            binary = source.with_suffix("")
            subprocess.run(["swiftc", "-swift-version", "5", "-warnings-as-errors", "-parse-as-library",
                            APP / "Core/Models/AssignmentTarget.swift", source, "-o", binary], check=True)
            result = subprocess.run([binary], check=True, timeout=20, capture_output=True, encoding="utf-8")
        self.assertEqual(result.stdout.splitlines(), [
            "reset A idle", "grades A", "reset B idle", "grades B", "same epoch true loaded cleared",
            "after failure failed", "reset pending idle", "reset C idle", "grades C", "resolved loaded",
            "grades C", "reset pending idle", "reset D idle", "assignments D cg", "focus task true",
            "reset E idle", "new owner none true", "reset B idle", "late A task idle", "grades B",
        ])

    def test_appearance_and_learning_controls_across_account_loading(self):
        callback = PROFILE.split("(table: UITableView, _) in", 1)[1].split("\n        }\n        observe()", 1)[0]
        render = LEARNING[LEARNING.index("private func render("):LEARNING.index("private func focusedRow(")]
        harness = (APP.parent / "Tests/Home/Rendering.swift").read_text(encoding="utf-8")
        harness += "\nfunc appearanceChanged(_ table: UITableView) {" + callback + "\n}\n"
        harness += "extension LearningHarness {\n" + render + "\n}\n"
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory) / "Rendering.swift"
            source.write_text(harness, encoding="utf-8")
            binary = source.with_suffix("")
            subprocess.run(["swiftc", "-swift-version", "5", "-warnings-as-errors", "-parse-as-library",
                            APP / "Core/Models/AssignmentTarget.swift", source, "-o", binary], check=True)
            result = subprocess.run([binary], check=True, timeout=20, capture_output=True, encoding="utf-8")
        lines = result.stdout.splitlines()
        with self.subTest("appearance change while other cells are prefetched"):
            self.assertEqual(lines[:2], ["refreshed before scroll 10 10", "empty 0"])
        with self.subTest("grades, account pending, assignments, account ready, grades"):
            self.assertEqual(lines[2:], [
                "grade hidden 教务网页 true 刷新成绩",
                "正在读取成绩… hidden 教务网页 true 刷新成绩",
                "正在读取作业… hidden hidden false 刷新作业",
                "正在读取作业… hidden hidden false 刷新作业",
                "reveal 慕课",
                "assignments chips 慕课 true 刷新慕课作业",
                "assignments chips hidden true 刷新已有数据的作业平台",
                "grade hidden 教务网页 true 刷新成绩",
                "正在读取成绩… hidden 教务网页 false 刷新成绩",
            ])

    def test_service_filters_can_collapse_when_clearing_city_search(self):
        tools = SERVICES.split("toolsScroll.addSubview(tools)", 1)[1].split("let header =", 1)[0]
        self.assertIn("toolsScroll.isHidden = !listing", SERVICES)
        self.assertNotIn("toolsScroll.heightAnchor.constraint(greaterThanOrEqualToConstant:", tools)
        self.assertIn("toolsHeight.priority = UILayoutPriority(999)", tools)
        self.assertIn("tools.heightAnchor.constraint(greaterThanOrEqualToConstant: 36)", tools)

    def test_hidden_directory_stacks_fit_the_other_cell_sizes(self):
        # The inactive stacks remain constrained because they are direct contentView children.
        # The service stack alone needs 13 + 30 + 8 + 11 pt in a 52 pt action cell.
        # The action stack needs 14 + 28 + 3 * 12 + 14 pt in an 89 pt app tile at 320 pt.
        for edge, anchor in (("serviceBottom", "serviceContainer.bottomAnchor"),
                             ("actionTrailing", "actionContainer.trailingAnchor")):
            with self.subTest(edge):
                self.assertIn(f"let {edge} = {anchor}.constraint(", SERVICES)
                self.assertIn(f"{edge}.priority = UILayoutPriority(999)", SERVICES)

    def test_home_actions_in_order_across_presentations_reuse_and_account_change(self):
        self.assertIn(".custom(plainBackground: true)", HOME)
        self.assertNotIn(".customView(", HOME)
        quick = HOME.split("private var quickAppsSection:", 1)[1].split("let sizes =", 1)[0]
        make_row = quick.split("} else {", 1)[1].rsplit("}", 1)[0]
        actions = HOME[HOME.index("private func titleDoubleTapped()"):HOME.index("private func editFavorites()")]
        accessibility = HOME.split('UIAccessibilityCustomAction(name: "打开学校门户") { [weak self] _ in', 1)[1].split("}]", 1)[0]
        harness = (APP.parent / "Tests/Home/Actions.swift").read_text(encoding="utf-8")
        harness += """
extension HomeHarness {
    """ + actions.removeprefix("private ") + """
    func accessibilityAction() -> Bool {
        let run: () -> Bool = { [weak self] in """ + accessibility + """ }
        return run()
    }
    func favorites(_ favorites: [PortalApp]) -> () -> CampusHomeFavoritesGrid {
        var rows: [CampusListRow] = []
        """ + make_row + """
        switch rows[0] { case .custom(let make): return make }
    }
}
"""
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory) / "HomeActions.swift"
            source.write_text(harness, encoding="utf-8")
            binary = source.with_suffix("")
            subprocess.run(["swiftc", "-swift-version", "5", "-warnings-as-errors", "-parse-as-library",
                            APP / "Core/Models/PortalModels.swift", APP / "Core/Models/NativeCampusService.swift",
                            APP / "Core/Support/JSONHelpers.swift", APP / "App/Navigation.swift", source,
                            "-o", binary], check=True)
            subprocess.run([binary], check=True, timeout=20)

    def test_table_does_not_snapshot_a_navigation_transition_or_nonanimated_update(self):
        check = LIST.split("let shouldAnimate =", 1)[1].split("if shouldAnimate", 1)[0]
        for guard in ("UIView.areAnimationsEnabled", "transitionCoordinator == nil",
                      "viewIfLoaded?.window != nil", "!UIAccessibility.isReduceMotionEnabled"):
            self.assertIn(guard, check)

    def test_reused_hosts_reset_background_before_a_same_child_early_return(self):
        mount = LIST.split("func mount(_ child:", 1)[1].split("if hosted === child", 1)[0]
        plain, grouped = mount.split("} else {", 1)
        self.assertIn("UIBackgroundConfiguration.clear()", plain)
        self.assertIn("backgroundConfiguration = defaultBackgroundConfiguration()", grouped)
        self.assertIn("separatorInset = .zero", grouped)

    def test_title_and_accessibility_share_the_official_portal_action(self):
        title = HOME.split("let titleLabel = UILabel()", 1)[1].split("navigationItem.titleView =", 1)[0]
        self.assertIn("doubleTap.numberOfTapsRequired = 2", title)
        self.assertIn("titleLabel.addGestureRecognizer(doubleTap)", title)
        self.assertIn("#selector(titleDoubleTapped)", title)
        self.assertIn("URL(string: CampusPortalOrigin.base)", HOME)
        self.assertIn("open(.web(repo.ecodeEntryURL))", HOME)
        self.assertIn("self?.open(.ecode)", HOME)

    def test_learning_filters_fit_inside_the_safe_width_and_can_collapse(self):
        outer = LEARNING.split("let stack = UIStackView(arrangedSubviews: [filters, list.view])", 1)[1].split("list.didMove", 1)[0]
        self.assertIn("stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor)", outer)
        self.assertIn("stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor)", outer)
        self.assertIn("platformScroll.isHidden = section == .grades", LEARNING)
        self.assertNotIn("platformScroll.clipsToBounds = false", LEARNING)
        self.assertNotIn("platformScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 42)", LEARNING)
        self.assertIn("platformHeight.priority = UILayoutPriority(999)", LEARNING)

    def test_credits_keep_the_heart_and_prompt_attached(self):
        self.assertIn('prompt.text = "喜欢我的项目吗"', PROFILE)
        self.assertIn("header.insertArrangedSubview(prompt, at: 1)", PROFILE)
        self.assertIn("heartbeat.onReveal = { [weak self] in self?.showCredits(true) }", PROFILE)
        toggle = PROFILE.split("private func showCredits(", 1)[1].split("private func openWebLogin", 1)[0]
        self.assertLess(toggle.index("if !visible { heartbeatExperience?.stop() }"), toggle.index("showingCredits = visible"))
        self.assertLess(toggle.index("render(sections)"), toggle.index("tableView.setContentOffset"))
        self.assertNotIn("heartbeat.removeFromSuperview", toggle)
        self.assertIn("config.subtitleLineBreakMode = .byWordWrapping", PROFILE)

    def test_profile_badges_refresh_for_the_current_appearance(self):
        profile = PROFILE.split("private final class ProfileSettingsController", 1)[0]
        self.assertEqual(profile.count("iconTint:"), 1)
        self.assertIn("iconTint: AppTheme.interactiveTint", profile)
        self.assertIn("[UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]", profile)
        self.assertIn("reconfigureRows(at:", profile)


if __name__ == "__main__":
    unittest.main()
