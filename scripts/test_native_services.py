"""Native routing/UI source contracts plus execution of the shipped Coremail reader."""
from pathlib import Path
import os
import shutil
import subprocess
import tempfile
import unittest

ROOT=Path(__file__).resolve().parents[1]

class NativeServicesTests(unittest.TestCase):
    def test_classroom_table_status_and_current_page_filter(self):
        with tempfile.TemporaryDirectory(prefix='lumen-rooms-') as directory:
            executable = Path(directory) / 'room-tests'
            subprocess.run(['swiftc', '-swift-version', '5', '-warnings-as-errors',
                            str(ROOT/'NEU-Lumen/Core/Models/NativeServiceDocument.swift'),
                            str(ROOT/'Tests/NativeClassroom/main.swift'), '-o', str(executable)], check=True)
            subprocess.run([str(executable)], check=True, timeout=30, cwd=ROOT)

    @unittest.skipUnless(shutil.which('swiftc'), 'Swift compiler is unavailable')
    def test_shenyang_places_and_transit_links(self):
        with tempfile.TemporaryDirectory() as directory:
            executable = Path(directory) / "city-tests"
            subprocess.run(['swiftc', '-swift-version', '5', '-warnings-as-errors',
                            str(ROOT/'NEU-Lumen/Core/Models/Campus.swift'),
                            str(ROOT/'NEU-Lumen/Core/Models/ShenyangLife.swift'),
                            str(ROOT/'Tests/ShenyangLife/main.swift'), '-o', str(executable)], check=True)
            subprocess.run([str(executable)], check=True, timeout=30)

    @unittest.skipUnless(shutil.which('swiftc'), 'Swift compiler is unavailable')
    def test_campus_shuttle_schedule(self):
        with tempfile.TemporaryDirectory() as directory:
            executable = Path(directory) / "campus-shuttle-tests"
            result = subprocess.run(['swiftc', '-swift-version', '5', '-warnings-as-errors',
                                     str(ROOT/'NEU-Lumen/Core/Models/Campus.swift'),
                                     str(ROOT/'NEU-Lumen/Core/Models/CampusShuttle.swift'),
                                     str(ROOT/'Tests/CampusShuttle/main.swift'), '-o', str(executable)],
                                    capture_output=True, text=True, encoding='utf-8')
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            environment = os.environ.copy()
            environment['TZ'] = 'America/Los_Angeles'
            result = subprocess.run([str(executable)], capture_output=True, text=True,
                                    encoding='utf-8', env=environment, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    @unittest.skipUnless(shutil.which('swiftc'), 'Swift compiler is unavailable')
    def test_campus_shuttle_reminder_save(self):
        view = (ROOT / 'NEU-Lumen/Features/Services/CampusShuttleView.swift').read_text(encoding='utf-8')
        start = 'private struct ShuttleReminderDraft:'
        end = 'private struct ShuttleReminderEditor:'
        self.assertIn(start, view)
        self.assertIn(end, view)
        draft = view[view.index(start):view.index(end, view.index(start))]
        fixture = (ROOT / 'Tests/CampusShuttle/ReminderTests.swift').read_text(encoding='utf-8')
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            source = path / 'ReminderProbe.swift'
            executable = path / 'campus-shuttle-reminder-tests'
            source.write_text(fixture + '\n' + draft, encoding='utf-8')
            models = ['Campus', 'CampusShuttle', 'AssignmentTarget', 'CampusReminders']
            result = subprocess.run(
                ['swiftc', '-swift-version', '5', '-warnings-as-errors', '-parse-as-library',
                 *(str(ROOT / 'NEU-Lumen/Core/Models' / f'{name}.swift') for name in models),
                 str(source), '-o', str(executable)],
                capture_output=True, text=True, encoding='utf-8')
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertNotRegex(result.stdout + result.stderr, r'(?im)\bwarning:')
            environment = os.environ.copy()
            environment['TZ'] = 'America/Los_Angeles'
            result = subprocess.run([str(executable)], capture_output=True, text=True,
                                    encoding='utf-8', env=environment, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    @unittest.skipUnless(shutil.which('swiftc'), 'Swift compiler is unavailable')
    def test_affairs_atomic_refresh_and_exact_retry(self):
        source=(ROOT/'NEU-Lumen/Features/Services/NativeCampusPages.swift').read_text(encoding='utf-8')
        store='import Foundation\nimport Observation\n@MainActor @Observable\nfinal class NativeAffairsStore {'+source.split('final class NativeAffairsStore {',1)[1].split('\nstruct NativeAffairsView:',1)[0]
        with tempfile.TemporaryDirectory() as directory:
            path=Path(directory)
            (path/'NativeAffairsStore.swift').write_text(store,encoding='utf-8')
            executable=path/'native-affairs-tests'
            result=subprocess.run(['swiftc','-swift-version','5','-parse-as-library',str(path/'NativeAffairsStore.swift'),
                                   str(ROOT/'Tests/NativeAffairs/main.swift'),'-o',str(executable)],
                                  capture_output=True,text=True,encoding='utf-8')
            self.assertEqual(result.returncode,0,result.stdout+result.stderr)
            self.assertNotRegex(result.stdout+result.stderr,r'(?im)\bwarning:')
            result=subprocess.run([str(executable)],capture_output=True,text=True,encoding='utf-8')
            self.assertEqual(result.returncode,0,result.stdout+result.stderr)

    def test_electricity_room_prefill(self):
        result=subprocess.run(['node',str(ROOT/'Tests/Learning/electricity-prefill.mjs')],capture_output=True,text=True,encoding='utf-8')
        self.assertEqual(result.returncode,0,result.stdout+result.stderr)

    def test_coremail_script(self):
        result=subprocess.run(['node',str(ROOT/'Tests/Learning/native-mail.mjs')],capture_output=True,text=True,encoding='utf-8')
        self.assertEqual(result.returncode,0,result.stdout+result.stderr)

    @unittest.skipUnless(shutil.which('swiftc'), 'Swift compiler is unavailable')
    def test_news_refresh_retry_and_search_ownership(self):
        source=(ROOT/'NEU-Lumen/Features/Services/NativeNewsView.swift').read_text(encoding='utf-8')
        store=source.split('struct NativeNewsView:',1)[0].replace('import SwiftUI','import Foundation')
        with tempfile.TemporaryDirectory() as directory:
            path=Path(directory)
            (path/'NativeNewsStore.swift').write_text(store,encoding='utf-8')
            executable=path/'native-news-tests'
            result=subprocess.run(['swiftc','-swift-version','5','-parse-as-library',str(path/'NativeNewsStore.swift'),
                                   str(ROOT/'Tests/NativeNews/main.swift'),'-o',str(executable)],
                                  capture_output=True,text=True,encoding='utf-8')
            self.assertEqual(result.returncode,0,result.stdout+result.stderr)
            self.assertNotRegex(result.stdout+result.stderr,r'(?im)\bwarning:')
            result=subprocess.run([str(executable)],capture_output=True,text=True,encoding='utf-8')
            self.assertEqual(result.returncode,0,result.stdout+result.stderr)

    def test_grouped_native_navigation_with_accessible_grid(self):
        folder = ROOT/'NEU-Lumen/Features/Services'
        host = (folder/'NativeServicesCarousel.swift').read_text(encoding='utf-8')
        services = (folder/'ServicesView.swift').read_text(encoding='utf-8')
        for key in ['isAccessibilityCategory', 'NativeCampusService.groups', 'UICollectionViewCompositionalLayout',
                    'NativeServiceCardArt(service: $0)', 'accessibilityContrast', 'accessibilityActivate()']:
            self.assertIn(key, services)
        self.assertIn('NativeServiceScrubber(', host)
        self.assertIn('tabViewStyle(.page', host)
        self.assertNotIn('Timer.publish', host + services)

    def test_mail_uses_isolated_world_and_epoch_guards(self):
        source=(ROOT/'NEU-Lumen/Core/Services/NativeMailStore.swift').read_text(encoding='utf-8')
        self.assertIn('contentWorld: Self.world',source)
        self.assertNotIn('contentWorld: .page',source)
        for key in ['session.requestEpoch == ownerEpoch','page == pageGeneration','verifiedPage == pageGeneration','vault.save(snapshot)']:
            self.assertIn(key,source)
        reader=(ROOT/'NEU-Lumen/Core/Models/NativeMail.swift').read_text(encoding='utf-8')
        self.assertNotIn('mbox:compose',reader)
        self.assertNotIn('sendMessages',reader)
        self.assertIn('await getIdentity()!==email',reader)

    def test_new_pages_keep_official_confirmations(self):
        source=(ROOT/'NEU-Lumen/Features/Services/NativeCampusPages.swift').read_text(encoding='utf-8')
        self.assertIn('学校页面核对缴费项目、金额并完成支付',source)
        self.assertIn('session.requestEpoch == epoch',source)
        self.assertIn('fetchTodos(page: target, pageSize: 20)',source)
        self.assertNotIn('DemoData',source)

    def test_form_order_bridge_keeps_school_state_and_one_shot_actions(self):
        bridge=(ROOT/'NEU-Lumen/Core/Models/NativeServiceDocument.swift').read_text(encoding='utf-8')
        for key in ['state.token!==token','state.url!==location.href','state.consumed',
                    'state.hidden.some', 'context(selected.node)!==selected.context', 'form.checkValidity()',
                    "command==='fill'", "el.dispatchEvent(new win.Event('input'", 'el.click()']:
            self.assertIn(key,bridge)
        for forbidden in ['method:', 'fetch(', 'localStorage', '.submit();']:
            self.assertNotIn(forbidden,bridge)
        view=(ROOT/'NEU-Lumen/Features/Services/NativeServiceDocumentView.swift').read_text(encoding='utf-8')
        self.assertIn('session.requestEpoch == epoch',view)
        self.assertIn('contentWorld: Self.world',view)
        self.assertIn('service.owns(host: host)',view)
        self.assertIn('pendingAction = action',view)
        fixture=(ROOT/'Tests/BrowserDownloads/WebKitValidation.swift').read_text(encoding='utf-8')
        self.assertIn('NativeServiceDocument.bridge',fixture)
        self.assertIn('changed order amount invalidates confirmation',fixture)
        self.assertIn('fill never resubmits form',fixture)

if __name__=='__main__': unittest.main()
