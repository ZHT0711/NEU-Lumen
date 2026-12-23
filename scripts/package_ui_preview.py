"""Package only screenshots captured by this run's simulator validation."""
import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import struct
import zipfile
import zlib

SCREENSHOTS = (
    'home-light.png', 'home-dark.png',
    'schedule-light.png', 'services-light.png', 'grades-light.png',
    'mooc-light.png', 'chaoxing-light.png', 'card-light.png',
    'profile-light.png', 'favorites-light.png', 'holidays-light.png',
    'calendar-light.png', 'browser-light.png', 'browser-dark.png',
    'live-activity-light.png', 'live-activity-custom-light.png',
    'live-activity-dark.png', 'profile-dark.png', 'downloads-light.png',
)
LIVE_KINDS = ('nextCourse', 'cardBalance', 'netBalance', 'electricBalance', 'assignments',
              'planner', 'dayOverview', 'academicOverview', 'custom')
LIVE_SCREENSHOTS = tuple(f'live-expanded-{kind}-light.png' for kind in LIVE_KINDS) + ('live-expanded-ax-stale-light.png',)
SYSTEM_ISLAND_SCREENSHOTS = tuple(f'system-island-{kind}.png' for kind in ('nextCourse', 'custom', 'electricBalance'))
NATIVE_SCREENS = ('academic-center', 'academic-calendar', 'academic-plan', 'academic-services', 'academic-exams')
SERVICE_SCREENS = ('campus-journey', 'indoor-points', 'indoor-route', 'indoor-navigation', 'native-analysis', 'native-map', 'native-library', 'native-telephone', 'services-directory', 'native-electricity', 'native-bills', 'native-payment', 'native-vpn', 'native-affairs', 'native-mail', 'native-news', 'native-agenda', 'native-downloads', 'services-art', 'notifications', 'native-ecode')
ACADEMIC_WEB_CHECK = 'academic-web-sync-checks.txt'
ACADEMIC_WEB_CASES = ('same-account', 'wrong-account', 'spoofed-page-world',
                      'identity-changes-between-checks', 'account-epoch-rejects-old-snapshot')
ACADEMIC_IDENTITY_EVIDENCE = [
    {'case': name, 'requests': requests, 'accepted': accepted}
    for name, requests, accepted in zip(ACADEMIC_WEB_CASES, (2, 1, 1, 2), (True, False, False, False))
]
LAYOUT_NEGATIVE_CONTROLS = ('negative-overlap-rejected', 'negative-oversize-rejected')
SCREENSHOTS = SCREENSHOTS + SYSTEM_ISLAND_SCREENSHOTS + LIVE_SCREENSHOTS + tuple(f'{screen}-light.png' for screen in (*NATIVE_SCREENS, *SERVICE_SCREENS)) + ('services-art-dark.png',)
LAYOUT_CHECK = 'live-activity-layout-checks.txt'
LAYOUT_COVERAGE = {
    'shared_view_cases': 174, 'metric_layout_cases': 12, 'negative_controls': 2,
    'widths_pt': [330, 350, 370], 'max_height_pt': 100, 'expanded_max_height_pt': 160, 'reserved_height_pt': 60, 'kinds': list(LIVE_KINDS),
    'dynamic_types': ['large', 'accessibility3'], 'variants': ['fresh', 'stale', 'nil-metadata'],
    'timer_modes': ['system-Text', 'multi-day-string'],
}
CHECKS = ('indoor-points-screenshot.txt', 'indoor-route-screenshot.txt', 'vpn-directory-screenshot.txt', 'indoor-navigation-screenshot.txt', 'browser-checks.txt', 'download-checks.txt', 'download-restore.txt', 'download-screenshot.txt', 'ecode-screenshot.txt', 'telephone-screenshot.txt',
          'session-save.txt', 'session-restore.txt', 'learning-save.txt', 'learning-restore.txt',
          'live-activity-checks.txt', 'live-activity-data-checks.txt',
          LAYOUT_CHECK, ACADEMIC_WEB_CHECK, 'system-island-checks.txt', 'campus-entrances-screenshot.txt',
          'service-title-academic-center.txt', 'service-title-native-analysis.txt', 'service-title-native-downloads.txt',
          'map-datum-screenshot.txt', 'services-panel-light-checks.txt', 'services-panel-dark-checks.txt',
          'affairs-card-margins.txt') + tuple(f'{screen}-screenshot.txt' for screen in NATIVE_SCREENS)
MANIFEST = 'ui-preview.json'
LEGACY_SCREENSHOTS = ('home-nanhu-light.png', 'haptics-dial-light.png',
                      'haptics-dial-ax-light.png')
ARCHIVE = 'NEU-Lumen-ui-preview.zip'
NIGHTLY_SCREENSHOTS = ('home-light.png', 'card-light.png', 'schedule-light.png', 'services-light.png',
                       'academic-center-light.png', 'native-analysis-light.png', 'services-art-light.png',
                       'services-art-dark.png', 'native-map-light.png', 'campus-journey-light.png')
NIGHTLY_CHECKS = ('campus-entrances-screenshot.txt', 'service-title-academic-center.txt',
                  'service-title-native-analysis.txt', 'map-datum-screenshot.txt',
                  'services-panel-light-checks.txt', 'services-panel-dark-checks.txt', 'affairs-card-margins.txt')

HAPTIC_SCREENSHOTS = ('haptics-about-light.png', 'haptics-about-dark.png', 'haptics-ocean-light.png',
                      'haptics-credits-light.png', 'haptics-about-ax-light.png')
HAPTIC_CHECKS = ('haptics-checks.txt', 'haptics-content-checks.txt')
HAPTIC_EVIDENCE = 'haptics-evidence.json'
# Schema v1 emitted by Tests/Haptics/HapticsUIKitValidation.swift. Keep this
# self-contained: pinned artifact verifiers also load this script in isolation.
HAPTIC_CASE_NAMES = (
    'manual_start_no_autoplay',
    'actual_corehaptics_pattern_construction',
    'heartbeat_start_and_capability_visual',
    'heartbeat_explicit_stop_no_revive',
    'credits_stay_visible_after_stop',
    'credits_return_restores_brand',
    'credits_navigation_without_playback',
    'credits_return_stops_playback',
    'heartbeat_cancel_during_startup',
    'heartbeat_immediate_restart',
    'explicit_stop_inside_callback_not_revived',
    'application_resign_active_stops',
    'application_background_stops',
    'scene_deactivate_stops',
    'scene_background_stops',
    'heartbeat_finite_timeline',
    'heartbeat_geometry_and_accessibility',
    'actual_navigation_stops_about_and_starts_ocean',
    'ocean_unsupported_visual_fallback',
    'ocean_finite_timeline',
    'ocean_scene_stop',
    'ocean_navigation_stop_and_about_return',
    'real_container_ax_trait',
)
HAPTIC_INTERACTION = 'programmatic UIKit controls and navigation; no OS touch injection'
HAPTIC_SOURCE = 'actual UIKit controllers and production controls in disposable simulator copy'
HAPTIC_DETAIL = (f'{len(HAPTIC_CASE_NAMES)} actual UIKit haptics cases; '
                 'simulator visual fallback; no physical haptic claim')
# Each actual OCR success is followed by its capture identity, emitted only
# after the pipefail-protected OCR pipeline succeeds in verify_ui_screenshots.sh.
HAPTIC_OCR_PASSES = tuple(line for capture, kind in zip(HAPTIC_SCREENSHOTS, (
    'haptics-about', 'haptics-about', 'haptics-ocean', 'haptics-credits', 'haptics-about-ax'))
    for line in ('PASS: rendered screenshot content ' + kind, 'PASS: haptics capture ' + capture))
SCREENSHOTS += HAPTIC_SCREENSHOTS
CHECKS += HAPTIC_CHECKS
NIGHTLY_SCREENSHOTS += HAPTIC_SCREENSHOTS
NIGHTLY_CHECKS += HAPTIC_CHECKS


def capture_profile(environment):
    profile = environment.get('UI_PREVIEW_PROFILE', 'full')
    if profile not in ('full', 'nightly'):
        raise ValueError('Unknown UI preview profile')
    return profile


def profile_files(profile):
    if profile == 'full':
        return SCREENSHOTS, CHECKS
    if profile == 'nightly':
        return NIGHTLY_SCREENSHOTS, NIGHTLY_CHECKS
    raise ValueError('Unknown UI preview profile')


def png_info(path):
    raw = path.read_bytes()
    header = raw[:24]
    if len(header) != 24 or header[:8] != b'\x89PNG\r\n\x1a\n' or header[12:16] != b'IHDR':
        raise ValueError(f'Invalid PNG: {path.name}')
    width, height = struct.unpack('>II', header[16:24])
    if width <= 0 or height <= 0:
        raise ValueError(f'Invalid image size: {path.name}')
    offset, image_data, ended = 8, bytearray(), False
    while offset + 12 <= len(raw):
        length = struct.unpack('>I', raw[offset:offset + 4])[0]
        end = offset + 12 + length
        if end > len(raw):
            raise ValueError(f'Truncated PNG: {path.name}')
        kind = raw[offset + 4:offset + 8]
        data = raw[offset + 8:end - 4]
        crc = struct.unpack('>I', raw[end - 4:end])[0]
        if zlib.crc32(kind + data) != crc:
            raise ValueError(f'PNG checksum mismatch: {path.name}')
        if offset == 8 and (kind != b'IHDR' or length != 13):
            raise ValueError(f'Invalid PNG header: {path.name}')
        if kind == b'IDAT':
            image_data.extend(data)
        if kind == b'IEND':
            ended = length == 0 and end == len(raw)
            break
        offset = end
    if not ended or not image_data:
        raise ValueError(f'Incomplete PNG: {path.name}')
    try:
        if not zlib.decompress(image_data):
            raise ValueError('Empty image stream')
    except (zlib.error, ValueError):
        raise ValueError(f'Invalid PNG image stream: {path.name}') from None
    return {'file': path.name, 'width': width, 'height': height,
            'sha256': hashlib.sha256(raw).hexdigest()}


def layout_case_keys():
    shared = {f'{kind}.{variant}.{font} width={width}'
              for kind in LIVE_KINDS for variant in LAYOUT_COVERAGE['variants']
              for font in LAYOUT_COVERAGE['dynamic_types'] for width in LAYOUT_COVERAGE['widths_pt']}
    for mode in ('multi-day-system-Text', 'multi-day-string'):
        for font in LAYOUT_COVERAGE['dynamic_types']:
            for width in LAYOUT_COVERAGE['widths_pt']:
                shared.add(f'{mode}.{font} width={width}')
                shared.add(f'actual-metric-Layout.{mode}.{font} width={width}')
    return shared


def check_info(directory, checks=CHECKS):
    evidence = []
    for name in checks:
        raw = (directory / name).read_bytes()
        text = raw.decode('utf-8')
        lines = text.splitlines()
        if not any(line.startswith('PASS:') for line in lines) or any(line.startswith('FAIL:') for line in lines):
            raise ValueError(f'UI check did not pass: {name}')
        if name == 'system-island-checks.txt':
            expected = [f'PASS: actual system expanded {kind}; title and metric visible above Settings; simulator synthetic data'
                        for kind in ('nextCourse', 'custom', 'electricBalance')]
            if [line for line in lines if line.startswith('PASS:')] != expected:
                raise ValueError('Incomplete actual system expanded Island evidence')
        if name == 'haptics-content-checks.txt':
            passes = [line for line in lines if line.lstrip().startswith('PASS:')]
            if (passes != list(HAPTIC_OCR_PASSES)
                    or any(line.lstrip().startswith('FAIL:') or 'Fatal error:' in line for line in lines)):
                raise ValueError('Incomplete or failed five-capture haptic OCR evidence')
        if name == ACADEMIC_WEB_CHECK:
            cases = [line[len('CASE: '):] for line in lines if line.startswith('CASE: ')]
            identities = [json.loads(line[len('IDENTITY: '):]) for line in lines if line.startswith('IDENTITY: ')]
            negative = [line[len('NEGATIVE-CONTROL: '):] for line in lines if line.startswith('NEGATIVE-CONTROL: ')]
            if (cases != list(ACADEMIC_WEB_CASES) or identities != ACADEMIC_IDENTITY_EVIDENCE
                    or any(type(item.get('requests')) is not int or type(item.get('accepted')) is not bool for item in identities)
                    or negative != ['unsafe-page-world-spoof-accepted']):
                raise ValueError('Incomplete actual WebKit identity/account evidence')
        if name == LAYOUT_CHECK:
            negative = [line[len('NEGATIVE-CONTROL: '):] for line in lines if line.startswith('NEGATIVE-CONTROL: ')]
            if negative != list(LAYOUT_NEGATIVE_CONTROLS):
                raise ValueError('Missing actual hosting negative-control rejection')
            coverage = [json.loads(line[len('COVERAGE: '):]) for line in lines if line.startswith('COVERAGE: ')]
            if coverage != [LAYOUT_COVERAGE]:
                raise ValueError('Incomplete actual simulator layout matrix')
            cases = [line[len('CASE: '):] for line in lines if line.startswith('CASE: ')]
            keys = [line.split(' intrinsic=', 1)[0] for line in cases]
            if len(keys) != 186 or set(keys) != layout_case_keys():
                raise ValueError('Missing/duplicate actual hosting measurements')
            for line in cases:
                fields = dict(field.split('=', 1) for field in line.split()[1:])
                if (any(not 0 < float(fields[key]) <= 100.5 for key in ('intrinsic', 'fitted', 'content'))
                        or int(fields['actual-bounds']) < 2):
                    raise ValueError('Invalid or overflowing actual hosting measurement')
        evidence.append({'file': name, 'sha256': hashlib.sha256(raw).hexdigest(), 'status': 'PASS'})
    return evidence


def haptic_info(directory):
    def unique_object(pairs):
        value = {}
        for key, item in pairs:
            if key in value:
                raise ValueError(f'Duplicate simulator haptic JSON field: {key}')
            value[key] = item
        return value

    def invalid_constant(value):
        raise ValueError(f'Invalid simulator haptic JSON constant: {value}')

    raw = (directory / HAPTIC_EVIDENCE).read_bytes()
    evidence = json.loads(raw, object_pairs_hook=unique_object, parse_constant=invalid_constant)
    if not isinstance(evidence, dict):
        raise ValueError('Simulator haptic evidence must be an object')
    if (type(evidence.get('schema_version')) is not int or evidence['schema_version'] != 1
            or evidence.get('platform') != 'iOS simulator' or evidence.get('result') != 'PASS'
            or evidence.get('source') != HAPTIC_SOURCE
            or type(evidence.get('supports_haptics')) is not bool
            or any(evidence.get(field) is not False for field in (
                'physical_haptics_verified', 'os_touch_automation', 'voiceover_gesture_automation'))):
        raise ValueError('Incomplete simulator haptic evidence or misleading capability/automation claim')
    cases = evidence.get('cases')
    if (not isinstance(cases, list) or len(cases) != len(HAPTIC_CASE_NAMES)
            or any(not isinstance(case, dict) for case in cases)):
        raise ValueError('Incomplete required simulator haptic case set')
    names = [case.get('name') for case in cases]
    if (any(not isinstance(name, str) for name in names)
            or len(set(names)) != len(names) or set(names) != set(HAPTIC_CASE_NAMES)):
        raise ValueError('Missing, unexpected or duplicate required haptic cases')
    for case in cases:
        if (case.get('passed') is not True
                or not isinstance(case.get('observations'), dict) or not case['observations']
                or case.get('interaction') != HAPTIC_INTERACTION):
            raise ValueError(f'Failed or incomplete haptic case observations/interaction: {case["name"]}')
    marker = (directory / 'haptics-checks.txt').read_text(encoding='utf-8')
    if evidence.get('detail') != HAPTIC_DETAIL or marker.splitlines() != ['PASS: ' + HAPTIC_DETAIL]:
        raise ValueError('Haptic marker/detail case count or result does not match JSON evidence')
    return {'screenshots': list(HAPTIC_SCREENSHOTS), 'evidence_file': HAPTIC_EVIDENCE,
            'evidence_sha256': hashlib.sha256(raw).hexdigest(), 'observations': evidence,
            'notice': 'Actual simulator UIKit and control/lifecycle invocation checks; not physical haptic or OS touch-delivery verification'}


def package(directory, environment=None):
    directory = Path(directory)
    env = os.environ if environment is None else environment
    profile = capture_profile(env)
    screenshots, required_checks = profile_files(profile)
    # All checks must belong to this run; validate_ui.sh clears its output first.
    checks = check_info(directory, required_checks)
    images = [png_info(directory / name) for name in screenshots]
    device = json.loads((directory / 'simulator-device.json').read_text(encoding='utf-8'))
    repo, run = env['GITHUB_REPOSITORY'], env['GITHUB_RUN_ID']
    manifest = {
        'schema_version': 2,
        'validation_profile': profile,
        'commit': env['GITHUB_SHA'], 'run_id': run, 'run_number': env['GITHUB_RUN_NUMBER'],
        'run_url': f'https://github.com/{repo}/actions/runs/{run}',
        'generated_at': datetime.now(timezone.utc).isoformat(),
        'capture_source': ('xcrun simctl io screenshot; system islands: uncropped simctl io recordVideo frames'
                           if profile == 'full' else 'xcrun simctl io screenshot'),
        'device_type': 'iPhone simulator', 'device': device,
        'data_source': 'UI validation fixtures; not a real campus account',
        'build_configuration': 'Debug simulator build from the same commit as the Release IPA',
        'required_checks': checks,
        'live_activity_layout': LAYOUT_COVERAGE if profile == 'full' else None,
        'system_island_preview': {'screenshots': list(SYSTEM_ISLAND_SCREENSHOTS),
            'source': 'SpringBoard ActivityKit expanded alert above Settings; whole native display frame independently decoded from simctl recordVideo; OCR-confirmed title and metric; synthetic simulator data',
            'recordings': island_recordings(directory) if profile == 'full' else {}},
        'live_activity_preview': {
            'screenshots': list(LIVE_SCREENSHOTS),
            'component': 'actual shared LiveActivityExpandedContent(state:isStale:)',
            'notice': '模拟器共享组件布局验证，非系统灵动岛截屏/非真机',
            'activitykit_lifecycle_evidence': 'live-activity-checks.txt (separate real ActivityKit tests)',
        },
        'native_preview': {
            'academic': 'actual AcademicCenterView / AcademicCalendarView / AcademicPlanView; explicit DEBUG seedAcademicPreview; synthetic only',
            'services': 'actual native services including analysis / map / library / telephone and twelve vector card illustrations; disposable Debug synthetic fixtures only; no real account',
            'indoor_navigation': 'actual SwiftUI selectors, bundled public Pathly catalog, native response decoder and UIKit route drawing with synthetic endpoints and floor image; no on-site accuracy validation',
            'campus_journey': 'actual cross-building form and 57 bundled approximate Pathly entrance alignments; automatic defaults, per-gate switching, override persistence and reset exercised in an isolated defaults suite; no live MapKit directions or on-site access validation',
            'intelligence': 'actual summary views with an explicitly synthetic injected generator on Home only; does not exercise Apple Intelligence inference or a real account; unavailable model UI is hidden on other fixture pages',
        },
        'haptics_preview': haptic_info(directory),
        'screenshots': images,
    }
    if profile == 'nightly':
        manifest['system_island_preview'] = None
        manifest['live_activity_preview'] = None
        manifest['validation_scope'] = 'Native tests, device/simulator compilation and selected page smoke checks; full interaction and ActivityKit matrix reserved for formal releases'
    (directory / MANIFEST).write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    with zipfile.ZipFile(directory / ARCHIVE, 'w', compression=zipfile.ZIP_DEFLATED) as archive:
        for name in (*screenshots, MANIFEST):
            archive.write(directory / name, name)
    return manifest


def island_recordings(directory):
    """Bind the selected entire frame, original video, pre-alert control and timing to the manifest."""
    recordings = {}
    for name in SYSTEM_ISLAND_SCREENSHOTS:
        kind = name[len('system-island-'):-4]
        folder = directory / 'island-frames' / kind
        capture = json.loads((folder / 'capture.json').read_text())
        proof = json.loads((folder / 'selection.json').read_text())
        if (set(proof) != set(capture) | {'index', 'timeValue', 'timeScale', 'frame_sha256'} or
                any(proof[key] != value for key, value in capture.items()) or capture['kind'] != kind or
                not 0 < capture['armed_s'] <= capture['acknowledged_s'] < capture['end_s'] or
                not 0 < proof['index'] < 30 or proof['timeScale'] <= 0 or proof['timeValue'] < 0):
            raise ValueError('Invalid system island recording provenance: ' + kind)
        for path, field in ((folder / 'display.mp4', 'video_sha256'), (folder / 'baseline.png', 'baseline_sha256'),
                            (directory / name, 'frame_sha256')):
            if hashlib.sha256(path.read_bytes()).hexdigest() != proof[field]:
                raise ValueError('System island recording checksum mismatch: ' + field)
        recordings[kind] = proof
    return recordings


def release_assets(directory):
    directory = Path(directory)
    manifest = json.loads((directory / MANIFEST).read_text(encoding='utf-8'))
    profile = capture_profile(os.environ)
    screenshots, required_checks = profile_files(profile)
    if manifest.get('validation_profile', 'full') != profile:
        raise ValueError('UI validation profile does not match publishing policy')
    if manifest['commit'] != os.environ['GITHUB_SHA'] or str(manifest['run_id']) != os.environ['GITHUB_RUN_ID']:
        raise ValueError('Screenshots do not belong to the publishing build')
    if tuple(item['file'] for item in manifest['screenshots']) != screenshots:
        raise ValueError('Unexpected screenshot list')
    if (manifest.get('required_checks') != check_info(directory, required_checks)
            or manifest.get('live_activity_layout') != (LAYOUT_COVERAGE if profile == 'full' else None)):
        raise ValueError('UI validation evidence changed or is incomplete')
    if profile == 'full' and manifest['system_island_preview']['recordings'] != island_recordings(directory):
        raise ValueError('Simulator island recording changed after packaging')
    if manifest.get('haptics_preview') != haptic_info(directory):
        raise ValueError('Simulator haptic observations changed after packaging')
    for item in manifest['screenshots']:
        if png_info(directory / item['file']) != item:
            raise ValueError(f'Screenshot checksum mismatch: {item["file"]}')
    with zipfile.ZipFile(directory / ARCHIVE) as archive:
        expected = (*screenshots, MANIFEST)
        if len(archive.namelist()) != len(expected) or set(archive.namelist()) != set(expected):
            raise ValueError('Unexpected screenshot archive contents')
        for name in expected:
            if archive.read(name) != (directory / name).read_bytes():
                raise ValueError(f'Screenshot archive mismatch: {name}')
    return [directory / name for name in (*screenshots, ARCHIVE, MANIFEST)]


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory')
    parser.add_argument('--list-assets', action='store_true')
    args = parser.parse_args()
    if args.list_assets:
        print('\n'.join(str(path) for path in release_assets(args.directory)))
    else:
        package(args.directory)
