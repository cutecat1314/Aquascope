"""Audit the API 26 build baseline and the version-gated behaviours.

This is a repository-only check: it never reads the DevEco SDK, signing
material, ``ohos/build-profile.json5`` or ``local.properties``. It answers the
questions the API 26 adaptation depends on and that a machine can answer
without hvigor:

* do the public template, the native probe, the SDK gate, ``app.json5`` and the
  two ``oh-package.json5``/``hvigor-config.json5`` pairs agree on the API 26
  SemVer baseline (``26.0.0`` / ``260000026``, floor ``6.0.0(20)`` /
  ``60000020``)?
* does the entry module keep the API 26 decisions (immersive material
  disabled, only the two system-grant permissions, VPN extension declared)?
* has source reintroduced a symbol or event whose API 26 behaviour needs
  explicit handling (empty ``List`` index ``-1``, Agent Framework symbols
  removed in API 26.0.0)? Immersive material stays covered by
  ``tool/check_material_policy.py``.
* do the optional/above-floor capabilities still keep their feature probes
  (VPN observer, ``protectProcessNet``, system CA path, VPN extension, scan,
  image decode, share, background task) and a localized message for the
  degraded path?
* does the "feature x API version" matrix still list every shipped feature?

The compiled HAP and device behaviour cannot be verified here; see
``docs/ohos-api-compatibility.md`` sections 12 and 13 for those open items.
"""
from __future__ import annotations

import argparse
import json
import re
import sys
import tempfile
from pathlib import Path

DEFAULT_ROOT = Path(__file__).resolve().parents[1]

BASELINE = {
    'compatibleSdkVersion': '6.0.0(20)',
    'minAPIVersion': 60000020,
    'targetSdkVersion': '26.0.0',
    'targetAPIVersion': 260000026,
    'compileSdkVersion': '26.0.0',
    'compileSdkVersionFull': '26.0.0.105',
    'modelVersion': '26.0.0',
    'sdkApiVersion': '26',
    'sdkPlatformVersion': '26.0.0',
    'sdkReleaseType': 'Release',
}

TEMPLATE = 'ohos/build-profile.example.json5'
PROBE_TEMPLATE = 'test/native_probe/ohos/build-profile.json5'
SDK_GATE = 'tool/sdk_version_check.py'
APP_CONFIG = 'ohos/AppScope/app.json5'
MODULE_CONFIG = 'ohos/entry/src/main/module.json5'
MODEL_FILES = [
    'ohos/oh-package.json5',
    'ohos/hvigor/hvigor-config.json5',
    'test/native_probe/ohos/oh-package.json5',
    'test/native_probe/ohos/hvigor/hvigor-config.json5',
]
UI_ERRORS = 'ohos/entry/src/main/ets/nativeui/NativeUiErrors.ets'
SOURCE_ROOT = 'ohos/entry/src/main/ets'

# GET_NETWORK_INFO was explicitly approved by the user (2026-12-18) for the
# `event network-change` script trigger (connection.createNetConnection).
# ACCESS_CERT_MANAGER (normal, system_grant; PermissionDefinitions.json) lets the
# MITM certificate wizard read the user CA store for its trust check
# (2026-12-19, MITM continuation T1). Installing/removing a user CA needs a
# system_core permission and stays a system-settings action.
PERMISSIONS = {'ohos.permission.INTERNET', 'ohos.permission.KEEP_BACKGROUND_RUNNING',
               'ohos.permission.GET_NETWORK_INFO', 'ohos.permission.ACCESS_CERT_MANAGER'}
MATERIAL_METADATA = ('ohos.arkui.UIMaterial.state', 'disable')
# Symbols/events whose API 26 behaviour differs from the API 20 floor. A hit
# means the call site must handle the new semantics or be removed.
FORBIDDEN_SOURCE = [
    ('onScrollVisibleContentChange', 'empty List reports index -1 when targetSdkVersion >= 26.0.0'),
    ('AgentOperation', 'AgentOperation was removed in API 26.0.0'),
    ('getClientSessionId', 'RequestContext.getClientSessionId was removed in API 26.0.0'),
]

# Each optional or above-floor system capability must keep a feature probe in
# the named file, so a refactor cannot silently turn a guarded call into a hard
# dependency. "minimum" is informational; HMS kits are versioned by HMS Core
# rather than by the API level, hence the non-numeric label.
CAPABILITY_PROBES = [
    ('ohos/entry/src/main/ets/mihomo/core/MihomoSession.ets',
     "typeof vpnExtension.startVpnExtensionAbility === 'function'",
     'VPN extension start', '11'),
    ('ohos/entry/src/main/ets/backend/native/NativeCore.ets',
     "typeof certificateManager.getCertificateStorePath === 'function'",
     'system CA store path', '18'),
    ('ohos/entry/src/main/ets/platform/OhosServices.ets',
     "typeof scanBarcode.startScanForResult !== 'function'",
     'QR scanner', 'HMS ScanKit'),
    ('ohos/entry/src/main/ets/platform/OhosServices.ets',
     "typeof detectBarcode.decode !== 'function'",
     'QR image decode', 'HMS ScanKit'),
    ('ohos/entry/src/main/ets/platform/OhosServices.ets',
     "canIUse('SystemCapability.Collaboration.SystemShare')",
     'system share panel', 'HMS ShareKit'),
    ('ohos/entry/src/main/ets/platform/OhosBackground.ets',
     "typeof backgroundTaskManager.startBackgroundRunning !== 'function'",
     'continuous background task', '9'),
]

# Missing capabilities must end in a localized message, never in a raw code or
# a silent timeout. One entry per typed platform error.
PLATFORM_ERROR_KEYS = [
    'background_unavailable',
    'scan_unavailable',
    'share_unavailable',
    'vpn_extension_unavailable',
    'vpn_start_timeout',
]

# The feature matrix is a deliverable of the compatibility work. Keep the
# user-facing feature names checked so a later edit cannot silently drop a row.
MATRIX_DOC = 'docs/ohos-api-compatibility.md'
MATRIX_FEATURES = [
    '抓包', '请求详情', '流量规则', '工具箱', '证书', '历史', '回放',
    'MCP', 'WebSocket', '脚本', 'VPN 授权', '后台任务',
]


def strip_comments(text: str) -> str:
    """Blank out ``//`` and ``/* */`` comments while preserving line numbers."""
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


def load_json5(path: Path) -> dict:
    text = strip_comments(path.read_text(encoding='utf-8-sig'))
    text = re.sub(r',(\s*[}\]])', r'\1', text)
    return json.loads(text)


def decode_version(value: str) -> tuple[tuple[int, int, int], int | None]:
    """Return ((major, minor, patch), apiLevel). API levels >= 26 are SemVer."""
    legacy = re.fullmatch(r'(\d+)\.(\d+)\.(\d+)\((\d+)\)', value)
    if legacy:
        return (int(legacy.group(1)), int(legacy.group(2)), int(legacy.group(3))), int(legacy.group(4))
    semantic = re.fullmatch(r'(\d+)\.(\d+)\.(\d+)', value)
    if semantic:
        major = int(semantic.group(1))
        api = major if major >= 26 else None
        return (major, int(semantic.group(2)), int(semantic.group(3))), api
    raise ValueError(f'unsupported SDK version: {value}')


def add(findings: list[str], message: str) -> None:
    findings.append(message)


def check_product(findings: list[str], label: str, profile: dict) -> None:
    products = profile.get('app', {}).get('products', [])
    product = next((item for item in products if item.get('name') == 'default'), None)
    if product is None:
        add(findings, f'{label}: missing default product')
        return
    if product.get('runtimeOS') != 'HarmonyOS':
        add(findings, f"{label}: runtimeOS must stay HarmonyOS, got {product.get('runtimeOS')!r}")
    mismatched = False
    for key in ('compatibleSdkVersion', 'targetSdkVersion', 'compileSdkVersion'):
        expected = BASELINE[key]
        actual = product.get(key)
        if actual != expected:
            add(findings, f'{label}: {key} must be {expected!r}, got {actual!r}')
            mismatched = True
    if mismatched:
        return
    try:
        compat = decode_version(product['compatibleSdkVersion'])
        target = decode_version(product['targetSdkVersion'])
        compile_ = decode_version(product['compileSdkVersion'])
    except (KeyError, ValueError):
        return
    if not (compat[0] <= target[0] <= compile_[0]):
        add(findings, f'{label}: require compatibleSdkVersion <= targetSdkVersion <= compileSdkVersion')
    if not (compat[1] is not None and target[1] is not None and compile_[1] is not None
            and compat[1] <= target[1] <= compile_[1]):
        add(findings, f'{label}: API levels must satisfy compatible <= target <= compile')


def check_template(findings: list[str], root: Path) -> None:
    path = root / TEMPLATE
    try:
        profile = load_json5(path)
    except (OSError, ValueError) as error:
        add(findings, f'{TEMPLATE}: cannot parse ({error})')
        return
    check_product(findings, TEMPLATE, profile)
    modes = {item.get('name') for item in profile.get('app', {}).get('buildModeSet', [])}
    if not {'debug', 'release'} <= modes:
        add(findings, f'{TEMPLATE}: buildModeSet must keep debug and release, got {sorted(str(item) for item in modes)}')
    modules = profile.get('modules', [])
    entry = next((item for item in modules if item.get('name') == 'entry'), None)
    if entry is None or entry.get('srcPath') != './entry':
        add(findings, f'{TEMPLATE}: entry module must point at ./entry')


def check_probe(findings: list[str], root: Path) -> None:
    path = root / PROBE_TEMPLATE
    try:
        check_product(findings, PROBE_TEMPLATE, load_json5(path))
    except (OSError, ValueError) as error:
        add(findings, f'{PROBE_TEMPLATE}: cannot parse ({error})')


def check_sdk_gate(findings: list[str], root: Path) -> None:
    path = root / SDK_GATE
    try:
        text = path.read_text(encoding='utf-8-sig')
    except OSError as error:
        add(findings, f'{SDK_GATE}: cannot read ({error})')
        return
    expected = {
        'apiVersion': BASELINE['sdkApiVersion'],
        'platformVersion': BASELINE['sdkPlatformVersion'],
        'version': BASELINE['compileSdkVersionFull'],
        'releaseType': BASELINE['sdkReleaseType'],
    }
    for key, value in expected.items():
        match = re.search(rf"'{key}'\s*:\s*'([^']+)'", text)
        if match is None:
            add(findings, f'{SDK_GATE}: missing EXPECTED entry {key}')
        elif match.group(1) != value:
            add(findings, f'{SDK_GATE}: {key} must be {value!r}, got {match.group(1)!r}')


def check_model_versions(findings: list[str], root: Path) -> None:
    for relative in MODEL_FILES:
        path = root / relative
        try:
            data = load_json5(path)
        except (OSError, ValueError) as error:
            add(findings, f'{relative}: cannot parse ({error})')
            continue
        actual = data.get('modelVersion')
        if actual != BASELINE['modelVersion']:
            add(findings, f"{relative}: modelVersion must be {BASELINE['modelVersion']!r}, got {actual!r}")
    try:
        package = load_json5(root / 'ohos/oh-package.json5')
    except (OSError, ValueError):
        return
    runtime = package.get('dependencies') or {}
    if runtime:
        add(findings, f'ohos/oh-package.json5: no runtime dependency is allowed, got {sorted(runtime)}')
    if '@ohos/hypium' not in (package.get('devDependencies') or {}):
        add(findings, 'ohos/oh-package.json5: @ohos/hypium devDependency is missing')


def check_module(findings: list[str], root: Path) -> None:
    try:
        module = load_json5(root / MODULE_CONFIG).get('module', {})
    except (OSError, ValueError) as error:
        add(findings, f'{MODULE_CONFIG}: cannot parse ({error})')
        return
    metadata = {(item.get('name'), item.get('value')) for item in module.get('metadata', [])}
    if MATERIAL_METADATA not in metadata:
        add(findings, f'{MODULE_CONFIG}: immersive material must stay disabled via {MATERIAL_METADATA[0]}')
    permissions = {item.get('name') for item in module.get('requestPermissions', [])}
    if permissions != PERMISSIONS:
        add(findings, f'{MODULE_CONFIG}: permissions must be exactly {sorted(PERMISSIONS)}, '
                     f'got {sorted(str(item) for item in permissions)}')
    if 'ohos.permission.DEFAULT_WEB_BROWSER' in permissions:
        add(findings, f'{MODULE_CONFIG}: the app is not a browser and must not request the default-browser permission')
    extensions = {item.get('type') for item in module.get('extensionAbilities', [])}
    if 'vpn' not in extensions:
        add(findings, f'{MODULE_CONFIG}: VPN extension ability is missing')
    abilities = module.get('abilities') or []
    if not abilities or abilities[0].get('srcEntry') != './ets/entryability/EntryAbility.ets':
        add(findings, f'{MODULE_CONFIG}: EntryAbility srcEntry changed')


def check_app(findings: list[str], root: Path) -> None:
    try:
        app = load_json5(root / APP_CONFIG).get('app', {})
    except (OSError, ValueError) as error:
        add(findings, f'{APP_CONFIG}: cannot parse ({error})')
        return
    for key in ('bundleName', 'versionName', 'icon', 'label'):
        if not isinstance(app.get(key), str) or not app[key]:
            add(findings, f'{APP_CONFIG}: {key} must be a non-empty string')
    if not isinstance(app.get('versionCode'), int) or app['versionCode'] <= 0:
        add(findings, f'{APP_CONFIG}: versionCode must be a positive integer')


def check_sources(findings: list[str], root: Path) -> int:
    source_root = root / SOURCE_ROOT
    files = sorted(source_root.rglob('*.ets'))
    for path in files:
        text = strip_comments(path.read_text(encoding='utf-8', errors='replace'))
        for token, reason in FORBIDDEN_SOURCE:
            for match in re.finditer(rf'\b{re.escape(token)}\b', text):
                line = text.count('\n', 0, match.start()) + 1
                add(findings, f'{path.relative_to(root).as_posix()}:{line}: {token}: {reason}')
    return len(files)


def check_capabilities(findings: list[str], root: Path) -> int:
    for relative, marker, feature, minimum in CAPABILITY_PROBES:
        path = root / relative
        try:
            text = strip_comments(path.read_text(encoding='utf-8', errors='replace'))
        except OSError as error:
            add(findings, f'{relative}: cannot read capability probe for {feature} ({error})')
            continue
        if marker not in text:
            add(findings, f'{relative}: {feature} needs an explicit capability probe ({minimum}): {marker}')
    try:
        ui_text = strip_comments((root / UI_ERRORS).read_text(encoding='utf-8'))
    except OSError as error:
        add(findings, f'{UI_ERRORS}: cannot read ({error})')
        return 0
    localized = 0
    for key in PLATFORM_ERROR_KEYS:
        if f"case '{key}':" not in ui_text:
            add(findings, f'{UI_ERRORS}: capability error {key!r} has no localized mapping')
        for locale in ('base', 'zh_CN', 'en_US'):
            relative = f'ohos/entry/src/main/resources/{locale}/element/string.json'
            try:
                names = {item.get('name') for item in load_json5(root / relative).get('string', [])}
            except (OSError, ValueError) as error:
                add(findings, f'{relative}: cannot parse ({error})')
                continue
            if f'native_error_{key}' not in names:
                add(findings, f'{relative}: missing native_error_{key}')
            else:
                localized += 1
    return localized


def check_matrix_doc(findings: list[str], root: Path) -> None:
    try:
        text = (root / MATRIX_DOC).read_text(encoding='utf-8-sig')
    except OSError as error:
        add(findings, f'{MATRIX_DOC}: cannot read ({error})')
        return
    if '## 13.' not in text:
        add(findings, f'{MATRIX_DOC}: the feature x API version matrix section is missing')
    for feature in MATRIX_FEATURES:
        if feature not in text:
            add(findings, f'{MATRIX_DOC}: matrix row for {feature!r} is missing')


def audit(root: Path) -> tuple[list[str], int]:
    findings: list[str] = []
    check_template(findings, root)
    check_probe(findings, root)
    check_sdk_gate(findings, root)
    check_model_versions(findings, root)
    check_module(findings, root)
    check_app(findings, root)
    check_capabilities(findings, root)
    check_matrix_doc(findings, root)
    file_count = check_sources(findings, root)
    return findings, file_count


def report(findings: list[str], file_count: int) -> int:
    for item in findings:
        print(f'API26_ADAPTATION_FINDING {item}')
    if findings:
        print(f'API26_ADAPTATION_FAILED {len(findings)} finding(s) in {file_count} .ets file(s)')
        return 1
    print(f'API26_ADAPTATION_OK baseline=26.0.0 floor=6.0.0(20) model=26.0.0 scanned {file_count} .ets files')
    return 0


def write_fixture(root: Path, overrides: dict[str, str] | None = None,
                  extra_sources: dict[str, str] | None = None) -> None:
    overrides = overrides or {}
    extra_sources = extra_sources or {}
    files = {
        TEMPLATE: json.dumps({
            'app': {
                'products': [{
                    'name': 'default',
                    'compatibleSdkVersion': BASELINE['compatibleSdkVersion'],
                    'targetSdkVersion': BASELINE['targetSdkVersion'],
                    'compileSdkVersion': BASELINE['compileSdkVersion'],
                    'runtimeOS': 'HarmonyOS',
                }],
                'buildModeSet': [{'name': 'debug'}, {'name': 'release'}],
            },
            'modules': [{'name': 'entry', 'srcPath': './entry',
                         'targets': [{'name': 'default', 'applyToProducts': ['default']}]}],
        }, indent=2),
        PROBE_TEMPLATE: json.dumps({
            'app': {'products': [{
                'name': 'default',
                'compatibleSdkVersion': BASELINE['compatibleSdkVersion'],
                'targetSdkVersion': BASELINE['targetSdkVersion'],
                'compileSdkVersion': BASELINE['compileSdkVersion'],
                'runtimeOS': 'HarmonyOS',
            }]},
        }, indent=2),
        SDK_GATE: (
            'EXPECTED = {\n'
            f"    'apiVersion': '{BASELINE['sdkApiVersion']}',\n"
            f"    'platformVersion': '{BASELINE['sdkPlatformVersion']}',\n"
            f"    'version': '{BASELINE['compileSdkVersionFull']}',\n"
            f"    'releaseType': '{BASELINE['sdkReleaseType']}',\n"
            '}\n'),
        APP_CONFIG: json.dumps({'app': {
            'bundleName': 'com.aquascope.app', 'versionCode': 1000001,
            'versionName': '1.0.1', 'icon': '$media:app_icon', 'label': '$string:app_name',
        }}, indent=2),
        MODULE_CONFIG: json.dumps({'module': {
            'name': 'entry', 'type': 'entry',
            'metadata': [{'name': MATERIAL_METADATA[0], 'value': MATERIAL_METADATA[1]}],
            'abilities': [{'name': 'EntryAbility', 'srcEntry': './ets/entryability/EntryAbility.ets'}],
            'extensionAbilities': [{'name': 'VpnTunnelAbility', 'type': 'vpn'}],
            'requestPermissions': [{'name': name} for name in sorted(PERMISSIONS)],
        }}, indent=2),
        'ohos/entry/src/main/ets/pages/Index.ets': '@Entry\n@Component\nstruct Index { build() {} }\n',
    }
    for relative in MODEL_FILES:
        files[relative] = json.dumps({'modelVersion': BASELINE['modelVersion'], 'dependencies': {}}, indent=2)
    files['ohos/oh-package.json5'] = json.dumps({
        'modelVersion': BASELINE['modelVersion'], 'dependencies': {},
        'devDependencies': {'@ohos/hypium': '1.0.6'},
    }, indent=2)
    probes: dict[str, list[str]] = {}
    for relative, marker, _, _ in CAPABILITY_PROBES:
        probes.setdefault(relative, []).append(marker)
    for relative, markers in probes.items():
        files[relative] = '\n'.join(markers) + '\n'
    files[UI_ERRORS] = '\n'.join(f"case '{key}': return undefined;" for key in PLATFORM_ERROR_KEYS) + '\n'
    for locale in ('base', 'zh_CN', 'en_US'):
        files[f'ohos/entry/src/main/resources/{locale}/element/string.json'] = json.dumps({
            'string': [{'name': f'native_error_{key}', 'value': key} for key in PLATFORM_ERROR_KEYS],
        }, indent=2)
    files[MATRIX_DOC] = '## 13. 功能 × API 版本矩阵（API 20–26）\n\n' + \
        '\n'.join(f'| {feature} |' for feature in MATRIX_FEATURES) + '\n'
    files.update(extra_sources)
    files.update(overrides)
    for relative, content in files.items():
        path = root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding='utf-8')


def template_text(target: str = BASELINE['targetSdkVersion'],
                  compile_version: str | None = BASELINE['compileSdkVersion']) -> str:
    product = {
        'name': 'default',
        'compatibleSdkVersion': BASELINE['compatibleSdkVersion'],
        'targetSdkVersion': target,
        'runtimeOS': 'HarmonyOS',
    }
    if compile_version is not None:
        product['compileSdkVersion'] = compile_version
    return json.dumps({
        'app': {
            'products': [product],
            'buildModeSet': [{'name': 'debug'}, {'name': 'release'}],
        },
        'modules': [{'name': 'entry', 'srcPath': './entry'}],
    }, indent=2)


def self_test() -> int:
    cases = [
        ('clean', {}, {}, 0),
        ('target_drift', {TEMPLATE: template_text(target='26.0.1')}, {}, 1),
        ('model_drift', {'ohos/hvigor/hvigor-config.json5':
                         json.dumps({'modelVersion': '5.1.0', 'dependencies': {}})}, {}, 1),
        ('missing_compile', {TEMPLATE: template_text(compile_version=None)}, {}, 1),
        ('empty_list_index', {}, {
            'ohos/entry/src/main/ets/nativeui/ListProbe.ets':
                'List().onScrollVisibleContentChange((start, end) => {})\n'}, 1),
        ('probe_removed', {
            'ohos/entry/src/main/ets/mihomo/core/MihomoSession.ets': 'void 0;\n'}, {}, 1),
        ('mapping_removed', {
            UI_ERRORS: '\n'.join(f"case '{key}': return undefined;"
                                 for key in PLATFORM_ERROR_KEYS if key != 'share_unavailable') + '\n'}, {}, 1),
        ('message_removed', {
            'ohos/entry/src/main/resources/zh_CN/element/string.json': json.dumps({
                'string': [{'name': f'native_error_{key}', 'value': key}
                           for key in PLATFORM_ERROR_KEYS if key != 'vpn_start_timeout'],
            }, indent=2)}, {}, 1),
        ('matrix_row_removed', {
            MATRIX_DOC: '## 13. 功能 × API 版本矩阵（API 20–26）\n\n' +
                        '\n'.join(f'| {feature} |' for feature in MATRIX_FEATURES if feature != '历史') + '\n',
        }, {}, 1),
    ]
    failures = 0
    with tempfile.TemporaryDirectory(prefix='api26-adaptation-') as temp:
        for name, overrides, extra, expected in cases:
            case_root = Path(temp) / name
            write_fixture(case_root, overrides, extra)
            findings, _ = audit(case_root)
            ok = len(findings) == expected
            print(f'SELF_TEST {name} {"PASS" if ok else "FAIL"}: '
                  f'expected {expected}, got {len(findings)} {findings if not ok else ""}'.rstrip())
            if not ok:
                failures += 1
    if failures:
        print(f'API26_ADAPTATION_SELFTEST_FAILED {failures} case(s)')
        return 1
    print(f'API26_ADAPTATION_SELFTEST_OK {len(cases)}/{len(cases)}')
    return 0


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument('--root', default=str(DEFAULT_ROOT),
                        help='repository root (default: %(default)s)')
    parser.add_argument('--self-test', action='store_true',
                        help='run temporary fixtures and exit')
    args = parser.parse_args()
    if args.self_test:
        return self_test()
    root = Path(args.root)
    if not (root / TEMPLATE).is_file():
        print(f'Repository root missing {TEMPLATE}: {root}', file=sys.stderr)
        return 2
    findings, file_count = audit(root)
    return report(findings, file_count)


if __name__ == '__main__':
    raise SystemExit(main())
