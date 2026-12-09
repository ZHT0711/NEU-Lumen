"""Give each unsigned simulator Mach-O its own bundle identity; never called for the IPA."""
import plistlib
import re
import subprocess
import sys
from pathlib import Path

APP = 'edu.neu.lumen'
EXT = APP + '.liveactivity'


def identity(identifier):
    return {'application-identifier': identifier, 'keychain-access-groups': [identifier]}


def prepare(root):
    directory = root / 'sim-entitlements'
    directory.mkdir(exist_ok=True)
    for ident in (APP, EXT):
        (directory / (ident + '.plist')).write_bytes(plistlib.dumps(identity(ident)))


def embedded(payload, listing):
    """otool reports the slice's file offset and byte count (single-arch Debug build)."""
    matches = re.findall(r'^\s*sectname __entitlements\s+segname __TEXT\s+addr 0x[0-9a-fA-F]+\s+'
                         r'size (0x[0-9a-fA-F]+)\s+offset (\d+)\s*$', listing, re.MULTILINE)
    if len(matches) != 1:
        raise ValueError('Expected exactly one simulator entitlement section')
    size, at = int(matches[0][0], 16), int(matches[0][1])
    if size <= 0 or at + size > len(payload):
        raise ValueError('Invalid simulator entitlement section bounds')
    return plistlib.loads(payload[at:at + size].rstrip(b'\0'))


def verify(bundle, expected):
    info = plistlib.loads((bundle / 'Info.plist').read_bytes())
    if info['CFBundleIdentifier'] != expected:
        raise ValueError(f'Unexpected simulator bundle ID: {info["CFBundleIdentifier"]}')
    binary = bundle / info['CFBundleExecutable']
    listing = subprocess.check_output(['xcrun', 'otool', '-l', str(binary)], text=True)
    if embedded(binary.read_bytes(), listing) != identity(expected):
        raise ValueError(f'Simulated entitlements do not match {expected}')
    print(f'PASS: simulator executable identity matches {expected}')


if __name__ == '__main__':
    operation, path = sys.argv[1:]
    root = Path(path)
    if operation == 'prepare':
        prepare(root)
    elif operation == 'verify':
        verify(root, APP)
        verify(root / 'PlugIns' / 'NEU-LumenLiveActivity.appex', EXT)
    else:
        raise ValueError('Unknown simulator identity operation')
