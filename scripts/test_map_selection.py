"""Run the map controllers' actual callbacks offline with suspended requests and recording controls."""
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SERVICES = ROOT / "NEU-Lumen/Features/Services"
FIXTURES = ROOT / "Tests/MapSelection"


def between(source, start, end):
    pos = source.index(start)
    return source[pos:source.index(end, pos)]


def after(source, start, end):
    return between(source, start, end)[len(start):]


def swift_source():
    page = (SERVICES / "CampusModelPage.swift").read_text(encoding="utf-8")
    page = between(page, "struct CampusModelPage:", "private struct IndoorModelPage:")
    choices = page[page.index("@ViewBuilder private var choices:"):]
    native = (SERVICES / "NativeCampusMapView.swift").read_text(encoding="utf-8")
    code = (FIXTURES / "Controls.swift").read_text(encoding="utf-8")
    code += "\nextension Store {\n" + between(native, "    func cancel()", "    func search(campus:") + "}\n"
    code += "extension MapPage {\n"
    code += between(native, "    func setActive(", "    private func loadEntrances()")
    code += between(native, "    func searchBarSearchButtonClicked", "    private func buildContent()")
    code += between(native, "    private func refreshAnnotations(", "    func mapView(_ mapView: MKMapView, viewFor")
    code += between(native, "    func mapView(_ mapView: MKMapView, didSelect", "\n}")
    code += "\n    func bindSwitch() {\n" + between(native, "        campusSwitch.onSelect =", "\n\n        address.text") + "    }\n}\n"
    code += "@MainActor struct Site {\n"
    code += between(page, "    @State private var campus:", "    private let models:")
    code += "    let pause = Pause()\n    func resolveMap() async { await pause.stop() }\n"
    code += "    init(_ all: [CampusEntranceMapPlace]) { entries = all; campus = .nanhu; selected = nil; walkingID = nil }\n"
    code += between(page, "    private var local:", "    var body:")
    code += "    func pick(_ keys: [String]) {" + after(page, ")) { keys in", "\n                            }") + "\n    }\n"
    code += "    func change(_ next: Campus) { campus = next; " + after(page, ".onChange(of: campus) { _, _ in ", " }\n") + " }\n"
    code += "    func leave() { " + after(page, ".onDisappear { ", " }\n") + " }\n"
    code += "    func confirm(_ place: CampusEntranceMapPlace) { " + after(page, "Button(place.building.name) { ", " }\n") + " }\n"
    for name, label in [("menu(_ place: CampusEntranceMapPlace)", "Button(place.building.name)"),
                        ("gate(_ gate: CampusEntranceMapPlace)", '?? "入口")'),
                        ("panorama()", 'Button("全景")'), ("allDoors()", 'Button("全校区")'),
                        ("request(_ entry: CampusEntranceMapPlace)", "Button")]:
        code += "    func " + name + " { " + after(choices, label + " { ", " }") + " }\n"
    code += "    var disabled: Bool { " + after(choices, ".disabled(", ")") + " }\n"
    code += "    func walk() -> () async -> Void { " + after(page, ".task(id: walkingID) ", "\n        }\n") + "\n    }\n}\n"
    return code + (FIXTURES / "Selection.swift").read_text(encoding="utf-8")


class MapSelectionTests(unittest.TestCase):
    def test_selection_and_cancellation_order(self):
        with tempfile.TemporaryDirectory() as temp:
            src = Path(temp) / "Selection.swift"
            src.write_text(swift_source(), encoding="utf-8")
            binary = src.with_suffix("")
            subprocess.run(["swiftc", "-swift-version", "5", "-warnings-as-errors", "-parse-as-library",
                            src, "-o", binary], check=True)
            result = subprocess.run([binary], capture_output=True, encoding="utf-8", timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("PASS", result.stdout)
            print(result.stdout.strip())


if __name__ == "__main__":
    unittest.main()
