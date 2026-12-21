const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { fixture, tick } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');

function httpFixture(handler) {
  const f = fixture();
  const calls = [];
  f.stubs['@ohos.net.http'].default = {
    RequestMethod: { GET: 'GET', PUT: 'PUT' },
    HttpDataType: { STRING: 0 },
    createHttp: () => ({
      request: async (url, options) => {
        calls.push({ url, options });
        return handler(url, options);
      },
      destroy() {},
    }),
  };
  return { f, calls };
}

test('selecting a node goes out as PUT /proxies/{group} with the target name', async () => {
  const { f, calls } = httpFixture(() => ({ responseCode: 204, result: '' }));
  const { MihomoApi } = f.load('../mihomo/data/MihomoApi');
  const api = new MihomoApi(9090, 'fixture-secret');
  const result = await api.selectProxy('PROXY', 'node-b');
  assert.equal(result.ok, true);
  assert.equal(result.status, 204);
  assert.equal(calls.length, 1);
  assert.equal(calls[0].url, 'http://127.0.0.1:9090/proxies/PROXY');
  assert.equal(calls[0].options.method, 'PUT');
  assert.deepEqual(JSON.parse(calls[0].options.extraData), { name: 'node-b' });
  assert.equal(calls[0].options.header.Authorization, 'Bearer fixture-secret');
});

test('getProxy reads one group so the caller can assert the selected node', async () => {
  const { f, calls } = httpFixture(() => ({
    responseCode: 200,
    result: '{"name":"PROXY","type":"Selector","now":"node-b","all":["node-a","node-b"]}',
  }));
  const { MihomoApi } = f.load('../mihomo/data/MihomoApi');
  const api = new MihomoApi(9090, 'fixture-secret');
  const result = await api.getProxy('PROXY');
  assert.equal(result.ok, true);
  assert.equal(result.data.now, 'node-b');
  assert.equal(calls[0].url, 'http://127.0.0.1:9090/proxies/PROXY');
});

function devFixture(handler) {
  const f = fixture();
  const files = new Map();
  const handles = new Map();
  const logs = [];
  let next = 1;
  let requests = [];
  f.stubs.BuildProfile.default.DEBUG = true;
  f.stubs['@kit.ArkData'].preferences = {
    getPreferences: async () => ({ get: async () => 'x'.repeat(32), put: async () => {}, flush: async () => {} }),
  };
  f.stubs['@ohos.file.fs'] = {
    default: {
      OpenMode: { READ_WRITE: 2, CREATE: 64, TRUNC: 512 },
      openSync(target) {
        const fd = next++;
        handles.set(fd, target);
        files.set(target, '');
        return { fd };
      },
      writeSync(fd, text) {
        files.set(handles.get(fd), text);
        return text.length;
      },
      closeSync() {},
      unlinkSync(target) {
        files.delete(target);
      },
    },
  };
  f.stubs['@ohos.net.http'].default = {
    RequestMethod: { GET: 'GET', PUT: 'PUT' },
    HttpDataType: { STRING: 0 },
    createHttp: () => ({
      request: async (url, options) => {
        requests.push({ url, options });
        return handler(url, options);
      },
      destroy() {},
    }),
  };
  const Ability = f.load('../entryability/EntryAbility').default;
  const ability = new Ability();
  ability.context = {
    filesDir: '/app/files',
    abilityInfo: { bundleName: 'com.aquascope.app' },
    getApplicationContext: () => ({ filesDir: '/app2/files' }),
  };
  return {
    f, ability, files, logs,
    requests: () => requests,
    info(message) { logs.push(message); },
  };
}

async function dispatch(env, parameters) {
  const original = console.info;
  console.info = (...args) => env.info(args.join(' '));
  try {
    env.ability.onNewWant({ parameters }, {});
    await tick();
  } finally {
    console.info = original;
  }
}

test('dev-config writes the two-node template the policy test restarts with', async () => {
  const env = devFixture(() => ({ responseCode: 204, result: '' }));
  await dispatch(env, { mihomoDev: 'dev-config' });
  // The UI ability and the extension resolve filesDir differently, so both roots
  // get the file and the kernel decides which one it actually reads.
  for (const target of ['/app/files/mihomo/config.min.yaml', '/app2/files/mihomo/config.min.yaml']) {
    assert.equal(env.files.has(target), true, target);
    const text = env.files.get(target);
    assert.match(text, /profile:\n {2}store-selected: true/, target);
    assert.match(text, /- name: node-a/, target);
    assert.match(text, /- name: node-b/, target);
    assert.match(text, /file-descriptor: __TUN_FD__/, target);
  }
  assert.ok(env.logs.some(line =>
    line.includes('dev-config written=/app/files/mihomo/config.min.yaml,/app2/files/mihomo/config.min.yaml') &&
    line.includes('store-selected=true') && line.includes('ok=true')));
});

test('dev-config-clear removes the saved config so the packaged default returns', async () => {
  const env = devFixture(() => ({ responseCode: 204, result: '' }));
  env.files.set('/app/files/mihomo/config.min.yaml', 'saved');
  env.files.set('/app2/files/mihomo/config.min.yaml', 'saved');
  await dispatch(env, { mihomoDev: 'dev-config-clear' });
  assert.equal(env.files.has('/app/files/mihomo/config.min.yaml'), false);
  assert.equal(env.files.has('/app2/files/mihomo/config.min.yaml'), false);
  assert.ok(env.logs.some(line => line.includes('dev-config cleared=') && line.includes('count=2')));
});

test('select mode reports the group now so a restart can be asserted against it', async () => {
  const env = devFixture(url => {
    if (url.endsWith('/proxies/PROXY')) {
      return { responseCode: 200, result: '{"name":"PROXY","type":"Selector","now":"node-b","all":["node-a","node-b"]}' };
    }
    return { responseCode: 204, result: '' };
  });
  await dispatch(env, { mihomoDev: 'select' });
  const put = env.requests().find(call => call.options.method === 'PUT');
  assert.equal(put.url, 'http://127.0.0.1:9090/proxies/PROXY');
  assert.deepEqual(JSON.parse(put.options.extraData), { name: 'node-b' });
  assert.ok(env.logs.some(line => line.includes('select group=PROXY target=node-b now=node-b ok=true')));
});

test('the packaged template and the canonical template both enable selection persistence', async () => {
  for (const file of ['mihomo/core/config/config.min.yaml', 'ohos/entry/src/main/resources/rawfile/config.min.yaml']) {
    const text = fs.readFileSync(path.join(ROOT, file), 'utf8');
    assert.match(text, /profile:\r?\n {2}store-selected: true/, file);
    assert.match(text, /proxies: \[\]/, file);
  }
});
