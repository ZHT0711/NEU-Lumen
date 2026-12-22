"""Offline Swift regressions for indoor and cross-building selection and task ordering."""
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / 'NEU-Lumen'
SWIFTC = shutil.which('swiftc')


def between(source, start, end):
    index = source.index(start)
    return source[index:source.index(end, index)]


def swift_source():
    def view(name):
        return (APP / 'Features/Services' / (name + '.swift')).read_text(encoding='utf-8')

    indoor = view('IndoorNavigationView')
    journey = view('CampusJourneyView')
    picker = view('JourneyDoorPicker')
    policy = (APP / 'Core/Models/CampusIntelligence.swift').read_text(encoding='utf-8')
    fixture = (ROOT / 'Tests/IndoorNavigation/Selection.swift').read_text(encoding='utf-8')
    # Keep the real stores, Observation callbacks, debounce and async completion checks.
    # Replace only the platform boundaries (bundle, preferences, door locations and clients).
    stores = between(indoor, '@MainActor @Observable', 'struct IndoorNavigationView:')
    stores += between(journey, '@MainActor @Observable', '    func setDoor(')
    stores += between(journey, '    func swap()', '    func openMaps()') + '}\n'
    stores = (stores.replace('UserDefaults', 'Preferences')
              .replace('try IndoorCatalog.bundled()', 'try Fixtures.catalog()')
              .replace('try CampusEntranceCatalog.bundled(catalog: loaded)', 'try Fixtures.entrances(loaded)'))
    controller = (between(journey, '    private func observe()', '    private func updateDigest()') +
                  between(journey, '    private func plan()', '    private func makeSections()'))
    rooms = between(indoor, '    private func render()', '    private func updateFloorMenu()')
    search = (between(picker, '    func searchBarSearchButtonClicked(', '    @objc private func mapTapped(') +
              between(picker, '    private func startSearch()', '            if region == nil {') +
              between(picker, '            let query = MKLocalSearch.Request();', '\n}'))
    return (fixture.replace('// STORES', stores)
            .replace('// OBSERVE_AND_PLAN', controller)
            .replace('// RENDER_ROOMS', rooms)
            .replace('// SEARCH_DOOR', search)
            + '\n' + policy[policy.index('enum CampusWalkingRoutePolicy {'):])


class JourneySelectionTests(unittest.TestCase):
    @unittest.skipUnless(SWIFTC, 'Swift compiler unavailable')
    def test_offline_navigation_sequences(self):
        with tempfile.TemporaryDirectory(prefix='journey-selection-') as directory:
            work = Path(directory)
            # Use the real names, room numbers and gate IDs, without any map or user data.
            catalog = json.loads((APP / 'Resources/PathlyCatalog.json').read_text(encoding='utf-8'))
            for building in catalog['buildings']:
                building['maps'] = {}
            (work / 'rooms.json').write_text(json.dumps(catalog), encoding='utf-8')
            source = work / 'Selection.swift'
            source.write_text(swift_source(), encoding='utf-8')
            binary = work / ('selection.exe' if sys.platform == 'win32' else 'selection')
            for command in ([SWIFTC, '-parse-as-library', '-swift-version', '5', '-warnings-as-errors',
                             str(APP / 'Core/Models/IndoorNavigation.swift'), str(source), '-o', str(binary)],
                            [str(binary)]):
                result = subprocess.run(command, cwd=work, capture_output=True, text=True,
                                        encoding='utf-8', errors='replace', timeout=90)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn('PASS:', result.stdout)
            print(result.stdout.strip())


if __name__ == '__main__':
    unittest.main()
