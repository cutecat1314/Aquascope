#!/usr/bin/env node
/**
 * Host CLI around the ArkTS module merge (`[Rule]`, `[DNS]` and `[Host]`, the same
 * three steps `applyModuleRules` runs on the device).
 *
 * mihomo/tools/verify-module-rules-host.ps1 uses it so the host gate exercises the
 * same code the device runs (mihomo/app/ets/data/ModuleRuleSync.ets and its
 * dependencies) instead of a PowerShell re-implementation.
 *
 *   node mihomo/tools/module-rules-cli.cjs --base <config.yaml> --out <merged.yaml> \
 *        [--module <file.sgmodule>]... [--module-off <file.sgmodule>]...
 *
 * Prints one JSON object on stdout:
 *   { ok, error, changed, added, skipped, removed, dnsChanged, dnsAdded,
 *     dnsSkipped, dnsRemoved, hostsChanged, hostsAdded, hostsSkipped, hostsRemoved,
 *     ids }
 * Exit code 0 when the merge succeeded, 2 otherwise. The merged document is always
 * written to --out (unchanged input when the merge failed).
 */
const fs = require('node:fs');
const path = require('node:path');
const { fixture } = require(path.resolve(__dirname, '../../test/support/ohos_runtime.cjs'));

const dataDir = path.resolve(__dirname, '../app/ets/data');
const runtime = fixture();
const pkg = runtime.load('ModulePackage', dataDir);
const sync = runtime.load('ModuleRuleSync', dataDir);
const dnsSync = runtime.load('ModuleDns', dataDir);
const hostsSync = runtime.load('ModuleHosts', dataDir);

function parseArgs(argv) {
  const args = { base: '', out: '', modules: [], off: [] };
  for (let i = 0; i < argv.length; i++) {
    const flag = argv[i];
    if (flag === '--base') {
      args.base = argv[++i];
    } else if (flag === '--out') {
      args.out = argv[++i];
    } else if (flag === '--module') {
      args.modules.push(argv[++i]);
    } else if (flag === '--module-off') {
      args.off.push(argv[++i]);
    } else {
      throw new Error(`unknown argument ${flag}`);
    }
  }
  if (!args.base || !args.out) {
    throw new Error('--base and --out are required');
  }
  return args;
}

function sourceOf(file, enabled) {
  const raw = fs.readFileSync(file, 'utf8');
  const parsed = pkg.parseModuleText(raw);
  if (!parsed.ok) {
    throw new Error(`${file}: ${parsed.error}`);
  }
  return { moduleId: pkg.moduleId(parsed.meta, raw), enabled: enabled, raw: raw };
}

function main() {
  const args = parseArgs(process.argv.slice(2));
  const base = fs.readFileSync(args.base, 'utf8');
  const sources = args.modules.map((file) => sourceOf(file, true))
    .concat(args.off.map((file) => sourceOf(file, false)));
  const result = sync.syncModuleRules(base, sources);
  let text = result.text;
  let ok = result.ok;
  let error = result.error;
  let dns = { ok: true, error: '', changed: false, added: [], skipped: [], removed: [], text: text };
  if (ok) {
    const dnsSources = sources.map((source) => ({
      moduleId: source.moduleId,
      enabled: source.enabled,
      lines: pkg.parseModuleText(source.raw).dns
    }));
    dns = dnsSync.syncModuleDns(text, dnsSources);
    ok = dns.ok;
    error = dns.error;
    text = dns.text;
  }
  let hosts = { ok: true, error: '', changed: false, added: [], skipped: [], removed: [], text: text };
  if (ok) {
    const hostsSources = sources.map((source) => ({
      moduleId: source.moduleId,
      enabled: source.enabled,
      lines: pkg.parseModuleText(source.raw).hosts
    }));
    hosts = hostsSync.syncModuleHosts(text, hostsSources);
    ok = hosts.ok;
    error = hosts.error;
    text = hosts.text;
  }
  fs.writeFileSync(args.out, text, 'utf8');
  const ids = sync.moduleIdsInConfig(text);
  for (const id of dnsSync.moduleDnsIdsInConfig(text)) {
    if (!ids.includes(id)) ids.push(id);
  }
  for (const id of hostsSync.moduleHostsIdsInConfig(text)) {
    if (!ids.includes(id)) ids.push(id);
  }
  process.stdout.write(JSON.stringify({
    ok: ok,
    error: error,
    changed: result.changed || dns.changed || hosts.changed,
    added: result.added,
    skipped: result.skipped,
    removed: result.removed,
    dnsChanged: dns.changed,
    dnsAdded: dns.added,
    dnsSkipped: dns.skipped,
    dnsRemoved: dns.removed,
    hostsChanged: hosts.changed,
    hostsAdded: hosts.added,
    hostsSkipped: hosts.skipped,
    hostsRemoved: hosts.removed,
    ids: ids
  }) + '\n');
  return ok ? 0 : 2;
}

try {
  process.exit(main());
} catch (err) {
  process.stdout.write(JSON.stringify({ ok: false, error: String(err && err.message ? err.message : err) }) + '\n');
  process.exit(2);
}
