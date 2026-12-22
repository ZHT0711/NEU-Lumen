"""Append DEBUG/simulator-only probes to their original disposable Swift files."""
from pathlib import Path

GUARD = "DEBUG && targetEnvironment(simulator)"
FAIL_FAST = '#error("Disposable haptics validation requires DEBUG and an iOS simulator")'
GUARD_SUFFIX = "#else\n" + FAIL_FAST + "\n#endif\n"

APPENDS = {
    "ProfileAccess.swift": "NEU-Lumen/Features/Profile/ProfileView.swift",
    "OceanAccess.swift": "NEU-Lumen/Features/Profile/AquaCoreEasterEggView.swift",
    "ExperienceAccess.swift": "NEU-Lumen/Components/CampusHapticExperienceView.swift",
    "DialAccess.swift": "NEU-Lumen/Components/CampusMechanicalDialView.swift",
    "PlayerAccess.swift": "NEU-Lumen/Core/Services/CampusHapticPlayer.swift",
}


def inject(root: Path, destination: Path):
    root, destination = root.resolve(), destination.resolve()
    if destination == root or root in destination.parents or destination in root.parents:
        raise RuntimeError("Haptics probes require a disposable copy outside the repository")
    fixtures = root / "Tests/Haptics"
    # Validate every input before writing any probe: a missing/stripped guard must
    # fail closed rather than producing a partially guarded disposable app.
    sources = {}
    for source in (*APPENDS, "HapticsUIKitValidation.swift"):
        raw = (fixtures / source).read_bytes()
        # Normalize only for guard validation. The simulator copy must contain
        # the exact probe bytes checked out by Git, including Windows newlines.
        text = raw.decode("utf-8").replace("\r\n", "\n")
        directives = [line.strip() for line in text.splitlines()
                      if line.lstrip().startswith(("#if ", "#elseif ", "#else", "#endif", "#error("))]
        expected = ["#if " + GUARD, "#else", FAIL_FAST, "#endif"]
        if (not text.startswith("#if " + GUARD + "\n") or not text.endswith(GUARD_SUFFIX)
                or directives != expected):
            raise RuntimeError(f"Haptics fixture must require DEBUG and simulator: {source}")
        sources[source] = raw
    pending = []
    for source, relative in APPENDS.items():
        target = destination / relative
        original = target.read_bytes()
        marker = b"// DISPOSABLE HAPTICS UI VALIDATION ONLY"
        if marker in original:
            raise RuntimeError(f"Haptics probes already installed in {relative}")
        pending.append((target, original + b"\n" + marker + b"\n" + sources[source]))
    for target, contents in pending:
        target.write_bytes(contents)
    (destination / "NEU-Lumen/App/HapticsUIKitValidation.swift").write_bytes(sources["HapticsUIKitValidation.swift"])
