const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const DATA = path.join(ROOT, 'mihomo/app/ets/data');
const f = fixture();
const pkg = f.load('ModulePackage', DATA);
const dns = f.load('ModuleDns', DATA);
const sync = f.load('ModuleRuleSync', DATA);
const apply = f.load('ModuleRuleApply', DATA);
const store = f.load('ModuleStore', DATA);

const HOME = '/data/mihomo';
const MAIN = 'config.min.yaml';
const MODULES = '/data/mihomo/modules';

function lines() {
  return Array.from(arguments).join('\n');
}

const BASE_CONFIG = [
  'mixed-port: 7890',
  'mode: rule',
  'dns:',
  '  enable: true',
  '  enhanced-mode: fake-ip',
  '  nameserver:',
  '    - 223.5.5.5',
  '    - 119.29.29.29',
  '  fake-ip-filter:',
  '    - "*.lan"',
  'rules:',
  '  - DOMAIN-SUFFIX,user.example,DIRECT',
  '  - MATCH,DIRECT',
  ''
].join('\n');

const MODULE_A = [
  '#!name=DnsA',
  '#!version=1.0.0',
  '[DNS]',
  'nameserver:',
  '  - https://dns.alidns.com/dns-query',
  '  - 223.5.5.5',
  'fallback:',
  '  - tls://1.1.1.1:853',
  'enhanced-mode: redir-host',
  'nameserver-policy:',
  '  "geosite:cn":',
  '    - 223.5.5.5',
  ''
].join('\n');

// Indented section style: the common indentation is removed before merging.
const MODULE_B = [
  '#!name=DnsB',
  '#!version=2.0.0',
  '[DNS]',
  '  nameserver:',
  '    - tls://dns.google/dns-query',
  '  fallback:',
  '    - tls://1.0.0.1:853',
  ''
].join('\n');

const BASE_RULES_MODULE = [
  '#!name=AdBlock',
  '#!version=1.0.0',
  '[Rule]',
  'DOMAIN-SUFFIX,a.example,REJECT',
  'DOMAIN-SUFFIX,b.example,DIRECT',
  ''
].join('\n');

const MIXED = [
  '#!name=Mixed',
  '#!version=1.0.0',
  '[Rule]',
  'DOMAIN-SUFFIX,ads.example,REJECT',
  '[DNS]',
  'nameserver:',
  '  - https://dns.example/dns-query',
  'fallback:',
  '  - tls://1.1.1.1:853',
  ''
].join('\n');

function memoryIo(files) {
  return {
    readText: (p) => (Object.hasOwn(files, p) ? files[p] : null),
    writeText: (p, text) => { files[p] = text; },
    remove: (p) => { delete files[p]; }
  };
}

function memoryReloadIo(files) {
  return {
    writeText: (p, text) => { files[p] = text; },
    readText: (p) => {
      if (!Object.hasOwn(files, p)) {
        throw new Error(`missing ${p}`);
      }
      return files[p];
    },
    removeFile: (p) => { delete files[p]; },
    exists: (p) => Object.hasOwn(files, p)
  };
}

function moduleFiles(entries) {
  const files = {};
  const io = memoryIo(files);
  const ids = [];
  for (const entry of entries) {
    const saved = store.saveModule(io, MODULES, entry.raw, 'pasted', entry.enabled, 1);
    assert.equal(saved.ok, true, saved.error);
    ids.push(saved.module.id);
  }
  return { files, io, ids };
}

function parse(raw) {
  const parsed = pkg.parseModuleText(raw);
  assert.equal(parsed.ok, true, parsed.error);
  return parsed;
}

test('parses [DNS] into normalized lines and counts its top-level keys', () => {
  const parsed = parse(MODULE_A);
  assert.equal(parsed.counts.dns, 4);
  assert.deepEqual(parsed.dns.slice(0, 2), [
    'nameserver:',
    '  - https://dns.alidns.com/dns-query'
  ]);
  assert.deepEqual(parsed.dns.slice(parsed.dns.length - 3), [
    'nameserver-policy:',
    '  "geosite:cn":',
    '    - 223.5.5.5'
  ]);
  assert.match(pkg.moduleCountsLine(parsed.counts), /DNS 4/);

  const indented = parse(MODULE_B);
  assert.deepEqual(indented.dns, [
    'nameserver:',
    '  - tls://dns.google/dns-query',
    'fallback:',
    '  - tls://1.0.0.1:853'
  ]);
  // A module without [DNS] parses to an empty list.
  const plain = parse(BASE_RULES_MODULE);
  assert.deepEqual(plain.dns, []);
  assert.equal(plain.counts.dns, 0);
  // Counts persisted before [DNS] existed carry no `dns` field.
  assert.equal(pkg.moduleCountsLine({ scripts: 0, rules: 0, rewrites: 0, mitmHosts: 0, otherLines: 0 }),
    '脚本 0 / 规则 0 / 改写 0 / MITM 0');
});

test('rejects a malformed [DNS] section with a line-numbered reason', () => {
  const tab = pkg.parseModuleText('#!name=Bad\n[DNS]\n  nameserver:\n\t- 1.1.1.1\n');
  assert.equal(tab.ok, false);
  assert.match(tab.error, /DNS 段无效/);
  assert.match(tab.error, /第 4 行/);
  assert.match(tab.error, /空格/);

  const topList = pkg.parseModuleText('#!name=Bad\n[DNS]\n- 1.1.1.1\n');
  assert.equal(topList.ok, false);
  assert.match(topList.error, /顶层必须是 key: value/);

  const scalar = pkg.parseModuleText('#!name=Bad\n[DNS]\nnot-a-key\n');
  assert.equal(scalar.ok, false);
  assert.match(scalar.error, /顶层必须是 key: value/);

  const orphan = pkg.parseModuleText('#!name=Bad\n[DNS]\n    - 1.1.1.1\nnameserver:\n  - 2.2.2.2\n');
  assert.equal(orphan.ok, false);
  assert.match(orphan.error, /子项前缺少顶层键/);

  const key = pkg.parseModuleText('#!name=Bad\n[DNS]\n"geosite:cn":\n  - 1.1.1.1\n');
  assert.equal(key.ok, false);
  assert.match(key.error, /键名不合法/);
});

test('injects new [DNS] blocks and appends de-duplicated list entries', () => {
  const sources = [{ moduleId: 'moda', enabled: true, lines: parse(MODULE_A).dns }];
  const merged = dns.syncModuleDns(BASE_CONFIG, sources);
  assert.equal(merged.ok, true, merged.error);
  assert.equal(merged.changed, true);
  const text = merged.text;

  // New list item under the existing nameserver list carries a marker.
  assert.match(text, /^ {4}- https:\/\/dns\.alidns\.com\/dns-query # module-dns:moda$/m);
  // The item the user already had stays, and nothing is added twice.
  assert.match(text, /^ {4}- 223\.5\.5\.5$/m);
  assert.match(text, /^ {4}- 119\.29\.29\.29$/m);
  assert.doesNotMatch(text, /^ {4}- 223\.5\.5\.5 /m);
  // A key that does not exist is inserted as a block at the end of the dns mapping.
  assert.match(text, /^ {2}fallback: # module-dns:moda\n {4}- tls:\/\/1\.1\.1\.1:853 # module-dns:moda$/m);
  assert.match(text, /^ {2}nameserver-policy: # module-dns:moda\n {4}"geosite:cn": # module-dns:moda\n {6}- 223\.5\.5\.5 # module-dns:moda$/m);
  // The existing scalar enhanced-mode is not overwritten.
  assert.match(text, /^ {2}enhanced-mode: fake-ip$/m);
  assert.doesNotMatch(text, /redir-host/);
  // ...and the dns mapping is still followed by the rules.
  assert.ok(text.indexOf('nameserver-policy:') < text.indexOf('\nrules:'));
  assert.match(text, /\nrules:\n {2}- DOMAIN-SUFFIX,user\.example,DIRECT\n {2}- MATCH,DIRECT\n$/);

  assert.equal(merged.added.length, 6, JSON.stringify(merged.added));
  assert.equal(merged.skipped.length, 2, JSON.stringify(merged.skipped));
  assert.ok(merged.skipped.some((s) => /dns\.nameserver/.test(s) && /223\.5\.5\.5/.test(s)));
  assert.ok(merged.skipped.some((s) => /dns\.enhanced-mode/.test(s)));
});

test('sync is idempotent, appends module items in store order and strips them all', () => {
  const a = { moduleId: 'moda', enabled: true, lines: parse(MODULE_A).dns };
  const b = { moduleId: 'modb', enabled: true, lines: parse(MODULE_B).dns };
  const first = dns.syncModuleDns(BASE_CONFIG, [a, b]);
  assert.equal(first.ok, true, first.error);
  const text = first.text;
  assert.match(text, /^ {4}- tls:\/\/dns\.google\/dns-query # module-dns:modb$/m);
  assert.match(text, /^ {4}- tls:\/\/1\.0\.0\.1:853 # module-dns:modb$/m);
  // Module A's fallback entry comes before module B's inside the same block.
  assert.ok(text.indexOf('tls://1.1.1.1:853') < text.indexOf('tls://1.0.0.1:853'));

  const again = dns.syncModuleDns(text, [a, b]);
  assert.equal(again.ok, true, again.error);
  assert.equal(again.changed, false);
  assert.equal(again.text, text);

  const off = dns.syncModuleDns(text, [a, { moduleId: 'modb', enabled: false, lines: parse(MODULE_B).dns }]);
  assert.equal(off.ok, true, off.error);
  assert.doesNotMatch(off.text, /modb/);
  assert.doesNotMatch(off.text, /dns\.google/);
  assert.doesNotMatch(off.text, /1\.0\.0\.1/);
  assert.match(off.text, /moda/);

  const none = dns.syncModuleDns(text, []);
  assert.equal(none.ok, true, none.error);
  assert.equal(none.changed, true);
  assert.equal(none.text, BASE_CONFIG);
  assert.equal(none.added.length, 0);
  // 6 lines from module A + 1 nameserver item and 1 fallback item from module B.
  assert.equal(none.removed.length, 8, JSON.stringify(none.removed));
});

test('keeps a disabled module out and reports unchanged when an existing key conflicts', () => {
  const a = { moduleId: 'moda', enabled: false, lines: parse(MODULE_A).dns };
  const skipped = dns.syncModuleDns(BASE_CONFIG, [a]);
  assert.equal(skipped.ok, true);
  assert.equal(skipped.changed, false);
  assert.equal(skipped.text, BASE_CONFIG);
  assert.deepEqual(skipped.added, []);

  // Inline list value: a list key is not merged into a scalar/inline shape.
  const inlineList = 'mode: rule\ndns:\n  nameserver: [1.1.1.1]\nrules:\n  - MATCH,DIRECT\n';
  const onlyNameserver = parse(MODULE_B).dns.slice(0, 2);
  const refused = dns.syncModuleDns(inlineList, [{ moduleId: 'modb', enabled: true, lines: onlyNameserver }]);
  assert.equal(refused.ok, true);
  assert.equal(refused.changed, false);
  assert.equal(refused.text, inlineList);
  assert.equal(refused.skipped.length, 1);
  assert.match(refused.skipped[0], /nameserver/);

  // Existing mapping block: a module mapping with the same key is not merged either.
  const mapping = 'mode: rule\ndns:\n  nameserver-policy:\n    "geosite:cn": 223.5.5.5\nrules:\n  - MATCH,DIRECT\n';
  const mappingOnly = parse(MODULE_A).dns.slice(-3);
  assert.match(mappingOnly[0], /^nameserver-policy:$/);
  const mapped = dns.syncModuleDns(mapping, [{ moduleId: 'moda', enabled: true, lines: mappingOnly }]);
  assert.equal(mapped.ok, true, mapped.error);
  assert.equal(mapped.text, mapping);
  assert.equal(mapped.changed, false);
  assert.ok(mapped.skipped.some((s) => /nameserver-policy/.test(s)));
});

test('refuses inline or missing dns mappings and keeps the input text', () => {
  const inline = 'mode: rule\ndns: {enable: true}\nrules:\n  - MATCH,DIRECT\n';
  const sources = [{ moduleId: 'moda', enabled: true, lines: parse(MODULE_A).dns }];
  const refused = dns.syncModuleDns(inline, sources);
  assert.equal(refused.ok, false);
  assert.match(refused.error, /内联/);
  assert.equal(refused.text, inline);
  assert.equal(refused.changed, false);

  const missing = 'mode: rule\nrules:\n  - MATCH,DIRECT\n';
  const none = dns.syncModuleDns(missing, sources);
  assert.equal(none.ok, false);
  assert.match(none.error, /没有 dns/);
  assert.equal(none.text, missing);

  // An empty block list key accepts the module's items.
  const empty = 'mode: rule\ndns:\n  enable: true\n  fallback:\nrules:\n  - MATCH,DIRECT\n';
  const bSource = { moduleId: 'modb', enabled: true, lines: parse(MODULE_B).dns };
  const filled = dns.syncModuleDns(empty, [bSource]);
  assert.equal(filled.ok, true, filled.error);
  assert.match(filled.text, /^ {2}fallback:\n {4}- tls:\/\/1\.0\.0\.1:853 # module-dns:modb$/m);
  assert.equal(dns.syncModuleDns(filled.text, [bSource]).changed, false);
});

test('applyModuleRules merges [Rule] and [DNS] in one candidate and reverts both on disable', () => {
  const modules = moduleFiles([{ raw: MIXED, enabled: true }]);
  const config = { [`${HOME}/${MAIN}`]: BASE_CONFIG };
  const seen = [];
  let calls = 0;
  const reload = async (candidate) => {
    calls++;
    seen.push(config[candidate]);
    return { ok: true, status: 204, error: '' };
  };
  return apply.applyModuleRules(modules.io, MODULES, memoryReloadIo(config), HOME, MAIN, reload)
    .then((first) => {
      assert.equal(first.ok, true, first.error);
      assert.equal(first.changed, true);
      assert.equal(first.promoted, true);
      assert.equal(calls, 1);
      assert.equal(first.added.length, 1);
      assert.equal(first.dnsAdded.length, 3, JSON.stringify(first.dnsAdded));
      assert.equal(first.dnsSkipped.length, 0);
      assert.match(seen[0], /# module:/);
      assert.match(seen[0], /https:\/\/dns\.example\/dns-query # module-dns:/);
      assert.match(apply.describeModuleRuleApply(first), /DNS 新增 3 项/);
      return apply.applyModuleRules(modules.io, MODULES, memoryReloadIo(config), HOME, MAIN, reload);
    })
    .then((second) => {
      assert.equal(second.ok, true, second.error);
      assert.equal(second.changed, false);
      assert.equal(calls, 1);
      assert.equal(store.setModuleEnabled(modules.io, MODULES, modules.ids[0], false), true);
      return apply.applyModuleRules(modules.io, MODULES, memoryReloadIo(config), HOME, MAIN, reload);
    })
    .then((third) => {
      assert.equal(third.ok, true, third.error);
      assert.equal(third.changed, true);
      assert.equal(calls, 2);
      assert.equal(config[`${HOME}/${MAIN}`], BASE_CONFIG);
    });
});

test('apply leaves the previous configuration untouched when the DNS merge is refused', () => {
  const modules = moduleFiles([{ raw: MIXED, enabled: true }]);
  const inline = 'mode: rule\ndns: {enable: true}\nrules:\n  - MATCH,DIRECT\n';
  const config = { [`${HOME}/${MAIN}`]: inline };
  let calls = 0;
  const reload = async () => { calls++; return { ok: true, status: 204, error: '' }; };
  return apply.applyModuleRules(modules.io, MODULES, memoryReloadIo(config), HOME, MAIN, reload)
    .then((result) => {
      assert.equal(result.ok, false);
      assert.match(result.error, /dns/);
      assert.equal(result.changed, false);
      assert.equal(calls, 0);
      assert.equal(config[`${HOME}/${MAIN}`], inline);
      assert.match(apply.describeModuleRuleApply(result), /未生效/);
    });
});

test('stored module header persists the DNS count and legacy 13-field headers still load', () => {
  const modules = moduleFiles([{ raw: MIXED, enabled: true }]);
  const text = modules.files[`${MODULES}/${modules.ids[0]}.mod`];
  const saved = store.parseStoredModule(text);
  assert.ok(saved);
  assert.equal(saved.counts.dns, 2);
  assert.equal(saved.counts.rules, 1);

  // Header written before `[DNS]` existed: 13 tab-separated fields, no dns column.
  const legacy = [
    'legacymod', '1', 'pasted', '1', '1', '2', '0', '3', '4', 'Legacy', 'old', 'me', '1.0.0'
  ].join('\t') + '\n#!name=Legacy\n';
  const loaded = store.parseStoredModule(legacy);
  assert.ok(loaded);
  assert.equal(loaded.counts.dns, 0);
  assert.equal(loaded.counts.scripts, 1);
  assert.equal(loaded.counts.rules, 2);
  assert.equal(loaded.counts.mitmHosts, 3);
  assert.equal(loaded.meta.version, '1.0.0');
  assert.match(loaded.raw, /#!name=Legacy/);

  const round = store.parseStoredModule(store.serializeModule(loaded));
  assert.ok(round);
  assert.equal(round.counts.dns, 0);
  assert.equal(round.meta.version, '1.0.0');
  assert.match(round.raw, /#!name=Legacy/);
});
