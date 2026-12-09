"""Source contracts for daily navigation feedback; no physical haptics or UI execution implied."""
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[1] / 'NEU-Lumen'
SERVICES = ROOT / 'Features' / 'Services'


def between(source, start, end):
    return source.split(start, 1)[1].split(end, 1)[0]


class DailyNavigationFeedback(unittest.TestCase):
    def test_tab_requires_an_actual_user_selection(self):
        tab = (ROOT / 'App/MainTabView.swift').read_text()
        select = between(tab, 'didSelect viewController:', 'private func scrollToTop')
        self.assertLess(select.index('guard navigation.selection !='), select.index('selectionFeedback?.selectionChanged()'))
        self.assertEqual(tab.count('selectionFeedback?.selectionChanged()'), 1)

    def test_scrubbing_has_one_owner_even_on_ios_17_0(self):
        host = (SERVICES / 'NativeServicesCarousel.swift').read_text()
        control = (SERVICES / 'NativeServiceScrubber.swift').read_text()
        self.assertNotIn('.sensoryFeedback', host)
        drag = between(control, 'case .changed:', 'case .ended:')
        self.assertLess(drag.index('guard previewIndex != index'), drag.index('selectionFeedback?.selectionChanged()'))
        commit = between(control, 'private func commit(', 'private func render(')
        self.assertIn('index != selectedIndex else { return }', commit)
        self.assertIn('if previewIndex != index { selectionFeedback?.selectionChanged() }', commit)
        for path in (between(control, 'func updateSelection(', '@objc private func openPicker'),
                     between(control, 'private func clearPreview()', 'private func commit('),
                     between(control, 'private func openPicker()', '@objc private func handleHold')):
            self.assertNotIn('Feedback', path)
        self.assertIn('accessibilityIncrement() { commit(', control)
        self.assertIn('accessibilityDecrement() { commit(', control)
        self.assertIn('case .cancelled, .failed:\n            clearPreview()', control)

    def test_plain_navigation_and_data_loading_are_silent(self):
        home = (ROOT / 'Features/Home/HomeView.swift').read_text()
        self.assertEqual(home.count('.selectionChanged()'), 1)
        menu = between(home, 'let sizes =', 'let menu =')
        self.assertLess(menu.index('!= option else { return }'), menu.index('.selectionChanged()'))
        directory = (SERVICES / 'ServicesView.swift').read_text()
        for path in (between(directory, 'private func observe()', 'private func toggleFavoritesFilter()'),
                     between(directory, 'private func activate(_ item:', 'contextMenuConfigurationForItemsAt')):
            self.assertNotIn('selectionChanged()', path)
        self.assertEqual(directory.count('self?.toggleFavoritesFilter()'), 2)
        category = between(directory, 'private func chooseCategory(', 'private func setDirectory')
        self.assertLess(category.index('guard category != next'), category.index('.selectionChanged()'))

    def test_panel_reselection_and_accessibility_share_the_same_decision(self):
        panel = (SERVICES / 'NativeServiceSwitcherPanel.swift').read_text()
        choose = between(panel, 'private func chooseService(', 'private static func makeLayout')
        self.assertIn('if service != selectedService {', choose)
        self.assertLess(choose.index('selectedService = service'), choose.index('.selectionChanged()'))
        self.assertNotIn('reloadData()', choose)
        self.assertNotIn('updateSelection(service)', choose)
        self.assertIn('self?.chooseService(service)', panel)
        self.assertIn('chooseService(services[indexPath.item])', panel)
        self.assertEqual(panel.count('.selectionChanged()'), 1)


if __name__ == '__main__':
    unittest.main()
