const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();
const schemaModule = f.load('ConfigSchema', path.join(ROOT, 'mihomo/app/ets/config'));

test('schema exposes the P2 high-frequency fields with unique keys and versions', () => {
  const keys = schemaModule.CONFIG_SCHEMA.map(field => field.key);
  assert.deepEqual(keys, ['mode', 'mixed-port', 'allow-lan', 'ipv6', 'log-level',
    'tun.enable', 'tun.stack', 'tun.mtu', 'dns.nameserver']);
  assert.equal(new Set(keys).size, keys.length);
  for (const field of schemaModule.CONFIG_SCHEMA) {
    assert.ok(field.title.length > 0, `${field.key} lacks a Chinese title`);
    assert.ok(Number.isInteger(field.version) && field.version >= 1, `${field.key} version`);
  }
});

test('every schema default passes its own validator', () => {
  for (const field of schemaModule.CONFIG_SCHEMA) {
    const result = schemaModule.validateConfigField(field.key, field.defaultValue);
    assert.equal(result.ok, true, `${field.key}: ${result.reason}`);
    assert.equal(result.reason, '');
  }
});

test('enum fields reject values outside options', () => {
  const mode = schemaModule.validateConfigField('mode', 'proxy');
  assert.equal(mode.ok, false);
  assert.match(mode.reason, /rule、global、direct/);
  assert.equal(schemaModule.validateConfigField('mode', 'global').ok, true);
  assert.equal(schemaModule.validateConfigField('tun.stack', 'system').ok, true);
});

test('number fields honour inclusive integer bounds', () => {
  assert.deepEqual(schemaModule.validateConfigField('mixed-port', ' 7890 '),
    { ok: true, value: '7890', reason: '' });
  assert.equal(schemaModule.validateConfigField('mixed-port', '0').ok, true);
  assert.equal(schemaModule.validateConfigField('mixed-port', '65535').ok, true);
  const above = schemaModule.validateConfigField('mixed-port', '65536');
  assert.equal(above.ok, false);
  assert.match(above.reason, /0 到 65535/);
  assert.equal(schemaModule.validateConfigField('mixed-port', '-1').ok, false);
  assert.equal(schemaModule.validateConfigField('mixed-port', '12.5').ok, false);
  assert.equal(schemaModule.validateConfigField('mixed-port', 'abc').ok, false);
});

test('mtu keeps the platform floor and ceiling', () => {
  assert.equal(schemaModule.validateConfigField('tun.mtu', '576').ok, true);
  assert.equal(schemaModule.validateConfigField('tun.mtu', '1500').ok, true);
  assert.match(schemaModule.validateConfigField('tun.mtu', '575').reason, /576 到 1500/);
});

test('boolean fields normalize case and reject loose words', () => {
  assert.deepEqual(schemaModule.validateConfigField('tun.enable', 'TRUE'),
    { ok: true, value: 'true', reason: '' });
  assert.equal(schemaModule.validateConfigField('allow-lan', 'false').ok, true);
  assert.equal(schemaModule.validateConfigField('ipv6', 'yes').ok, false);
});

test('string fields enforce required and pattern rules', () => {
  assert.equal(schemaModule.validateConfigField('dns.nameserver', '223.5.5.5').ok, true);
  assert.equal(schemaModule.validateConfigField('dns.nameserver', '8.8.8.8, 1.1.1.1').ok, true);
  const empty = schemaModule.validateConfigField('dns.nameserver', '   ');
  assert.equal(empty.ok, false);
  assert.match(empty.reason, /不能为空/);
  assert.match(schemaModule.validateConfigField('dns.nameserver', 'not a server!').reason, /格式不正确/);
});

test('unknown keys are rejected instead of silently passing', () => {
  const result = schemaModule.validateConfigField('tun.mtux', '1400');
  assert.equal(result.ok, false);
  assert.match(result.reason, /未知配置项/);
  assert.equal(schemaModule.findConfigField('tun.mtux'), null);
});
