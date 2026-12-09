"""Check source ownership in Lumen's app and widget. Standard library only; no Xcode required."""
import argparse
import json
import re
import sys
from collections import Counter, defaultdict
from pathlib import Path

APP = 'NEU-Lumen'
WIDGET = 'NEU-LumenLiveActivity'
CORE = {'Models', 'Support', 'Networking', 'Persistence', 'Services'}
PURE = {'Models', 'Support', 'Routing'}
INFRA = {'Networking', 'Persistence'}
PRESENTATION = {'App', 'Composition', 'Components'}
SHARED_SOURCES = {
    f'{APP}/App/OpenCampusPageIntent.swift',
    f'{APP}/Core/Models/CampusWidgetSnapshot.swift',
    f'{APP}/Core/Models/LiveActivityPresentation.swift',
    f'{APP}/Core/Services/DynamicIslandActivityAttributes.swift',
    f'{APP}/Core/Services/LiveActivityExpandedContent.swift',
}
DECL = {'actor', 'class', 'enum', 'protocol', 'struct', 'typealias'}
SYSTEM_IO = {'URLSession', 'URLCache', 'FileManager', 'FileHandle', 'UserDefaults', 'URLCredentialStorage',
             'HTTPCookieStorage', 'AppStorage'}
TOKEN = re.compile(r'\s+|//[^\n]*|/\*|\#+"""|"""|\#+"|"|`[^\n`]+`|[^\W\d]\w*|.', re.DOTALL)
BLOCK = re.compile(r'/\*|\*/')


def lex(source):
    """Omit prose/JS, not executable Swift inside string interpolation, including raw strings."""
    out = []
    end = len(source)

    def code(at, interpolation=False):
        depth = 1
        while at < end:
            m = TOKEN.match(source, at)
            t, at = m[0], m.end()
            if t.isspace() or t.startswith('//'):
                continue
            if t == '/*':
                nesting = 1
                for mark in BLOCK.finditer(source, at):
                    nesting += 1 if mark[0] == '/*' else -1
                    if not nesting:
                        at = mark.end()
                        break
                else:
                    raise ValueError('unterminated block comment')
            elif t.endswith('"'):
                quotes, hashes = t.count('"') * '"', t.count('#') * '#'
                closer, escape = quotes + hashes, '\\' + hashes
                # Jump over literal contents (some embedded JavaScript strings are large).
                marker = re.compile(re.escape(closer) + '|' + re.escape(escape))
                while True:
                    hit = marker.search(source, at)
                    if not hit:
                        raise ValueError('unterminated Swift string')
                    at = hit.end()
                    if hit[0] == closer:
                        break
                    if at < end and source[at] == '(':
                        at = code(at + 1, True)
                    else:
                        at += 1
            else:
                if interpolation:
                    if t == '(':
                        depth += 1
                    elif t == ')':
                        depth -= 1
                        if not depth:
                            return at
                out.append(t.strip('`'))
        if interpolation:
            raise ValueError('unterminated string interpolation')
        return at

    code(0)
    return out


def layer(path):
    parts = path.split('/')
    if parts[0] == WIDGET:
        return 'Widget'
    if parts[0] == APP and len(parts) >= 3:
        if parts[1] == 'App':
            if len(parts) == 3:
                return 'App'
            if parts[2] in {'Composition', 'Routing'}:
                return parts[2]
        if parts[1] == 'Components':
            return 'Components'
        if parts[1] == 'Core' and len(parts) >= 4 and parts[2] in CORE:
            return parts[2]
        if parts[1] == 'Features' and len(parts) >= 4:
            return 'Feature/' + parts[2]
    raise ValueError('unassigned Swift source; choose an architecture layer')


def declarations(ts):
    """Index module-visible nominal types/aliases, never a similarly named private or nested type."""
    depth = 0
    for i, t in enumerate(ts[:-1]):
        if t == '{':
            depth += 1
        elif t == '}':
            depth -= 1
        elif (depth == 0 and t in DECL and (not i or ts[i-1] != 'import')
              and ts[i+1].isidentifier() and ts[i+1] not in DECL):
            j = i - 1
            while j >= 0 and ts[j] in {'final', 'indirect', 'nonisolated', 'open', 'public', 'internal',
                                        'private', 'fileprivate', 'package'}:
                if ts[j] in {'private', 'fileprivate'}:
                    break
                j -= 1
            else:
                yield ts[i+1]


def edge(src, dst):
    if src.startswith('Feature/') and dst.startswith('Feature/') and src != dst:
        return 'sibling-feature'
    if src in CORE and (dst in PRESENTATION | {'Routing'} or dst.startswith('Feature/')):
        return 'core-to-presentation'
    if src in PURE and dst not in PURE:
        return 'pure-outward'
    if src in INFRA and dst == 'Services':
        return 'adapter-to-service'
    if src == 'Components' and dst.startswith('Feature/'):
        return 'component-to-feature'


def scan(sources):
    owners = defaultdict(set)
    units = {}
    counts = Counter()
    for path, source in sorted(sources.items()):
        where = layer(path)
        ts = lex(source)
        units[path] = where, ts
        for name in declarations(ts):
            owners[name].add(path)
    features = {kind.partition('/')[2] for kind, _ in units.values() if kind.startswith('Feature/')}
    for path, (where, ts) in units.items():
        feature = where.startswith('Feature/')
        for i, t in enumerate(ts):
            next3 = ts[i+1:i+4]
            def record(rule, subject=t):
                counts[path, rule, subject] += 1

            if t == 'import' and next3:
                module = next3[1] if next3[0] in DECL | {'let', 'var', 'func'} and len(next3) >= 2 else next3[0]
                if feature and module in features and where != 'Feature/' + module:
                    record('sibling-import', module)
                if where in PURE and module != 'Foundation':
                    record('pure-import', module)
            if t in SYSTEM_IO and (where in PURE or feature or where == 'Components'):
                record('direct-system-io')
            if where in PURE and t in {'Data', 'String'} and next3 == ['(', 'contentsOf', ':']:
                record('pure-file-read', t + '(contentsOf:)')
            if t not in owners or path in owners[t]:
                continue
            targets = owners[t]
            if (where == 'Widget' or path in SHARED_SOURCES) and not any(
                    p.startswith(WIDGET + '/') or p in SHARED_SOURCES for p in targets):
                record('widget-nonshared-type')
            destinations = {units[p][0] for p in targets}
            # If a name is shared by multiple layers Swift name binding needs a compiler; don't guess.
            if len(destinations) != 1:
                continue
            dst = next(iter(destinations))
            if dst == 'Widget' and where != 'Widget' and path not in SHARED_SOURCES:
                record('app-to-widget')
            if rule := edge(where, dst):
                record(rule)
            if feature or where == 'Components':
                if dst == 'Composition' and t != 'AppEnvironment':
                    record('ui-to-composition')
                if t in {'AppEnvironment', 'PortalRepository', 'SessionStore'} and next3[:1] == ['(']:
                    record('duplicate-state-owner')
                if dst in INFRA | {'Services'} and next3[:2] == ['.', 'shared']:
                    record('direct-singleton', t + '.shared')
                if dst in INFRA and next3[:1] == ['('] and t.endswith(('Client', 'Store', 'Gate')):
                    record('construct-adapter')
    return counts


def inventory(root):
    sources = {}
    for target in [APP, WIDGET]:
        files = sorted((root / target).rglob('*.swift'))
        if not files:
            raise ValueError('missing production source tree: ' + target)
        for path in files:
            try:
                name = path.relative_to(root).as_posix()
                layer(name)
                sources[name] = path.read_text(encoding='utf-8')
            except ValueError as error:
                raise ValueError(f'{path}: {error}') from error
    return sources


def observations(counts):
    return {path: {f'{r}: {s}': n for (p, r, s), n in sorted(counts.items()) if p == path}
            for path in sorted({p for p, _, _ in counts})}


def compare(actual, allowed):
    errors = []
    for path in sorted(set(actual) | set(allowed)):
        for key in sorted(set(actual.get(path, {})) | set(allowed.get(path, {}))):
            seen, old = actual.get(path, {}).get(key, 0), allowed.get(path, {}).get(key, 0)
            if seen != old:
                note = 'new dependency' if seen > old else 'remove or reduce the stale exception'
                errors.append(f'{path}: {key} (expected {old}, found {seen}; {note})')
    return errors


def ledger_growth(new, base):
    """A PR cannot make a new violation pass simply by updating the checked-in ledger."""
    return [f'{p}: {key} (new/increased exception; remove the dependency)'
            for p in sorted(new) for key, n in sorted(new[p].items())
            if n > base.get(p, {}).get(key, 0)]


def project_contracts(root):
    # The app uses a synchronized group. Cross-target app files are explicitly referenced
    # from the widget's group using ../NEU-Lumen/... in this Xcode project.
    project = (root / (APP + '.xcodeproj') / 'project.pbxproj').read_text(encoding='utf-8')
    refs = set(re.findall(r'\bpath\s*=\s*"?\.\./(NEU-Lumen/[^";\n]+?\.swift)"?\s*;', project))
    return [f'widget shared-source reference changed: {p}' for p in sorted(refs ^ SHARED_SOURCES)]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--root', type=Path, default=Path(__file__).resolve().parents[2])
    parser.add_argument('--base-ledger', type=Path, help='reject new exceptions relative to the PR base')
    args = parser.parse_args()
    try:
        src = inventory(args.root)
        allowed = json.loads(Path(__file__).with_name('legacy-edges.json').read_text())
        errors = project_contracts(args.root) + compare(observations(scan(src)), allowed)
        if args.base_ledger:
            errors += ledger_growth(allowed, json.loads(args.base_ledger.read_text()))
    except (OSError, ValueError) as exc:
        print(exc, file=sys.stderr)
        return 1
    if errors:
        print('\n'.join(errors), file=sys.stderr)
        return 1
    print(f'{len(src)} Swift files checked; {sum(map(len, allowed.values()))} exact legacy dependencies.')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
