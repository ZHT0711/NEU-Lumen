"""Linux-only source regressions for the home card route and opt-in recharge.

These checks do not compile Swift, run an iOS UI, contact the school, or pay.
Run: python3 scripts/test_home_card_entry.py -v
"""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
HOME = (ROOT / "NEU-Lumen/Features/Home/HomeView.swift").read_text(encoding="utf-8")
NAVIGATION = (ROOT / "NEU-Lumen/App/CampusHostedNavigation.swift").read_text(encoding="utf-8")
CARD = (ROOT / "NEU-Lumen/Features/Card/CardView.swift").read_text(encoding="utf-8")


def block(source, marker):
    """Extract a balanced Swift block, ignoring quoted text and comments."""
    start = source.index("{", source.index(marker))
    masked = re.sub(r'//[^\n]*|/\*[\s\S]*?\*/|"(?:\\.|[^"\\])*"',
                    lambda match: " " * len(match.group()), source)
    depth = 0
    for index in range(start, len(source)):
        if masked[index] == "{":
            depth += 1
        elif masked[index] == "}":
            depth -= 1
            if depth == 0:
                return source[start + 1:index]
    raise AssertionError("Unbalanced Swift block: " + marker)


class HomeCardEntryTests(unittest.TestCase):
    def test_home_tile_opens_native_card_not_recharge(self):
        tile = block(HOME, "private var cardEntrySection:")
        action = block(tile, "action: {")
        self.assertIn("self?.open(.card)", action)
        self.assertNotIn("CampusPaymentEntry.cardRecharge", HOME)
        self.assertNotIn(".web(", tile)
        self.assertIn('.text("校园卡", detail: cardEntrySubtitle', tile)
        self.assertIn('identifier: "home.card"', tile)

    def test_native_card_destination_remains_available(self):
        self.assertRegex(NAVIGATION, r"case \.card:\s*pushViewController\(CampusCardController\(")
        self.assertIn("CampusHomeController: CampusListController", HOME)
        self.assertIn("CampusNavigationController", HOME)

    def test_home_summary_describes_the_original_overview(self):
        subtitle = block(HOME, "private var cardEntrySubtitle:")
        self.assertIn("余额 · 流水 · 网费 · 电费", subtitle)
        self.assertIn("repo.cardBalance", subtitle)
        self.assertIn("repo.netInfo", subtitle)
        self.assertIn('parts.joined(separator: " · ")', subtitle)
        self.assertNotIn("充值", subtitle)
        # Flow metadata is not a prerequisite for showing a known net balance.
        self.assertNotIn("net.flowFromPortal", subtitle)
        self.assertIn("case .loading:", subtitle)

    def test_recharge_is_an_independent_explicit_control(self):
        body = block(CARD, "private func makeSections()")
        self.assertIn("[balanceCard, rechargeEntry]", body)
        self.assertLess(body.index("rechargeEntry"), body.index("billsSection"))
        entry = block(CARD, "private var rechargeEntry:")
        self.assertIn('style.title = "校园卡充值"', entry)
        self.assertIn("self?.openRecharge()", entry)
        self.assertIn("for: .primaryActionTriggered", entry)
        self.assertIn("greaterThanOrEqualToConstant: 44", entry)
        self.assertIn('button.accessibilityIdentifier = "card.recharge"', entry)
        self.assertIn("button.accessibilityHint", entry)
        self.assertNotIn("openRecharge", block(CARD, "private var balanceCard:"))

    def test_recharge_sheet_reuses_the_payment_browser(self):
        route = block(CARD, "private func openRecharge()")
        self.assertIn("openBrowser(.init(url: CampusPaymentEntry.cardRecharge, nativeService: .payment))", route)
        self.assertNotIn("cardMode:", route)
        self.assertNotIn("cardQuery:", route)
        browser = block(CARD, "private func openBrowser(")
        self.assertIn("PortalBrowserController.navigation(request: request", browser)
        self.assertIn("present(browser, animated: true)", browser)
        self.assertEqual(CARD.count("CampusPaymentEntry.cardRecharge"), 1)

    def test_recharge_does_not_create_or_submit_a_payment(self):
        self.assertEqual(CARD.count("self?.openRecharge()"), 1)
        entry = block(CARD, "private var rechargeEntry:")
        route = block(CARD, "private func openRecharge()")
        for source in (entry, route):
            self.assertNotRegex(source, r"URLSession|WKWebView|evaluateJavaScript|\.submit\(|\.click\(|httpMethod|URL\(string:")
        self.assertNotIn("https://pay.neu.edu.cn", HOME + CARD)
        refresh = block(CARD, "private func refresh(")
        self.assertNotIn("openRecharge", refresh)
        self.assertNotIn("CampusPaymentEntry.cardRecharge", refresh)

    def test_all_original_overview_sections_and_queries_remain(self):
        body = block(CARD, "private func makeSections()")
        sections = ["balanceCard", "billsSection", "querySection", "netSection", "electricSection"]
        positions = [body.index(section) for section in sections]
        self.assertEqual(positions, sorted(positions))
        balance = block(CARD, "private var balanceCard:")
        for token in ("repo.cardBalance", "balance?.subsidy", "balance?.status", "repo.cardState"):
            self.assertIn(token, balance)
        bills = block(CARD, "private var billsSection:")
        for token in ("repo.daySpends()", "CardSpendingChart(spends: spends)", "repo.cardBills.map",
                      "repo.billTruncated", "repo.billsWarning", "repo.billsUpdatedAt"):
            self.assertIn(token, bills)
        month = block(CARD, "private func monthToolbar(")
        self.assertIn("repo.shiftBillsMonth(-1)", month)
        self.assertIn("repo.shiftBillsMonth(1)", month)
        self.assertNotIn("cardBills.prefix(", bills)
        queries = block(CARD, "private var querySection:")
        for title in ("存款信息查询", "补助信息查询", "圈存信息查询", "取款信息查询",
                      "消费信息查询", "交易汇总信息", "捡到卡信息"):
            self.assertIn(title, queries)
        self.assertIn("openCardWeb(query: title)", queries)
        self.assertIn("cardMode: true, cardQuery: query", CARD)

    def test_electricity_room_binding_and_net_data_are_preserved(self):
        electric = block(CARD, "private var electricSection:")
        for token in ("repo.electricRoomCode", "repo.loadElectric(force: true)", "info.unbound", "info.remainKwh", "info.lastReadAt"):
            self.assertIn(token, electric)
        self.assertIn('openElectricityPayment()', electric)
        room = block(CARD, "private func editRoom()")
        for token in ("field.text = repo.electricRoomCode", "ElectricRoomKey.isValid(roomDraft)",
                      "self.environment.session.requestEpoch == expectedEpoch", "repo.electricRoomCode = roomDraft",
                      "repo.loadElectric(force: true)", 'UIAlertAction(title: "取消", style: .cancel)'):
            self.assertIn(token, room)
        route = block(CARD, "private func openElectricityPayment()")
        self.assertIn("openBrowser(.init(url: CampusPaymentEntry.electricity, nativeService: .payment))", route)
        net = block(CARD, "private var netSection:")
        for token in ("repo.netInfo", "$0.balance", "net?.usedFlowText", "net?.monthTimes", "repo.loadNetInfo(force: true)"):
            self.assertIn(token, net)

    def test_account_refresh_and_cached_data_provenance_remain(self):
        observe = block(CARD, "private func observe()")
        for token in ("environment.session.requestEpoch", "load(force: false)", "self?.refresh(force: true)"):
            self.assertIn(token, observe)
        refresh = block(CARD, "private func refresh(")
        for token in ("repo.ensureLoadedForCurrentUser()", "repo.loadCardOverview(force: force)",
                      "repo.loadBills(year: repo.billsYear, month: repo.billsMonth, force: force)"):
            self.assertIn(token, refresh)
        for prefix in ("card", "bills", "net", "electric"):
            self.assertIn(f"repo.{prefix}Warning", CARD)
            self.assertIn(f"repo.{prefix}UpdatedAt", CARD)


if __name__ == "__main__":
    unittest.main()
