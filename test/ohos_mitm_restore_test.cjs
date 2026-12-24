const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const DATA = path.join(ROOT, 'mihomo/app/ets/data');
const f = fixture();
const restore = f.load('MitmRestore', DATA);
const routes = f.load('MitmRoutes', DATA);

const HOME = '/data/mihomo';
const MAIN = 'config.min.yaml';
const MAIN_PATH = `${HOME}/${MAIN}`;
const CANDIDATE = `${HOME}/config.candidate.yaml`;
const PREVIOUS = `${HOME}/config.previous.yaml`;
const PORT = 8899;

const BASE_CONFIG = [
  'mixed-port: 7890',
  'mode: rule',
  'tun:',
  '  enable: true',
  '  stack: gvisor',
  'proxies:',
  '  - name: merge-node',
  '    type: http',
  '    server: 127.0.0.1',
  '    port: 8080',
  'rules:',
  '  - DOMAIN-SUFFIX,user.example,DIRECT',
  '  - MATCH,DIRECT',
  ''
].join('\n');

/** ReloadIo over a map, recording the order of the calls applyConfigText makes. */
function memoryIo(files, log) {
  return {
    exists: (p) => Object.hasOwn(files, p),
    readText: (p) => {
      if (!Object.hasOwn(files, p)) {
        throw new Error(`missing ${p}`);
      }
      return files[p];
    },
    writeText: (p, text) => {
      files[p] = text;
      log.push(`write ${p}`);
    },
    removeFile: (p) => {
      delete files[p];
      log.push(`remove ${p}`);
    }
  };
}

function okReload(log) {
  return async (candidatePath) => {
    log.push(`reload ${candidatePath}`);
    return { ok: true, status: 204, error: '' };
  };
}

const MITM_PROXY = { name: 'MITM', type: 'http' };
const OTHER_PROXY = { name: 'merge-node', type: 'http' };

test('plan refuses when the running configuration has no MITM proxy', () => {
  const plan = restore.mitmRestorePlan([{ type: 'MATCH', payload: '', proxy: 'DIRECT' }], [OTHER_PROXY], true);
  assert.equal(plan.hadRoutes, false);
  assert.equal(plan.restore, false);
  assert.deepEqual(plan.hosts, []);
  assert.match(plan.reason, /没有 MITM 代理/);
});

test('plan refuses a MITM proxy this app did not create', () => {
  const plan = restore.mitmRestorePlan(
    [{ type: 'DOMAIN-SUFFIX', payload: 'a.example', proxy: 'MITM' }],
    [{ name: 'MITM', type: 'socks5' }], true);
  assert.equal(plan.hadRoutes, false);
  assert.equal(plan.restore, false);
  assert.match(plan.reason, /不是本应用/);
});

test('plan refuses when no MITM rule is running', () => {
  const plan = restore.mitmRestorePlan(
    [{ type: 'DOMAIN-SUFFIX', payload: 'user.example', proxy: 'DIRECT' }, { type: 'MATCH', payload: '', proxy: 'DIRECT' }],
    [OTHER_PROXY, MITM_PROXY], true);
  assert.equal(plan.hadRoutes, false);
  assert.equal(plan.restore, false);
  assert.match(plan.reason, /没有 MITM 规则/);
});

test('plan keeps the routes but refuses to restore them while the listener is down', () => {
  const plan = restore.mitmRestorePlan(
    [{ type: 'DOMAIN-SUFFIX', payload: 'a.example', proxy: 'MITM' }],
    [OTHER_PROXY, MITM_PROXY], false);
  assert.equal(plan.hadRoutes, true);
  assert.equal(plan.restore, false);
  assert.deepEqual(plan.hosts, ['a.example']);
  assert.match(plan.reason, /未在监听/);
  assert.match(restore.describeMitmPlan(plan), /重启 VPN 后生效/);
});

test('plan keeps only the rules this app injects, in running order, without duplicates', () => {
  // The kernel reports CamelCase names (constant/rule.go RuleType.String); the
  // document this app writes says DOMAIN-SUFFIX. Both spellings are ours.
  const rules = [
    { type: 'DomainSuffix', payload: 'mitm-example.com', proxy: 'MITM' },
    { type: 'IPCIDR', payload: '10.0.0.0/8', proxy: 'MITM' },
    { type: 'DomainWildcard', payload: 'api.*.mitm.test', proxy: 'MITM' },
    // A wildcard rule whose payload carries no `*` would be rewritten as a suffix
    // rule, so it is not treated as one of ours.
    { type: 'DomainWildcard', payload: 'plain.example', proxy: 'MITM' },
    { type: 'DomainSuffix', payload: 'user.example', proxy: 'DIRECT' },
    { type: 'DOMAIN-SUFFIX', payload: 'mitm-example.com', proxy: 'MITM' },
    { type: 'DomainSuffix', payload: 'bad payload', proxy: 'MITM' },
    { type: 'Match', payload: '', proxy: 'DIRECT' }
  ];
  const plan = restore.mitmRestorePlan(rules, [OTHER_PROXY, { name: 'MITM', type: 'Http' }], true);
  assert.equal(plan.hadRoutes, true);
  assert.equal(plan.restore, true);
  assert.deepEqual(plan.hosts, ['mitm-example.com', 'api.*.mitm.test']);
  assert.equal(restore.describeMitmPlan(plan), '');
});

test('plan accepts the adapter name the kernel reports for the injected proxy', () => {
  const plan = restore.mitmRestorePlan([{ type: 'DomainSuffix', payload: 'a.example', proxy: 'MITM' }],
    [{ name: 'MITM', type: 'Http' }], true);
  assert.equal(plan.restore, true);
  assert.deepEqual(plan.hosts, ['a.example']);
});

test('plan recognises the global capture-all rule as ours', () => {
  const plan = restore.mitmRestorePlan(
    [{ type: 'And', payload: '((Network,tcp) && (!(InName,mitm-out)))', proxy: 'MITM' }],
    [OTHER_PROXY, { name: 'MITM', type: 'Http' }], true);
  assert.equal(plan.hadRoutes, true);
  assert.equal(plan.restore, true);
  assert.deepEqual(plan.hosts, [], 'a composite payload is not a host name');
  assert.match(plan.reason, /1 条 MITM 规则/);
});

test('restore writes the running routes back, reloads the candidate and promotes it', async () => {
  const files = { [MAIN_PATH]: BASE_CONFIG };
  const log = [];
  const result = await restore.restoreMitmRoutes(memoryIo(files, log), HOME, MAIN,
    ['mitm-example.com', 'api.*.mitm.test'], PORT, okReload(log));
  assert.equal(result.ok, true);
  assert.equal(result.applied, true);
  assert.equal(result.changed, true);
  assert.equal(result.promoted, true);
  assert.equal(result.status, 204);
  assert.deepEqual(log, [
    `write ${CANDIDATE}`,
    `reload ${CANDIDATE}`,
    `write ${PREVIOUS}`,
    `write ${MAIN_PATH}`,
    `remove ${CANDIDATE}`
  ]);
  const main = files[MAIN_PATH];
  assert.match(main, /name: MITM/);
  assert.match(main, /port: 8899/);
  assert.match(main, /AND,\(\(NOT,\(\(IN-NAME,mitm-out\)\)\),\(NETWORK,TCP\)\),MITM/);
  assert.match(main, /AND,\(\(NETWORK,UDP\),\(DST-PORT,443\)\),REJECT/);
  assert.doesNotMatch(main, /DOMAIN-SUFFIX,mitm-example\.com/);
  assert.match(main, /DOMAIN-SUFFIX,user\.example,DIRECT/);
  assert.equal(files[PREVIOUS], BASE_CONFIG);
  assert.equal(Object.hasOwn(files, CANDIDATE), false);
  const lines = main.split('\n').filter((line) => /MITM\s*$/.test(line.trim()));
  assert.equal(lines.length, 1, 'one global capture rule targets MITM');
  assert.ok(main.indexOf('MITM,') < main.indexOf('MATCH,DIRECT'), 'MITM rules stay before MATCH');
  assert.match(restore.describeMitmRestore(result), /MITM 捕获已恢复/);
});

test('restore is a no-op when the main file already carries the same routes', async () => {
  const injected = routes.applyMitmRoutes(BASE_CONFIG, true, ['mitm-example.com', 'api.mitm.test'], PORT);
  assert.equal(injected.applied, true);
  const files = { [MAIN_PATH]: injected.text };
  const log = [];
  const result = await restore.restoreMitmRoutes(memoryIo(files, log), HOME, MAIN,
    ['mitm-example.com', 'api.mitm.test'], PORT, okReload(log));
  assert.equal(result.ok, true);
  assert.equal(result.applied, true);
  assert.equal(result.changed, false);
  assert.equal(result.promoted, false);
  assert.deepEqual(log, []);
  assert.equal(files[MAIN_PATH], injected.text);
  assert.match(restore.describeMitmRestore(result), /无需恢复/);
});

test('restore keeps the main file when the kernel rejects the candidate', async () => {
  const files = { [MAIN_PATH]: BASE_CONFIG };
  const log = [];
  const result = await restore.restoreMitmRoutes(memoryIo(files, log), HOME, MAIN, ['a.example'], PORT,
    async (candidatePath) => {
      log.push(`reload ${candidatePath}`);
      return { ok: false, status: 400, error: 'bad candidate' };
    });
  assert.equal(result.ok, false);
  assert.equal(result.status, 400);
  assert.equal(result.promoted, false);
  assert.equal(files[MAIN_PATH], BASE_CONFIG);
  assert.equal(Object.hasOwn(files, CANDIDATE), false);
  assert.equal(Object.hasOwn(files, PREVIOUS), false);
  assert.match(restore.describeMitmRestore(result), /未恢复：bad candidate（HTTP 400）/);
});

test('restore reports a missing main configuration without touching the kernel', async () => {
  const files = {};
  const log = [];
  const result = await restore.restoreMitmRoutes(memoryIo(files, log), HOME, MAIN, ['a.example'], PORT, okReload(log));
  assert.equal(result.ok, false);
  assert.equal(result.applied, false);
  assert.deepEqual(log, []);
  assert.match(result.error, /未找到内核配置文件/);
});

test('restore reports a document it cannot extend instead of corrupting it', async () => {
  const inline = [
    'mixed-port: 7890',
    'proxies: [{ name: merge-node, type: http }]',
    'rules:',
    '  - MATCH,DIRECT',
    ''
  ].join('\n');
  const files = { [MAIN_PATH]: inline };
  const log = [];
  const result = await restore.restoreMitmRoutes(memoryIo(files, log), HOME, MAIN, ['a.example'], PORT, okReload(log));
  assert.equal(result.ok, true);
  assert.equal(result.applied, false);
  assert.equal(result.changed, false);
  assert.deepEqual(log, []);
  assert.equal(files[MAIN_PATH], inline);
  assert.match(restore.describeMitmRestore(result), /重启 VPN 后生效/);
});

test('restore renders the kernel-facing candidate and keeps the placeholders in the file', async () => {
  const files = {
    [MAIN_PATH]: ['tun:', '  enable: true', '  file-descriptor: __TUN_FD__', 'secret: __SECRET__',
      'proxies:', '  - name: merge-node', '    type: http', 'rules:', '  - MATCH,DIRECT', ''].join('\n')
  };
  const log = [];
  const seen = [];
  const result = await restore.restoreMitmRoutes(memoryIo(files, log), HOME, MAIN, ['a.example'], PORT,
    async (candidatePath) => {
      seen.push(files[candidatePath]);
      return { ok: true, status: 204, error: '' };
    },
    { render: (text) => text.replace('__SECRET__', 'rendered-secret').replace('__TUN_FD__', '42') });
  assert.equal(result.ok, true);
  assert.equal(result.promoted, true);
  assert.equal(seen.length, 1);
  assert.match(seen[0], /file-descriptor: 42/);
  assert.match(seen[0], /secret: rendered-secret/);
  assert.equal(seen[0].includes('__TUN_FD__'), false);
  assert.match(files[MAIN_PATH], /__TUN_FD__/);
  assert.match(files[MAIN_PATH], /__SECRET__/);
});

test('a restore without a renderer refuses an unrendered candidate', async () => {
  const files = {
    [MAIN_PATH]: ['tun:', '  enable: true', '  file-descriptor: __TUN_FD__', 'proxies:',
      '  - name: merge-node', '    type: http', 'rules:', '  - MATCH,DIRECT', ''].join('\n')
  };
  const log = [];
  const result = await restore.restoreMitmRoutes(memoryIo(files, log), HOME, MAIN, ['a.example'], PORT, okReload(log));
  assert.equal(result.ok, false);
  assert.equal(result.applied, true);
  assert.equal(result.changed, true);
  assert.equal(result.promoted, false);
  assert.equal(files[MAIN_PATH].includes('name: MITM'), false);
  assert.match(result.error, /占位符/);
});

test('hosts taken from the running rules reproduce the injected lines', async () => {
  const hosts = ['*.a.example', 'api.*.b.test', 'c.example'];
  const injected = routes.applyMitmRoutes(BASE_CONFIG, true, hosts, PORT);
  assert.equal(injected.applied, true);
  const running = [
    { type: 'DomainSuffix', payload: 'a.example', proxy: 'MITM' },
    { type: 'DomainWildcard', payload: 'api.*.b.test', proxy: 'MITM' },
    { type: 'DomainSuffix', payload: 'c.example', proxy: 'MITM' },
    { type: 'Match', payload: '', proxy: 'DIRECT' }
  ];
  const plan = restore.mitmRestorePlan(running, [OTHER_PROXY, { name: 'MITM', type: 'Http' }], true);
  assert.equal(plan.restore, true);
  const files = { [MAIN_PATH]: BASE_CONFIG };
  const log = [];
  const result = await restore.restoreMitmRoutes(memoryIo(files, log), HOME, MAIN, plan.hosts, PORT, okReload(log));
  assert.equal(result.changed, true);
  const mitmLines = (text) => text.split('\n').map((line) => line.trim())
    .filter((line) => line.endsWith(',MITM') || line.includes('name: MITM'));
  assert.deepEqual(mitmLines(files[MAIN_PATH]), mitmLines(injected.text));
});
