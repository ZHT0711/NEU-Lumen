"""Regression fixtures for the PR-only source boundary check (not iOS behavior tests)."""
import tempfile
import unittest
from pathlib import Path
from check import APP, WIDGET, SHARED_SOURCES, compare, inventory, layer, ledger_growth, observations, project_contracts, scan


def app(path):
    return APP + '/' + path


ROUTES = app('App/Routing/Route.swift')
MODEL = app('Core/Models/Report.swift')
WIRE = app('App/Composition/Assembly.swift')
NET = app('Core/Networking/ReportClient.swift')
PORT = app('Core/Services/Reporting.swift')
UI = app('Features/Reports/ReportsPage.swift')
OTHER = app('Features/Home/HomePage.swift')
WEXT = WIDGET + '/Widget.swift'


class Boundaries(unittest.TestCase):
    def setUp(self):
        self.files = {
            MODEL: 'struct Report {}',
            ROUTES: 'import Foundation\nenum Route { case report(Report) }',
            NET: 'final class ReportClient { static let shared = ReportClient() }',
            PORT: 'protocol Reporting {}\nfinal class ReportService: Reporting { let client: ReportClient }',
            UI: 'struct ReportsPage { let access: any Reporting }',
            OTHER: 'struct HomePage { let page: Route }',
            WIRE: 'struct ReportBinding { func build(_ access: Reporting) -> ReportsPage { ReportsPage(access: access) } }',
            WEXT: 'import WidgetKit\nstruct WidgetEntry {}',
        }

    def edges(self, path, extra):
        files = dict(self.files)
        files[path] = files.get(path, '') + '\n' + extra
        return observations(scan(files)).get(path, {})

    def test_typed_feature_and_composition(self):
        self.assertEqual(scan(self.files), {})

    def test_no_core_upward_or_io_in_policy(self):
        self.assertEqual(self.edges(ROUTES, 'import class UIKit.UIView\nlet x=Data(contentsOf: file)'),
                         {'pure-import: UIKit': 1, 'pure-file-read: Data(contentsOf:)': 1})
        self.assertEqual(self.edges(MODEL, 'let x: ReportsPage; let y: ReportClient'),
                         {'core-to-presentation: ReportsPage': 1, 'pure-outward: ReportClient': 1})
        self.assertIn('adapter-to-service: ReportService', self.edges(NET, 'let service: ReportService'))
        self.assertIn('core-to-presentation: ReportBinding', self.edges(PORT, 'let binding: ReportBinding'))

    def test_sibling_feature_and_feature_construction(self):
        self.assertEqual(self.edges(UI, 'import Home\nlet v: HomePage; let x = ReportClient.shared; let y = ReportClient()'),
                         {'sibling-import: Home': 1, 'sibling-feature: HomePage': 1,
                          'direct-singleton: ReportClient.shared': 1, 'construct-adapter: ReportClient': 1})
        self.assertIn('direct-system-io: UserDefaults', self.edges(UI, 'let d = UserDefaults.standard'))
        self.assertIn('ui-to-composition: ReportBinding', self.edges(UI, 'let b: ReportBinding'))
        self.files[WIRE] += '\nfinal class AppEnvironment {}'
        self.assertIn('duplicate-state-owner: AppEnvironment', self.edges(UI, 'let second = AppEnvironment()'))

    def test_source_text_and_nested_names_are_not_module_dependencies(self):
        self.files[OTHER] += '\nprivate final class Secret {}\nenum Nest { struct Inner {} }'
        harmless = '''/* HomePage /* nested */ ReportClient.shared */ // ReportClient()
let text = #"private UserDefaults \\(HomePage())"#; let script = """\nReportClient()\n"""
let v: Secret; let w: Inner'''
        self.assertEqual(self.edges(UI, harmless), {})
        interpolated = r'let title = #"raw: \#(HomePage())"#; let s = "\(ReportClient.shared)"'
        self.assertEqual(self.edges(UI, interpolated),
                         {'sibling-feature: HomePage': 1, 'direct-singleton: ReportClient.shared': 1})

    def test_shared_contracts_only(self):
        self.files[next(iter(sorted(SHARED_SOURCES)))] = 'enum SharedSnapshot {}'
        self.assertEqual(self.edges(WEXT, 'let x: SharedSnapshot'), {})
        self.assertIn('widget-nonshared-type: Report', self.edges(WEXT, 'let x: Report'))
        self.assertIn('app-to-widget: WidgetEntry', self.edges(UI, 'let v: WidgetEntry'))

    def test_match_exact_debt_never_file_or_directory_wide(self):
        debt = {'a.swift': {'sibling-feature: HomePage': 1}}
        self.assertFalse(compare(debt, debt))
        self.assertTrue(compare({'a.swift': {'sibling-feature: HomePage': 2}}, debt))
        self.assertTrue(compare({'other.swift': debt['a.swift']}, debt))
        self.assertTrue(compare({'a.swift': {'sibling-feature: NewPage': 1}}, debt))
        self.assertIn('stale exception', compare({}, debt)[0])
        self.assertFalse(ledger_growth({}, debt))
        self.assertTrue(ledger_growth({'b.swift': debt['a.swift']}, debt))
        self.assertTrue(ledger_growth({'a.swift': {'sibling-feature: HomePage': 2}}, debt))

    def test_inventory_and_project_edges(self):
        with self.assertRaises(ValueError):
            layer(app('Core/Junk/X.swift'))
        with self.assertRaises(ValueError):
            layer(app('Features/Page.swift'))
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            for name, src in self.files.items():
                p = root / name
                p.parent.mkdir(parents=True, exist_ok=True)
                p.write_text(src)
            self.assertEqual(inventory(root), self.files)
            project = root / (APP + '.xcodeproj/project.pbxproj')
            project.parent.mkdir()
            source = '\n'.join('path = "../' + p + '";' for p in sorted(SHARED_SOURCES))
            project.write_text(source)
            self.assertEqual(project_contracts(root), [])
            project.write_text(source + '\npath = "../' + UI + '";')
            self.assertTrue(project_contracts(root))


if __name__ == '__main__':
    unittest.main()
