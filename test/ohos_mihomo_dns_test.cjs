const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();
const dns = f.load('YamlDns', path.join(ROOT, 'mihomo/app/ets/config'));

const template = [
  'mixed-port: 7890',
  'mode: rule',
  '',
  'dns:',
  '  enable: true',
  '  ipv6: false',
  '  listen: 127.0.0.1:1053',
  '  enhanced-mode: fake-ip',
  '  fake-ip-range: 198.18.0.1/16',
  '  nameserver:',
  '    - 223.5.5.5',
  '    - 119.29.29.29',
  '',
  'rules:',
  '  - MATCH,DIRECT',
  '',
].join('\n');

test('parses the block-form nameserver list and ignores later sections', () => {
  assert.deepEqual(dns.parseNameservers(template), ['223.5.5.5', '119.29.29.29']);
  assert.deepEqual(dns.parseNameservers('mode: rule\n'), []);
});

test('rewriting only touches the nameserver lines', () => {
  const out = dns.setNameservers(template, ['1.1.1.1', '8.8.8.8']);
  assert.ok(out.includes('  nameserver:\n    - 1.1.1.1\n    - 8.8.8.8\n'));
  assert.ok(!out.includes('223.5.5.5'));
  assert.ok(out.includes('  fake-ip-range: 198.18.0.1/16\n'));
  assert.ok(out.endsWith('rules:\n  - MATCH,DIRECT\n'));
  assert.equal(dns.parseNameservers(out).length, 2);
});

test('block followed immediately by the next section still round-trips', () => {
  const compact = 'dns:\n  enable: true\n  nameserver:\n    - a\nrules:\n  - MATCH,DIRECT\n';
  const out = dns.setNameservers(compact, ['b', 'c']);
  assert.equal(out, 'dns:\n  enable: true\n  nameserver:\n    - b\n    - c\nrules:\n  - MATCH,DIRECT\n');
  assert.deepEqual(dns.parseNameservers(out), ['b', 'c']);
});

test('inline list and missing dns block are normalized', () => {
  assert.deepEqual(dns.parseNameservers('dns:\n  nameserver: [a, b]\nrules: []\n'), ['a', 'b']);
  const withInline = dns.setNameservers('dns:\n  nameserver: [a, b]\nrules: []\n', ['c']);
  assert.deepEqual(dns.parseNameservers(withInline), ['c']);
  const missing = dns.setNameservers('mode: rule\n', ['1.1.1.1']);
  assert.deepEqual(dns.parseNameservers(missing), ['1.1.1.1']);
});

test('rejects empty or whitespace entries without producing text', () => {
  assert.throws(() => dns.setNameservers(template, []), /不能为空/);
  assert.throws(() => dns.setNameservers(template, ['']), /非法/);
  assert.throws(() => dns.setNameservers(template, ['1.1.1.1 2.2.2.2']), /非法/);
  assert.throws(() => dns.setNameservers(template, ['a,b']), /非法/);
});
