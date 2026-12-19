const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const TEST_URL = 'http://www.gstatic.com/generate_204';
const ENCODED = 'http%3A%2F%2Fwww.gstatic.com%2Fgenerate_204';

function httpFixture(handler) {
  const f = fixture();
  const calls = [];
  f.stubs['@ohos.net.http'].default = {
    RequestMethod: { GET: 'GET', PUT: 'PUT', POST: 'POST', DELETE: 'DELETE', PATCH: 'PATCH' },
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

function apiOf(f) {
  const { MihomoApi } = f.load('../mihomo/data/MihomoApi');
  return new MihomoApi(9090, 'fixture-secret');
}

test('single-node delay sends the kernel timeout and waits longer than the kernel', async () => {
  const { f, calls } = httpFixture(() => ({ responseCode: 200, result: '{"delay":412}' }));
  const result = await apiOf(f).getProxyDelay('node a', TEST_URL, 5000);
  assert.equal(result.ok, true);
  assert.equal(result.status, 200);
  assert.equal(result.data.delay, 412);
  assert.equal(calls.length, 1);
  assert.equal(calls[0].url,
    `http://127.0.0.1:9090/proxies/node%20a/delay?timeout=5000&url=${ENCODED}`);
  assert.equal(calls[0].options.method, 'GET');
  assert.equal(calls[0].options.connectTimeout, 7000);
  assert.equal(calls[0].options.readTimeout, 7000);
  assert.equal(calls[0].options.header.Authorization, 'Bearer fixture-secret');
  assert.equal(calls[0].options.extraData, undefined, 'a delay test sends no body');
});

test('group delay asks /group/{name}/delay and returns the bare kernel map', async () => {
  const { f, calls } = httpFixture(() => ({ responseCode: 200, result: '{"fast":12,"slow":345}' }));
  const result = await apiOf(f).getGroupDelay('auto group', TEST_URL, 3000);
  assert.equal(result.ok, true);
  assert.deepEqual(result.data, { fast: 12, slow: 345 });
  assert.equal(calls[0].url,
    `http://127.0.0.1:9090/group/auto%20group/delay?timeout=3000&url=${ENCODED}`);
  assert.equal(calls[0].options.connectTimeout, 5000);
  assert.equal(calls[0].options.readTimeout, 5000);
});

test('calls without an explicit budget keep the 3 s client window', async () => {
  const { f, calls } = httpFixture(() => ({ responseCode: 200, result: '{"proxies":{}}' }));
  await apiOf(f).getProxies();
  assert.equal(calls[0].options.connectTimeout, 3000);
  assert.equal(calls[0].options.readTimeout, 3000);
});

test('a kernel 504 or 503 is reported as a failed delay test, never as a delay', async () => {
  const gateway = httpFixture(() => ({ responseCode: 504, result: '{"message":"timeout"}' }));
  const timeout = await apiOf(gateway.f).getGroupDelay('auto', TEST_URL, 5000);
  assert.equal(timeout.ok, false);
  assert.equal(timeout.status, 504);
  assert.equal(timeout.error, 'HTTP 504');
  assert.equal(timeout.data, undefined);

  const refused = httpFixture(() => ({ responseCode: 503, result: '{"message":"An error occurred in the delay test"}' }));
  const failed = await apiOf(refused.f).getProxyDelay('dead', TEST_URL, 5000);
  assert.equal(failed.ok, false);
  assert.equal(failed.status, 503);
  assert.equal(failed.data, undefined);
});

test('a client-side abort is reported with status 0 instead of throwing', async () => {
  const { f } = httpFixture(() => {
    throw new Error('request timeout');
  });
  const result = await apiOf(f).getProxyDelay('slow', TEST_URL, 5000);
  assert.equal(result.ok, false);
  assert.equal(result.status, 0);
  assert.match(result.error, /request timeout/);
});
