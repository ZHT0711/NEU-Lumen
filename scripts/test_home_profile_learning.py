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


class HomeProfileLearningTests(unittest.TestCase):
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
