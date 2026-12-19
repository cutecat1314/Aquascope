const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const DATA = path.join(ROOT, 'mihomo/app/ets/data');
const f = fixture();
const pkg = f.load('ModulePackage', DATA);
const hosts = f.load('ModuleHosts', DATA);
const apply = f.load('ModuleRuleApply', DATA);
const store = f.load('ModuleStore', DATA);

const HOME = '/data/mihomo';
const MAIN = 'config.min.yaml';
const MODULES = '/data/mihomo/modules';

const BASE_CONFIG = [
  'mixed-port: 7890',
  'mode: rule',
  'hosts:',
  '  pinned.example: 203.0.113.9',
  'rules:',
  '  - DOMAIN-SUFFIX,user.example,DIRECT',
  '  - MATCH,DIRECT',
  ''
].join('\n');

const MODULE_A = [
  '#!name=HostsA',
  '#!version=1.0.0',
  '[Host]',
  'probe.example = 198.51.100.77',
  'multi.example = 198.51.100.78, 198.51.100.79',
  'pinned.example = 198.51.100.1',
  '*.wild.example = 198.51.100.80',
  '[Rule]',
  'DOMAIN-SUFFIX,ads.example,REJECT',
  ''
].join('\n');

const MIXED = [
  '#!name=Mixed',
  '#!version=1.0.0',
  '[Rule]',
  'DOMAIN-SUFFIX,ads.example,REJECT',
  '[Host]',
  'probe.example = 198.51.100.77',
  'multi.example = 198.51.100.78, 198.51.100.79',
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
    readText: (p) => {
      if (!Object.hasOwn(files, p)) {
        throw new Error(`missing ${p}`);
      }
      return files[p];
    },
    writeText: (p, text) => { files[p] = text; },
    exists: (p) => Object.hasOwn(files, p),
    removeFile: (p) => { delete files[p]; }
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

test('parses [Host] into normalized entries and counts them', () => {
  const parsed = parse(MODULE_A);
  assert.deepEqual(parsed.hosts, [
    'probe.example: 198.51.100.77',
    'multi.example: 198.51.100.78, 198.51.100.79',
    'pinned.example: 198.51.100.1',
    '"*.wild.example": 198.51.100.80'
  ]);
  assert.equal(parsed.counts.hosts, 4);
  assert.match(pkg.moduleCountsLine(parsed.counts), /Host 4/);
  assert.deepEqual(parse('#!name=X\n[Rule]\nDOMAIN,a,REJECT\n').hosts, []);

  // Duplicate domain: first wins and the line is reported.
  const dup = pkg.parseModuleText('#!name=X\n[Host]\na.example = 1.1.1.1\na.example = 2.2.2.2\n');
  assert.equal(dup.ok, true, dup.error);
  assert.deepEqual(dup.hosts, ['a.example: 1.1.1.1']);
  assert.equal(dup.warnings.length, 1);
  assert.match(dup.warnings[0], /Host.*重复/);

  // Unsupported forms are warnings, not import failures.
  const unsupported = pkg.parseModuleText([
    '#!name=X', '[Host]', 'server.example = server:proxy', 'not-an-entry', 'bad.example = not a host!', ''
  ].join('\n'));
  assert.equal(unsupported.ok, true, unsupported.error);
  assert.deepEqual(unsupported.hosts, []);
  assert.equal(unsupported.warnings.length, 3);
  assert.equal(unsupported.counts.otherLines, 3);
});

test('injects [Host] entries as marked YAML lists without overwriting the user', () => {
  const sources = [{ moduleId: 'moda', enabled: true, lines: parse(MODULE_A).hosts }];
  const merged = hosts.syncModuleHosts(BASE_CONFIG, sources);
  assert.equal(merged.ok, true, merged.error);
  assert.equal(merged.changed, true);
  const text = merged.text;
  assert.match(text, /^ {2}probe\.example: # module-hosts:moda\n {4}- 198\.51\.100\.77$/m);
  assert.match(text, /^ {2}multi\.example: # module-hosts:moda\n {4}- 198\.51\.100\.78\n {4}- 198\.51\.100\.79$/m);
  assert.match(text, /^ {2}"\*\.wild\.example": # module-hosts:moda\n {4}- 198\.51\.100\.80$/m);
  // A mapping the user already declared is never touched.
  assert.match(text, /^ {2}pinned\.example: 203\.0\.113\.9$/m);
  assert.ok(merged.skipped.some((s) => /pinned\.example/.test(s) && /未覆盖/.test(s)));
  assert.equal(merged.added.length, 3);

  const again = hosts.syncModuleHosts(text, sources);
  assert.equal(again.ok, true, again.error);
  assert.equal(again.changed, false);
  assert.equal(again.text, text);

  const off = hosts.syncModuleHosts(text, [{ moduleId: 'moda', enabled: false, lines: parse(MODULE_A).hosts }]);
  assert.equal(off.ok, true, off.error);
  assert.equal(off.text, BASE_CONFIG);
  assert.equal(off.removed.length, 3);
  assert.ok(off.removed.includes('multi.example: 198.51.100.78, 198.51.100.79'));

  const none = hosts.syncModuleHosts(text, []);
  assert.equal(none.text, BASE_CONFIG);
  assert.equal(none.changed, true);
});

test('creates a hosts mapping when the configuration has none', () => {
  const noHosts = 'mode: rule\nrules:\n  - MATCH,DIRECT\n';
  const source = { moduleId: 'moda', enabled: true, lines: parse(MODULE_A).hosts };
  const merged = hosts.syncModuleHosts(noHosts, [source]);
  assert.equal(merged.ok, true, merged.error);
  assert.match(merged.text, /^hosts:$/m);
  assert.match(merged.text, /^ {2}probe\.example: # module-hosts:moda$/m);
  const back = hosts.syncModuleHosts(merged.text, []);
  assert.equal(back.ok, true, back.error);
  assert.doesNotMatch(back.text, /module-hosts/);
  assert.match(back.text, /- MATCH,DIRECT/);
});

test('refuses an inline hosts mapping and keeps the input text', () => {
  const inline = 'mode: rule\nhosts: {a.example: 1.1.1.1}\nrules:\n  - MATCH,DIRECT\n';
  const refused = hosts.syncModuleHosts(inline, [{ moduleId: 'moda', enabled: true, lines: parse(MODULE_A).hosts }]);
  assert.equal(refused.ok, false);
  assert.match(refused.error, /内联/);
  assert.equal(refused.text, inline);
  assert.equal(refused.changed, false);

  const indented = 'mode: rule\nrules:\n  - MATCH,DIRECT\n  hosts:\n';
  const denied = hosts.syncModuleHosts(indented, [{ moduleId: 'moda', enabled: true, lines: parse(MODULE_A).hosts }]);
  assert.equal(denied.ok, false);
  assert.match(denied.error, /顶层/);

  const tabs = 'mode: rule\nhosts:\n\ta.example: 1.1.1.1\n';
  const tabbed = hosts.syncModuleHosts(tabs, [{ moduleId: 'moda', enabled: true, lines: parse(MODULE_A).hosts }]);
  assert.equal(tabbed.ok, false);
  assert.match(tabbed.error, /制表符/);
});

test('applyModuleRules merges [Rule] and [Host] in one candidate and reverts on disable', () => {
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
      assert.equal(first.hostsAdded.length, 2, JSON.stringify(first.hostsAdded));
      assert.equal(first.hostsSkipped.length, 0);
      assert.match(seen[0], /# module-hosts:/);
      assert.match(seen[0], /- 198\.51\.100\.77/);
      assert.match(apply.describeModuleRuleApply(first), /Host 新增 2 项/);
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

test('stored header persists the Host count and the row line shows it', () => {
  const modules = moduleFiles([{ raw: MIXED, enabled: true }]);
  const text = modules.files[`${MODULES}/${modules.ids[0]}.mod`];
  const saved = store.parseStoredModule(text);
  assert.ok(saved);
  assert.equal(saved.counts.hosts, 2);
  assert.equal(saved.counts.rules, 1);
  const rows = store.buildModuleRows(store.loadModules(modules.io, MODULES));
  assert.match(rows[0].detail, /Host 2/);
});
