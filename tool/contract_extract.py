#!/usr/bin/env python3
"""Generate contracts from the active C++/ArkTS implementation and frozen data."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
CONTRACTS = ROOT / 'contracts'
UI_FILE = ROOT / 'native-backend/src/runtime/router.cpp'
FEATURES = ROOT / 'native-backend/src/tools/features.cpp'
TOOLS = ROOT / 'native-backend/src/tools/tools.cpp'
MCP = ROOT / 'mcp/src/tools.ts'
CORE = ROOT / 'native-backend/src/core/core.cpp'
MODELS = ROOT / 'ohos/entry/src/main/ets/nativeui/NativeAdvancedModels.ets'
RETRIABLE = {'busy', 'port_in_use', 'draining', 'stale_handle'}


def canonical_bytes(path):
    """Bytes used for a source stamp.

    A checkout carries CRLF on Windows and LF on Linux/macOS, so hashing the raw
    bytes made --check depend on the machine that generated the contracts: a
    commit generated on one platform turned all five contracts stale on the
    other. Hash the canonical LF form instead, so the same source text always
    yields the same stamp and only real edits change a hash.
    """
    return path.read_bytes().replace(b'\r\n', b'\n')


def source(path):
    return {'path': path.relative_to(ROOT).as_posix(),
            'sha256': hashlib.sha256(canonical_bytes(path)).hexdigest()}


def line_of(text, position):
    return text.count('\n', 0, position) + 1


def table(path, name):
    text = path.read_text(encoding='utf-8')
    match = re.search(r'\b' + name + r'\s*=\s*\{(.*?)\n\};', text, re.S)
    if not match:
        raise ValueError(f'Native contract table missing: {name}')
    return text, match


def extract_ui_methods():
    text, match = table(UI_FILE, 'kMethods')
    rows = []
    for row in re.finditer(r'\{"(\w+)", "(\w+)", "(\w+)", "(\w+)", "(\w*)"\}', match[1]):
        name, input_kind, output_kind, timeout, release = row.groups()
        rows.append({'method': name, 'input_kind': input_kind, 'output_kind': output_kind,
                     'timeout_class': timeout, 'release_method': release or None,
                     'max_bytes': 4 * 1024 * 1024 if input_kind in ('json_string', 'bytes') else None,
                     'line': line_of(text, match.start(1) + row.start()),
                     'source': UI_FILE.relative_to(ROOT).as_posix()})
    return rows


def extract_features():
    _, match = table(FEATURES, 'kFeatures')
    rows = []
    for name, route, test_id in re.findall(r'\{"(\w+)", "(\w+)", "([^\"]+)"\}', match[1]):
        rows.append({'feature': name, 'owner': 'aquascope::tools', 'route': route,
                     'test_id': test_id,
                     'input_limit_bytes': 4 * 1024 * 1024 if route == 'editor' else None,
                     'pagination': {'body_page_bytes': 4096, 'frames_per_page': 50}
                     if route == 'editor' else None})
    # Catch a UI-only addition/removal, even if the C++ table stays unchanged.
    model = MODELS.read_text(encoding='utf-8')
    listing = re.search(r'static\s+(?:readonly\s+)?features[^=]*=\s*\[(.*?)\]', model, re.S)
    if not listing or set(re.findall(r"'([^']+)'", listing[1])) != {r['feature'] for r in rows}:
        raise ValueError('ArkTS feature list differs from the native C++ catalog')
    return rows


def extract_tool_operations():
    text = TOOLS.read_text(encoding='utf-8')
    found = {}
    for match in re.finditer(r'\boperation\s*==\s*"([a-z0-9]+\.[a-z0-9]+)"', text):
        found.setdefault(match[1], match.start())
    return [{'operation': name, 'input_bytes_limit': 64 * 1024,
             'output_bytes_limit': 512 * 1024, 'input_encoding': 'utf8',
             'output_encoding': 'utf8', 'line': line_of(text, position)}
            for name, position in found.items()]


def extract_errors():
    baseline = json.loads((CONTRACTS / 'baseline/ui-errors.json').read_text(encoding='utf-8'))
    result = {entry['code']: {**entry, 'source': 'compatibility-contract'}
              for entry in baseline['errors']}
    native = CORE.read_text(encoding='utf-8')
    for code in re.findall(r'case\s+PP_E_\w+:\s*return\s+"([a-z_]+)";', native):
        result[code] = {'code': code, 'source': 'native-core', 'retriable': code in RETRIABLE}
    return sorted(result.values(), key=lambda item: item['code'])


def extract_mcp_surface():
    """The active MCP surface is the stdio server in mcp/src/tools.ts.

    The 51-tool embedded capture service in native-backend/src/mcp/ was retired
    with the legacy data plane (A2 decision 4); it is intentionally not read here.
    """
    text = MCP.read_text(encoding='utf-8')
    match = re.search(r'export const TOOL_DEFINITIONS[^=]*=\s*\[(.*?)\n\];', text, re.S)
    if not match:
        raise ValueError('MCP tool table missing: TOOL_DEFINITIONS')
    destructive = {'select_proxy', 'update_subscription'}
    tools = [{'name': row[1], 'destructive': row[1] in destructive,
              'source': MCP.relative_to(ROOT).as_posix(),
              'line': line_of(text, match.start(1) + row.start())}
             for row in re.finditer(r"\{\s*name:\s*'([a-z0-9_]+)'", match[1])]
    return {'transport': 'stdio', 'auth': {'scheme': 'environment',
                                           'variable': 'AQUASCOPE_CONTROLLER_SECRET',
                                           'mobile_only': False},
            'tools': tools}


def build():
    ui, features, tools, errors, mcp = (extract_ui_methods(), extract_features(),
                                      extract_tool_operations(), extract_errors(), extract_mcp_surface())
    for label, rows, expected in [('methods', ui, 23), ('features', features, 44),
                                   ('operations', tools, 13), ('mcp', mcp['tools'], 8)]:
        if len(rows) != expected:
            raise ValueError(f'{label}: expected {expected}, found {len(rows)}')
    stamps = [source(path) for path in [UI_FILE, FEATURES, TOOLS, MCP, CORE, MODELS]]
    stamps.append(source(CONTRACTS / 'baseline/ui-errors.json'))
    generated = {}
    for name, key, rows in [('ui-methods.json', 'methods', ui),
                            ('feature-actions.json', 'features', features),
                            ('tool-operations.json', 'operations', tools),
                            ('errors.json', 'errors', errors)]:
        generated[name] = {'version': 2, 'sources': stamps, 'count': len(rows), key: rows}
    generated['mcp-surface.json'] = {'version': 2, 'sources': stamps,
                                      'count': len(mcp['tools']), **mcp}
    return generated


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--check', action='store_true')
    args = parser.parse_args()
    generated = build()
    stale = []
    for name, payload in generated.items():
        path = CONTRACTS / name
        if args.check:
            if not path.exists() or json.loads(path.read_text(encoding='utf-8')) != payload:
                stale.append(name)
        else:
            path.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    if stale:
        print('Stale native contracts: ' + ', '.join(stale), file=sys.stderr)
        return 1
    print('Native contracts ' + ('are up to date' if args.check else 'generated from C++/ArkTS'))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
