#!/usr/bin/env python3
"""Read-only consistency check for the Surge compatibility documentation.

The Surge layer is described in several places that drift independently:

* `docs/ohos-surge-compat.md` — the feature guide, including contract counts;
* `SKILL.md` — the MCP client contract;
* `README_OHOS.md` / `AGENTS.md` — project entry points.

A number that no longer matches `contracts/`, or a sentence that still claims a
capability is unimplemented after it was wired up, is a real defect: readers and
downstream agents act on it. This check fails the gate on either.

Two kinds of assertion, both read-only:

1. **Counts.** The numbers quoted in the docs must equal the counts actually
   present in `contracts/*.json` (features, MCP tools, storage entries, UI
   methods, operations, error codes, tools that accept `expected_revision`).
2. **Retired claims.** Phrases that assert an unimplemented capability are
   rejected outright. They must be deleted, not softened.

Exit codes: 0 clean / 1 drift found / 2 missing input.
"""
from __future__ import annotations

import argparse
import json
import sys
import tempfile
from pathlib import Path

DEFAULT_ROOT = Path(__file__).resolve().parents[1]

# Documents that must stay consistent with the implementation.
CONSISTENCY_DOCS = (
    'docs/ohos-surge-compat.md',
    'SKILL.md',
    'README_OHOS.md',
    'AGENTS.md',
)

SURGE_TOOLS = (
    'create_surge_rule', 'update_surge_rule', 'remove_surge_rule',
    'create_plugin', 'update_plugin', 'remove_plugin',
)

# MCP tools that do not take `expected_revision`: flow reads, replay/send,
# favourites, recording/SSL state and the certificate probe.
NON_REVISION_TOOLS = 19

# Phrases that assert a capability is *not* implemented. Each one was true once
# and became false when the wiring landed; keeping them around misleads readers.
RETIRED_CLAIMS = (
    '不会触发 MITM',
    '只记录主机名',
    '会被记录但不改变脚本执行时机',
    'HTTP/2 目前只有缓冲阶段',
    '头部阶段不能改写正文',
    '插件 `files` 内嵌文件不会落盘',
)

# (document, required substring template). `{count}` fields come from contracts.
REQUIRED_CLAIMS = (
    ('docs/ohos-surge-compat.md', '| UI 方法 | {methods}'),
    ('docs/ohos-surge-compat.md', '| 功能 | {features}'),
    ('docs/ohos-surge-compat.md', '| 工具 operation | {operations}'),
    ('docs/ohos-surge-compat.md', '| MCP 工具 | {mcp}'),
    ('docs/ohos-surge-compat.md', '| 存储路径 | {storage}'),
    ('docs/ohos-surge-compat.md', '| 错误码 | {errors}'),
    ('SKILL.md', '**{mcp} tools**'),
    ('SKILL.md', '{revision_tools} rule query/write tools'),
    ('README_OHOS.md', '{revision_tools} 个规则查询/写入工具'),
    ('AGENTS.md', '{methods} methods, {features} features, {operations} '
                  'operations and {mcp} MCP tools'),
    ('AGENTS.md', '{storage} path entries'),
)


def load_counts(root: Path) -> dict[str, int]:
    """Read the authoritative counts from the generated contracts."""
    contracts = root / 'contracts'

    def read(name: str) -> dict:
        path = contracts / name
        if not path.is_file():
            raise FileNotFoundError(path)
        return json.loads(path.read_text(encoding='utf-8'))

    features = read('feature-actions.json')
    mcp = read('mcp-surface.json')
    storage = read('storage-paths.json')
    methods = read('ui-methods.json')
    operations = read('tool-operations.json')
    errors = read('errors.json')
    names = {tool['name'] for tool in mcp['tools']}
    missing = set(SURGE_TOOLS) - names
    if missing:
        raise ValueError('surge tools missing from contracts: ' +
                         ', '.join(sorted(missing)))
    return {
        'methods': len(methods['methods']),
        'features': len(features['features']),
        'operations': len(operations['operations']),
        'mcp': len(mcp['tools']),
        'storage': len(storage['entries']),
        'errors': len(errors['errors']),
        # Derived rather than hard-coded: a new revision tool must move the
        # documented number with it.
        'revision_tools': len(mcp['tools']) - NON_REVISION_TOOLS,
    }


def _read(path: Path) -> str | None:
    """Read a document, or None when it is not valid UTF-8."""
    try:
        return path.read_text(encoding='utf-8')
    except (UnicodeDecodeError, OSError):
        return None


def find_retired_claims(root: Path) -> list[str]:
    problems: list[str] = []
    for relative in CONSISTENCY_DOCS:
        path = root / relative
        if not path.is_file():
            problems.append(f'{relative}: missing document')
            continue
        text = _read(path)
        if text is None:
            problems.append(f'{relative}: not valid UTF-8')
            continue
        for claim in RETIRED_CLAIMS:
            if claim in text:
                problems.append(f'{relative}: retired claim present: {claim!r}')
    return problems


def find_count_drift(root: Path, counts: dict[str, int]) -> list[str]:
    problems: list[str] = []
    for relative, template in REQUIRED_CLAIMS:
        path = root / relative
        if not path.is_file():
            problems.append(f'{relative}: missing document')
            continue
        expected = template.format(**counts)
        text = _read(path)
        if text is None:
            problems.append(f'{relative}: not valid UTF-8')
            continue
        if expected not in text:
            problems.append(f'{relative}: missing/incorrect claim: {expected!r}')
    return problems


def check(root: Path) -> list[str]:
    try:
        counts = load_counts(root)
    except (FileNotFoundError, ValueError, KeyError, TypeError) as error:
        return [f'contracts: {error}']
    return find_retired_claims(root) + find_count_drift(root, counts)


# --- self-test ------------------------------------------------------------
# A gate that can only pass is worthless. These fixtures inject each failure
# mode into a throwaway tree and require the checker to report it.

def _write(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding='utf-8')


def _fixture(root: Path, *, counts: dict[str, int],
             doc_counts: dict[str, int] | None = None,
             retire: bool = False,
             drop_surge_tool: bool = False) -> None:
    tools = [{'name': f'tool_{index}', 'destructive': False}
             for index in range(counts['mcp'] - len(SURGE_TOOLS))]
    tools += [{'name': name, 'destructive': False} for name in SURGE_TOOLS]
    if drop_surge_tool:
        tools = [tool for tool in tools
                 if tool['name'] != 'create_surge_rule']
    _write(root / 'contracts/feature-actions.json',
           json.dumps({'features': [{'feature': f'f{i}'}
                                    for i in range(counts['features'])]}))
    _write(root / 'contracts/mcp-surface.json', json.dumps({'tools': tools}))
    _write(root / 'contracts/storage-paths.json',
           json.dumps({'entries': [{} for _ in range(counts['storage'])]}))
    _write(root / 'contracts/ui-methods.json',
           json.dumps({'methods': [{} for _ in range(counts['methods'])]}))
    _write(root / 'contracts/tool-operations.json',
           json.dumps({'operations': [{} for _ in range(counts['operations'])]}))
    _write(root / 'contracts/errors.json',
           json.dumps({'errors': [{} for _ in range(counts['errors'])]}))
    written = doc_counts or counts
    for relative in CONSISTENCY_DOCS:
        claims = [template.format(**written)
                  for doc, template in REQUIRED_CLAIMS if doc == relative]
        if retire:
            claims.append(RETIRED_CLAIMS[3])
        _write(root / relative, '\n'.join(claims) + '\n')


def self_test() -> int:
    base = {'methods': 23, 'features': 44, 'operations': 13, 'mcp': 51,
            'storage': 24, 'errors': 118, 'revision_tools': 32}
    failures = 0

    def expect(name: str, problems: list[str], should_fail: bool) -> None:
        nonlocal failures
        failed = bool(problems)
        if failed != should_fail:
            failures += 1
            print(f'SELF_TEST {name}: expected '
                  f'{"failure" if should_fail else "clean"}, got {problems}')

    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        _fixture(root / 'clean', counts=base)
        expect('clean', check(root / 'clean'), False)

        # Contracts say 45 features, docs still quote 44: must be reported.
        _fixture(root / 'count_drift', counts={**base, 'features': 45},
                 doc_counts=base)
        expect('count_drift', check(root / 'count_drift'), True)

        _fixture(root / 'retired', counts=base, retire=True)
        expect('retired_claim', check(root / 'retired'), True)

        _fixture(root / 'missing_tool', counts=base, drop_surge_tool=True)
        expect('missing_surge_tool', check(root / 'missing_tool'), True)

        _fixture(root / 'empty', counts=base)
        for relative in CONSISTENCY_DOCS:
            _write(root / 'empty' / relative, '')
        expect('claims_removed', check(root / 'empty'), True)

    if failures:
        print(f'SELF_TEST FAILED ({failures})')
        return 1
    print('SURGE_DOCS_SELFTEST_OK 5/5')
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--root', type=Path, default=DEFAULT_ROOT)
    parser.add_argument('--self-test', action='store_true')
    args = parser.parse_args(argv)
    if args.self_test:
        return self_test()
    if not args.root.is_dir():
        print(f'missing root: {args.root}')
        return 2
    problems = check(args.root)
    for problem in problems:
        print(f'SURGE_DOCS_DRIFT: {problem}')
    if problems:
        print(f'{len(problems)} surge documentation drift(s)')
        return 1
    print('Surge documentation matches the contracts')
    return 0


if __name__ == '__main__':
    sys.exit(main())
