#!/usr/bin/env node
/**
 * Host CLI around the ArkTS MITM restore after a whole-section replacement.
 *
 * mihomo/tools/verify-hot-reload-host.ps1 uses it so the host gate exercises the
 * same code the device runs (mihomo/app/ets/data/MitmRestore.ets) instead of a
 * PowerShell re-implementation.
 *
 *   node mihomo/tools/mitm-restore-cli.cjs --mode plan \
 *        --rules <GET /rules body> --proxies <GET /proxies body> [--listener-up true|false]
 *
 *   node mihomo/tools/mitm-restore-cli.cjs --mode restore --main <config.min.yaml> \
 *        --out <rendered candidate.yaml> --hosts "a.example,api.*.b.test" [--port 8899] \
 *        [--render-secret <secret>] [--render-fd <fd>] [--reload-status 204]
 *
 * `--mode plan` prints { ok, hadRoutes, restore, hosts, reason, message }.
 * `--mode restore` runs the real applyConfigText ordering (candidate -> reload ->
 * promote) over the real files, copies the kernel-facing candidate to --out and
 * prints { ok, status, error, applied, changed, promoted, reason, message }.
 * The exit code is 0 whenever the call itself succeeded - "not restored" is a
 * legitimate outcome the JSON reports - and 2 only on usage or I/O errors.
 */
const fs = require('node:fs');
const path = require('node:path');
const { fixture } = require(path.resolve(__dirname, '../../test/support/ohos_runtime.cjs'));

const dataDir = path.resolve(__dirname, '../app/ets/data');
const runtime = fixture();
const restore = runtime.load('MitmRestore', dataDir);

function parseArgs(argv) {
  const args = {
    mode: '', rules: '', proxies: '', listenerUp: true, main: '', out: '', hosts: [],
    port: 8899, secret: '', fd: '', reloadStatus: 204
  };
  for (let i = 0; i < argv.length; i++) {
    const flag = argv[i];
    if (flag === '--mode') {
      args.mode = String(argv[++i]);
    } else if (flag === '--rules') {
      args.rules = argv[++i];
    } else if (flag === '--proxies') {
      args.proxies = argv[++i];
    } else if (flag === '--listener-up') {
      args.listenerUp = String(argv[++i]).toLowerCase() !== 'false';
    } else if (flag === '--main') {
      args.main = argv[++i];
    } else if (flag === '--out') {
      args.out = argv[++i];
    } else if (flag === '--hosts') {
      args.hosts = String(argv[++i] || '').split(',').map((host) => host.trim()).filter((host) => host !== '');
    } else if (flag === '--port') {
      const port = Number(argv[++i]);
      if (!Number.isInteger(port) || port <= 0) {
        throw new Error('--port must be a positive integer');
      }
      args.port = port;
    } else if (flag === '--render-secret') {
      args.secret = String(argv[++i]);
    } else if (flag === '--render-fd') {
      args.fd = String(argv[++i]);
    } else if (flag === '--reload-status') {
      const status = Number(argv[++i]);
      if (!Number.isInteger(status) || status < 100 || status > 599) {
        throw new Error('--reload-status must be an HTTP status');
      }
      args.reloadStatus = status;
    } else {
      throw new Error(`unknown argument ${flag}`);
    }
  }
  if (args.mode !== 'plan' && args.mode !== 'restore') {
    throw new Error('--mode must be plan or restore');
  }
  if (args.mode === 'plan' && (!args.rules || !args.proxies)) {
    throw new Error('--rules and --proxies are required in plan mode');
  }
  if (args.mode === 'restore' && (!args.main || !args.out)) {
    throw new Error('--main and --out are required in restore mode');
  }
  return args;
}

function readJson(file) {
  return JSON.parse(fs.readFileSync(file, 'utf8'));
}

/** Accepts both the controller body and a bare array. */
function normalizeRules(body) {
  const rules = Array.isArray(body) ? body : (body && Array.isArray(body.rules) ? body.rules : []);
  return rules.map((rule) => ({
    type: String(rule.type === undefined ? '' : rule.type),
    payload: String(rule.payload === undefined ? '' : rule.payload),
    proxy: String(rule.proxy === undefined ? '' : rule.proxy)
  }));
}

function normalizeProxies(body) {
  if (Array.isArray(body)) {
    return body.map((node) => ({ name: String(node.name), type: String(node.type === undefined ? '' : node.type) }));
  }
  const table = body && typeof body.proxies === 'object' && body.proxies !== null ? body.proxies : {};
  return Object.keys(table).map((name) => ({
    name: name,
    type: String(table[name] && table[name].type !== undefined ? table[name].type : '')
  }));
}

function planMode(args) {
  const plan = restore.mitmRestorePlan(normalizeRules(readJson(args.rules)), normalizeProxies(readJson(args.proxies)),
    args.listenerUp);
  process.stdout.write(JSON.stringify({
    ok: true,
    hadRoutes: plan.hadRoutes,
    restore: plan.restore,
    hosts: plan.hosts,
    reason: plan.reason,
    message: restore.describeMitmPlan(plan)
  }) + '\n');
  return 0;
}

async function restoreMode(args) {
  const home = path.dirname(args.main);
  const mainName = path.basename(args.main);
  const io = {
    exists: (p) => fs.existsSync(p),
    readText: (p) => fs.readFileSync(p, 'utf8'),
    writeText: (p, text) => fs.writeFileSync(p, text, 'utf8'),
    removeFile: (p) => {
      if (fs.existsSync(p)) {
        fs.unlinkSync(p);
      }
    }
  };
  const options = (args.secret !== '' || args.fd !== '')
    ? {
      render: (text) => text.split('__SECRET__').join(args.secret).split('__TUN_FD__').join(args.fd)
    }
    : undefined;
  const reload = async (candidatePath) => {
    fs.copyFileSync(candidatePath, args.out);
    const ok = args.reloadStatus < 400;
    return { ok: ok, status: args.reloadStatus, error: ok ? '' : `kernel rejected the candidate (${args.reloadStatus})` };
  };
  const result = await restore.restoreMitmRoutes(io, home, mainName, args.hosts, args.port, reload, options);
  process.stdout.write(JSON.stringify({
    ok: result.ok,
    status: result.status,
    error: result.error,
    applied: result.applied,
    changed: result.changed,
    promoted: result.promoted,
    reason: result.reason,
    message: restore.describeMitmRestore(result)
  }) + '\n');
  return 0;
}

async function main() {
  const args = parseArgs(process.argv.slice(2));
  return args.mode === 'plan' ? planMode(args) : await restoreMode(args);
}

main().then((code) => process.exit(code)).catch((err) => {
  process.stdout.write(JSON.stringify({
    ok: false,
    error: String(err && err.message ? err.message : err)
  }) + '\n');
  process.exit(2);
});
