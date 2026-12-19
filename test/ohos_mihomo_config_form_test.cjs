const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();
const patch = f.load('ConfigPatch', path.join(ROOT, 'mihomo/app/ets/config'));
const form = f.load('ConfigFormModel', path.join(ROOT, 'mihomo/app/ets/config'));
const schema = f.load('ConfigSchema', path.join(ROOT, 'mihomo/app/ets/config'));

test('flat keys stay flat and keep their JSON type', () => {
  assert.deepEqual(patch.buildConfigPatch([{ key: 'mixed-port', value: ' 7890 ' }]),
    { ok: true, body: '{"mixed-port":7890}', reason: '' });
  assert.equal(patch.buildConfigPatch([{ key: 'ipv6', value: 'true' }]).body, '{"ipv6":true}');
  assert.equal(patch.buildConfigPatch([{ key: 'log-level', value: 'debug' }]).body,
    '{"log-level":"debug"}');
});

test('dotted keys nest one level under their top-level object', () => {
  assert.equal(patch.buildConfigPatch([{ key: 'tun.mtu', value: '1400' }]).body,
    '{"tun":{"mtu":1400}}');
  assert.equal(patch.buildConfigPatch([{ key: 'tun.enable', value: 'false' }]).body,
    '{"tun":{"enable":false}}');
});

test('multiple edits merge into one partial config body', () => {
  const result = patch.buildConfigPatch([
    { key: 'mode', value: 'global' },
    { key: 'tun.enable', value: 'true' },
    { key: 'tun.mtu', value: '1300' },
    { key: 'allow-lan', value: 'true' }
  ]);
  assert.equal(result.ok, true);
  assert.equal(result.body,
    '{"mode":"global","tun":{"enable":true,"mtu":1300},"allow-lan":true}');
});

test('invalid or unknown edits are rejected before any HTTP call', () => {
  const unknown = patch.buildConfigPatch([{ key: 'secret', value: 'x' }]);
  assert.equal(unknown.ok, false);
  assert.match(unknown.reason, /未知配置项/);

  const duplicate = patch.buildConfigPatch([
    { key: 'mode', value: 'rule' },
    { key: 'mode', value: 'global' }
  ]);
  assert.equal(duplicate.ok, false);
  assert.match(duplicate.reason, /重复/);

  const badEnum = patch.buildConfigPatch([{ key: 'mode', value: 'proxy' }]);
  assert.equal(badEnum.ok, false);
  assert.match(badEnum.reason, /rule、global、direct/);

  const badNumber = patch.buildConfigPatch([{ key: 'tun.mtu', value: '9000' }]);
  assert.equal(badNumber.ok, false);
  assert.match(badNumber.reason, /576 到 1500/);

  assert.equal(patch.buildConfigPatch([]).ok, false);
});

test('reload-only fields never enter a PATCH body', () => {
  const result = patch.buildConfigPatch([{ key: 'dns.nameserver', value: '1.1.1.1' }]);
  assert.equal(result.ok, false);
  assert.match(result.reason, /整份配置重载/);
  assert.equal(schema.findConfigField('dns.nameserver').apply, 'reload');
  assert.equal(schema.findConfigField('tun.mtu').apply, 'patch');
});

test('GET /configs text parses into typed form values', () => {
  const text = JSON.stringify({
    'port': 7891,
    'mixed-port': 7890,
    'allow-lan': true,
    'mode': 'global',
    'log-level': 'debug',
    'ipv6': false,
    'tun': { enable: true, stack: 'system', mtu: 1350 },
    'dns': { enable: true, nameserver: ['1.1.1.1', '9.9.9.9'] }
  });
  const parsed = patch.parseKernelConfigText(text);
  assert.equal(parsed.ok, true);
  assert.equal(parsed.values.mode, 'global');
  assert.equal(parsed.values.mixedPort, 7890);
  assert.equal(parsed.values.allowLan, true);
  assert.equal(parsed.values.ipv6, false);
  assert.equal(parsed.values.logLevel, 'debug');
  assert.equal(parsed.values.tunEnable, true);
  assert.equal(parsed.values.tunStack, 'system');
  assert.equal(parsed.values.tunMtu, 1350);
  assert.equal(parsed.values.dnsNameserver, '1.1.1.1,9.9.9.9');
});

test('missing or malformed config values fall back to schema defaults', () => {
  const missing = patch.parseKernelConfigText('{}');
  assert.equal(missing.ok, true);
  assert.equal(missing.values.mode, 'rule');
  assert.equal(missing.values.mixedPort, 7890);
  assert.equal(missing.values.tunEnable, true);
  assert.equal(missing.values.tunMtu, 1400);
  assert.equal(missing.values.dnsNameserver, '223.5.5.5');

  const broken = patch.parseKernelConfigText('not json');
  assert.equal(broken.ok, false);
  assert.match(broken.reason, /合法 JSON/);
});

test('form model tracks dirty fields, builds the patch and resets', () => {
  const model = new form.ConfigFormModel(patch.parseKernelConfigText('{"mode":"rule","tun":{"mtu":1400}}').values);
  assert.equal(model.hasChanges(), false);
  assert.equal(model.buildPatch().ok, false);

  assert.equal(model.setValue('mode', 'global'), '');
  assert.equal(model.setValue('tun.mtu', '1300'), '');
  const updates = model.dirty();
  assert.deepEqual(updates.map(u => u.key), ['mode', 'tun.mtu']);
  assert.equal(model.buildPatch().body, '{"mode":"global","tun":{"mtu":1300}}');

  model.reset();
  assert.equal(model.hasChanges(), false);
  assert.equal(model.setValue('mixed-port', '70000'), '混合端口必须在 0 到 65535 之间');
  assert.equal(model.rows().find(r => r.key === 'mixed-port').error,
    '混合端口必须在 0 到 65535 之间');
});

test('form model refuses reload-only edits and re-reads kernel values on reload', () => {
  const model = new form.ConfigFormModel(patch.parseKernelConfigText('{}').values);
  assert.match(model.setValue('dns.nameserver', '1.1.1.1'), /整份配置重载/);
  assert.equal(model.hasChanges(), false);

  model.reload(patch.parseKernelConfigText('{"mode":"direct","mixed-port":7000}').values);
  assert.equal(model.rows().find(r => r.key === 'mode').value, 'direct');
  assert.equal(model.rows().find(r => r.key === 'mixed-port').value, '7000');
  assert.equal(model.hasChanges(), false);
});

test('the loopback PATCH request carries auth, length and the partial body', () => {
  const body = '{"tun":{"enable":true}}';
  const request = patch.buildPatchRequest('127.0.0.1', 9090, '/configs', 's3cr3t', body);
  assert.equal(request,
    'PATCH /configs HTTP/1.1\r\n' +
    'Host: 127.0.0.1:9090\r\n' +
    'Authorization: Bearer s3cr3t\r\n' +
    'Content-Type: application/json\r\n' +
    `Content-Length: ${body.length}\r\n` +
    'Connection: close\r\n\r\n' +
    body);
});

test('the response status line is parsed and junk resolves to zero', () => {
  assert.equal(patch.parseHttpStatus('HTTP/1.1 204 No Content'), 204);
  assert.equal(patch.parseHttpStatus('HTTP/1.1 200 OK'), 200);
  assert.equal(patch.parseHttpStatus('HTTP/1.1 400 Bad Request'), 400);
  assert.equal(patch.parseHttpStatus('not-http'), 0);
  assert.equal(patch.parseHttpStatus(''), 0);
});
