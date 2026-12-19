#!/usr/bin/env node
/**
 * Host CLI around the ArkTS subscription merge.
 *
 * mihomo/tools/verify-hot-reload-host.ps1 uses it so the host gate exercises the
 * same code the device runs (mihomo/app/ets/data/SubscriptionMerge.ets) instead of a
 * PowerShell re-implementation.
 *
 *   node mihomo/tools/subscription-merge-cli.cjs --main <config.yaml> \
 *        --subscription <sub.yaml> --out <candidate.yaml>
 *
 * Prints one JSON object on stdout:
 *   { ok, error, needsMerge, merged, replaced, appended }
 * Exit code 0 when a candidate was written, 2 otherwise. The candidate is the merged
 * document when the main config carries runtime information (tun block / placeholders)
 * and the subscription text itself otherwise, which is what the device does; a refused
 * merge leaves the main text in --out.
 */
const fs = require('node:fs');
const path = require('node:path');
const { fixture } = require(path.resolve(__dirname, '../../test/support/ohos_runtime.cjs'));

const dataDir = path.resolve(__dirname, '../app/ets/data');
const runtime = fixture();
const merge = runtime.load('SubscriptionMerge', dataDir);

function parseArgs(argv) {
  const args = { main: '', subscription: '', out: '' };
  for (let i = 0; i < argv.length; i++) {
    const flag = argv[i];
    if (flag === '--main' || flag === '--subscription' || flag === '--out') {
      args[flag.slice(2)] = argv[++i];
    } else {
      throw new Error(`unknown argument ${flag}`);
    }
  }
  if (!args.main || !args.subscription || !args.out) {
    throw new Error('--main, --subscription and --out are required');
  }
  return args;
}

function main() {
  const args = parseArgs(process.argv.slice(2));
  const mainText = fs.readFileSync(args.main, 'utf8');
  const subscriptionText = fs.readFileSync(args.subscription, 'utf8');
  const needsMerge = merge.needsMerge(mainText);
  if (!needsMerge) {
    fs.writeFileSync(args.out, subscriptionText, 'utf8');
    process.stdout.write(JSON.stringify({
      ok: true, error: '', needsMerge: false, merged: false, replaced: [], appended: []
    }) + '\n');
    return 0;
  }
  const result = merge.mergeSubscriptionConfig(mainText, subscriptionText);
  fs.writeFileSync(args.out, result.ok ? result.text : mainText, 'utf8');
  process.stdout.write(JSON.stringify({
    ok: result.ok,
    error: result.error,
    needsMerge: true,
    merged: result.ok,
    replaced: result.replaced,
    appended: result.appended
  }) + '\n');
  return result.ok ? 0 : 2;
}

try {
  process.exit(main());
} catch (err) {
  process.stdout.write(JSON.stringify({ ok: false, error: String(err && err.message ? err.message : err) }) + '\n');
  process.exit(2);
}
