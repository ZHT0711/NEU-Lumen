"""Exercise the WebKit payload boundary and saved CG reports with the production Swift model."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class CGAssignmentTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which('swiftc'), 'Swift compiler is unavailable')
    def test_partial_and_failed_reports(self):
        with tempfile.TemporaryDirectory(prefix='lumen-cg-') as directory:
            executable = Path(directory) / 'cg-reports'
            core = ROOT / 'NEU-Lumen/Core'
            # Use the actual assignment summary without importing the rest of the app.
            activity = (core / 'Models/LiveActivityData.swift').read_text(encoding='utf-8')
            assignments = activity[activity.index('struct LiveActivityAssignments {'):activity.index('struct LiveActivityAcademic {')]
            learning = (core / 'Models/LearningAssignments.swift').read_text(encoding='utf-8')
            source = Path(directory) / 'Summary.swift'
            source.write_text('#if canImport(FoundationNetworking)\nimport FoundationNetworking\n#endif\n'
                              + learning + '\n' + assignments, encoding='utf-8')
            subprocess.run(['swiftc', '-swift-version', '5', '-warnings-as-errors',
                            core / 'Networking/NetworkError.swift', core / 'Support/LoadState.swift',
                            core / 'Models/CGAssignments.swift', core / 'Models/AssignmentTarget.swift', source,
                            ROOT / 'Tests/Learning/CGAssignments/main.swift',
                            '-o', executable], check=True)
            subprocess.run([executable], check=True, timeout=30)


if __name__ == '__main__':
    unittest.main()
