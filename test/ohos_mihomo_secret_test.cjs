const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();
// The CSPRNG and the N-API bridge are not exercised here: this test only pins the
// pure byte->alphabet mapping that both the sync generator and its fallback use.
f.stubs['@ohos.security.cryptoFramework'] = { default: { createRandom: () => ({ generateRandomSync: n => ({ data: new Uint8Array(n) }) }) } };
f.stubs['./MihomoBridge'] = {};
f.stubs['@ohos.app.ability.common'] = { default: {} };
const mod = f.load('MihomoController', path.join(ROOT, 'mihomo/app/ets/core'));

const ALPHABET = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';

test('CSPRNG bytes map onto the URL-safe alphabet in order', () => {
  const bytes = [0, 1, 25, 26, 51, 52, 61, 62, 63, 255];
  assert.equal(mod.mapSecretBytes(bytes), 'ABZaz09ABH');
});

test('a full-length secret is 32 alphabet characters', () => {
  const bytes = [];
  for (let i = 0; i < 32; i++) {
    bytes.push((i * 37) % 256);
  }
  const secret = mod.mapSecretBytes(bytes);
  assert.equal(secret.length, 32);
  for (const ch of secret) {
    assert.ok(ALPHABET.includes(ch), `unexpected character ${ch}`);
  }
});
