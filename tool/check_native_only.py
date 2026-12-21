"""Check active native boundaries, without consulting the archived app source."""
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]
ACTIVE_TOOLS = ['tool/contract_extract.py', 'tool/storage_inventory.py',
                'tool/build_ohos_native.ps1', 'ohos/build-native.ps1',
                'tool/ci_native.ps1', 'tool/shadow_compare.ps1', 'tool/shadow_compare.py',
                'tool/go_unit_tests.ps1',
                'test/ohos_native_build_test.py', 'test/support/native_runtime.cjs']


def check(root=ROOT):
    errors = []
    # Inspect explicit dependencies/commands, not old on-disk data encodings.
    forbidden = re.compile(r'(?:@ohos/flutter_ohos|FlutterAbility|FlutterPage|MethodChannel|'
                           r'GeneratedPluginRegistrant|\.(?:dart)[\'\"]|'
                           r'(?:^|[;&\s])(?:flutter(?:\.bat)?|dart(?:\.exe)?)\s+(?:test|build|run|pub)\b)')
    for relative in ACTIVE_TOOLS:
        path = root / relative
        if not path.is_file():
            errors.append(f'active native tool missing: {relative}')
            continue
        for index, line in enumerate(path.read_text(encoding='utf-8').splitlines(), 1):
            dependency = re.search(r'\.dart[\'\"]|@ohos/flutter_ohos|flutterHvigorPlugin|'
                                   r'(?:^|[;&\s])(?:flutter(?:\.bat)?|dart(?:\.exe)?)\s+(?:test|build|run|pub)\b', line)
            if dependency:
                errors.append(f'previous-runtime dependency: {relative}:{index}')
    for path in (root / 'ohos/entry/src/main/ets').rglob('*.ets'):
        for index, line in enumerate(path.read_text(encoding='utf-8').splitlines(), 1):
            if re.search(r'(?:^\s*import|extends\s+)', line) and forbidden.search(line):
                errors.append(f'previous-runtime import: {path.relative_to(root)}:{index}')
    for relative in ['ohos/oh-package.json5', 'ohos/oh-package-lock.json5', 'ohos/hvigorfile.ts', 'ohos/entry/src/main/cpp/CMakeLists.txt']:
        path = root / relative
        if not path.is_file():
            errors.append(f'native build input missing: {relative}')
        elif re.search(r'(?:flutterHvigorPlugin|flutter-hvigor-plugin|[\'\"][^\'\"\n]*(?:flutter_assets|code_forge|flutter_ohos))',
                       path.read_text(encoding='utf-8')):
            errors.append(f'previous-runtime build dependency: {relative}')
    def inspect(value, file):
        if isinstance(value, dict):
            for child in value.values(): inspect(child, file)
        elif isinstance(value, list):
            for child in value: inspect(child, file)
        elif isinstance(value, str) and (value.endswith('.dart') or value.startswith('lib/')):
            errors.append(f'contract uses archived source: {file}: {value}')
    for path in sorted((root / 'contracts').glob('*.json')):
        inspect(json.loads(path.read_text(encoding='utf-8')), path.name)
    return errors


if __name__ == '__main__':
    errors = check()
    print('\n'.join(errors) if errors else 'Native-only dependencies passed (ArkTS/C++ and data contracts)')
    raise SystemExit(bool(errors))
