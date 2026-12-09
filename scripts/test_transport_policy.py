"""Static release contracts. Runtime cookie and route checks also run in the native mock suites."""
from pathlib import Path
import json
import plistlib
import re
import unittest

ROOT = Path(__file__).resolve().parents[1] / "NEU-Lumen"


class TransportPolicyTests(unittest.TestCase):
    def test_native_card_transport_has_no_http_exception(self):
        ats = plistlib.loads((ROOT / "Info.plist").read_bytes()).get("NSAppTransportSecurity", {})
        self.assertFalse(ats.get("NSAllowsArbitraryLoads", False))
        self.assertFalse(ats.get("NSExceptionDomains", {}).get("ecard.neu.edu.cn", {})
                         .get("NSExceptionAllowsInsecureHTTPLoads", False))

    def test_sensitive_submissions_disable_preserved_body_redirects(self):
        portal = (ROOT / "Core/Networking/PortalClient.swift").read_text()
        for func in ("func login(username", "func requestSecondAuthSMS(", "func submitSecondAuth("):
            body = portal.split(func, 1)[1].split("\n    }", 1)[0]
            self.assertIn("], allowPostRedirects: false)", body)

    def test_web_card_queries_reject_redirects(self):
        bridge = (ROOT / "Core/Services/CardWebBridge.swift").read_text()
        self.assertIn("guard isCardPage(view.url), isCardPage(url)", bridge)
        self.assertIn("redirect: 'error'", bridge)
        self.assertIn("form.action = destination", bridge)

    def test_hidden_card_view_pins_its_network_destinations_before_loading(self):
        bridge = (ROOT / "Core/Services/CardWebBridge.swift").read_text()
        install = bridge.index("try await protectCardRequests(in: view)")
        self.assertLess(install, bridge.index("_ = try await navigate(entry)"))
        policy = bridge.split('let rules = #"""', 1)[1].split('"""#', 1)[0]
        rules = json.loads(policy)
        def allowed(url):
            state = True
            for rule in rules:
                if re.search(rule["trigger"]["url-filter"], url):
                    state = rule["action"]["type"] == "ignore-previous-rules"
            return state
        self.assertTrue(allowed("https://webvpn.neu.edu.cn/"))
        self.assertTrue(allowed("https://pass.neu.edu.cn/"))
        self.assertFalse(allowed("http://ecard.neu.edu.cn/"))
        self.assertFalse(allowed("https://example.org/"))


if __name__ == "__main__":
    unittest.main()
