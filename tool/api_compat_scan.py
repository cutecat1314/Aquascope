"""Scan ArkTS sources for SDK APIs newer than the declared compatibility floor.

The DevEco/OpenHarmony SDK ships `.d.ts` declarations annotated with `@since`.
This tool indexes those annotations for the modules the application imports and
reports every symbol whose `@since` is above `--min-api`. It is a static,
heuristic reader: it resolves named imports through the `@kit.*` re-export
files, matches namespace member accesses (`ns.member`), and matches ArkUI global
enums referenced as `EnumName.MEMBER`.

Exit codes: 0 no unguarded finding / 1 at least one unguarded above-floor API /
2 SDK or source missing. Guarded and structural findings are reported but do not
fail the run.

This does not replace `tool/build_sdk_compat.ps1`. The compiler check proves the
package builds at a lower compatibleSdkVersion; this scan explains *which* APIs
depend on a newer system and whether the source guards them.
"""
from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

DECL_RE = re.compile(
    r'^\s*(?:export\s+)?(?:declare\s+)?(?:default\s+)?'
    r'(interface|class|enum|namespace|type|const|let|var|function)\s+'
    r'([A-Za-z_$][\w$]*)')
MEMBER_RE = re.compile(
    r'^\s+(?:static\s+|readonly\s+)*([A-Za-z_$][\w$]*)\s*(?:\?|!)?\s*[:=(<;]')
SINCE_RE = re.compile(r'@since\s+([0-9]+(?:\.[0-9]+)*)')
SYSCAP_RE = re.compile(r'@syscap\s+(SystemCapability\.[\w.]+)')
KIT_EXPORT_RE = re.compile(
    r"export\s*\{([^}]*)\}\s*from\s*'(@[^']+)'")
KIT_IMPORT_RE = re.compile(
    r"import\s*\{([^}]*)\}\s*from\s*'(@[^']+)'")
KIT_DEFAULT_IMPORT_RE = re.compile(
    r"import\s+([A-Za-z_$][\w$]*)\s+from\s*'(@[^']+)'")
IMPORT_NAMED_RE = re.compile(
    r"import\s*\{([^}]*)\}\s*from\s*'(@[^']+)'")
IMPORT_DEFAULT_RE = re.compile(
    r"import\s+([A-Za-z_$][\w$]*)\s+from\s*'(@[^']+)'")
DYNAMIC_IMPORT_RE = re.compile(r"import\(\s*'(@[^']+)'\s*\)")


def api_level(version: str) -> float:
    """Map an `@since` string to a comparable API level.

    `20` -> 20, `26.0.0` -> 26, `26.0.1` -> 26.01. Only the major part decides
    the API level; minor digits keep ordering inside a major level.
    """
    parts = version.split('.')
    major = int(parts[0])
    minor = int(parts[1]) if len(parts) > 1 else 0
    patch = int(parts[2]) if len(parts) > 2 else 0
    return major + minor / 100.0 + patch / 10000.0


def strip_comments(lines: list[str]) -> tuple[list[str], dict[int, dict]]:
    """Blank out block comments and keep each block's `@since` and `@syscap`.

    Returns the comment-free lines plus a map of line index -> metadata of the
    block comment that ended immediately before that line.
    """
    cleaned: list[str] = []
    meta_by_line: dict[int, dict] = {}
    in_block = False
    last_since: str | None = None
    last_syscaps: list[str] = []
    for index, line in enumerate(lines):
        out = line
        if in_block:
            out = ''
            found = SINCE_RE.search(line)
            if found:
                last_since = found.group(1)
            last_syscaps.extend(SYSCAP_RE.findall(line))
            if '*/' in line:
                in_block = False
                meta_by_line[index] = {'since': last_since or '',
                                       'syscaps': list(last_syscaps)}
        elif '/**' in line:
            out = line[:line.index('/**')]
            in_block = '*/' not in line
            last_since = None
            last_syscaps = []
            if not in_block:
                found = SINCE_RE.search(line)
                last_since = found.group(1) if found else None
                last_syscaps = SYSCAP_RE.findall(line)
                meta_by_line[index] = {'since': last_since or '',
                                       'syscaps': list(last_syscaps)}
        else:
            found = SINCE_RE.search(line)
            if found:
                last_since = found.group(1)
            last_syscaps.extend(SYSCAP_RE.findall(line))
        cleaned.append(out)
    return cleaned, meta_by_line


class Declarations:
    """`@since` index for one declaration file."""

    def __init__(self, path: Path) -> None:
        self.path = path
        self.top: dict[str, str] = {}
        self.members: dict[str, str] = {}
        self.ns_members: dict[str, str] = {}
        self.enums: dict[str, str] = {}
        self.top_syscaps: dict[str, set[str]] = {}
        self.member_syscaps: dict[str, set[str]] = {}
        text = path.read_text(encoding='utf-8', errors='replace')
        lines, meta_by_line = strip_comments(text.splitlines())
        stack: list[tuple[str, str]] = []
        depth = 0
        pending: str | None = None
        pending_syscaps: list[str] = []
        for index, line in enumerate(lines):
            if index in meta_by_line:
                pending = meta_by_line[index]['since'] or pending
                pending_syscaps = meta_by_line[index]['syscaps'] or pending_syscaps
            stripped = line.strip()
            if not stripped:
                depth += 0
                continue
            decl = DECL_RE.match(line)
            if decl:
                kind, name = decl.group(1), decl.group(2)
                since = pending or ''
                if kind in ('interface', 'class', 'enum', 'namespace'):
                    self.top.setdefault(name, since)
                    if pending_syscaps:
                        self.top_syscaps.setdefault(name, set(pending_syscaps))
                    if kind == 'enum':
                        self.enums.setdefault(name, since)
                    if '{' in line:
                        stack.append((kind, name))
                else:
                    self.top.setdefault(name, since)
                    if pending_syscaps:
                        self.top_syscaps.setdefault(name, set(pending_syscaps))
                    # `declare namespace ns { function f(): void }` declares a
                    # namespace member, not a global one.
                    if stack:
                        key = f'{stack[-1][1]}.{name}'
                        self.members.setdefault(key, since)
                        if pending_syscaps:
                            self.member_syscaps.setdefault(key, set(pending_syscaps))
                        if stack[-1][0] == 'namespace':
                            self.ns_members.setdefault(key, since)
                pending = None
            else:
                member = MEMBER_RE.match(line)
                if member and stack:
                    kind, container = stack[-1]
                    key = f'{container}.{member.group(1)}'
                    self.members.setdefault(key, pending or '')
                    if pending_syscaps:
                        self.member_syscaps.setdefault(key, set(pending_syscaps))
                    if kind == 'namespace':
                        self.ns_members.setdefault(key, pending or '')
                    pending = None
            depth += line.count('{') - line.count('}')
            while stack and depth <= len(stack) - 1:
                stack.pop()


class SdkIndex:
    def __init__(self, sdk_root: Path) -> None:
        self.files: dict[str, Declarations] = {}
        self.kit_exports: dict[str, dict[str, str]] = {}
        roots = [
            sdk_root / 'default/openharmony/ets',
            sdk_root / 'default/hms/ets',
        ]
        self.roots = [root for root in roots if root.is_dir()]
        if not self.roots:
            raise SystemExit(f'No ets directory under {sdk_root}/default')
        for root in self.roots:
            for sub in ('api', 'component', 'arkts'):
                directory = root / sub
                if not directory.is_dir():
                    continue
                for path in sorted(directory.glob('*.d.ts')):
                    try:
                        self.files[str(path)] = Declarations(path)
                    except OSError:
                        continue
            kit_dir = root / 'kits'
            if kit_dir.is_dir():
                for path in sorted(kit_dir.glob('*.d.ts')):
                    self._read_kit(path)

    def _read_kit(self, path: Path) -> None:
        text = path.read_text(encoding='utf-8', errors='replace')
        mapping: dict[str, str] = {}
        # Kits both re-export (`export {...} from`) and pre-import a module and
        # then re-export the local names; the latter has no `from` clause.
        for pattern in (KIT_EXPORT_RE, KIT_IMPORT_RE):
            for block, module in pattern.findall(text):
                for item in block.split(','):
                    name = item.strip().split(' as ')[-1].strip()
                    if name:
                        mapping.setdefault(name, module)
        for name, module in KIT_DEFAULT_IMPORT_RE.findall(text):
            mapping.setdefault(name, module)
        # `Path.stem` only strips `.ts`, so `@kit.X.d.ts` would become
        # `@kit.X.d`; drop the full `.d.ts` suffix instead.
        self.kit_exports[path.name[:-5]] = mapping

    def namespace_module(self, kit: str, local: str) -> str | None:
        """Resolve `import ns from '@kit.X'` to the module that defines ns."""
        if not kit.startswith('@kit.'):
            return kit if self.module_file(kit) else None
        mapping = self.kit_exports.get(kit, {})
        module = mapping.get(local)
        if module and self.module_file(module):
            return module
        return None

    def module_file(self, module: str) -> Declarations | None:
        for root in self.roots:
            for sub in ('api', 'component', 'arkts'):
                candidate = root / sub / f'{module}.d.ts'
                if str(candidate) in self.files:
                    return self.files[str(candidate)]
        return None

    def resolve_symbol(self, kit: str, name: str) -> tuple[str, str, str] | None:
        """Return (module, since, origin) for a named import from a kit/module."""
        if kit.startswith('@kit.'):
            module = self.kit_exports.get(kit, {}).get(name)
            if not module:
                return None
            decls = self.module_file(module)
            if not decls:
                return None
            since = decls.top.get(name, '')
            return module, since, 'declaration' if since else 'unknown'
        decls = self.module_file(kit)
        if decls:
            since = decls.top.get(name, '')
            return kit, since, 'declaration' if since else 'unknown'
        # Some kits re-export a symbol through a syntax this reader does not
        # model (`export * from`). Fall back to a unique top-level declaration
        # of the same name anywhere in the SDK.
        owners = [key for key, item in self.files.items() if name in item.top]
        if len(owners) == 1:
            module = Path(owners[0]).name[:-5]
            return module, self.files[owners[0]].top[name], 'global-unique'
        return None

    def member_since(self, module: str, member: str) -> str:
        decls = self.module_file(module)
        if not decls:
            return ''
        candidates = [value for key, value in decls.members.items()
                      if key.endswith('.' + member)]
        if not candidates:
            return ''
        return min(candidates, key=api_level)

    def enum_since(self, name: str, member: str | None = None) -> str:
        for decls in self.files.values():
            if name not in decls.enums:
                continue
            if member is None:
                return decls.enums[name]
            return decls.members.get(f'{name}.{member}', '')
        return ''

    def syscaps_of_symbol(self, module: str, name: str) -> set[str]:
        decls = self.module_file(module)
        if not decls:
            return set()
        return set(decls.top_syscaps.get(name, set()))

    def syscaps_of_member(self, module: str, member: str) -> set[str]:
        decls = self.module_file(module)
        if not decls:
            return set()
        result: set[str] = set()
        for key, caps in decls.member_syscaps.items():
            if key.endswith('.' + member):
                result |= caps
        return result

    def enum_owner(self, name: str) -> tuple[str, Declarations] | None:
        for decls in self.files.values():
            if name in decls.enums:
                return Path(decls.path).name[:-5], decls
        return None

    def syscaps_of_enum(self, name: str, member: str) -> set[str]:
        owner = self.enum_owner(name)
        if not owner:
            return set()
        return set(owner[1].member_syscaps.get(f'{name}.{member}', set()))

    def high_member_candidates(self, module: str, min_api: float) -> dict[str, str]:
        """Members above the floor that are unambiguous within `module`.

        A member name declared by more than one container in the same module is
        skipped, because a name-only match could attribute the wrong container.
        """
        decls = self.module_file(module)
        if not decls:
            return {}
        counts: dict[str, int] = {}
        for key in decls.members:
            counts[key.split('.')[-1]] = counts.get(key.split('.')[-1], 0) + 1
        result: dict[str, str] = {}
        for key, since in decls.members.items():
            name = key.split('.')[-1]
            if counts.get(name, 0) != 1:
                continue
            if not since or api_level(since) <= min_api:
                continue
            result[name] = since
        return result

    def high_members(self, module: str, min_api: float) -> dict[str, str]:
        """Namespace functions of `module` whose `@since` is above the floor.

        Interface/class members are excluded: `obj.prop` version depends on the
        object type, which a name-only scan cannot attribute reliably.
        """
        decls = self.module_file(module)
        if not decls:
            return {}
        result: dict[str, str] = {}
        for key, since in decls.ns_members.items():
            if not since or api_level(since) <= min_api:
                continue
            result.setdefault(key.split('.')[-1], since)
        return result


def parse_imports(
        text: str) -> tuple[dict[str, tuple[str, str]], dict[str, str], list[str]]:
    named: dict[str, tuple[str, str]] = {}
    namespaces: dict[str, str] = {}
    for block, module in IMPORT_NAMED_RE.findall(text):
        for item in block.split(','):
            item = item.strip()
            if not item:
                continue
            parts = [part.strip() for part in item.split(' as ')]
            original, local = parts[0], parts[-1]
            named[local] = (module, original)
    for local, module in IMPORT_DEFAULT_RE.findall(text):
        namespaces[local] = module
    dynamic = sorted(set(DYNAMIC_IMPORT_RE.findall(text)))
    return named, namespaces, dynamic


def scan(sdk: SdkIndex, source_root: Path, min_api: float,
         stats: dict | None = None) -> list[dict]:
    findings: list[dict] = []
    if stats is None:
        stats = {}
    stats.setdefault('named', 0)
    stats.setdefault('namedResolved', 0)
    stats.setdefault('namespaces', 0)
    stats.setdefault('namespacesResolved', 0)
    stats.setdefault('unresolved', [])
    sources = sorted(source_root.rglob('*.ets'))
    for path in sources:
        text = path.read_text(encoding='utf-8', errors='replace')
        named, namespaces, dynamic = parse_imports(text)
        lines = text.splitlines()
        rel = path.as_posix()
        for local, (module, original) in named.items():
            stats['named'] += 1
            resolved = sdk.resolve_symbol(module, original)
            if not resolved:
                stats['unresolved'].append(f'{module}:{original}')
                continue
            stats['namedResolved'] += 1
            resolved_module, since, origin = resolved
            # A named import can be a namespace object (`import { vpnExtension }
            # from '@kit.NetworkKit'`); scan its member accesses as well, because
            # the namespace itself is old while individual members may be new.
            for index, line in enumerate(lines, 1):
                for member in re.findall(
                        rf'\b{re.escape(local)}\.([A-Za-z_$][\w$]*)', line):
                    member_since = sdk.member_since(resolved_module, member)
                    if member_since and api_level(member_since) > min_api:
                        findings.append({
                            'file': rel, 'line': index,
                            'api': f'{local}.{member}',
                            'module': resolved_module, 'since': member_since,
                            'kind': 'member', 'origin': 'declaration',
                        })
            if not since or api_level(since) <= min_api:
                continue
            line = next((i for i, item in enumerate(lines, 1)
                         if re.search(rf'\b{re.escape(local)}\b', item)), 1)
            findings.append({
                'file': rel, 'line': line, 'api': original,
                'module': resolved_module, 'since': since, 'kind': 'import',
                'origin': origin,
            })
        for local, module in namespaces.items():
            stats['namespaces'] += 1
            resolved_module = sdk.namespace_module(module, local)
            if not resolved_module:
                stats['unresolved'].append(f'{module}:{local}')
                continue
            stats['namespacesResolved'] += 1
            for index, line in enumerate(lines, 1):
                for member in re.findall(rf'\b{re.escape(local)}\.([A-Za-z_$][\w$]*)',
                                         line):
                    since = sdk.member_since(resolved_module, member)
                    if not since or api_level(since) <= min_api:
                        continue
                    findings.append({
                        'file': rel, 'line': index,
                        'api': f'{local}.{member}', 'module': resolved_module,
                        'since': since, 'kind': 'member', 'origin': 'declaration',
                    })
        # Receiver-agnostic pass: the source may alias an imported namespace
        # (`const mod = vpnExtension`), so also look for `.member` accesses whose
        # member name exists in an imported module above the floor. These are
        # candidates: the receiver identity is inferred, not proven.
        imported_modules = {sdk.namespace_module(module, local)
                            for local, module in namespaces.items()}
        for module, original in named.values():
            resolved = sdk.resolve_symbol(module, original)
            if resolved:
                imported_modules.add(resolved[0])
        imported_modules.update(dynamic)
        imported_modules.discard(None)
        for module in sorted(imported_modules):
            for member, since in sdk.high_member_candidates(module, min_api).items():
                # Only call sites: methods and namespace functions are invoked,
                # plain properties are attributed by their receiver type and are
                # out of scope for a name-only scan.
                pattern = re.compile(
                    rf'\b([A-Za-z_$][\w$]*)\.{re.escape(member)}\s*\(')
                for index, line in enumerate(lines, 1):
                    match = pattern.search(line)
                    if not match:
                        continue
                    findings.append({
                        'file': rel, 'line': index,
                        'api': f'{match.group(1)}.{member}',
                        'module': module, 'since': since, 'kind': 'call',
                        'origin': 'inferred receiver',
                    })
        for index, line in enumerate(lines, 1):
            for enum_name, enum_member in set(re.findall(
                    r'\b([A-Z][A-Za-z0-9_]*)\.([A-Z][A-Z0-9_]*)(?![A-Za-z0-9_])',
                    line)):
                since = sdk.enum_since(enum_name, enum_member)
                if not since or api_level(since) <= min_api:
                    continue
                findings.append({
                    'file': rel, 'line': index,
                    'api': f'{enum_name}.{enum_member}',
                    'module': 'ArkUI global', 'since': since, 'kind': 'enum',
                    'origin': 'declaration',
                })
    dedup: dict[tuple, dict] = {}
    for item in findings:
        key = (item['file'], item['api'], item['since'])
        dedup.setdefault(key, item)
    return sorted(dedup.values(), key=lambda item: (item['file'], item['line']))


def guard_state(text: str, api: str) -> str:
    """Classify how an above-floor API is kept safe.

    runtime        - a `typeof`/`canIUse` availability check exists in the file
    local-interface - the member is declared by an interface in the same file,
                      so the call is structural and only reachable through the
                      guarded factory that produced the object
    none           - no evidence of a guard; needs review
    """
    short = api.split('.')[-1]
    patterns = [
        rf'typeof\s+[\w.$]*{re.escape(short)}\s*!?===?\s*[\'"]function',
        rf'typeof\s+[\w.$]*{re.escape(short)}\s*!==?\s*[\'"]undefined',
        rf'canIUse\(\s*[\'"][^\'"]*{re.escape(short)}',
    ]
    if any(re.search(pattern, text) for pattern in patterns):
        return 'runtime'
    if re.search(rf'interface\s+\w+\s*\{{[^}}]*\b{re.escape(short)}\s*\(', text,
                 re.S):
        return 'local-interface'
    return 'none'


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument('--sdk-root', required=True)
    parser.add_argument('--source-root', default='ohos/entry/src/main/ets')
    parser.add_argument('--min-api', type=int, default=20)
    parser.add_argument('--json', action='store_true')
    args = parser.parse_args()

    sdk_root = Path(args.sdk_root)
    source_root = Path(args.source_root)
    if not source_root.is_dir():
        print(f'Source root missing: {source_root}', file=sys.stderr)
        return 2
    sdk = SdkIndex(sdk_root)
    stats: dict = {}
    findings = scan(sdk, source_root, float(args.min_api), stats)
    for item in findings:
        text = Path(item['file']).read_text(encoding='utf-8', errors='replace')
        item['guard'] = guard_state(text, item['api'])
        item['guarded'] = item['guard'] != 'none'
    payload = {
        'minApi': args.min_api,
        'sdkRoot': str(sdk_root),
        'sourceRoot': str(source_root),
        'filesScanned': len(list(source_root.rglob('*.ets'))),
        'coverage': {
            'namedImports': stats['named'],
            'namedResolved': stats['namedResolved'],
            'namespaceImports': stats['namespaces'],
            'namespaceResolved': stats['namespacesResolved'],
            'unresolved': sorted(set(stats['unresolved'])),
        },
        'findings': findings,
        'unguarded': [item for item in findings if not item['guarded']],
    }
    if args.json:
        print(json.dumps(payload, ensure_ascii=False, indent=2))
    else:
        coverage = payload['coverage']
        print(f"scanned {payload['filesScanned']} .ets files against API {args.min_api}")
        print(f"resolved {coverage['namedResolved']}/{coverage['namedImports']} named "
              f"and {coverage['namespaceResolved']}/{coverage['namespaceImports']} "
              f"namespace imports")
        if coverage['unresolved']:
            print('unresolved: ' + ', '.join(coverage['unresolved']))
        if not findings:
            print('no API above the floor was referenced')
        for item in findings:
            flag = {'runtime': 'GUARDED ', 'local-interface': 'STRUCT  ',
                    'none': 'UNGUARDED'}[item['guard']]
            print(f"{flag} {item['since']:>7}  {item['api']:<40} "
                  f"{item['file']}:{item['line']}")
    return 1 if payload['unguarded'] else 0


if __name__ == '__main__':
    raise SystemExit(main())
