const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();
const model = f.load('ProxyGroupModel', path.join(ROOT, 'mihomo/app/ets/data'));

const proxies = {
  GLOBAL: { name: 'GLOBAL', type: 'Selector', all: ['auto', 'HK', 'US'], now: 'auto' },
  auto: { name: 'auto', type: 'URLTest', all: ['HK', 'US'], now: 'HK' },
  HK: { name: 'HK', type: 'Shadowsocks', history: [] },
  US: { name: 'US', type: 'Shadowsocks', history: [] },
  '节点 A': { name: '节点 A', type: 'Trojan' },
};

test('only real groups are listed, GLOBAL is dropped and rows are name-sorted', () => {
  const rows = model.buildProxyGroups(proxies);
  assert.deepEqual(rows.map(r => r.name), ['auto']);
  assert.equal(rows[0].type, 'URLTest');
  assert.equal(rows[0].now, 'HK');
  assert.deepEqual(rows[0].nodes, ['HK', 'US']);
});

test('rows without a member list are not groups even when they have a name', () => {
  const rows = model.buildProxyGroups({ single: { name: 'single', type: 'Selector' } });
  assert.deepEqual(rows, []);
});

test('selection updates the target row and clears its stale delay', () => {
  const rows = model.buildProxyGroups({ auto: { name: 'auto', type: 'Selector', all: ['a'], now: 'a' } });
  const withDelay = model.setRowDelay(rows, 'auto', '99ms');
  const selected = model.applySelection(withDelay, 'auto', 'b');
  assert.equal(selected[0].now, 'b');
  assert.equal(selected[0].delay, '');
  // unknown group is a no-op
  assert.deepEqual(model.applySelection(selected, 'missing', 'x'), selected);
});

test('delay target prefers the selected node and falls back to the first member', () => {
  const base = model.buildProxyGroups({ auto: { name: 'auto', type: 'Selector', all: ['a', 'b'], now: 'a' } });
  assert.equal(model.delayTarget(base[0]), 'a');
  const missingNow = model.buildProxyGroups({ auto: { name: 'auto', type: 'Selector', all: ['a', 'b'] } });
  assert.equal(model.delayTarget(missingNow[0]), 'a');
  assert.equal(model.delayTarget({ name: 'x', type: 'Selector', now: 'a', nodes: [], delay: '' }), '');
});

test('sorting by delay puts tested rows first, timed-out and untested last, stably', () => {
  const rows = [
    { name: 'slow', type: 'Selector', now: 'a', nodes: ['a'], delay: '300ms' },
    { name: 'untested', type: 'Selector', now: 'a', nodes: ['a'], delay: '' },
    { name: 'timedout', type: 'Selector', now: 'a', nodes: ['a'], delay: '超时' },
    { name: 'fast', type: 'Selector', now: 'a', nodes: ['a'], delay: '12ms' },
  ];
  const sorted = model.sortByDelay(rows);
  assert.deepEqual(sorted.map(r => r.name), ['fast', 'slow', 'untested', 'timedout']);
  assert.deepEqual(rows.map(r => r.name), ['slow', 'untested', 'timedout', 'fast']);
});

test('a bare group delay map marks absent members as timed out and ignores foreign keys', () => {
  const rows = model.buildProxyGroups({
    auto: { name: 'auto', type: 'Selector', all: ['fast', 'slow', 'dead'], now: 'slow' },
  });
  const next = model.applyGroupDelays(rows, 'auto', { fast: 12, slow: 345.6, ghost: 7 });
  assert.deepEqual(next[0].nodeDelays, { fast: '12ms', slow: '346ms', dead: '超时' });
  assert.equal(next[0].delay, '346ms', 'row delay follows the selected member');
  assert.deepEqual(next[0].nodes, ['fast', 'slow', 'dead'], 'member order is not rewritten');
  assert.equal(next[0].now, 'slow');
  // unknown group is a no-op and the input rows stay untouched
  assert.deepEqual(model.applyGroupDelays(next, 'missing', { fast: 1 }), next);
  assert.deepEqual(rows[0].nodeDelays, {});
});

test('an empty delay map (kernel 504: nothing answered) marks every member as timed out', () => {
  const rows = model.buildProxyGroups({
    auto: { name: 'auto', type: 'Selector', all: ['a', 'b'], now: 'a' },
  });
  const next = model.applyGroupDelays(rows, 'auto', {});
  assert.deepEqual(next[0].nodeDelays, { a: '超时', b: '超时' });
  assert.equal(next[0].delay, '超时');
  assert.deepEqual(model.orderedNodes(next[0]), ['a', 'b'], 'ties keep kernel order');
});

test('non-positive and non-numeric delay values are treated as timed out', () => {
  const rows = model.buildProxyGroups({
    auto: { name: 'auto', type: 'Selector', all: ['zero', 'negative', 'nan', 'text'], now: 'zero' },
  });
  const next = model.applyGroupDelays(rows, 'auto', { zero: 0, negative: -5, nan: Number.NaN, text: '12' });
  assert.deepEqual(next[0].nodeDelays, {
    zero: '超时',
    negative: '超时',
    nan: '超时',
    text: '超时',
  });
});

test('members are ordered by delay with untested and timed-out members last, stably', () => {
  const row = {
    name: 'auto',
    type: 'Selector',
    now: 'slow',
    nodes: ['untested', 'slow', 'dead', 'fast', 'fast2', 'alsoUntested'],
    delay: '300ms',
    nodeDelays: { slow: '300ms', dead: '超时', fast: '12ms', fast2: '12ms' },
  };
  // measured members first (ascending), then untested and timed-out members in
  // kernel order — both are "unknown", so the tie keeps the kernel sequence
  assert.deepEqual(model.orderedNodes(row), ['fast', 'fast2', 'slow', 'untested', 'dead', 'alsoUntested']);
  assert.deepEqual(model.orderedNodes({ name: 'x', type: 'Selector', now: '', nodes: ['a', 'b'], delay: '' }),
    ['a', 'b'], 'rows without nodeDelays keep kernel order');
  assert.equal(model.nodeDelayText(row, 'fast'), '12ms');
  assert.equal(model.nodeDelayText(row, 'untested'), '');
});

test('single-node delay is recorded for the measured member', () => {
  const rows = model.buildProxyGroups({
    auto: { name: 'auto', type: 'Selector', all: ['a', 'b'], now: 'b' },
  });
  const next = model.setRowDelay(rows, 'auto', '99ms');
  assert.deepEqual(next[0].nodeDelays, { b: '99ms' });
  assert.equal(next[0].delay, '99ms');
  // switching to the other member must not show the previous member's text
  const switched = model.applySelection(next, 'auto', 'a');
  assert.equal(switched[0].delay, '');
  assert.deepEqual(switched[0].nodeDelays, { b: '99ms' }, 'the measurement survives the switch');
  // switching back shows it again
  assert.equal(model.applySelection(switched, 'auto', 'b')[0].delay, '99ms');
});

test('setNodeDelay writes one member and only moves the row delay when it is selected', () => {
  const rows = model.buildProxyGroups({
    auto: { name: 'auto', type: 'Selector', all: ['a', 'b'], now: 'a' },
  });
  const other = model.setNodeDelay(rows, 'auto', 'b', '40ms');
  assert.equal(other[0].delay, '', 'unselected member does not move the row delay');
  assert.deepEqual(other[0].nodeDelays, { b: '40ms' });
  const selected = model.setNodeDelay(other, 'auto', 'a', '55ms');
  assert.equal(selected[0].delay, '55ms');
  assert.deepEqual(selected[0].nodeDelays, { b: '40ms', a: '55ms' });
  assert.deepEqual(model.setNodeDelay(selected, 'missing', 'a', '1ms'), selected);
});

test('applyGroupNow follows a kernel re-selection and ignores a non-member', () => {
  const rows = model.applyGroupDelays(
    model.buildProxyGroups({ urltest: { name: 'urltest', type: 'URLTest', all: ['slow', 'fast'], now: 'slow' } }),
    'urltest',
    { slow: 300, fast: 12 }
  );
  assert.equal(rows[0].delay, '300ms');
  const reselected = model.applyGroupNow(rows, 'urltest', 'fast');
  assert.equal(reselected[0].now, 'fast');
  assert.equal(reselected[0].delay, '12ms');
  assert.deepEqual(reselected[0].nodeDelays, { slow: '300ms', fast: '12ms' });
  assert.deepEqual(model.applyGroupNow(reselected, 'urltest', 'ghost'), reselected);
  assert.deepEqual(model.applyGroupNow(reselected, 'missing', 'fast'), reselected);
});

test('groupCategory maps names to chips and groupCategories keeps a fixed order', () => {
  assert.equal(model.groupCategory('HK Area'), '地区');
  assert.equal(model.groupCategory('Netflix'), '媒体');
  assert.equal(model.groupCategory('AdBlock'), '广告');
  assert.equal(model.groupCategory('Apple'), '苹果');
  assert.equal(model.groupCategory('Fallback'), model.GROUP_CATEGORY_OTHER);
  assert.equal(model.groupCategory('香港地区'), '地区');
  assert.equal(model.groupCategory('流媒体'), '媒体');
  assert.equal(model.groupCategory('去广告'), '广告');
  assert.equal(model.groupCategory('苹果服务'), '苹果');

  const rows = [
    { name: 'HK Area', type: 'Selector', now: 'a', nodes: ['a'], delay: '—' },
    { name: 'Netflix', type: 'Selector', now: 'b', nodes: ['b'], delay: '—' },
    { name: 'AdBlock', type: 'Selector', now: 'c', nodes: ['c'], delay: '—' },
    { name: 'Apple', type: 'Selector', now: 'd', nodes: ['d'], delay: '—' },
    { name: 'Fallback', type: 'Selector', now: 'e', nodes: ['e'], delay: '—' },
  ];
  assert.deepEqual(model.groupCategories(rows), [
    model.GROUP_CATEGORY_ALL, '地区', '媒体', '广告', '苹果', model.GROUP_CATEGORY_OTHER,
  ]);
  assert.deepEqual(model.groupCategories(rows.slice(0, 2)), [model.GROUP_CATEGORY_ALL, '地区', '媒体']);
  assert.deepEqual(model.groupCategories([]), [model.GROUP_CATEGORY_ALL]);
  assert.deepEqual(model.filterByCategory(rows, model.GROUP_CATEGORY_ALL), rows);
  assert.deepEqual(model.filterByCategory(rows, '媒体').map(row => row.name), ['Netflix']);
  assert.deepEqual(model.filterByCategory(rows, '不存在'), []);
});
