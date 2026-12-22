"""Download contracts and Swift presentation events. Disk tests also require macOS.

CI: python3 scripts/test_browser_downloads.py --require-swift -v
Other hosts: python3 scripts/test_browser_downloads.py -v (explicit disk-test skip)
"""
from pathlib import Path
import argparse
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
MODEL = ROOT / 'NEU-Lumen/Core/Models/BrowserDownloadRecord.swift'
FILES = ROOT / 'NEU-Lumen/Core/Models/BrowserDownloadFiles.swift'
STORE = ROOT / 'NEU-Lumen/Core/Services/BrowserDownloadStore.swift'
PORTAL = ROOT / 'NEU-Lumen/Features/Web/PortalWebView.swift'
VIEW = ROOT / 'NEU-Lumen/Features/Web/BrowserDownloadsView.swift'
CELL = VIEW.with_name('BrowserDownloadCell.swift')
SWIFTC = shutil.which('swiftc') if sys.platform == 'darwin' else None


class DownloadContracts(unittest.TestCase):
    def test_metadata_contains_no_request_or_credentials(self):
        source = MODEL.read_text(encoding='utf-8')
        for token in ['URLRequest', 'HTTPCookie', 'var url:', 'let url:', 'var token:', 'var resumeData:']:
            self.assertNotIn(token, source)
        self.assertIn('case downloading, completed, failed, cancelled, interrupted', source)
        self.assertIn('interruptUnfinished()', source)
        self.assertIn('Set(records.map(\\.id))', source)

    def test_private_atomic_disk_layout(self):
        source = FILES.read_text(encoding='utf-8')
        for token in ['SHA256.hash', 'id.uuidString', 'isExcludedFromBackup = true',
                      'completeUntilFirstUserAuthentication', '.atomic', 'rejectSymlink',
                      'record.filename == BrowserDownloadNames.sanitize(record.filename)',
                      'guard !manager.fileExists(atPath: directory.path)']:
            self.assertIn(token, source)
        self.assertIn('Data("%PDF-".utf8)', source)

    def test_webkit_owns_original_download(self):
        store = STORE.read_text(encoding='utf-8')
        portal = PORTAL.read_text(encoding='utf-8')
        self.assertIn('webView.startDownload(using: request)', store)
        self.assertIn('download.delegate = self', store)
        self.assertIn('let webView: WKWebView', store)
        self.assertIn('job.download.progress', store)
        for forbidden in ['URLSession.shared', 'downloadTask(', 'resumeDownload(', 'sharedFile', 'temporaryDirectory']:
            self.assertNotIn(forbidden, store + portal)
        original = portal.split('    func downloadCurrentFile()', 1)[1].split('    private func validDownloadScope()', 1)[0]
        self.assertNotIn('.pdf(configuration:', original)
        self.assertIn('documentUnsafeMethod', original)
        self.assertIn('POST', original)
        self.assertIn('forHTTPHeaderField: "Referer"', original)
        self.assertIn('documentMIMEType = BrowserDownloadNames.mime(response.response.mimeType)', portal)

    def test_account_epoch_and_late_callbacks(self):
        source = STORE.read_text(encoding='utf-8')
        activation = source.split('func activate(account:', 1)[1].split('func accepts(', 1)[0]
        self.assertLess(activation.index('scope = UUID()'), activation.index('for job in oldJobs'))
        self.assertIn('jobs.removeAll()', activation)
        self.assertIn('pending.removeAll()', activation)
        self.assertIn('self.accepts(token)', source)
        self.assertIn('job.scope == scope', source)
        self.assertIn('download.cancel(nil)', source)
        self.assertIn('records = []', activation)
        self.assertIn('manifest.interruptUnfinished()', activation)
        self.assertIn('epoch ?? sessionEpoch', activation)
        self.assertIn('nextEpoch != sessionEpoch', activation)
        self.assertIn('session.requestEpoch == downloadSessionEpoch', PORTAL.read_text(encoding='utf-8'))
        self.assertIn('Identity(account: account, epoch: session.requestEpoch)', VIEW.read_text(encoding='utf-8'))

    def test_user_controlled_presentation(self):
        portal = PORTAL.read_text(encoding='utf-8')
        view = VIEW.read_text(encoding='utf-8')
        for label in ['下载管理', '下载原始PDF', '导出网页为 PDF']:
            self.assertIn(label, portal)
        for token in ['UITableViewDiffableDataSource', 'QLPreviewController()', 'UIActivityViewController', 'UIAlertController(',
                      'store.cancel(record.id)', 'store.delete(record.id)', 'displayedScope != scope', 'self.store.scope == scope',
                      'BrowserDownloadCoordinator', 'activate(account: value.account, epoch: value.epoch)']:
            self.assertIn(token, view)
        self.assertNotIn('UIApplication.shared.open', STORE.read_text(encoding='utf-8'))
        self.assertNotIn('self.error = "下载失败', portal)

    def test_new_files_are_in_synchronized_main_group(self):
        project = (ROOT / 'NEU-Lumen.xcodeproj/project.pbxproj').read_text(encoding='utf-8')
        self.assertIn('isa = PBXFileSystemSynchronizedRootGroup;', project)
        self.assertIn('fileSystemSynchronizedGroups = (', project)
        for path in [MODEL, FILES, STORE, VIEW, CELL]:
            self.assertTrue(path.is_file())
            self.assertNotIn(path.name, project.split('membershipExceptions = (', 1)[1].split(');', 1)[0])

    def test_download_cards_have_independent_spacing_and_reusable_state(self):
        cell = CELL.read_text(encoding="utf-8")
        screen = VIEW.read_text(encoding="utf-8")
        for token in ("card.topAnchor", "card.bottomAnchor", "constant: 6", "constant: -6",
                      "progress.isHidden", "spinner.stopAnimating()", "menu.menu = actions",
                      "adjustsFontForContentSizeCategory", "accessibilityLabel"):
            self.assertIn(token, cell)
        self.assertIn("tableView.separatorStyle = .none", screen)
        self.assertIn("snapshot.reconfigureItems", screen)
        self.assertIn("search.text = nil", screen)
        self.assertIn("self?.fileType", screen)

    @unittest.skipUnless(shutil.which('swiftc'), 'Swift compiler is unavailable')
    def test_download_activation_events(self):
        store = STORE.read_text(encoding='utf-8')
        fixture = (ROOT / 'Tests/BrowserDownloads/DownloadActivation.swift').read_text(encoding='utf-8')
        activation = store[store.index('    func activate(account:'):store.index('    /// Called for WebKit')]
        files = store[store.index('    func cancel(_ id:'):store.index('    private func attach(')]
        persist = store[store.index('    private func persist('):store.index('    private func startProgress()')]
        self.run_swift_probe(fixture + '\nextension ActivationProbe {\n' + activation + files + persist + '}\n')

    @unittest.skipUnless(shutil.which('swiftc'), 'Swift compiler is unavailable')
    def test_attachment_navigation_events(self):
        browser = PORTAL.read_text(encoding='utf-8')
        fixture = (ROOT / 'Tests/BrowserDownloads/DownloadNavigation.swift').read_text(encoding='utf-8')

        def section(start, end):
            first = browser.index(start)
            return browser[first:browser.index(end, first)]

        fields = section('    @ObservationIgnored private var pendingDocumentRequest:',
                         '    @ObservationIgnored private var service:')
        fixture = fixture.replace('    // Document state', fields.replace('@ObservationIgnored ', ''))
        fixture = fixture.replace('        // Resume', section('        guard !started else {', '        started = true'))
        fixture = fixture.replace('        // Request', section('            if navigationAction.targetFrame?.isMainFrame == true,',
                                                               '            decisionHandler(navigationAction.shouldPerformDownload'))
        methods = (section('    func close() {', '    func saveSession()') +
                   section('    func webView(_ webView: WKWebView, decidePolicyFor response:',
                           '    func webView(_ webView: WKWebView, didStartProvisionalNavigation') +
                   section('    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome',
                           '    static func present('))
        self.run_swift_probe(fixture.replace('    // Callbacks', methods))

    @unittest.skipUnless(shutil.which('swiftc'), 'Swift compiler is unavailable')
    def test_download_presentation_events(self):
        # Run shipped methods against recording controls, without needing an iOS SDK.
        # The simulator fixture separately checks real UIKit layout and animations.
        view = VIEW.read_text(encoding='utf-8')
        cell = CELL.read_text(encoding='utf-8')
        fixture = (ROOT / 'Tests/BrowserDownloads/DownloadPresentation.swift').read_text(encoding='utf-8')

        def between(source, start, end):
            index = source.index(start)
            return source[index:source.index(end, index)]

        fixture = fixture.replace('    // Download view state', between(view, '    private var records:', '    var onClose:'))
        header = between(view, '        override func tableView(_ tableView: UITableView, titleForHeaderInSection', '\n    }')
        fixture = fixture.replace('        // Download section title', header.replace('override func', 'func'))
        methods = [between(view, '    private final class PreviewItem:', '    private final class DataSource:'),
                   between(view, '    private func observeStore()', '    func searchBar('),
                   between(view, '    private func category(', '    private func cell('),
                   between(view, '    private func actions(', '    override func tableView('),
                   between(view, '    private func clearFilters()', '\n}')
                   .replace('    override func tableView(', '    private func tableView(')]
        fixture += '\nextension ListProbe {\n' + ''.join(methods) + '}\n'
        fixture += 'extension CardProbe {\n' + between(cell, '    func configure(', '    override func setHighlighted(') + '}\n'
        self.run_swift_probe(fixture)

    def run_swift_probe(self, fixture):
        with tempfile.TemporaryDirectory(prefix='download-probe-') as directory:
            path = Path(directory) / 'Probe.swift'
            path.write_text(fixture, encoding='utf-8')
            binary = path.with_suffix('.exe' if sys.platform == 'win32' else '')
            for command in (['swiftc', '-swift-version', '5', '-warnings-as-errors', '-parse-as-library',
                             str(MODEL), str(path), '-o', str(binary)], [str(binary)]):
                result = subprocess.run(command, cwd=directory, capture_output=True, text=True,
                                        encoding='utf-8', errors='replace', timeout=90)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn('PASS:', result.stdout)
            print(result.stdout.strip())

    @unittest.skipUnless(SWIFTC, 'requires macOS swiftc/Foundation/CryptoKit; not a Linux native-pass claim')
    def test_native_foundation_behaviour(self):
        with tempfile.TemporaryDirectory(prefix='browser-download-tests-') as directory:
            binary = Path(directory) / 'tests'
            command = [SWIFTC, '-warnings-as-errors', str(MODEL), str(FILES),
                       str(ROOT / 'Tests/BrowserDownloads/main.swift'), '-o', str(binary)]
            built = subprocess.run(command, text=True, capture_output=True)
            self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
            run = subprocess.run([str(binary)], text=True, capture_output=True)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            self.assertIn('PASS:', run.stdout)
            print(run.stdout.strip())


if __name__ == '__main__':
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument('--require-swift', action='store_true')
    options, remaining = parser.parse_known_args()
    if options.require_swift and not SWIFTC:
        raise SystemExit('ERROR: --require-swift needs macOS swiftc; native tests were NOT run')
    unittest.main(argv=[sys.argv[0], *remaining])
