const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();
const model = f.load('RuleListModel', path.join(ROOT, 'mihomo/app/ets/data'));

const rules = [
  { index: 0, type: 'Domain', payload: 'a.example', proxy: 'DIRECT', size: -1 },
  { index: 1, type: 'DomainSuffix', payload: 'b.example', proxy: 'auto', size: -1, extra: { disabled: true, hitCount: 3 } },
  { index: 2, type: 'GEOIP', payload: 'CN', proxy: 'DIRECT', size: 1200, extra: { disabled: false, hitCount: 0 } },
];

test('rows keep index/type/payload/proxy and default disabled to false', () => {
  const rows = model.buildRuleRows(rules, 0);
  assert.deepEqual(rows.map(r => r.index), [0, 1, 2]);
  assert.deepEqual(rows.map(r => r.disabled), [false, true, false]);
  assert.equal(rows[1].payload, 'b.example');
});

test('limit slices from the front and oversized limits keep everything', () => {
  assert.deepEqual(model.buildRuleRows(rules, 2).map(r => r.index), [0, 1]);
  assert.equal(model.buildRuleRows(rules, 99).length, 3);
  assert.equal(model.buildRuleRows([], 5).length, 0);
});

test('toggling one rule rewrites only that row', () => {
  const rows = model.buildRuleRows(rules, 0);
  const off = model.setRuleDisabled(rows, 2, true);
  assert.deepEqual(off.map(r => r.disabled), [false, true, true]);
  assert.deepEqual(model.setRuleDisabled(off, 2, false).map(r => r.disabled), [false, true, false]);
  // unknown index is a no-op copy
  assert.deepEqual(model.setRuleDisabled(rows, 9, true), rows);
});

test('disable body matches the kernel map body', () => {
  assert.equal(model.ruleDisableBody(12, true), '{"12":true}');
  assert.equal(model.ruleDisableBody(0, false), '{"0":false}');
});
