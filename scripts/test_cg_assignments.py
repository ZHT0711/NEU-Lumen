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
            subprocess.run(['swiftc', '-swift-version', '5', '-warnings-as-errors',
                            ROOT / 'NEU-Lumen/Core/Networking/NetworkError.swift',
                            ROOT / 'NEU-Lumen/Core/Models/CGAssignments.swift',
                            ROOT / 'Tests/Learning/CGAssignments/main.swift',
                            '-o', executable], check=True)
            subprocess.run([executable], check=True, timeout=30)


if __name__ == '__main__':
    unittest.main()
