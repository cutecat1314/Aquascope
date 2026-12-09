#!/usr/bin/env python3
"""Native serializer read/write comparison against frozen compatibility data."""
import argparse
from datetime import datetime, timezone
import json
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]
RULES = ['rewrite', 'map', 'scripts', 'block', 'breakpoint', 'crypto', 'hosts',
         'environment', 'network_condition', 'client_certificates', 'report_servers']


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--fixture', type=Path, default=ROOT / 'test/fixtures/ohos_native_compat')
    parser.add_argument('--dump', type=Path, default=ROOT / 'build/native-host/aquascope_shadow_dump.exe')
    parser.add_argument('--sandbox', type=Path, default=ROOT / 'build/native-compat')
    parser.add_argument('--out', type=Path, default=ROOT / '.codeartsdoer/specs/ohos_native_backend/reports/native-compat.json')
    args = parser.parse_args()
    args.sandbox.mkdir(parents=True, exist_ok=True)
    checks = []
    cases = [('config', name, args.fixture / f'inputs/config/{name}_fields.cnf',
              args.fixture / f'expected/config/{name}.normalized.json') for name in ['missing', 'unknown']]
    cases += [('rule', name, args.fixture / f'inputs/rulesets/{name}.json',
               args.fixture / f'expected/rulesets/{name}.normalized.json') for name in RULES]
    for kind, name, input_path, expected in cases:
        output = args.sandbox / f'{kind}.{name}.json'
        arguments = [str(args.dump), kind]
        if kind == 'rule': arguments.append(name)
        arguments += [str(input_path), str(output)]
        completed = subprocess.run(arguments, capture_output=True, text=True)
        ok = completed.returncode == 0 and output.is_file()
        if ok:
            ok = json.loads(output.read_text(encoding='utf-8')) == json.loads(expected.read_text(encoding='utf-8'))
        checks.append({'name': f'{kind}-{name}', 'ok': ok, 'exit': completed.returncode,
                       'stderr': completed.stderr.strip()})
        if ok:
            # Feed the native output to the same native reader; bytes must settle.
            second = args.sandbox / f'{kind}.{name}.roundtrip.json'
            arguments[-2:] = [str(output), str(second)]
            repeated = subprocess.run(arguments, capture_output=True, text=True)
            checks.append({'name': f'{kind}-{name}-roundtrip',
                           'ok': repeated.returncode == 0 and second.read_bytes() == output.read_bytes()})
    report = {'generated_at': datetime.now(timezone.utc).isoformat(),
              'source': 'frozen compatibility data + native serializer',
              'checks': checks, 'device_tested': False,
              'result': 'pass' if all(c['ok'] for c in checks) else 'fail'}
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(report, indent=2) + '\n', encoding='utf-8')
    print(f'Native compatibility: {sum(c["ok"] for c in checks)}/{len(checks)}; {args.out}')
    return 0 if report['result'] == 'pass' else 1


if __name__ == '__main__':
    raise SystemExit(main())
