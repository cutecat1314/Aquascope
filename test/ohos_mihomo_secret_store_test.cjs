'use strict';

// Behavior checks for the controller-secret storage module: Asset Store first,
// legacy preferences migrated exactly once, preferences fallback when the
// keystore rejects a write.
const test = require('node:test');
const assert = require('node:assert');
const path = require('node:path');
const { fixture } = require('./support/ohos_runtime.cjs');

const root = path.resolve(__dirname, '..');
const mihomoEts = path.join(root, 'ohos/entry/src/main/ets/mihomo');

function loadStore(fx) {
  return fx.load('core/SecretStore', mihomoEts);
}

function backend(fx) {
  const asset = fx.stubs['@kit.AssetStoreKit'].asset;
  return {
    asset,
    saved: [],
    removed: [],
    install() {
      asset.add = async attrs => {
        this.saved.push(Buffer.from(attrs.get(asset.Tag.SECRET)).toString('utf8'));
      };
      asset.query = async () => [];
      asset.remove = async () => { this.removed.push(true); };
    },
  };
}

test('empty stores return an empty secret', async () => {
  const fx = fixture();
  const io = backend(fx);
  io.install();
  const store = loadStore(fx);
  assert.equal(await store.loadStoredSecret({}), '');
  assert.equal(io.saved.length, 0);
});

test('asset store value wins without touching preferences', async () => {
  const fx = fixture();
  const io = backend(fx);
  io.install();
  const asset = io.asset;
  asset.query = async () => [new Map([[asset.Tag.SECRET, new Uint8Array(Buffer.from('asset-secret'))]])];
  const store = loadStore(fx);
  assert.equal(await store.loadStoredSecret({}), 'asset-secret');
  assert.equal(io.saved.length, 0);
});

test('legacy preferences value migrates into the asset store and is deleted', async () => {
  const fx = fixture();
  const io = backend(fx);
  io.install();
  const deleted = [];
  fx.stubs['@kit.ArkData'] = { preferences: { getPreferences: async () => ({
    get: async () => 'legacy-secret',
    put: async () => {},
    delete: async key => { deleted.push(key); },
    flush: async () => {},
  }) } };
  const store = loadStore(fx);
  assert.equal(await store.loadStoredSecret({}), 'legacy-secret');
  assert.deepEqual(io.saved, ['legacy-secret']);
  assert.deepEqual(deleted, [store.SECRET_PREFS_KEY]);
});

test('asset write failure falls back to preferences', async () => {
  const fx = fixture();
  const io = backend(fx);
  io.install();
  io.asset.add = async () => { throw new Error('keystore offline'); };
  const put = [];
  fx.stubs['@kit.ArkData'] = { preferences: { getPreferences: async () => ({
    get: async () => '',
    put: async (key, value) => { put.push([key, value]); },
    delete: async () => {},
    flush: async () => {},
  }) } };
  const store = loadStore(fx);
  await store.persistSecret({}, 'fallback-secret');
  assert.deepEqual(put, [[store.SECRET_PREFS_KEY, 'fallback-secret']]);
  assert.equal(io.saved.length, 0);
});
