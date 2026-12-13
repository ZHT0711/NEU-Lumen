"""Exercises the app's actual Foundation-only navigation contracts; no simulator claims."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "NEU-Lumen"


class AppRoutingTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swiftc"), "requires Swift/Foundation")
    def test_routing_from_scene_to_feature(self):
        with tempfile.TemporaryDirectory() as temporary:
            binary = Path(temporary) / "routing"
            sources = [APP / s for s in ["App/Routing/AppTab.swift", "App/Routing/CampusActivityRoute.swift",
                "Core/Models/AssignmentTarget.swift", "Core/Models/PortalModels.swift", "Core/Models/NativeCampusService.swift", "Core/Support/JSONHelpers.swift"]]
            subprocess.run([shutil.which("swiftc"), "-swift-version", "5", "-warnings-as-errors",
                            *sources, ROOT / "Tests/AppRouting/main.swift", "-o", binary], check=True)
            subprocess.run([binary], check=True, timeout=30)


if __name__ == "__main__":
    unittest.main()
