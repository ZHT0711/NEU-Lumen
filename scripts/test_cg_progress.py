"""Run the production CG list builder with synthetic reports and no UIKit runtime."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / 'NEU-Lumen'


class CGProgressTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which('swiftc'), 'Swift compiler is unavailable')
    def test_current_history_and_cached_rows(self):
        page = (APP / 'Components/CampusListPage.swift').read_text(encoding='utf-8')
        rows = page[page.index('@MainActor\nstruct CampusListSection'):page.index('    static func toggle(')] + '}\n'
        view = (APP / 'Features/Grades/CGAssignmentsView.swift').read_text(encoding='utf-8')
        with tempfile.TemporaryDirectory(prefix='lumen-cg-progress-') as temporary:
            source = Path(temporary) / 'Rows.swift'
            source.write_text(rows + view.replace('import UIKit\n', ''), encoding='utf-8')
            binary = Path(temporary) / 'cg-progress'
            subprocess.run(['swiftc', '-swift-version', '5', '-warnings-as-errors', '-parse-as-library',
                            APP / 'Core/Networking/NetworkError.swift', APP / 'Core/Support/LoadState.swift',
                            APP / 'Core/Models/CGAssignments.swift', source,
                            ROOT / 'Tests/Learning/CGProgress/main.swift', '-o', binary], check=True)
            subprocess.run([binary], check=True, timeout=30)


if __name__ == '__main__':
    unittest.main()
