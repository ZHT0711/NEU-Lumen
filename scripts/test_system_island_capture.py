"""Offline orchestration tests. Only the full macOS gate proves an expanded island."""
import hashlib
import plistlib
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import island_frames as frames
import island_sim_identity as ident


class EvidenceTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.kind = 'nextCourse'

    def add_frames(self):
        directory = frames.frame_dir(self.root, self.kind)
        directory.mkdir(parents=True)
        for name, contents in [('baseline.png', b'background'), ('frame-00.png', b'early'),
                               ('frame-01.png', b'original PNG bytes from the system')]:
            (directory / name).write_bytes(contents)
        return directory

    def test_winning_frame_is_byte_identical_and_stale_destination_is_refused(self):
        source = self.add_frames() / 'frame-01.png'
        with patch.object(frames, 'matches', side_effect=lambda o, image, k: k == 'island-background' or image == source):
            frames.select(self.root, self.kind, 'ocr')
            result = self.root / 'system-island-nextCourse.png'
            self.assertEqual(hashlib.sha256(result.read_bytes()).digest(), hashlib.sha256(source.read_bytes()).digest())
            with self.assertRaisesRegex(ValueError, 'existing canonical'):
                frames.select(self.root, self.kind, 'ocr')

    def test_no_matching_frame_never_creates_output(self):
        self.add_frames()
        with patch.object(frames, 'matches', side_effect=lambda o, image, k: k == 'island-background'), self.assertRaisesRegex(ValueError, 'none of 2'):
            frames.select(self.root, self.kind, 'ocr')
        self.assertFalse((self.root / 'system-island-nextCourse.png').exists())

    def test_matching_baseline_is_not_fresh_evidence(self):
        self.add_frames()
        with patch.object(frames, 'matches', return_value=False), self.assertRaisesRegex(ValueError, 'baseline must show Settings'):
            frames.select(self.root, self.kind, 'ocr')

    def test_only_content_mismatch_is_recoverable(self):
        for code, output, expected in [(65, 'missing', False), (1, 'Vision unavailable', RuntimeError),
                                       (-5, 'trap', RuntimeError), (0, 'PASS: another kind', ValueError),
                                       (0, 'PASS: actual system expanded nextCourse; title and metric visible above Settings; simulator synthetic data', True)]:
            with self.subTest(code=code, output=output), patch.object(subprocess, 'run',
                    return_value=subprocess.CompletedProcess([], code, stdout=output)):
                if isinstance(expected, type):
                    with self.assertRaises(expected):
                        frames.matches('ocr', self.root / 'frame.png', self.kind)
                else:
                    self.assertIs(frames.matches('ocr', self.root / 'frame.png', self.kind), expected)

    def test_capture_arms_only_after_baseline_and_waits_for_alert(self):
        for acknowledge in (True, False):
            with self.subTest(acknowledge=acknowledge):
                output = self.root / str(acknowledge)
                arm = output.parent / f'system-island-arm-{self.kind}.txt'
                sent = arm.with_name('system-island-sent.txt')
                arm.with_name(f'system-island-background-{self.kind}.txt').write_text(f'BACKGROUND: {self.kind}')
                times = iter(range(0, 100, 2))
                def shot(argv, **kwargs):
                    target = Path(argv[-1])
                    self.assertEqual(argv[:-1], ['xcrun', 'simctl', 'io', 'selected-device', 'screenshot'])
                    self.assertEqual(arm.exists(), target.name != 'baseline.png')
                    self.assertGreater(kwargs['timeout'], 0)
                    target.write_bytes(b'fixture PNG')
                    if acknowledge and arm.exists():
                        sent.write_text('PASS: real ActivityKit background alert sent; synthetic data')
                with patch.object(subprocess, 'run', side_effect=shot), patch.object(frames.time, 'sleep'), \
                        patch.object(frames.time, 'monotonic', side_effect=lambda: next(times)):
                    if acknowledge:
                        frames.capture(output, self.kind, 'selected-device', arm)
                    else:
                        with self.assertRaisesRegex(ValueError, 'No ActivityKit alert'):
                            frames.capture(output, self.kind, 'selected-device', arm)
                arm.unlink()
                sent.unlink(missing_ok=True)
                candidates = list(frames.frame_dir(output, self.kind).glob('frame-*.png'))
                self.assertGreater(len(candidates), 1)
                self.assertLessEqual(len(candidates), 30)

    def test_identity_verified_against_each_macho_not_only_info_plist(self):
        ident.prepare(self.root)
        sim = self.root / 'sim-entitlements'
        keychain = 'keychain-access-groups'
        app = plistlib.loads((sim / (ident.APP + '.plist')).read_bytes())
        ext = plistlib.loads((sim / (ident.EXT + '.plist')).read_bytes())
        self.assertEqual(app[keychain], [ident.APP])
        self.assertEqual(ext[keychain], [ident.EXT])
        (self.root / 'Info.plist').write_bytes(plistlib.dumps(
            {'CFBundleExecutable': 'test-binary', 'CFBundleIdentifier': ident.EXT}))
        for value, correct in [(ext, True), (app, False)]:
            raw = plistlib.dumps(value)
            (self.root / 'test-binary').write_bytes(b'x' * 32 + raw)
            listing = f'Section\n  sectname __entitlements\n   segname __TEXT\n      addr 0x1000\n      size {len(raw):#x}\n    offset 32\n     align 2^0 (1)\n'
            with patch.object(subprocess, 'check_output', return_value=listing):
                if correct:
                    ident.verify(self.root, ident.EXT)
                else:
                    with self.assertRaisesRegex(ValueError, 'do not match'):
                        ident.verify(self.root, ident.EXT)
            for invalid in ('', listing + listing, listing.replace('offset 32', 'offset 999999')):
                with self.assertRaises(ValueError):
                    ident.embedded(b'x' * 32 + raw, invalid)


if __name__ == '__main__':
    unittest.main()
