"""Native payment cache behavior; never contacts a school or creates an order."""
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class PaymentUXTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which('swiftc'), 'Swift compiler is unavailable')
    def test_native_drafts_and_bill_presentation(self):
        with tempfile.TemporaryDirectory() as directory:
            executable = Path(directory) / 'payment-tests'
            files = ['NEU-Lumen/Core/Support/JSONHelpers.swift',
                     'NEU-Lumen/Core/Models/NativeServiceDocument.swift',
                     'NEU-Lumen/Core/Models/NativeFormDraftCache.swift',
                     'NEU-Lumen/Core/Models/CardModels.swift',
                     'NEU-Lumen/Core/Models/NativePaymentPresentation.swift',
                     'NEU-Lumen/Core/Services/NativePaymentReading.swift',
                     'NEU-Lumen/App/Composition/PaymentReadingBinding.swift',
                     'Tests/Payment/main.swift']
            result = subprocess.run(['swiftc', '-swift-version', '5', *[str(ROOT / f) for f in files], '-o', str(executable)],
                                    capture_output=True, text=True, encoding='utf-8')
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertNotRegex(result.stdout + result.stderr, r'(?im)\bwarning:')
            result = subprocess.run([str(executable)], capture_output=True, text=True, encoding='utf-8')
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_checked_payment_reader_conformance_is_declared_with_its_owner(self):
        # NativePaymentReading inherits Sendable; the checked conformance belongs in the owner's file.
        repository = (ROOT / 'NEU-Lumen/Core/Services/PortalRepository.swift').read_text(encoding='utf-8')
        owner = re.search(r'\bclass\s+PortalRepository\s*:\s*Sendable\s*\{', repository)
        self.assertIsNotNone(owner, 'Keep the checked Sendable conformance with PortalRepository, not in a UI extension')
        binding = (ROOT / 'NEU-Lumen/App/Composition/PaymentReadingBinding.swift').read_text(encoding='utf-8')
        self.assertRegex(binding, r'\bextension\s+PortalRepository\s*:\s*NativePaymentReading\s*\{\s*\}')

    def test_real_controller_limits_reads_to_the_visible_session_and_segment(self):
        view = (ROOT / 'NEU-Lumen/Features/Services/NativeCampusPages.swift').read_text().split('@MainActor @Observable', 1)[0]
        self.assertIn('private var section = Section.account', view)
        selected = view.split('scope.onSelect =', 1)[1].split('room.placeholder', 1)[0]
        self.assertIn('self.section != section', selected)
        self.assertLess(selected.index('self.section = section'), selected.index('self.load()'))
        load = view.split('private func load()', 1)[1].split('private func render()', 1)[0]
        self.assertIn('loads[selected] == nil', load)
        self.assertIn('await selected.refresh(using: repo, force: force)', load)
        for guard in ('self.active', 'self.visible', 'self.section == selected', 'self.environment.session.requestEpoch == epoch'):
            self.assertIn(guard, load)
        self.assertNotIn('loadCardOverview', load)
        self.assertIn('refresh(selected, epoch: epoch, force: true)', view)
        sections = view.split('private func makeSections()', 1)[1].split('private var accountSections', 1)[0]
        self.assertLess(sections.index('guard repo.hasCurrentLiveActivityAccount'), sections.index('switch section'))
        self.assertIn('repo.hasCurrentLiveActivityAccount ? repo.electricRoomCode : ""', view)

    def test_statement_rejects_stale_owner_before_writing_or_falling_back(self):
        source = (ROOT / 'NEU-Lumen/Core/Services/PortalRepository.swift').read_text()
        bills = source.split('func loadBills(', 1)[1].split('func shiftBillsMonth(', 1)[0]
        self.assertLess(bills.index('let epoch = session.requestEpoch'), bills.index('await ensureLoadedForCurrentUser()'))
        self.assertLess(bills.index('context.epoch == epoch'), bills.index('billsYear = year'))
        attempt = bills.split('let result = try await withRecovery {', 1)[1]
        self.assertLess(attempt.index('requestID == self.billsRequestID'), attempt.index('if self.cardUsesWebKit'))
        fallback = bills.split('catch {', 1)[1].split('return statement', 1)[0]
        self.assertLess(fallback.index('self.isCurrent(context)'), fallback.index('let statement'))
        self.assertLess(fallback.rindex('self.isCurrent(context)'), fallback.index('self.cardUsesWebKit = true'))
        writes = bills.split('return statement', 1)[1]
        self.assertLess(writes.index('guard isCurrent(context), requestID == billsRequestID'), writes.index('billsCache[key] = result.bills'))
        self.assertIn('guard isCurrent(context), requestID == billsRequestID', writes.split('catch {', 1)[1])

    def test_network_recharge_uses_the_official_account_payment_page(self):
        entries = (ROOT / 'NEU-Lumen/Core/Models/NativeCampusService.swift').read_text(encoding='utf-8')
        self.assertIn('static let netRecharge = URL(string: "https://pay.neu.edu.cn/netdetails51247N005.html")!', entries)
        self.assertIn('[electricity, cardRecharge, netRecharge].first { $0 == url }', entries)
        view = (ROOT / 'NEU-Lumen/Features/Services/NativeCampusPages.swift').read_text(encoding='utf-8')
        network = view.split('var network: [CampusListRow]', 1)[1].split('        return [', 1)[0]
        self.assertIn('.text("充值网费", icon: "wifi", identifier: "payment.netRecharge"', network)
        self.assertIn('openPaymentURL(CampusPaymentEntry.netRecharge)', network)
        self.assertIn('打开学校网费支付页面，不使用宿舍房间码', network)
        self.assertLess(network.index('CampusPaymentEntry.netRecharge'), network.index('net.usageFacts'))
        for field in ('electricRoomCode', 'elecroomno', 'roomDraft', 'hasUnsavedRoom', '.electricity'):
            self.assertNotIn(field, network)
        self.assertIn('openPayment(path: "/openApplication")', view)
        self.assertIn('openPayment(path: "/orders.html")', view)

    def test_electricity_prefill_cannot_touch_network_or_card_recharge(self):
        browser = (ROOT / 'NEU-Lumen/Features/Web/PortalWebView.swift').read_text(encoding='utf-8')
        prefill = browser.split('func prefillElectricityRoom(', 1)[1].split('private func resumePaymentAfterLogin(', 1)[0]
        self.assertIn('CampusPaymentEntry.isElectricity(url) else { return }', prefill)
        self.assertIn('session.requestEpoch == downloadSessionEpoch', prefill)
        script = (ROOT / 'NEU-Lumen/Core/Models/ElectricityPaymentPrefill.swift').read_text(encoding='utf-8')
        self.assertIn("location.pathname!=='/openPayElecPagesDbdx51414E039.html'", script)
        self.assertNotIn('netdetails51247N005', script)
        negative = (ROOT / 'Tests/Learning/electricity-prefill.mjs').read_text(encoding='utf-8')
        for path in ('/netdetails51247N005.html', '/scardrecharge51264Z006.html'):
            self.assertIn("{pathname:'" + path + "'}", negative)

    def test_payment_resume_is_once_and_stays_in_the_live_account(self):
        source = (ROOT / 'NEU-Lumen/Features/Web/PortalWebView.swift').read_text(encoding='utf-8')
        resume = source.split('private func resumePaymentAfterLogin() async {', 1)[1].split('func webView(_ webView: WKWebView, didFailProvisionalNavigation', 1)[0]
        for guard in ('!Task.isCancelled', '!isClosed', '!webView.isLoading', '!paymentResumeAttempted',
                      'session.phase == .loggedIn', 'session.requestEpoch == downloadSessionEpoch',
                      'client.sessionGeneration == clientEpoch', 'NativeCampusService.payment.allowsNativeDocument(source)'):
            self.assertIn(guard, resume)
        # Anonymous / is a meta-refresh to the login page, not an authenticated landing.
        self.assertNotIn('"/"', resume)
        self.assertLess(resume.index('paymentResumeAttempted = true'), resume.index('webView.load(URLRequest(url: paymentResumeURL))'))
        for unsafe in ('httpBody', 'postForm', '.submit(', 'prefillElectricityRoom(', 'electricRoomCode'):
            self.assertNotIn(unsafe, resume)
        self.assertIn('await resumePaymentAfterLogin()', source)

    def test_payment_pages_remain_separate_and_clear_on_account_change(self):
        view = (ROOT / 'NEU-Lumen/Features/Services/NativeCampusPages.swift').read_text(encoding='utf-8').split('@MainActor @Observable', 1)[0]
        self.assertIn('if paymentBrowsers[url] == nil { paymentBrowsers[url] = PortalBrowser() }', view)
        self.assertIn('retainedBrowser: paymentBrowsers[url]', view)
        self.assertIn('let changed = owner != epoch', view)
        self.assertIn('for browser in paymentBrowsers.values { browser.close() }', view)
        self.assertIn('paymentBrowsers = [:]', view)
        self.assertIn('presentedViewController?.dismiss(animated: false)', view)

    def test_bill_refresh_never_mislabels_another_month(self):
        source = (ROOT / 'NEU-Lumen/Core/Services/PortalRepository.swift').read_text(encoding='utf-8')
        bills = source.split('func loadBills(', 1)[1].split('func shiftBillsMonth(', 1)[0]
        self.assertLess(bills.index('cardBills = billsCache[key] ?? []'), bills.index('billsState = .loading'))
        self.assertIn('billsUpdatedAt = billsDates[key]', bills)
        self.assertIn('billsWarning = "本次查询失败', bills)
        view = (ROOT / 'NEU-Lumen/Features/Services/NativeCampusPages.swift').read_text(encoding='utf-8').split('struct NativeVPNView:', 1)[0]
        self.assertNotIn('cardBills.prefix(', view)
        self.assertIn('loadBills(force: true)', view)


if __name__ == '__main__':
    unittest.main()
