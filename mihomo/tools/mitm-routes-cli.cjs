#!/usr/bin/env node
/**
 * Host CLI around the ArkTS MITM route reconciliation.
 *
 * mihomo/tools/verify-hot-reload-host.ps1 uses it so the host gate exercises the
 * same code the device runs (mihomo/app/ets/data/MitmRoutes.ets) instead of a
 * PowerShell re-implementation.
 *
 *   node mihomo/tools/mitm-routes-cli.cjs --config <config.yaml> --out <config.yaml> \
 *        [--enabled true|false] [--hosts "a.example.com,*.b.test"] [--port 8899]
 *
 * Prints one JSON object on stdout:
 *   { ok, error, applied, reason, changed, proxies, rules }
 * `applied` is false when capture is disabled, the allow-list is empty, or the
 * document cannot be extended safely; that is a legitimate outcome, so the exit
 * code is 0 whenever the call itself succeeded and 2 only on usage or I/O errors.
 * The reconciled document is always written to --out.
 */
const fs = require('node:fs');
const path = require('node:path');
const { fixture } = require(path.resolve(__dirname, '../../test/support/ohos_runtime.cjs'));

const dataDir = path.resolve(__dirname, '../app/ets/data');
const runtime = fixture();
const mitm = runtime.load('MitmRoutes', dataDir);

const PROXY_LINE = /^\s*-\s*\{\s*name:\s*MITM\s*,\s*type:\s*http\s*,\s*server:\s*127\.0\.0\.1\s*,\s*port:\s*\d+\s*\}\s*$/;
const RULE_LINE = /^\s*-\s*(DOMAIN-SUFFIX|DOMAIN-WILDCARD),[^,\s]+,MITM\s*$/;

function parseArgs(argv) {
  const args = { config: '', out: '', enabled: true, hosts: [], port: 8899 };
  for (let i = 0; i < argv.length; i++) {
    const flag = argv[i];
    if (flag === '--config') {
      args.config = argv[++i];
    } else if (flag === '--out') {
      args.out = argv[++i];
    } else if (flag === '--enabled') {
      args.enabled = String(argv[++i]).toLowerCase() !== 'false';
    } else if (flag === '--hosts') {
      args.hosts = mitm.parseHosts(String(argv[++i] || ''));
    } else if (flag === '--port') {
      const port = Number(argv[++i]);
      if (!Number.isInteger(port) || port <= 0) {
        throw new Error('--port must be a positive integer');
      }
      args.port = port;
    } else {
      throw new Error(`unknown argument ${flag}`);
    }
  }
  if (!args.config || !args.out) {
    throw new Error('--config and --out are required');
  }
  return args;
}

function countLines(text, pattern) {
  let count = 0;
  for (const line of text.split('\n')) {
    if (pattern.test(line)) count++;
  }
  return count;
}

function main() {
  const args = parseArgs(process.argv.slice(2));
  const before = fs.readFileSync(args.config, 'utf8');
  const result = mitm.applyMitmRoutes(before, args.enabled, args.hosts, args.port);
  fs.writeFileSync(args.out, result.text, 'utf8');
  process.stdout.write(JSON.stringify({
    ok: true,
    error: '',
    applied: result.applied,
    reason: result.reason,
    changed: result.text !== before,
    proxies: countLines(result.text, PROXY_LINE),
    rules: countLines(result.text, RULE_LINE)
  }) + '\n');
  return 0;
}

try {
  process.exit(main());
} catch (err) {
  process.stdout.write(JSON.stringify({
    ok: false,
    error: String(err && err.message ? err.message : err)
  }) + '\n');
  process.exit(2);
}
