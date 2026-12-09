"""Offline orchestration tests. Only the full macOS gate proves an expanded island."""
import hashlib
import json
import signal
from unittest.mock import Mock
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

    def add_recording(self):
        folder = frames.frame_dir(self.root, self.kind)
        folder.mkdir(parents=True)
        (folder / 'baseline.png').write_bytes(self.picture(b'background'))
        (folder / 'display.mp4').write_bytes(b'original mock movie')
        capture = {'kind': self.kind, 'video_sha256': frames.digest(folder / 'display.mp4'),
                   'baseline_sha256': frames.digest(folder / 'baseline.png'), 'armed_s': 1,
                   'acknowledged_s': 2, 'end_s': 10}
        (folder / 'capture.json').write_text(json.dumps(capture))
        return folder

    @staticmethod
    def picture(payload):
        # Opaque fake pixels for isolated orchestration tests only.
        return b'X' * 16 + bytes.fromhex('000004b600000a3e') + payload

    def fake_decode(self, decoder, movie, output, index=None):
        self.assertEqual(movie.read_bytes(), b'original mock movie')
        indices = [0, 1, 2] if index is None else [index]
        for i in indices:
            (output / f'frame-{i:02}.png').write_bytes(self.picture(str(i).encode()))
        return [dict(index=i, timeValue=i, timeScale=2) for i in indices]

    def test_winner_requires_independent_redecode_and_stale_output_is_refused(self):
        folder = self.add_recording()
        with patch.object(frames, 'decode', side_effect=self.fake_decode) as decode, \
                patch.object(frames, 'matches', side_effect=lambda o, image, k:
                             k == 'island-background' or image.name == 'frame-02.png'):
            frames.select(self.root, self.kind, 'ocr', 'decoder')
            result = self.root / 'system-island-nextCourse.png'
            self.assertEqual(result.read_bytes(), self.picture(b'2'))
            self.assertEqual(decode.call_count, 2)
            self.assertEqual(decode.call_args.args[-1], 2)
            proof = json.loads((folder / 'selection.json').read_text())
            self.assertEqual(proof['frame_sha256'], hashlib.sha256(self.picture(b'2')).hexdigest())
            self.assertEqual(proof['video_sha256'], frames.digest(folder / 'display.mp4'))
            with self.assertRaisesRegex(ValueError, 'existing canonical'):
                frames.select(self.root, self.kind, 'ocr', 'decoder')

    def test_no_frame_or_altered_redecode_never_creates_output(self):
        folder = self.add_recording()
        (folder / 'frame-01.png').write_bytes(b'stale forged PNG outside decoder')
        with patch.object(frames, 'decode', side_effect=self.fake_decode), \
                patch.object(frames, 'matches', side_effect=lambda o, image, k: k == 'island-background'), \
                self.assertRaisesRegex(ValueError, 'none of 2'):
            frames.select(self.root, self.kind, 'ocr', 'decoder')
        def altered(decoder, movie, output, index=None):
            samples = self.fake_decode(decoder, movie, output, index)
            if index is not None:
                (output / f'frame-{index:02}.png').write_bytes(b'wrong')
            return samples
        with patch.object(frames, 'decode', side_effect=altered), patch.object(frames, 'matches', return_value=True), \
                self.assertRaisesRegex(ValueError, 'Independent re-decode'):
            frames.select(self.root, self.kind, 'ocr', 'decoder')
        self.assertFalse((self.root / 'system-island-nextCourse.png').exists())
        self.assertFalse((folder / 'selection.json').exists())

    def test_negative_control_required_in_both_still_and_video(self):
        self.add_recording()
        for excluded, reason in [('baseline.png', 'baseline must show Settings'), ('frame-00.png', 'recording must start')]:
            with self.subTest(excluded=excluded), patch.object(frames, 'decode', side_effect=self.fake_decode), \
                    patch.object(frames, 'matches', side_effect=lambda o, image, k: image.name != excluded), \
                    self.assertRaisesRegex(ValueError, reason):
                frames.select(self.root, self.kind, 'ocr', 'decoder')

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

    def test_capture_arms_after_first_recorded_frame_and_finalizes_on_all_paths(self):
        for mode in ('ok', 'no-first-frame', 'no-ack', 'bad-stop'):
            with self.subTest(mode=mode):
                output = self.root / mode
                output.mkdir()
                arm = output / f'system-island-arm-{self.kind}.txt'
                sent = arm.with_name('system-island-sent.txt')
                arm.with_name(f'system-island-background-{self.kind}.txt').write_text(f'BACKGROUND: {self.kind}')
                ticks = iter(range(1000))
                def shot(argv, **kwargs):
                    self.assertEqual(argv[:-1], ['xcrun', 'simctl', 'io', 'selected-device', 'screenshot'])
                    self.assertFalse(arm.exists())
                    self.assertEqual(Path(argv[-1]).name, 'baseline.png')
                    Path(argv[-1]).write_bytes(b'test baseline')
                proc = Mock()
                proc.poll.return_value = None
                proc.wait.return_value = 1 if mode == 'bad-stop' else 0
                def record(argv, **kwargs):
                    self.assertEqual(argv[:-1], ['xcrun', 'simctl', 'io', 'selected-device', 'recordVideo', '--codec=h264'])
                    self.assertFalse(arm.exists())
                    if mode != 'no-first-frame':
                        kwargs['stderr'].write(b'Recording started\n')
                        kwargs['stderr'].flush()
                    Path(argv[-1]).write_bytes(b'original mock movie')
                    return proc
                def sleep(seconds):
                    if arm.exists() and mode != 'no-ack':
                        sent.write_text('PASS: real ActivityKit background alert sent; synthetic data')
                with patch.object(subprocess, 'run', side_effect=shot) as stills, \
                        patch.object(subprocess, 'Popen', side_effect=record), patch.object(frames.time, 'sleep', side_effect=sleep), \
                        patch.object(frames.time, 'monotonic', side_effect=lambda: next(ticks)):
                    if mode == 'ok':
                        frames.capture(output, self.kind, 'selected-device', arm)
                    else:
                        with self.assertRaises(ValueError):
                            frames.capture(output, self.kind, 'selected-device', arm)
                self.assertEqual(stills.call_count, 1)
                proc.send_signal.assert_called_once_with(signal.SIGINT)
                self.assertEqual((frames.frame_dir(output, self.kind) / 'capture.json').exists(), mode == 'ok')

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
