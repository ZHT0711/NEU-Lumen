"""Capture original full-display frames as a real ActivityKit alert is issued.

The capture host has no reliable Vision. The separate verifier checks these frames
with the same OCR as the release gate, copying one whole PNG or failing closed.
"""
import hashlib
import json
import signal
import tempfile
from datetime import datetime, timezone
from pathlib import Path
import shutil
import subprocess
import sys
import time

KINDS = ('nextCourse', 'custom', 'electricBalance')
MISMATCH = 65


def frame_dir(root, kind):
    if kind not in KINDS:
        raise ValueError('Unsupported system island kind')
    return root / 'island-frames' / kind


def capture(root, kind, simulator, arm):
    frames = frame_dir(root, kind)
    frames.mkdir(parents=True, exist_ok=False)
    if arm.name != f'system-island-arm-{kind}.txt' or arm.exists():
        raise ValueError('Refusing stale or incorrect capture handshake')
    sent = arm.with_name('system-island-sent.txt')
    def shot(path):
        subprocess.run(['xcrun', 'simctl', 'io', simulator, 'screenshot', str(path)],
                       check=True, timeout=12)
    # The baseline is never an eligible result; the fixture cannot send until armed.
    background = arm.with_name(f'system-island-background-{kind}.txt')
    deadline = time.monotonic() + 12
    while not background.exists():
        if time.monotonic() >= deadline:
            raise ValueError('Fixture did not confirm it entered the background')
        time.sleep(0.1)
    if background.read_text() != f'BACKGROUND: {kind}':
        raise ValueError('Invalid background handshake')
    # A simctl still may suppress the Island itself. Use it only as a negative
    # control. Never take a simctl screenshot while recording the alert.
    shot(frames / 'baseline.png')
    if sent.exists():
        raise ValueError('Fixture sent before capture was armed')
    movie = frames / 'display.mp4'
    log = frames / 'recorder.log'
    with log.open('xb') as out:
        process = subprocess.Popen(['xcrun', 'simctl', 'io', simulator, 'recordVideo',
                                    '--codec=h264', str(movie)], stdout=out, stderr=out)
        try:
            start = time.monotonic()
            while 'recording started' not in log.read_text(errors='replace').lower():
                if process.poll() is not None or time.monotonic() - start >= 18:
                    raise ValueError('Simulator recorder did not confirm its first frame: ' + log.read_text()[-500:])
                time.sleep(0.1)
            first = time.monotonic()
            first_utc = datetime.now(timezone.utc).isoformat()
            time.sleep(1)  # Capture an unarmed Settings frame on the same video stream.
            if process.poll() is not None or sent.exists():
                raise ValueError('Recording stopped or alert sent before arming')
            arm.write_text('capture ready\n')
            armed = time.monotonic() - first
            while not sent.exists():
                if process.poll() is not None or time.monotonic() - first >= 15:
                    raise ValueError('No ActivityKit alert acknowledgement during recording')
                time.sleep(0.1)
            receipt = sent.read_text()
            if not receipt.startswith('PASS: real ActivityKit background alert sent;'):
                raise ValueError('ActivityKit update reported failure')
            acknowledged = time.monotonic() - first
            time.sleep(8)
            if process.poll() is not None:
                raise ValueError('Simulator stopped recording before the capture window ended')
            end = time.monotonic() - first
        finally:
            if process.poll() is None:
                process.send_signal(signal.SIGINT)  # simctl finalizes the original container on Ctrl-C.
            try:
                code = process.wait(timeout=20)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait(timeout=5)
                raise
    if code != 0 or not movie.is_file() or not movie.stat().st_size:
        raise ValueError(f'Capture did not finalize ({code}): ' + log.read_text()[-500:])
    (frames / 'capture.json').write_text(json.dumps({
        'kind': kind, 'simulator': simulator, 'video_sha256': digest(movie),
        'baseline_sha256': digest(frames / 'baseline.png'), 'first_frame_utc': first_utc,
        'activity_acknowledgement': receipt,
        'armed_s': armed, 'acknowledged_s': acknowledged, 'end_s': end}, indent=2))


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def decode(decoder, movie, folder, index=None):
    args = [str(decoder), str(movie), str(folder)]
    if index is not None:
        args.append(str(index))
    result = subprocess.run(args, capture_output=True, text=True, timeout=90)
    if result.returncode != 0:
        raise RuntimeError(f'Cannot decode original {movie}: {result.stderr[-1200:]}')
    return json.loads(result.stdout)


def matches(verifier, image, kind):
    response = subprocess.run([str(verifier), str(image), kind], stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, text=True, timeout=20)
    if response.returncode == MISMATCH:
        print(f'{image.name} ({kind}): {response.stdout.strip()[-300:]}')
        return False
    if response.returncode != 0:
        raise RuntimeError(f'Cannot verify {image.name}: {response.stdout[-1000:]}')
    expected = ('PASS: Settings background before the system island update' if kind == 'island-background' else
                f'PASS: actual system expanded {kind}; title and metric visible above Settings; simulator synthetic data')
    if expected not in response.stdout.splitlines():
        raise ValueError('OCR returned success without the exact per-kind evidence')
    return True


def select(root, kind, verifier, decoder):
    frames = frame_dir(root, kind)
    dest = root / f'system-island-{kind}.png'
    if dest.exists():
        raise ValueError('Refusing an existing canonical screenshot')
    movie = frames / 'display.mp4'
    capture = json.loads((frames / 'capture.json').read_text())
    if (capture['kind'] != kind or digest(movie) != capture['video_sha256'] or
            digest(frames / 'baseline.png') != capture['baseline_sha256'] or
            not 0 < capture['armed_s'] <= capture['acknowledged_s'] < capture['end_s']):
        raise ValueError('Original display capture or timing does not match')
    if not matches(verifier, frames / 'baseline.png', 'island-background'):
        raise ValueError(f'{kind}: baseline must show Settings without the expanded test activity')
    # Never accept PNGs supplied beside the video. Decode in a new empty directory.
    with tempfile.TemporaryDirectory() as tmp, tempfile.TemporaryDirectory() as independent:
        folder = Path(tmp)
        samples = decode(decoder, movie, folder)
        if not 2 <= len(samples) <= 30 or [s['index'] for s in samples] != list(range(len(samples))):
            raise ValueError('Incomplete bounded original display frames')
        if not matches(verifier, folder / 'frame-00.png', 'island-background'):
            raise ValueError(f'{kind}: recording must start on Settings without the final alert')
        for sample in samples[1:]:
            index = sample['index']
            name = f'frame-{index:02}.png'
            image = folder / name
            if not matches(verifier, image, kind):
                continue
            # Re-open the immutable original and separately decode this exact instant.
            # Never accept a crop, overlay, recompressed preview, or screenshot stand-in.
            if (image.read_bytes()[16:24] != (frames / 'baseline.png').read_bytes()[16:24] or
                    decode(decoder, movie, Path(independent), index) != [sample] or
                    digest(image) != digest(Path(independent) / name)):
                raise ValueError('Independent re-decode of the complete frame did not match')
            shutil.copyfile(image, dest)
            proof = {**capture, **sample, 'frame_sha256': digest(dest)}
            (frames / 'selection.json').write_text(json.dumps(proof, indent=2))
            print(f'{kind}: full frame {index} (PTS {sample["timeValue"]}/{sample["timeScale"]}), '
                  f'PNG sha256 {proof["frame_sha256"]}, original H.264 sha256 {capture["video_sha256"]}')
            return
    raise ValueError(f'{kind}: none of {len(samples) - 1} original video frames showed the required title and metric')


if __name__ == '__main__':
    op, directory, case, *rest = sys.argv[1:]
    if op == 'capture' and len(rest) == 2:
        capture(Path(directory), case, rest[0], Path(rest[1]))
    elif op == 'select' and len(rest) == 2:
        select(Path(directory), case, Path(rest[0]), Path(rest[1]))
    else:
        raise SystemExit('Expected capture DIR KIND SIMULATOR ARM or select DIR KIND VERIFIER DECODER')
