"""Reject ArkTS references to the API 26 immersive-material modules.

`uiMaterial` (and its `systemMaterial` component attribute) starts at API 26.
The application keeps API 20 as its compatibility floor and disables immersive
material through entry-module metadata instead, so no application source may
import or call these symbols. This scanner enforces that red line statically:

* static named/default/side-effect imports and re-exports whose module specifier
  or binding mentions `uiMaterial` or `systemMaterial`;
* dynamic imports whose string literal mentions either token;
* any identifier use such as `uiMaterial.Material` or `systemMaterial(...)`.

Comment-only mentions are documentation and never fail. Plain string constants
are not code references and are ignored unless they are import specifiers.

Exit codes: 0 clean / 1 at least one violation / 2 scan root missing.
"""
from __future__ import annotations

import argparse
import re
import sys
import tempfile
from pathlib import Path

DEFAULT_ROOT = Path('ohos/entry/src/main/ets')
TOKEN_RE = re.compile(r'\b(uiMaterial|systemMaterial)\b')
# Module specifiers are matched on the string-masked text (so prose strings can
# never look like imports) and then read back from the original offsets.
# `import ... from '<specifier>'` and `export ... from '<specifier>'`.
FROM_SPEC_RE = re.compile(
    r"""(?:^|[;\s])(import|export)\b[^;]*?\bfrom\s*(["'`])([ \t\r\n]*)\2""",
    re.S)
# Side-effect import: `import '<specifier>'`.
SIDE_EFFECT_RE = re.compile(
    r"""(?:^|[;\s])(import)\s*(["'`])([ \t\r\n]*)\2""")
# Dynamic import: `import('<specifier>')`.
DYNAMIC_IMPORT_RE = re.compile(
    r"""\bimport\s*\(\s*(["'`])([ \t\r\n]*)\1\s*\)""")


def strip_comments(text: str) -> str:
    """Blank out `//` and `/* */` comments while keeping strings and lines.

    Newlines are preserved so reported line numbers match the source file.
    String literals are copied verbatim; a `//` inside a string is not a comment.
    """
    out: list[str] = []
    index = 0
    length = len(text)
    in_line = False
    in_block = False
    quote = ''
    while index < length:
        char = text[index]
        following = text[index + 1] if index + 1 < length else ''
        if in_line:
            if char == '\n':
                in_line = False
                out.append('\n')
            else:
                out.append(' ')
            index += 1
            continue
        if in_block:
            if char == '*' and following == '/':
                in_block = False
                out.append('  ')
                index += 2
                continue
            out.append('\n' if char == '\n' else ' ')
            index += 1
            continue
        if quote:
            out.append(char)
            if char == '\\' and index + 1 < length:
                out.append(text[index + 1])
                index += 2
                continue
            if char == quote:
                quote = ''
            index += 1
            continue
        if char == '/' and following == '/':
            in_line = True
            out.append('  ')
            index += 2
            continue
        if char == '/' and following == '*':
            in_block = True
            out.append('  ')
            index += 2
            continue
        if char in ('"', "'", '`'):
            quote = char
        out.append(char)
        index += 1
    return ''.join(out)


def mask_strings(text: str) -> str:
    """Blank out string contents so only executable identifiers remain.

    Import specifiers are checked separately against the comment-free text.
    Newlines inside template literals are preserved for line numbering.
    """
    out: list[str] = []
    index = 0
    length = len(text)
    quote = ''
    while index < length:
        char = text[index]
        if quote:
            if char == '\\' and index + 1 < length:
                out.append('  ')
                index += 2
                continue
            if char == quote:
                quote = ''
                out.append(char)
            else:
                out.append('\n' if char == '\n' else ' ')
            index += 1
            continue
        if char in ('"', "'", '`'):
            quote = char
        out.append(char)
        index += 1
    return ''.join(out)


def line_of(text: str, offset: int) -> int:
    return text.count('\n', 0, offset) + 1


def add_finding(findings: dict[tuple[str, int, str], dict], path: Path,
                line: int, token: str) -> None:
    key = (path.as_posix(), line, token)
    findings.setdefault(key, {
        'file': path.as_posix(),
        'line': line,
        'token': token,
    })


def scan_source(path: Path) -> list[dict]:
    """Return every policy violation in one `.ets` file."""
    findings: dict[tuple[str, int, str], dict] = {}
    text = path.read_text(encoding='utf-8', errors='replace')
    code = strip_comments(text)
    masked = mask_strings(code)

    # Inspect module specifiers: the masked text locates the import, while the
    # original text supplies the specifier that was blanked out.
    for pattern, keyword_group, quote_group, content_group in (
            (FROM_SPEC_RE, 1, 2, 3),
            (SIDE_EFFECT_RE, 1, 2, 3),
            (DYNAMIC_IMPORT_RE, 0, 1, 2)):
        for match in pattern.finditer(masked):
            start = match.start(quote_group) + 1
            specifier = code[start:start + len(match.group(content_group))]
            for token in TOKEN_RE.findall(specifier):
                add_finding(findings, path,
                            line_of(masked, match.start(keyword_group)), token)

    # Identifier uses cover imports, namespace access and direct calls. String
    # contents are masked, so ordinary prose is not mistaken for a reference.
    for match in TOKEN_RE.finditer(masked):
        add_finding(findings, path, line_of(masked, match.start()),
                    match.group(1))

    return sorted(findings.values(),
                  key=lambda item: (item['file'], item['line'], item['token']))


def scan_root(root: Path) -> tuple[list[dict], int]:
    """Scan every `.ets` file below `root`, returning findings and file count."""
    sources = sorted(root.rglob('*.ets'))
    findings: list[dict] = []
    for path in sources:
        findings.extend(scan_source(path))
    return findings, len(sources)


def report(findings: list[dict], file_count: int) -> int:
    for item in findings:
        print(f"MATERIAL_POLICY_VIOLATION {item['file']}:{item['line']}: "
              f"{item['token']}")
    if findings:
        print(f'MATERIAL_POLICY_FAILED {len(findings)} violation(s) in '
              f'{file_count} .ets file(s)')
        return 1
    print(f'MATERIAL_POLICY_OK scanned {file_count} .ets files')
    return 0


def self_test() -> int:
    cases = [
        ('clean.ets',
         'export const label: string = "material";\n',
         0, ''),
        ('ui_material_import.ets',
         "import { uiMaterial } from '@kit.ArkUI';\n",
         1, 'uiMaterial'),
        ('system_material_call.ets',
         'const style = systemMaterial(0);\n',
         1, 'systemMaterial'),
        ('comment_mention.ets',
         '// uiMaterial is forbidden in application code\n'
         '/* systemMaterial must never be called */\n'
         'export const note: string = "metadata disables it";\n',
         0, ''),
    ]
    failures = 0
    with tempfile.TemporaryDirectory(prefix='material-policy-') as temp:
        base = Path(temp)
        for name, content, expected, expected_token in cases:
            case_dir = base / name.replace('.ets', '')
            case_dir.mkdir()
            source = case_dir / name
            source.write_text(content, encoding='utf-8')
            findings, _ = scan_root(case_dir)
            ok = len(findings) == expected
            if expected_token and ok:
                ok = any(item['token'] == expected_token for item in findings)
            if expected and ok:
                ok = all(item['file'].endswith(name) for item in findings)
            if ok:
                print(f'SELF_TEST {name} PASS')
            else:
                failures += 1
                detail = findings if findings else 'no finding'
                print(f'SELF_TEST {name} FAIL: expected {expected} '
                      f'{expected_token or "clean"}, got {detail}')
    if failures:
        print(f'MATERIAL_POLICY_SELFTEST_FAILED {failures} case(s)')
        return 1
    print(f'MATERIAL_POLICY_SELFTEST_OK {len(cases)}/{len(cases)}')
    return 0


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument('--root', default=str(DEFAULT_ROOT),
                        help='ArkTS source root (default: %(default)s)')
    parser.add_argument('--self-test', action='store_true',
                        help='run temporary fixtures and exit')
    args = parser.parse_args()

    if args.self_test:
        return self_test()

    root = Path(args.root)
    if not root.is_dir():
        print(f'Scan root missing: {root}', file=sys.stderr)
        return 2
    try:
        findings, file_count = scan_root(root)
    except OSError as error:
        print(f'MATERIAL_POLICY_READ_ERROR {error}', file=sys.stderr)
        return 1
    return report(findings, file_count)


if __name__ == '__main__':
    raise SystemExit(main())
