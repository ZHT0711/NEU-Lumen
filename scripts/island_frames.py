"""Capture original full-display frames as a real ActivityKit alert is issued.

The capture host has no reliable Vision. The separate verifier checks these frames
with the same OCR as the release gate, copying one whole PNG or failing closed.
"""
import hashlib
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
    shot(frames / 'baseline.png')
    if sent.exists():
        raise ValueError('Fixture sent before capture was armed')
    arm.write_text('capture ready\n')
    start = time.monotonic()
    sent_time = None
    for index in range(30):
        shot(frames / f'frame-{index:02}.png')
        now = time.monotonic()
        if sent.exists():
            if not sent.read_text().startswith('PASS: real ActivityKit background alert sent;'):
                raise ValueError('ActivityKit update reported failure')
            if sent_time is None:
                sent_time = now
            if now - sent_time >= 8:
                break
        if now - start >= 20:
            break
        time.sleep(0.3)
    if sent_time is None:
        raise ValueError('No ActivityKit alert acknowledgement during capture')


def matches(verifier, image, kind):
    response = subprocess.run([str(verifier), str(image), kind], stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, text=True, timeout=20)
    if response.returncode == MISMATCH:
        return False
    if response.returncode != 0:
        raise RuntimeError(f'Cannot verify {image.name}: {response.stdout[-1000:]}')
    expected = ('PASS: Settings background before the system island update' if kind == 'island-background' else
                f'PASS: actual system expanded {kind}; title and metric visible above Settings; simulator synthetic data')
    if expected not in response.stdout.splitlines():
        raise ValueError('OCR returned success without the exact per-kind evidence')
    return True


def select(root, kind, verifier):
    frames = frame_dir(root, kind)
    dest = root / f'system-island-{kind}.png'
    if dest.exists():
        raise ValueError('Refusing an existing canonical screenshot')
    if not matches(verifier, frames / 'baseline.png', 'island-background'):
        raise ValueError(f'{kind}: baseline must show Settings without the expanded test activity')
    images = sorted(frames.glob('frame-[0-9][0-9].png'))
    if not 1 <= len(images) <= 30:
        raise ValueError('No current bounded set of candidate frames')
    for image in images:
        if matches(verifier, image, kind):
            shutil.copyfile(image, dest)
            print(f'{kind}: original {image.name}, sha256 {hashlib.sha256(dest.read_bytes()).hexdigest()}')
            return
    raise ValueError(f'{kind}: none of {len(images)} original system frames showed the required title and metric')


if __name__ == '__main__':
    op, directory, case, *rest = sys.argv[1:]
    if op == 'capture' and len(rest) == 2:
        capture(Path(directory), case, rest[0], Path(rest[1]))
    elif op == 'select' and len(rest) == 1:
        select(Path(directory), case, Path(rest[0]))
    else:
        raise SystemExit('Expected capture DIR KIND SIMULATOR ARM or select DIR KIND VERIFIER')
