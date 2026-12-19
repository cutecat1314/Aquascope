// Consumers of the legacy MITM additions (data/LegacyRules.ets) must keep the
// wide `LegacyMitmAdditions` type: it carries `rewrites` on top of the proxy's
// block/map shape. Reading `.rewrites` through the narrower `MitmRuleAdditions`
// annotation type-checks the assignment but fails the ArkTS compile with
// "Property 'rewrites' does not exist" (2026-12-19: six such errors, HAP build
// failed). Node strips types when it loads an .ets file, so the behaviour tests
// stayed green; this guard reads the source instead.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');

const ROOT = path.resolve(__dirname, '..');
const CONSUMERS = [
  'mihomo/app/ets/vpn/MihomoVpnAbility.ets',
  'mihomo/app/ets/pages/MihomoMitm.ets',
  'ohos/entry/src/main/ets/mihomo/vpn/MihomoVpnAbility.ets',
  'ohos/entry/src/main/ets/mihomo/pages/MihomoMitm.ets'
];

const DECLARATION = /const legacyRules:\s*([A-Za-z]+)\s*\|\s*null\s*=\s*legacy\.ok\s*\?\s*legacy\.mitm\s*:\s*null;/;

test('legacy MITM additions are read through LegacyMitmAdditions wherever rewrites are used', () => {
  for (const file of CONSUMERS) {
    const text = fs.readFileSync(path.join(ROOT, file), 'utf8');
    const declared = DECLARATION.exec(text);
    assert.ok(declared, `${file}: the legacyRules declaration was not found`);
    assert.equal(declared[1], 'LegacyMitmAdditions', `${file}: legacyRules is declared as ${declared[1]}`);
    assert.match(text, /legacyRules\.rewrites/, `${file}: expected the consumer to merge legacy rewrites`);
    assert.match(text, /import \{[^}]*\bLegacyMitmAdditions\b[^}]*\} from '\.\.\/data\/LegacyRules';/,
      `${file}: LegacyMitmAdditions is not imported`);
  }
});

test('LegacyMitmAdditions extends the manifest shape nominally (ArkTS has no structural typing)', () => {
  const legacy = fs.readFileSync(path.join(ROOT, 'mihomo/app/ets/data/LegacyRules.ets'), 'utf8');
  const hooks = fs.readFileSync(path.join(ROOT, 'mihomo/app/ets/data/MitmHooks.ets'), 'utf8');
  // A look-alike interface with the same fields is a *different* type for the
  // ArkTS compiler (arkts-no-structural-typing), so handing the translated rules
  // to buildHookManifest only compiles when one type extends the other.
  assert.match(legacy, /import \{ MitmMapEntry, MitmRuleAdditions \} from '\.\/MitmHooks';/);
  assert.match(legacy, /export type LegacyMapEntry = MitmMapEntry;/);
  assert.match(legacy, /export interface LegacyMitmAdditions extends MitmRuleAdditions \{\s*rewrites: string\[\];\s*\}/);
  // ...and the builder must not depend back on the translator, or the import cycles.
  assert.doesNotMatch(hooks, /from '\.\/LegacyRules'/);
  assert.match(hooks, /export interface MitmRuleAdditions \{\s*blocks: string\[\];\s*maps: MitmMapEntry\[\];\s*\}/);
});
