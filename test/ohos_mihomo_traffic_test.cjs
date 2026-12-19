// Unit tests for mihomo/app/ets/data/TrafficModel.ets (dashboard /traffic rates).
const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();
const m = f.load('TrafficModel', path.join(ROOT, 'mihomo/app/ets/data'));

test('a kernel traffic frame becomes per-second rates and cumulative totals', () => {
  const rates = m.parseTrafficFrame(JSON.stringify({ up: 1536, down: 5 * 1024 * 1024, upTotal: 1024, downTotal: 2048 }));
  assert.deepEqual(rates, { up: '1.5 KB/s', down: '5.0 MB/s', upTotal: '1.0 KB', downTotal: '2.0 KB' });
});

test('an idle tick renders as 0 B/s instead of a stale value', () => {
  const rates = m.parseTrafficFrame('{"up":0,"down":0,"upTotal":0,"downTotal":0}');
  assert.deepEqual(rates, { up: '0 B/s', down: '0 B/s', upTotal: '0 B', downTotal: '0 B' });
});

test('anything that is not a traffic frame is rejected', () => {
  assert.equal(m.parseTrafficFrame('not json'), null);
  assert.equal(m.parseTrafficFrame('null'), null);
  assert.equal(m.parseTrafficFrame('[]'), null);
  assert.equal(m.parseTrafficFrame('{"up":1,"down":2,"upTotal":3}'), null);
  assert.equal(m.parseTrafficFrame('{"up":-1,"down":2,"upTotal":3,"downTotal":4}'), null);
  assert.equal(m.parseTrafficFrame('{"up":"1","down":2,"upTotal":3,"downTotal":4}'), null);
  assert.equal(m.parseTrafficFrame('{"connections":[]}'), null);
});
