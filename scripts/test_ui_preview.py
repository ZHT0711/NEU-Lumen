import re
import hashlib
import json
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile
import zlib

import package_ui_preview as preview


def png():
    def chunk(kind, data):
        return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data))
    return (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', 1, 1, 8, 2, 0, 0, 0))
            + chunk(b'IDAT', zlib.compress(b'\x00\x00\x00\x00')) + chunk(b'IEND', b''))


def layout_marker():
    # Python test-only synthetic measurements; this is NOT evidence of a simulator run.
    cases = [f'CASE: {key} intrinsic=100.0 fitted=100.0 content=94.0 actual-bounds=4'
             for key in sorted(preview.layout_case_keys())]
    return '\n'.join(['PASS: unit-test synthetic layout marker',
                      'COVERAGE: ' + json.dumps(preview.LAYOUT_COVERAGE), *cases,
                      *(f'NEGATIVE-CONTROL: {name}' for name in preview.LAYOUT_NEGATIVE_CONTROLS)])


def academic_marker():
    # Synthetic packaging input only; native WebKit writes its own observed evidence.
    return '\n'.join(['PASS: unit-test synthetic identity marker',
                      *(f'CASE: {name}' for name in preview.ACADEMIC_WEB_CASES),
                      *('IDENTITY: ' + json.dumps(item) for item in preview.ACADEMIC_IDENTITY_EVIDENCE),
                      'NEGATIVE-CONTROL: unsafe-page-world-spoof-accepted'])


def synthetic_haptic_evidence():
    # Test-only synthetic packaging input, NOT evidence of a UIKit/simulator run.
    return {
        'schema_version': 1, 'platform': 'iOS simulator', 'result': 'PASS',
        'source': preview.HAPTIC_SOURCE, 'supports_haptics': False,
        'physical_haptics_verified': False, 'os_touch_automation': False,
        'voiceover_gesture_automation': False, 'detail': preview.HAPTIC_DETAIL,
        'synthetic': True,
        'cases': [{'name': name, 'passed': True, 'interaction': preview.HAPTIC_INTERACTION,
                   'observations': {'synthetic': True, 'note': 'unit-test input; not runtime observations'}}
                  for name in preview.HAPTIC_CASE_NAMES],
    }


class UIPreviewTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.path = Path(self.temp.name)
        # The synthetic full capture and the verifier must agree, even on a nightly PR runner.
        self.env = {'GITHUB_REPOSITORY': 'owner/repo', 'GITHUB_SHA': 'a' * 40,
                    'GITHUB_RUN_ID': '123', 'GITHUB_RUN_NUMBER': '45', 'UI_PREVIEW_PROFILE': 'full'}
        for name in preview.SCREENSHOTS:
            (self.path / name).write_bytes(png())
        for name in preview.CHECKS:
            (self.path / name).write_text('PASS: fixture checks\n')
        (self.path / preview.LAYOUT_CHECK).write_text(layout_marker())
        (self.path / preview.ACADEMIC_WEB_CHECK).write_text(academic_marker())
        (self.path / 'system-island-checks.txt').write_text('\n'.join(
            f'PASS: actual system expanded {kind}; title and metric visible above Settings; simulator synthetic data'
            for kind in ('nextCourse', 'custom', 'electricBalance')))
        # Isolated packager input only, not output of a real recorder or decoder.
        for kind in ('nextCourse', 'custom', 'electricBalance'):
            folder = self.path / 'island-frames' / kind
            folder.mkdir(parents=True)
            (folder / 'display.mp4').write_bytes(b'test-only video')
            (folder / 'baseline.png').write_bytes(png())
            sha = lambda data: hashlib.sha256(data).hexdigest()
            capture = {'kind': kind, 'simulator': 'test', 'first_frame_utc': 'test',
                       'video_sha256': sha(b'test-only video'), 'baseline_sha256': sha(png()),
                       'armed_s': 1, 'acknowledged_s': 2, 'end_s': 10}
            (folder / 'capture.json').write_text(json.dumps(capture))
            (folder / 'selection.json').write_text(json.dumps(dict(capture, index=1, timeValue=1,
                                                                  timeScale=2, frame_sha256=sha(png()))))
        # Exact-format markers are synthetic too; only the native runner may
        # produce real acceptance evidence. Never copy these inputs into assets.
        (self.path / preview.HAPTIC_EVIDENCE).write_text(json.dumps(synthetic_haptic_evidence()))
        (self.path / 'haptics-checks.txt').write_text('PASS: ' + preview.HAPTIC_DETAIL)
        (self.path / 'haptics-content-checks.txt').write_text('\n'.join(preview.HAPTIC_OCR_PASSES))
        (self.path / 'simulator-device.json').write_text(json.dumps({'name': 'iPhone', 'runtime': 'iOS-test'}))

    @patch.dict(os.environ, {'UI_PREVIEW_PROFILE': 'nightly'})
    def test_package_provenance_and_allowlist(self):
        (self.path / 'server.log').write_text('not a release asset')
        (self.path / 'old-user-screenshot.jpg').write_bytes(b'old')
        manifest = preview.package(self.path, self.env)
        self.assertEqual(manifest['commit'], self.env['GITHUB_SHA'])
        self.assertEqual(manifest['run_url'], 'https://github.com/owner/repo/actions/runs/123')
        self.assertEqual(manifest['device_type'], 'iPhone simulator')
        self.assertIn('not a real campus account', manifest['data_source'])
        self.assertEqual(len(manifest['screenshots']), len(preview.SCREENSHOTS))
        with zipfile.ZipFile(self.path / preview.ARCHIVE) as archive:
            self.assertEqual(set(archive.namelist()), set((*preview.SCREENSHOTS, preview.MANIFEST)))
        with patch.dict(os.environ, self.env):
            assets = preview.release_assets(self.path)
        self.assertEqual(len(assets), len(preview.SCREENSHOTS) + 2)
        self.assertNotIn(self.path / 'server.log', assets)

    def test_formal_manifest_rejects_replaced_source_recording_or_selection(self):
        manifest = preview.package(self.path, self.env)
        record = manifest['system_island_preview']['recordings']['nextCourse']
        self.assertEqual(record['timeValue'], 1)
        folder = self.path / 'island-frames/nextCourse'
        for name in ('display.mp4', 'baseline.png', 'selection.json'):
            path = folder / name
            original = path.read_bytes()
            path.write_bytes(b'{}' if name.endswith('.json') else b'changed')
            with patch.dict(os.environ, self.env), self.assertRaises(ValueError):
                preview.release_assets(self.path)
            path.write_bytes(original)

    def test_nightly_profile_is_small_and_cannot_replace_formal_evidence(self):
        environment = dict(self.env, UI_PREVIEW_PROFILE='nightly')
        for name in set(preview.SCREENSHOTS) - set(preview.NIGHTLY_SCREENSHOTS):
            (self.path / name).unlink()
        for name in set(preview.CHECKS) - set(preview.NIGHTLY_CHECKS):
            (self.path / name).unlink()
        manifest = preview.package(self.path, environment)
        self.assertEqual(len(manifest['screenshots']), 15)
        self.assertEqual(len(manifest['required_checks']), 9)
        self.assertIsNone(manifest['live_activity_layout'])
        self.assertIsNone(manifest['system_island_preview'])
        with patch.dict(os.environ, environment):
            self.assertEqual(len(preview.release_assets(self.path)), 17)
        with patch.dict(os.environ, dict(self.env, UI_PREVIEW_PROFILE='full')):
            with self.assertRaisesRegex(ValueError, 'profile'):
                preview.release_assets(self.path)
        (self.path / preview.NIGHTLY_CHECKS[0]).unlink()
        with self.assertRaises(FileNotFoundError):
            preview.package(self.path, environment)
        with self.assertRaises(ValueError):
            preview.package(self.path, dict(self.env, UI_PREVIEW_PROFILE='unknown'))

    def test_nightly_cleanup_targets_retired_haptics_and_preserves_unmanaged_assets(self):
        retired = {'haptics-dial-light.png', 'haptics-dial-ax-light.png'}
        self.assertTrue(retired.isdisjoint(preview.SCREENSHOTS))
        managed = set(preview.SCREENSHOTS) | set(preview.LEGACY_SCREENSHOTS)
        cleanup_candidates = managed - set(preview.NIGHTLY_SCREENSHOTS)
        previous = {'NEU-Lumen-iOS-unsigned.ipa', 'NEU-Lumen-ui-preview.zip', 'ui-preview.json',
                    'build-provenance.json', 'home-light.png', 'user-uploaded.png', *retired}
        current = {'NEU-Lumen-iOS-unsigned.ipa', 'NEU-Lumen-ui-preview.zip', 'ui-preview.json',
                   'build-provenance.json', *preview.NIGHTLY_SCREENSHOTS}
        selected = (previous & cleanup_candidates) - current
        self.assertEqual(selected, retired)
        self.assertNotIn('user-uploaded.png', selected)

    def test_nightly_readme_uses_only_current_profile_screenshots(self):
        import re
        root = Path(__file__).resolve().parents[1]
        readme = (root / 'README.md').read_text()
        names = re.findall(r'/releases/download/nightly/([^"\s]+\.png)', readme)
        self.assertTrue(names)
        self.assertTrue(set(names).issubset(preview.NIGHTLY_SCREENSHOTS))
        changed_pages = {'academic-center-light.png', 'native-analysis-light.png', 'services-art-light.png',
                         'services-art-dark.png', 'native-map-light.png', 'campus-journey-light.png'}
        self.assertTrue(changed_pages.issubset(preview.NIGHTLY_SCREENSHOTS))
        runner = (root / 'scripts/validate_ui.sh').read_text()
        nightly = runner.split('if [[ "${UI_PREVIEW_PROFILE:-full}" == nightly ]]', 1)[1].split('exit 0', 1)[0]
        captured_match = re.search(r'for SCREEN in ([^;]+); do', nightly)
        assert captured_match is not None, 'nightly screenshot loop is missing'
        captured = captured_match.group(1).split()
        self.assertEqual({name + '-light.png' for name in captured} | {'services-art-dark.png'} | set(preview.HAPTIC_SCREENSHOTS), set(preview.NIGHTLY_SCREENSHOTS))
        common = runner.split('if [[ "${UI_PREVIEW_PROFILE:-full}" == nightly ]]', 1)[0]
        self.assertIn('launch_screenshot_page haptics-checks', common)
        self.assertIn('wait_ui_marker haptics-checks.txt', common)
        self.assertIn('for HAPTIC_SCREEN in haptics-about haptics-ocean haptics-credits; do', common)
        self.assertIn('launch_screenshot_page haptics-about --haptics-ax', common)
        self.assertIn('screenshot "$OUTPUT/haptics-about-ax-light.png"', common)
        verifier = (root / 'scripts/verify_ui_screenshots.sh').read_text()
        nightly_verifier = verifier.split('  nightly)', 1)[1].split('    ;;', 1)[0]
        self.assertIn('SCREENS=(card services native-map campus-journey)', nightly_verifier)
        panel_state = 'PASS: UIKit service indicator opened 12-item collection; index, VoiceOver and visible cells checked'
        self.assertIn("grep -Fxq '" + panel_state + "' \"$STATE\"", verifier)
        ocr = (root / 'scripts/check_system_island.swift').read_text()
        services = ocr.split('"services":', 1)[1].split('],', 1)[0]
        self.assertIn('"服务大厅", "搜索服务和应用", "校园服务", "应用目录", "学习与生活"', services)
        self.assertIn('"办事大厅", "成绩分析", "校园资源", "WebVPN", "校园资讯"', services)
        self.assertNotIn('校园地图', services)
        services_art = ocr.split('"services-art":', 1)[1].split('],', 1)[0]
        self.assertIn('"切换服务", "当前", "学业查询", "办事大厅", "校园日程", "校园地图"', services_art)
        self.assertNotIn('缴费大厅', services_art)
        self.assertNotIn('学校邮箱', services_art)
        self.assertIn('if screen == "native-mail"', ocr)
        self.assertIn('title.midX < 0.55', ocr)
        self.assertIn('batch.maxY + 0.005 < title.minY', ocr)
        workflow = (root / '.github/workflows/build-unsigned.yml').read_text()
        self.assertEqual(workflow.count('UI_PREVIEW_PROFILE:'), 1)
        self.assertIn("startsWith(github.head_ref, 'validation/full-')", workflow)
        self.assertIn("github.event.pull_request.head.repo.full_name == github.repository", workflow)
        self.assertIn('if [[ "$UI_PREVIEW_PROFILE" == full ]]', workflow)
        self.assertIn("if: startsWith(github.ref, 'refs/tags/v') && needs.build.result == 'success'", workflow)
        self.assertIn("if: github.event_name == 'workflow_dispatch' && needs.build.result == 'success'", workflow)
        self.assertIn("if: (github.ref == 'refs/heads/main' || startsWith(github.ref, 'refs/tags/v'))", workflow)

    def test_haptic_observations_fail_closed_and_bind_to_manifest(self):
        path = self.path / preview.HAPTIC_EVIDENCE
        original = path.read_text()
        evidence = json.loads(original)
        invalid = [dict(evidence, physical_haptics_verified=True),
                   dict(evidence, cases=[]),
                   dict(evidence, cases=[{'name': 'duplicate', 'passed': True}] * 8),
                   dict(evidence, cases=[{'name': f'case-{i}', 'passed': False} for i in range(8)])]
        for value in invalid:
            path.write_text(json.dumps(value))
            with self.assertRaises(ValueError):
                preview.package(self.path, self.env)
        path.write_text(original)
        manifest = preview.package(self.path, self.env)
        self.assertFalse(manifest['haptics_preview']['observations']['physical_haptics_verified'])
        # Same logical results with different bytes must still fail the immutable hash contract.
        path.write_text(original + '\n')
        with patch.dict(os.environ, self.env), self.assertRaisesRegex(ValueError, 'haptic observations changed'):
            preview.release_assets(self.path)
        path.unlink()
        with self.assertRaises(FileNotFoundError):
            preview.package(self.path, self.env)

    def test_haptic_contract_matches_actual_uikit_and_ocr_producers(self):
        root = Path(__file__).resolve().parents[1]
        source = (root / 'Tests/Haptics/HapticsUIKitValidation.swift').read_text()
        before, after = source.split('let notifications:', 1)
        direct_before = re.findall(r'try record\("([^"]+)"', before)
        notifications = re.findall(r'\("((?:application|scene)_[^"]+)",', after)
        direct_after = re.findall(r'try record\("([^"]+)"', after)
        actual = (*direct_before, *(name + '_stops' for name in notifications), *direct_after)
        self.assertEqual(len(actual), 23)
        self.assertEqual(actual, preview.HAPTIC_CASE_NAMES)
        self.assertEqual(len(set(actual)), 23)
        self.assertIn('"interaction": "' + preview.HAPTIC_INTERACTION + '"', source)
        self.assertIn('"source": "' + preview.HAPTIC_SOURCE + '"', source)
        self.assertIn('\\(cases.count) actual UIKit haptics cases; simulator visual fallback; no physical haptic claim', source)
        verifier = (root / 'scripts/verify_ui_screenshots.sh').read_text()
        captures = re.search(r'for CAPTURE in ([^;]+); do', verifier).group(1).split()
        self.assertEqual(tuple(name + '.png' for name in captures), preview.HAPTIC_SCREENSHOTS)
        kinds = tuple(re.sub(r'-(?:light|dark)$', '', name) for name in captures)
        expected_passes = tuple(line for capture, kind in zip(captures, kinds)
                                for line in ('PASS: rendered screenshot content ' + kind,
                                             'PASS: haptics capture ' + capture + '.png'))
        self.assertEqual(expected_passes, preview.HAPTIC_OCR_PASSES)
        self.assertIn('PASS: haptics capture', verifier)
        self.assertIn('set -euo pipefail', verifier)
        checker = (root / 'scripts/check_system_island.swift').read_text()
        self.assertIn('print("PASS: rendered screenshot content " + screen)', checker)
        for kind in set(kinds):
            self.assertIn('"' + kind + '": [', checker)

    def test_complete_synthetic_haptic_input_accepts_both_bool_capabilities(self):
        for supports in (False, True):
            with self.subTest(supports=supports):
                value = synthetic_haptic_evidence()
                value['supports_haptics'] = supports
                # Evidence is a case set, not a dependency on JSON array ordering.
                value['cases'].reverse()
                (self.path / preview.HAPTIC_EVIDENCE).write_text(json.dumps(value))
                info = preview.haptic_info(self.path)
                self.assertEqual(info['observations'], value)
                self.assertIs(info['observations']['synthetic'], True)
                self.assertIs(info['observations']['physical_haptics_verified'], False)
                self.assertEqual(len(info['observations']['cases']), 23)

    def test_haptic_every_required_case_deletion_is_rejected(self):
        for index, name in enumerate(preview.HAPTIC_CASE_NAMES):
            with self.subTest(case=name):
                value = synthetic_haptic_evidence()
                del value['cases'][index]
                (self.path / preview.HAPTIC_EVIDENCE).write_text(json.dumps(value))
                with self.assertRaises(ValueError):
                    preview.haptic_info(self.path)

    def test_haptic_every_required_case_rename_is_rejected(self):
        for index, name in enumerate(preview.HAPTIC_CASE_NAMES):
            with self.subTest(case=name):
                value = synthetic_haptic_evidence()
                value['cases'][index]['name'] = 'synthetic-unrelated-replacement'
                (self.path / preview.HAPTIC_EVIDENCE).write_text(json.dumps(value))
                with self.assertRaises(ValueError):
                    preview.haptic_info(self.path)

    def test_haptic_every_required_case_duplicate_is_rejected(self):
        for index, name in enumerate(preview.HAPTIC_CASE_NAMES):
            with self.subTest(case=name):
                value = synthetic_haptic_evidence()
                value['cases'][index]['name'] = preview.HAPTIC_CASE_NAMES[(index + 1) % 23]
                (self.path / preview.HAPTIC_EVIDENCE).write_text(json.dumps(value))
                with self.assertRaises(ValueError):
                    preview.haptic_info(self.path)

    def test_haptic_each_case_field_is_required(self):
        for index, name in enumerate(preview.HAPTIC_CASE_NAMES):
            for field in ('name', 'passed', 'observations', 'interaction'):
                with self.subTest(case=name, field=field):
                    value = synthetic_haptic_evidence()
                    del value['cases'][index][field]
                    (self.path / preview.HAPTIC_EVIDENCE).write_text(json.dumps(value))
                    with self.assertRaises(ValueError):
                        preview.haptic_info(self.path)

    def test_haptic_each_case_field_rejects_wrong_types_and_claims(self):
        invalid = {
            'name': (None, 0, [], {}, '', 'synthetic-unrelated'),
            'passed': (False, 0, 1, None, 'true'),
            'observations': ({}, None, [], '', False, 1),
            'interaction': (None, '', 'OS touch injection', False, 1, []),
        }
        for index, name in enumerate(preview.HAPTIC_CASE_NAMES):
            for field, values in invalid.items():
                for item in values:
                    with self.subTest(case=name, field=field, invalid=item):
                        value = synthetic_haptic_evidence()
                        value['cases'][index][field] = item
                        (self.path / preview.HAPTIC_EVIDENCE).write_text(json.dumps(value))
                        with self.assertRaises(ValueError):
                            preview.haptic_info(self.path)

    def test_haptic_all_top_level_contract_fields_are_required(self):
        for field in ('schema_version', 'platform', 'result', 'source', 'supports_haptics',
                      'physical_haptics_verified', 'os_touch_automation', 'voiceover_gesture_automation',
                      'cases', 'detail'):
            with self.subTest(field=field):
                value = synthetic_haptic_evidence()
                del value[field]
                (self.path / preview.HAPTIC_EVIDENCE).write_text(json.dumps(value))
                with self.assertRaises(ValueError):
                    preview.haptic_info(self.path)

    def test_haptic_top_level_types_and_scope_fail_closed(self):
        false_only_invalid = (None, 0, 1, True, 'false', [], {})
        invalid = {
            'schema_version': (True, False, 1.0, '1', 0, 2, None, [], {}),
            'platform': ('iOS device', 'iOS Simulator', None, False, 1, [], {}),
            'source': (None, 'synthetic replacement source', '', False, 1, [], {}),
            'supports_haptics': (None, 0, 1, 'false', 'true', [], {}),
            'result': (None, 'FAIL', 'pass', 'PASS ', True, 1, [], {}),
            'physical_haptics_verified': false_only_invalid,
            'os_touch_automation': false_only_invalid,
            'voiceover_gesture_automation': false_only_invalid,
            'detail': (None, '', '8 actual UIKit haptics cases', 1, True, [], {}),
            'cases': (None, {}, 'cases', [], True, [{}] * 23),
        }
        for field, values in invalid.items():
            for item in values:
                with self.subTest(field=field, invalid=item):
                    value = synthetic_haptic_evidence()
                    value[field] = item
                    (self.path / preview.HAPTIC_EVIDENCE).write_text(json.dumps(value))
                    with self.assertRaises(ValueError):
                        preview.haptic_info(self.path)

    def test_haptic_nonobject_and_extra_case_evidence_is_rejected(self):
        values = [None, [], True, 0, 1, 'synthetic non-object']
        for count in (8, 22, 24):
            value = synthetic_haptic_evidence()
            value['cases'] = [dict(value['cases'][0], name=f'synthetic-unrelated-{i}')
                              for i in range(count)]
            values.append(value)
        extra = synthetic_haptic_evidence()
        extra['cases'].append(dict(extra['cases'][0], name='synthetic-extra-case'))
        values.append(extra)
        nonobject_case = synthetic_haptic_evidence()
        nonobject_case['cases'][0] = None
        values.append(nonobject_case)
        for index, value in enumerate(values):
            with self.subTest(input=index):
                (self.path / preview.HAPTIC_EVIDENCE).write_text(json.dumps(value))
                with self.assertRaises(ValueError):
                    preview.haptic_info(self.path)

    def test_haptic_json_rejects_ambiguous_and_nonstandard_values(self):
        valid = json.dumps(synthetic_haptic_evidence())
        invalid = [
            valid.replace('"result": "PASS"', '"result": "FAIL", "result": "PASS"'),
            valid.replace('"supports_haptics": false', '"supports_haptics": 0, "supports_haptics": false'),
            valid.replace('"passed": true', '"passed": false, "passed": true', 1),
            valid.replace('"observations": {', '"observations": {}, "observations": {', 1),
            valid.replace('"synthetic": true', '"synthetic": false, "synthetic": true', 1),
            valid.replace('"synthetic": true', '"synthetic": NaN', 1),
            valid.replace('"synthetic": true', '"synthetic": Infinity', 1),
            valid.replace('"synthetic": true', '"synthetic": -Infinity', 1),
            '{', valid + '{}',
        ]
        for index, text in enumerate(invalid):
            with self.subTest(input=index):
                (self.path / preview.HAPTIC_EVIDENCE).write_text(text)
                with self.assertRaises(ValueError):
                    preview.haptic_info(self.path)

    def test_haptic_marker_and_json_count_and_result_must_agree(self):
        path = self.path / 'haptics-checks.txt'
        valid = 'PASS: ' + preview.HAPTIC_DETAIL
        invalid = ('', 'pending', 'PASS: generic synthetic marker',
                   valid.replace('23 ', '8 ', 1), valid.replace('23 ', '24 ', 1),
                   valid.replace('PASS:', 'FAIL:', 1), valid + '\n' + valid,
                   valid + '\nFAIL: synthetic failure', 'diagnostic\n' + valid,
                   valid.replace('no physical haptic claim', 'physical haptics verified'))
        for text in invalid:
            with self.subTest(marker=text):
                path.write_text(text)
                with self.assertRaises(ValueError):
                    preview.haptic_info(self.path)
        # Matching marker/JSON claims still cannot substitute a different count.
        for count in (8, 22, 24):
            with self.subTest(synchronized_wrong_count=count):
                value = synthetic_haptic_evidence()
                value['detail'] = preview.HAPTIC_DETAIL.replace('23 ', f'{count} ', 1)
                (self.path / preview.HAPTIC_EVIDENCE).write_text(json.dumps(value))
                path.write_text('PASS: ' + value['detail'])
                with self.assertRaises(ValueError):
                    preview.haptic_info(self.path)
        (self.path / preview.HAPTIC_EVIDENCE).write_text(json.dumps(synthetic_haptic_evidence()))
        path.unlink()
        with self.assertRaises(FileNotFoundError):
            preview.haptic_info(self.path)

    def test_haptic_ocr_requires_all_five_capture_pairs_in_exact_order(self):
        path = self.path / 'haptics-content-checks.txt'
        valid = list(preview.HAPTIC_OCR_PASSES)
        self.assertEqual(len(valid), 10)
        invalid = [[], ['PASS: synthetic generic OCR'], valid[:1], valid[::2], valid[1::2],
                   list(reversed(valid)), valid + ['PASS: unrelated synthetic check'],
                   valid + ['FAIL: synthetic OCR failure'], valid + ['  FAIL: synthetic OCR failure'],
                   valid + ['main/check.swift: Fatal error: synthetic OCR failure'],
                   valid + ['  PASS: unexpected synthetic result']]
        for index in range(len(valid)):
            invalid.extend((valid[:index] + valid[index + 1:],
                            valid[:index] + ['PASS: synthetic incorrect screen'] + valid[index + 1:],
                            valid[:index] + [valid[index]] + valid[index:]))
        for index in range(0, len(valid), 2):
            value = valid.copy()
            value[index:index + 2] = reversed(value[index:index + 2])
            invalid.append(value)
        swapped_about = valid.copy()
        swapped_about[1], swapped_about[3] = swapped_about[3], swapped_about[1]
        invalid.append(swapped_about)
        substituted_ax = valid.copy()
        substituted_ax[-1] = substituted_ax[-3]
        invalid.append(substituted_ax)
        self.assertEqual(len(invalid), 48)
        for index, lines in enumerate(invalid):
            with self.subTest(input=index):
                path.write_text('\n'.join(lines))
                with self.assertRaises(ValueError):
                    preview.check_info(self.path, ('haptics-content-checks.txt',))

    def test_haptic_ocr_allows_nonresult_host_diagnostics(self):
        path = self.path / 'haptics-content-checks.txt'
        # Actual host Vision may emit this driver diagnostic on macOS runners.
        text = '\nIOServiceMatchingfailed for: AppleM2ScalerParavirtDriver\n'.join(preview.HAPTIC_OCR_PASSES)
        path.write_text(text + '\n')
        self.assertEqual(preview.check_info(self.path, ('haptics-content-checks.txt',))[0]['status'], 'PASS')

    def test_haptic_schema_ocr_and_markers_gate_both_profiles_and_release(self):
        evidence = self.path / preview.HAPTIC_EVIDENCE
        marker = self.path / 'haptics-checks.txt'
        ocr = self.path / 'haptics-content-checks.txt'
        originals = {path: path.read_bytes() for path in (evidence, marker, ocr)}
        missing_case = synthetic_haptic_evidence()
        missing_case['cases'].pop()
        mutations = ((evidence, json.dumps(missing_case)),
                     (marker, 'PASS: ' + preview.HAPTIC_DETAIL.replace('23 ', '8 ', 1)),
                     (ocr, '\n'.join(preview.HAPTIC_OCR_PASSES[:-1])))
        for profile in ('full', 'nightly'):
            env = dict(self.env, UI_PREVIEW_PROFILE=profile)
            manifest = preview.package(self.path, env)
            self.assertEqual(manifest['validation_profile'], profile)
            with patch.dict(os.environ, env):
                preview.release_assets(self.path)
            for path, text in mutations:
                with self.subTest(profile=profile, file=path.name):
                    path.write_text(text)
                    with self.assertRaises(ValueError):
                        preview.package(self.path, env)
                    with patch.dict(os.environ, env), self.assertRaises(ValueError):
                        preview.release_assets(self.path)
                    path.write_bytes(originals[path])
            # Even logically unchanged bytes must match the immutable run hashes.
            for path in originals:
                with self.subTest(profile=profile, changed_bytes=path.name):
                    path.write_bytes(originals[path] + b'\n')
                    with patch.dict(os.environ, env), self.assertRaises(ValueError):
                        preview.release_assets(self.path)
                    path.write_bytes(originals[path])
            for path in originals:
                with self.subTest(profile=profile, missing=path.name):
                    path.unlink()
                    with self.assertRaises(FileNotFoundError):
                        preview.package(self.path, env)
                    path.write_bytes(originals[path])

    @unittest.skipUnless(os.name == 'posix', 'Requires the CI bash runtime')
    def test_haptic_capture_marker_follows_successful_ocr_pipeline_only(self):
        # Synthetic shell integration only; no screenshot or Vision execution.
        root = Path(__file__).resolve().parents[1]
        source = (root / 'scripts/verify_ui_screenshots.sh').read_text()
        block = ': > "$OUTPUT/haptics-content-checks.txt"' + source.split(
            ': > "$OUTPUT/haptics-content-checks.txt"', 1)[1].split(
            'python3 "$ROOT/scripts/package_ui_preview.py"', 1)[0]
        fake_ocr = self.path / 'synthetic-ocr'
        fake_ocr.write_text('#!/bin/bash\nset -eu\n'
                            'if [[ "$1" == *"${SYNTHETIC_FAIL_CAPTURE}.png" ]]; then\n'
                            '  printf "FAIL: synthetic forced OCR failure\\n"; exit 1\nfi\n'
                            'printf "PASS: rendered screenshot content %s\\n" "${2#screen:}"\n')
        fake_ocr.chmod(0o755)
        env = dict(os.environ, OUTPUT=str(self.path), LOG=str(self.path / 'synthetic-ocr.log'),
                   OCR=str(fake_ocr), SYNTHETIC_FAIL_CAPTURE='none')
        result = subprocess.run(['bash', '-c', 'set -euo pipefail\n' + block],
                                env=env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual((self.path / 'haptics-content-checks.txt').read_text().splitlines(),
                         list(preview.HAPTIC_OCR_PASSES))
        for index, capture in enumerate(preview.HAPTIC_SCREENSHOTS):
            with self.subTest(failing_capture=capture):
                env['SYNTHETIC_FAIL_CAPTURE'] = capture.removesuffix('.png')
                result = subprocess.run(['bash', '-c', 'set -euo pipefail\n' + block],
                                        env=env, capture_output=True, text=True)
                self.assertNotEqual(result.returncode, 0, 'OCR pipeline failure must stop before its capture PASS')
                self.assertEqual((self.path / 'haptics-content-checks.txt').read_text().splitlines(),
                                 [*preview.HAPTIC_OCR_PASSES[:index * 2], 'FAIL: synthetic forced OCR failure'])
                with self.assertRaises(ValueError):
                    preview.check_info(self.path, ('haptics-content-checks.txt',))

    def test_pinned_haptic_packager_is_self_contained(self):
        source = Path(preview.__file__).read_bytes()
        isolated = self.path / 'isolated-pinned-verifier'
        isolated.mkdir()
        script = isolated / 'package_ui_preview.py'
        script.write_bytes(source)
        result = subprocess.run([sys.executable, '-I', str(script), '--help'],
                                cwd=isolated, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn('Package only screenshots', result.stdout)

    def test_missing_and_invalid_screenshot_block_package(self):
        image = self.path / preview.SCREENSHOTS[0]
        image.unlink()
        with self.assertRaises(FileNotFoundError):
            preview.package(self.path, self.env)
        for invalid in [b'not a PNG', png()[:24], png()[:-1], png()[:-12]]:
            image.write_bytes(invalid)
            with self.assertRaises(ValueError):
                preview.package(self.path, self.env)

    def test_failed_checks_block_package(self):
        for text in ['pending\n', 'FAIL: broken\n', 'PASS: first\nFAIL: second\n']:
            (self.path / preview.CHECKS[0]).write_text(text)
            with self.assertRaises(ValueError):
                preview.package(self.path, self.env)

    def test_cross_run_and_cross_commit_block_release(self):
        preview.package(self.path, self.env)
        for key in ['GITHUB_SHA', 'GITHUB_RUN_ID']:
            wrong = dict(self.env, **{key: 'different'})
            with patch.dict(os.environ, wrong), self.assertRaises(ValueError):
                preview.release_assets(self.path)

    def test_changed_pixels_and_unexpected_files_block_release(self):
        preview.package(self.path, self.env)
        image = self.path / preview.SCREENSHOTS[0]
        image.write_bytes(png() + b'changed')
        with patch.dict(os.environ, self.env), self.assertRaises(ValueError):
            preview.release_assets(self.path)
        image.write_bytes(png())
        manifest = json.loads((self.path / preview.MANIFEST).read_text())
        manifest['screenshots'][0]['file'] = '../outside.png'
        (self.path / preview.MANIFEST).write_text(json.dumps(manifest))
        with patch.dict(os.environ, self.env), self.assertRaises(ValueError):
            preview.release_assets(self.path)

    def test_screenshot_fixtures_are_disposable_and_loaded(self):
        root = Path(__file__).resolve().parents[1]
        destination = self.path / 'generated-project'
        subprocess.run([sys.executable, str(root / 'scripts/prepare_ui_validation.py'), str(destination)], check=True, capture_output=True)
        # Chinese identity labels must survive real HTTP loading without a charset header.
        self.assertIn('<meta charset="utf-8">', (destination / 'fixtures/ecode.html').read_text(encoding='utf-8'))
        session = 'NEU-Lumen/Core/Services/SessionStore.swift'
        repository = 'NEU-Lumen/Core/Services/PortalRepository.swift'
        self.assertNotIn('seedScreenshotSession', (root / session).read_text())
        self.assertNotIn('hasPrefix("--screen=")', (root / repository).read_text())
        generated = (destination / repository).read_text()
        self.assertEqual(generated.count('hasPrefix("--screen=")'), 8)
        # The term loader reads additional school calendars. The screenshot copy
        # must skip it before scheduling either the portal or the academic reads.
        schedule = generated.split('func loadTimetable(starting sunday:', 1)[1].split('func loadTodaySchedule(', 1)[0]
        self.assertLess(schedule.index('hasPrefix("--screen=")'), schedule.index('loadTimetableTerms('))
        self.assertLess(schedule.index('hasPrefix("--screen=")'), schedule.index('loadDisplayWeek('))
        schedule_ui = 'NEU-Lumen/Features/Schedule/ScheduleView.swift'
        self.assertIn('verifySemesterNavigation()', (destination / schedule_ui).read_text())
        self.assertNotIn('verifySemesterNavigation()', (root / schedule_ui).read_text())
        search_ui = 'NEU-Lumen/Features/Schedule/TimetableCourseSearchController.swift'
        self.assertIn('selectHistoricalCourse()', (destination / search_ui).read_text())
        self.assertNotIn('selectHistoricalCourse()', (root / search_ui).read_text())
        self.assertIn('await schedule.verifyCourseSearchNavigation()',
                      (destination / 'NEU-Lumen/App/NEULumenApp.swift').read_text())
        self.assertIn('loadedForEpoch = session.requestEpoch', generated)
        self.assertIn('for key in weekCache.keys {', generated)
        self.assertIn('weekStates[key] = .loaded', generated)
        self.assertIn('weekUpdatedAt[key] = Date()', generated)
        self.assertIn('cardBalance = CardBalance(balance: 66.50', generated)
        self.assertIn('billsCache["\\(billsYear)-\\(billsMonth)"] = cardBills', generated)
        seed = generated.split('func seedUIValidation() {', 1)[1].split('private func require(', 1)[0]
        coverage = ('intelligenceAssignmentPartial = source.hasUnreadData || '
                    'source.loadedPlatformCount < LearningPlatform.allCases.count')
        self.assertIn(coverage, (root / repository).read_text())
        self.assertLess(seed.index(coverage),
                        seed.index('.assignments(intelligenceAssignments, partial: intelligenceAssignmentPartial,'))
        self.assertIn('func seedScreenshotSession()', (destination / session).read_text())
        app = (destination / 'NEU-Lumen/App/NEULumenApp.swift').read_text()
        cg_guard = app.split('guard cg.assignments.count == 3,', 1)[1].split('else {', 1)[0]
        self.assertLess(cg_guard.index('first.problems.count == 2,'),
                        cg_guard.index('first.problems[1].status == .notSubmitted'))
        self.assertLess(app.index('environment.session.seedScreenshotSession()'), app.index('environment.repository.seedUIValidation()'))
        self.assertNotIn('browser.sharedFile', app)
        self.assertIn('struct NativeMailNavigationFixture: View', app)
        self.assertIn('NativeServiceNavigationFixture(service: .mail', app)
        self.assertIn('controller.open(.nativeService(service)', app)
        self.assertIn('case "native-mail": NativeMailNavigationFixture()', app)
        self.assertIn('CampusNavigationController(rootViewController: root)', app)
        self.assertNotIn('NativeMailNavigationFixture', (root / 'NEU-Lumen/App/NEULumenApp.swift').read_text())
        self.assertIn('BrowserDownloadCoordinator()', app)
        self.assertIn('case "downloads":', app)
        self.assertIn('--download-restore-check', app)
        injected = destination / 'NEU-Lumen/App/BrowserDownloadValidation.swift'
        self.assertTrue(injected.is_file())
        self.assertFalse((root / 'NEU-Lumen/App/BrowserDownloadValidation.swift').exists())
        checks = injected.read_text()
        self.assertIn('try bytes(original) == pdf', checks)
        self.assertIn('seedBrowserDownloadScreenshot', checks)
        self.assertIn('verifyBrowserDownloadProcessRestart', checks)

    def test_download_fixture_real_http_routes(self):
        # Real localhost server exercises the integrated GET/POST dispatch, not string matching.
        import http.cookiejar
        from http.server import ThreadingHTTPServer
        import threading
        import urllib.error
        import urllib.request
        import ui_fixture_server
        from browser_download_fixture import PDF

        class QuietHandler(ui_fixture_server.Handler):
            def log_message(self, format, *args):
                pass

        (self.path / 'plain.txt').write_text('ordinary fixture still works')
        with patch.object(sys, 'argv', ['fixture-server', str(self.path)]):
            server = ThreadingHTTPServer(('127.0.0.1', 0), QuietHandler)
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                base = 'http://127.0.0.1:' + str(server.server_port)
                opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))
                def fetch(path, referer=False, body=None):
                    headers = {'Referer': base + '/dl/index'} if referer else {}
                    request = urllib.request.Request(base + path, data=body, headers=headers)
                    with opener.open(request, timeout=5) as response:
                        return response.read(), response.headers.get_content_type()
                self.assertEqual(fetch('/plain.txt')[0], b'ordinary fixture still works')
                self.assertIn(b'Login required', fetch('/dl/document')[0])
                fetch('/dl/index')
                self.assertIn(b'Login required', fetch('/dl/document')[0])  # cookie alone is insufficient
                self.assertEqual(fetch('/dl/document', True), (PDF, 'application/pdf'))
                self.assertEqual(fetch('/dl/reference')[0], PDF)
                self.assertEqual(fetch('/dl/post', True, b'document=fixture')[0], PDF)
                self.assertEqual(fetch('/dl/post-attachment', True, b'document=fixture')[0], PDF)
                with self.assertRaises(urllib.error.HTTPError) as denied:
                    fetch('/dl/post', True)
                with denied.exception as response:
                    self.assertEqual(response.code, 405)
                    self.assertEqual(response.read(), b'GET replay forbidden')
                self.assertEqual(fetch('/dl/same?v=1')[0], b'same-1')
                self.assertEqual(fetch('/dl/same?v=2')[0], b'same-2')
                self.assertEqual(fetch('/dl/attachment')[0], b'NEU-Lumen original attachment')
            finally:
                server.shutdown()
                server.server_close()
                thread.join(timeout=5)

    def test_download_checks_and_twentieth_screenshot_are_required(self):
        self.assertEqual(len(preview.SCREENSHOTS), 64)
        self.assertIn('downloads-light.png', preview.SCREENSHOTS)
        for name in ['download-checks.txt', 'download-restore.txt', 'download-screenshot.txt',
                     'learning-save.txt', 'learning-restore.txt']:
            self.assertIn(name, preview.CHECKS)
            path = self.path / name
            path.write_text('FAIL: download regression\n')
            with self.assertRaises(ValueError):
                preview.package(self.path, self.env)
            path.write_text('PASS: synthetic download fixture\n')
        (self.path / 'downloads-light.png').unlink()
        with self.assertRaises(FileNotFoundError):
            preview.package(self.path, self.env)

    @unittest.skipUnless(os.name == 'posix', 'Requires the CI bash runtime')
    def test_download_screens_require_fresh_markers_between_launches(self):
        source = Path(__file__).with_name('validate_ui.sh').read_text()
        wait = source[source.index('wait_ui_marker() {'):source.index('python3 "$ROOT/scripts/ui_fixture_server.py"')]
        launch = source[source.index('launch_screenshot_page() {'):source.index('xcrun simctl status_bar')]
        capture = source[source.index('# Existing real running download list'):].split('\n\n', 1)[0]
        # A terminating process can still publish a PASS after an early cleanup.
        script = r'''
set -euo pipefail
CONTAINER=$1; OUTPUT=$1; MODE=$2; SIM_ID=test
marker="$CONTAINER/Documents/download-screenshot.txt"
echo 'PASS: previous run' > "$marker"
sleep() { :; }
xcrun() {
  case "$2" in
    terminate)
      echo terminate >> "$OUTPUT/events"
      echo 'PASS: late writer' > "$marker" ;;
    launch)
      local screen="${6#--screen=}"
      if [[ -f "$marker" ]]; then echo stale >> "$OUTPUT/events"; fi
      echo "$screen" >> "$OUTPUT/events"
      echo "PASS: screenshot page mounted $screen" > "$CONTAINER/Documents/screen-ready.txt"
      case "$screen:$MODE" in
        native-downloads:*) echo 'PASS: native-downloads' > "$marker" ;;
        downloads:fresh) echo 'PASS: current downloads' > "$marker" ;;
        downloads:fail) echo 'FAIL: current downloads' > "$marker" ;;
      esac ;;
    io) echo screenshot >> "$OUTPUT/events" ;;
  esac
}
''' + wait + launch + '\nlaunch_screenshot_page native-downloads\n' + capture
        for mode in ('fresh', 'missing', 'fail'):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                (root / 'Documents').mkdir()
                run = subprocess.run(['bash', '-c', script, 'download-test', tmp, mode],
                                     capture_output=True, text=True, timeout=10)
                events = ['terminate', 'native-downloads', 'terminate', 'downloads']
                if mode == 'fresh':
                    self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
                    self.assertEqual((root / 'download-screenshot.txt').read_text(), 'PASS: current downloads\n')
                    events.append('screenshot')
                else:
                    self.assertNotEqual(run.returncode, 0, 'Only a current download PASS may allow capture')
                    with self.assertRaises((FileNotFoundError, ValueError)):
                        preview.check_info(root, ('download-screenshot.txt',))
                self.assertEqual((root / 'events').read_text().splitlines(), events)

    def test_readme_and_workflow_contract(self):
        root = Path(__file__).resolve().parents[1]
        readme = (root / 'README.md').read_text()
        self.assertNotIn('docs/screenshots/', readme)
        self.assertNotIn('AquaCore', readme)
        self.assertNotIn('三次', readme)
        self.assertIn('模拟器', readme)
        self.assertIn('/releases/download/nightly/home-light.png', readme)
        workflow = (root / '.github/workflows/build-unsigned.yml').read_text()
        self.assertEqual(workflow.count('cron: "17 19 * * *"'), 1)
        self.assertEqual(workflow.count('--dir release-assets/ui-preview'), 3)
        self.assertIn('run: python3 scripts/publish_nightly.py', workflow)
        concurrency = workflow.split("concurrency:", 1)[1].split("jobs:", 1)[0]
        self.assertIn("cancel-in-progress: ${{ github.event_name == 'pull_request' }}", concurrency)
        prepare = (root / 'scripts/prepare_ui_validation.py').read_text()
        self.assertIn('contains("--screen=grades") ? "成绩" : "作业"', prepare)
        self.assertNotIn('bash scripts/validate_ui.sh\n          fi', workflow)
    @unittest.skipUnless(os.name == 'posix', 'Requires the CI bash runtime')
    def test_journey_launch_delivers_current_native_evidence_to_the_packager(self):
        source = (Path(__file__).resolve().parents[1] / 'scripts/validate_ui.sh').read_text()
        wait = source.split('wait_ui_marker() {', 1)[1].split('\n}', 1)[0]
        launch = source.split('launch_screenshot_page() {', 1)[1].split('\n}', 1)[0]
        marker = 'campus-entrances-screenshot.txt'
        # Exercise the same two Bash functions that the full and nightly loops use.
        # Only simctl and sleep are stubbed; marker validation/copy and packager are real.
        script = r"""
set -euo pipefail
CONTAINER=$1; OUTPUT=$2; MODE=$3; SIM_ID=test
sleep() { :; }
xcrun() {
  case "$2" in
    terminate) echo 'PASS: old writer' > "$CONTAINER/Documents/campus-entrances-screenshot.txt" ;;
    launch)
      echo 'PASS: screenshot page mounted campus-journey' > "$CONTAINER/Documents/screen-ready.txt"
      case "$MODE" in
        fresh) echo 'PASS: current test-only journey check' > "$CONTAINER/Documents/campus-entrances-screenshot.txt" ;;
        fail) echo 'FAIL: current journey rejected' > "$CONTAINER/Documents/campus-entrances-screenshot.txt" ;;
      esac ;;
  esac
}
""" + 'wait_ui_marker() {' + wait + '\n}\nlaunch_screenshot_page() {' + launch + '\n}\nlaunch_screenshot_page campus-journey'
        for mode in ('fresh', 'missing', 'fail'):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                (root / 'Documents').mkdir()
                output = root / 'artifact'
                output.mkdir()
                run = subprocess.run(['bash', '-c', script, 'test-journey', str(root), str(output), mode],
                                     capture_output=True, text=True, timeout=10)
                if mode == 'fresh':
                    self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
                    self.assertEqual((output / marker).read_bytes(), b'PASS: current test-only journey check\n')
                    self.assertTrue(preview.check_info(output, (marker,)))
                else:
                    self.assertNotEqual(run.returncode, 0, 'Mounted page or old writer must not pass')
                    with self.assertRaises((FileNotFoundError, ValueError)):
                        preview.check_info(output, (marker,))

    @unittest.skipUnless(os.name == 'posix', 'Requires the CI bash runtime')
    def test_screenshot_launch_stops_old_marker_writer(self):
        source = (Path(__file__).resolve().parents[1] / 'scripts/validate_ui.sh').read_text()
        function = 'launch_screenshot_page() {' + source.split('launch_screenshot_page() {', 1)[1].split('\nxcrun simctl status_bar', 1)[0]
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / 'Documents').mkdir()
            # An old process can publish its marker while simctl terminates it.
            script = r'''
set -eu
CONTAINER="$1"
OUTPUT="$1"
SIM_ID=synthetic
old_writer=1
xcrun() {
  if [[ "$2" == terminate ]]; then old_writer=0; return; fi
  if [[ "$2" == launch ]]; then
    if [[ "$old_writer" == 1 ]]; then
      printf 'PASS: screenshot page mounted downloads' > "$CONTAINER/Documents/screen-ready.txt"
    else
      printf 'PASS: screenshot page mounted home' > "$CONTAINER/Documents/screen-ready.txt"
    fi
  fi
}
wait_ui_marker() { cp "$CONTAINER/Documents/$1" "$OUTPUT/$1"; }
''' + function + '\nlaunch_screenshot_page home\n'
            result = subprocess.run(['bash', '-c', script, 'launcher-test', str(root)], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            broken = script.replace('  xcrun simctl terminate "$SIM_ID" edu.neu.lumen >/dev/null 2>&1 || true', '')
            result = subprocess.run(['bash', '-c', broken, 'launcher-test', str(root)], capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0, 'The stale-page negative control must fail')

    def test_every_checked_screen_has_content_expectations(self):
        root = Path(__file__).resolve().parents[1]
        shell = (root / 'scripts/verify_ui_screenshots.sh').read_text()
        checker = (root / 'scripts/check_system_island.swift').read_text()
        lists = re.findall(r'(?:HEADERS|SCREENS)=\(([^)]+)\)', shell)
        self.assertEqual(len(lists), 4)
        screens = {screen for names in lists for screen in names.split()}
        expectations = set(re.findall(r'^\s*"([^"\n]+)": \[', checker, re.M))
        self.assertFalse(screens - expectations)
        self.assertTrue(screens.issubset({name.removesuffix('-light.png') for name in preview.SCREENSHOTS}))

    def test_exact_new_snapshots_and_required_checks(self):
        self.assertEqual(len(preview.SCREENSHOTS), 64)
        self.assertEqual(len(preview.CHECKS), 34)
        self.assertEqual(len(set(preview.SCREENSHOTS)), 64)
        self.assertEqual(len(set(preview.CHECKS)), 34)
        for screen in ['native-ecode', 'native-electricity', 'native-bills', 'services-directory']:
            self.assertIn(screen + '-light.png', preview.SCREENSHOTS)
        self.assertIn('ecode-screenshot.txt', preview.CHECKS)
        self.assertIn('telephone-screenshot.txt', preview.CHECKS)
        for kind in preview.LIVE_KINDS:
            self.assertIn(f'live-expanded-{kind}-light.png', preview.SCREENSHOTS)
        self.assertIn('live-expanded-ax-stale-light.png', preview.SCREENSHOTS)
        for name in (preview.LAYOUT_CHECK, 'affairs-card-margins.txt', *(f'{s}-screenshot.txt' for s in preview.NATIVE_SCREENS)):
            path = self.path / name
            original = path.read_bytes()
            path.unlink()
            with self.assertRaises(FileNotFoundError):
                preview.package(self.path, self.env)
            path.write_text('FAIL: native/layout regression\n')
            with self.assertRaises(ValueError):
                preview.package(self.path, self.env)
            path.write_bytes(original)
        for name in (*preview.LIVE_SCREENSHOTS, *(f'{s}-light.png' for s in preview.NATIVE_SCREENS)):
            path = self.path / name
            path.unlink()
            with self.assertRaises(FileNotFoundError):
                preview.package(self.path, self.env)
            path.write_bytes(png())

    def test_real_measurement_matrix_not_only_a_pass_flag(self):
        path = self.path / preview.LAYOUT_CHECK
        valid = layout_marker()
        coverage = preview.LAYOUT_COVERAGE
        self.assertEqual((len(coverage['kinds']) * len(coverage['variants']) + 2)
                         * len(coverage['widths_pt']) * len(coverage['dynamic_types']), 174)
        self.assertEqual(2 * len(coverage['widths_pt']) * len(coverage['dynamic_types']), 12)
        self.assertEqual(len(preview.layout_case_keys()), 186)
        bad_coverage = dict(coverage, shared_view_cases=54)
        for invalid in ['PASS: geometry only\n',
                        valid.replace(json.dumps(coverage), json.dumps(bad_coverage)),
                        '\n'.join(valid.splitlines()[:-1]),
                        valid + '\n' + valid.splitlines()[-1],
                        valid.replace('content=94.0', 'content=131.0', 1),
                        valid.replace('actual-bounds=4', 'actual-bounds=0', 1)]:
            path.write_text(invalid)
            with self.assertRaises(ValueError):
                preview.package(self.path, self.env)
        path.write_text(valid)
        manifest = preview.package(self.path, self.env)
        self.assertEqual(manifest['live_activity_layout'], coverage)
        self.assertIn('非系统灵动岛截屏/非真机', manifest['live_activity_preview']['notice'])

    def test_system_island_requires_all_three_actual_expanded_cases(self):
        path = self.path / 'system-island-checks.txt'
        valid = path.read_text()
        for invalid in ['PASS: generic flag only', valid.splitlines()[0], valid + '\n' + valid.splitlines()[0]]:
            path.write_text(invalid)
            with self.assertRaises(ValueError):
                preview.package(self.path, self.env)
        path.write_text(valid)
        preview.package(self.path, self.env)
        path.write_text('IOServiceMatchingfailed for: AppleM2ScalerParavirtDriver\n' + valid)
        preview.package(self.path, self.env)

    def test_check_evidence_hash_cannot_change_after_packaging(self):
        manifest = preview.package(self.path, self.env)
        self.assertEqual(tuple(item['file'] for item in manifest['required_checks']), preview.CHECKS)
        path = self.path / 'academic-center-screenshot.txt'
        path.write_text('PASS: different synthetic run\n')
        with patch.dict(os.environ, self.env), self.assertRaises(ValueError):
            preview.release_assets(self.path)

    def test_probe_hooks_keep_actual_layout_and_fail_closed(self):
        import ui_layout_fixture
        root = Path(__file__).resolve().parents[1]
        source = (root / 'NEU-Lumen/Core/Services/LiveActivityExpandedContent.swift').read_text()
        instrumented = ui_layout_fixture.instrument(source)
        restored = instrumented
        for old, new in reversed(ui_layout_fixture.HOOKS):
            self.assertEqual(restored.count(new), 1)
            restored = restored.replace(new, old)
        self.assertEqual(restored, source)
        self.assertIn('Text(timerInterval: now...target, countsDown: true)', instrumented)
        self.assertIn('subviews[0].sizeThatFits(.unspecified)', instrumented)
        self.assertIn('subviews[index].place(', instrumented)
        with self.assertRaises(RuntimeError):
            ui_layout_fixture.instrument(source.replace('var compact = false', 'var compact = true'))
        fixture = (root / 'scripts/live_activity_ui_fixture.swift').read_text()
        for term in ['UIHostingController', 'host.sizeThatFits(in:', 'observation.bounds',
                     'LiveActivityMetricLayout {', 'Text(timerInterval:', 'intersection(',
                     'bodies.count == 1', 'sharedCount == 174', 'metricCount == 12',
                     'negativeCount == 2', 'negative-overlap', 'negative-oversize', 'accessibility3']:
            self.assertIn(term, fixture)
        self.assertNotIn('metricPlan(width:', fixture)
        self.assertNotIn('.clipped()', fixture)

    def test_fixture_copies_native_sources_and_only_explicit_debug_seeds(self):
        root = Path(__file__).resolve().parents[1]
        paths = ['NEU-Lumen/App/NEULumenApp.swift',
                 'NEU-Lumen/Core/Services/LiveActivityExpandedContent.swift',
                 'NEU-Lumen/Core/Services/PortalRepository.swift',
                 'NEU-Lumen/Features/Academic/AcademicWebSyncSheet.swift',
                 'NEU-Lumen/Core/Models/AcademicPageReader.swift',
                 'Tests/Learning/PersistenceValidation.swift']
        original = {path: (root / path).read_bytes() for path in paths}
        destination = self.path / 'native-generated-project'
        subprocess.run([sys.executable, str(root / 'scripts/prepare_ui_validation.py'), str(destination)],
                       check=True, capture_output=True)
        for path in paths:
            self.assertEqual((root / path).read_bytes(), original[path])
        app = (destination / 'NEU-Lumen/App/NEULumenApp.swift').read_text()
        for view in ('NativeServiceNavigationFixture(service: .academic', 'AcademicCalendarView()', 'PersonalAcademicProgramDetail(program:',
                     'LiveActivityExpandedPreview(', 'runLiveActivityLayoutChecks()',
                     'runAcademicWebSyncChecks(environment)', 'verifyLearningProcessRestart(save: save'):
            self.assertIn(view, app)
        helper = (destination / 'NEU-Lumen/App/NativeUIFixture.swift').read_text()
        self.assertLess(helper.index('await repo.ensureLoadedForCurrentUser()'), helper.index('repo.seedAcademicPreview('))
        for term in ('#if DEBUG', 'repo.seedAcademicPreview(', 'verifyAcademicUIValidation(environment)',
                     'SYNTH-TERM', 'SYNTH-PLAN', 'SYNTH-C-1'):
            self.assertIn(term, helper)
        self.assertNotIn('evaluateJavaScript("fetch(', helper)
        self.assertEqual((destination / 'NEU-Lumen/App/LearningPersistenceValidation.swift').read_bytes(),
                         original['Tests/Learning/PersistenceValidation.swift'])
        for path in paths[3:5]:
            self.assertEqual((destination / path).read_bytes(), original[path])
        for name in ('NativeUIFixture.swift', 'LiveActivityUIFixture.swift', 'AcademicWebSyncFixture.swift',
                     'LearningPersistenceValidation.swift'):
            self.assertFalse((root / 'NEU-Lumen/App' / name).exists())

    def test_prepare_refuses_production_or_nested_destination(self):
        root = Path(__file__).resolve().parents[1]
        for target in (root, root / 'build/never-fixture'):
            result = subprocess.run([sys.executable, str(root / 'scripts/prepare_ui_validation.py'), str(target)],
                                    capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('outside the production repository', result.stderr)

    def test_simulator_launches_matrix_and_all_native_routes(self):
        root = Path(__file__).resolve().parents[1]
        shell = (root / 'scripts/validate_ui.sh').read_text()
        self.assertIn('--live-activity-layout-checks', shell)
        self.assertIn('wait_ui_marker live-activity-layout-checks.txt', shell)
        self.assertIn('from package_ui_preview import CHECKS', shell)
        for token in (*preview.LIVE_KINDS, 'ax-stale', *preview.NATIVE_SCREENS):
            self.assertIn(token, shell)
        for token in ('--download-checks', '--download-save-check', '--download-restore-check',
                      '--live-activity-data-checks', '--live-activity-checks', '--browser-checks',
                      '--session-${STAGE}-check'):
            self.assertIn(token, shell)
    def test_identity_evidence_and_negative_controls_fail_closed(self):
        path = self.path / preview.ACADEMIC_WEB_CHECK
        valid = academic_marker()
        invalid = [
            'PASS: without real identity evidence\n',
            valid.replace('CASE: wrong-account\n', ''),
            valid + '\nCASE: same-account',
            valid.replace('"requests": 2', '"requests": 0', 1),
            valid.replace('"accepted": true', '"accepted": 1', 1),
            valid.replace('NEGATIVE-CONTROL: unsafe-page-world-spoof-accepted', ''),
        ]
        for text in invalid:
            path.write_text(text)
            with self.assertRaisesRegex(ValueError, 'WebKit identity/account evidence'):
                preview.package(self.path, self.env)
        path.write_text(valid)
        layout = self.path / preview.LAYOUT_CHECK
        for name in preview.LAYOUT_NEGATIVE_CONTROLS:
            layout.write_text(layout_marker().replace('NEGATIVE-CONTROL: ' + name, ''))
            with self.assertRaisesRegex(ValueError, 'negative-control rejection'):
                preview.package(self.path, self.env)
        layout.write_text(layout_marker())
        preview.package(self.path, self.env)

    def test_academic_fixture_actual_local_http_identity_counts(self):
        import http.cookiejar
        from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
        import threading
        import urllib.request
        from academic_fixture_server import handle_academic_fixture

        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                if not handle_academic_fixture(self):
                    self.send_error(404)
            def log_message(self, format, *args):
                pass

        server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        base = 'http://127.0.0.1:' + str(server.server_port)
        try:
            for index, mode in enumerate(('same', 'wrong', 'spoof', 'change')):
                opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))
                identifier = 'unit-identity-' + str(index)
                with opener.open(base + '/jwapp/sys/synthetic/identity.html?id=' + identifier + '&mode=' + mode + '&account=SYNTH-A', timeout=5) as response:
                    body = response.read()
                    self.assertIn('HttpOnly', response.headers['Set-Cookie'])
                    self.assertIn('合成账号隔离课程'.encode(), body)
                    if mode == 'spoof':
                        self.assertIn(b'window.__academicSpoofFetchCalls', body)
                for count in (1, 2):
                    with opener.open(base + '/jwapp/sys/homeapp/api/home/currentUser.do', timeout=5) as response:
                        value = json.load(response)
                    expected = 'SYNTH-B' if mode in ('wrong', 'spoof') or (mode == 'change' and count == 2) else 'SYNTH-A'
                    self.assertEqual(value, {'code': '0', 'datas': {'userId': expected}})
                    with opener.open(base + '/academic-fixture/evidence?id=' + identifier, timeout=5) as response:
                        self.assertEqual(json.load(response), {'requests': count})
            with urllib.request.urlopen(base + '/jwapp/sys/homeapp/api/home/currentUser.do', timeout=5) as response:
                self.assertEqual(json.load(response), {'code': '401'})
        finally:
            server.shutdown()
            server.server_close()
            thread.join(timeout=5)


if __name__ == '__main__':
    unittest.main()
