const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const DATA = path.join(ROOT, 'mihomo/app/ets/data');
const f = fixture();
const sync = f.load('ModuleRuleSync', DATA);
const apply = f.load('ModuleRuleApply', DATA);
const store = f.load('ModuleStore', DATA);

const HOME = '/data/mihomo';
const MAIN = 'config.min.yaml';
const MODULES = '/data/mihomo/modules';

const BASE_CONFIG = [
  'mixed-port: 7890',
  'mode: rule',
  'rules:',
  '  - DOMAIN-SUFFIX,user.example,DIRECT',
  '  - MATCH,DIRECT',
  ''
].join('\n');

const MODULE_A = [
  '#!name=AdBlock',
  '#!version=1.0.0',
  '[Rule]',
  'DOMAIN-SUFFIX,a.example,REJECT',
  'DOMAIN-SUFFIX,b.example,DIRECT',
  ''
].join('\n');

const MODULE_B = [
  '#!name=Ports',
  '#!version=2.0.0',
  '[Rule]',
  'DEST-PORT,443,REJECT',
  'USER-AGENT,SomeBot,REJECT',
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

function moduleIdsOf(io) {
  return store.readModuleIndex(io, MODULES);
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

test('reads module ids from the configuration in document order', () => {
  const merged = f.load('ModuleRules', DATA).mergeModuleRules(BASE_CONFIG, [
    { moduleId: 'm1', line: 'DOMAIN-SUFFIX,a.example,REJECT' },
    { moduleId: 'm2', line: 'DOMAIN-SUFFIX,b.example,REJECT' }
  ]);
  assert.equal(merged.ok, true, merged.error);
  assert.deepEqual(sync.moduleIdsInConfig(merged.text), ['m1', 'm2']);
  assert.deepEqual(sync.moduleIdsInConfig(BASE_CONFIG), []);
  assert.deepEqual(sync.moduleIdsInConfig('rules:\n  - MATCH,DIRECT # not a marker\n'), []);
});

test('collects the rules of enabled modules only, in store order', () => {
  const inputs = sync.moduleRuleInputs([
    { moduleId: 'm1', enabled: true, raw: MODULE_A },
    { moduleId: 'm2', enabled: false, raw: MODULE_B },
    { moduleId: 'm3', enabled: true, raw: MODULE_B }
  ]);
  assert.deepEqual(inputs, [
    { moduleId: 'm1', line: 'DOMAIN-SUFFIX,a.example,REJECT' },
    { moduleId: 'm1', line: 'DOMAIN-SUFFIX,b.example,DIRECT' },
    { moduleId: 'm3', line: 'DEST-PORT,443,REJECT' },
    { moduleId: 'm3', line: 'USER-AGENT,SomeBot,REJECT' }
  ]);
});

test('sync leaves a configuration without module rules untouched', () => {
  const result = sync.syncModuleRules(BASE_CONFIG, []);
  assert.equal(result.ok, true, result.error);
  assert.equal(result.changed, false);
  assert.equal(result.text, BASE_CONFIG);
  assert.deepEqual(result.added, []);
  assert.deepEqual(result.removed, []);
});

test('sync merges enabled modules and keeps the user rules first', () => {
  const result = sync.syncModuleRules(BASE_CONFIG, [
    { moduleId: 'm1', enabled: true, raw: MODULE_A },
    { moduleId: 'm2', enabled: false, raw: MODULE_B }
  ]);
  assert.equal(result.ok, true, result.error);
  assert.equal(result.changed, true);
  assert.deepEqual(result.added, [
    'DOMAIN-SUFFIX,a.example,REJECT',
    'DOMAIN-SUFFIX,b.example,DIRECT'
  ]);
  assert.equal(result.skipped.length, 0);
  const rules = result.text.split('\n').filter((line) => line.trim().startsWith('- '));
  assert.deepEqual(rules.map((line) => line.trim()), [
    '- DOMAIN-SUFFIX,user.example,DIRECT',
    "- 'DOMAIN-SUFFIX,a.example,REJECT' # module:m1",
    "- 'DOMAIN-SUFFIX,b.example,DIRECT' # module:m1",
    '- MATCH,DIRECT'
  ]);
});

test('sync reports an unsupported module rule instead of dropping it silently', () => {
  const result = sync.syncModuleRules(BASE_CONFIG, [
    { moduleId: 'm2', enabled: true, raw: MODULE_B }
  ]);
  assert.equal(result.ok, true, result.error);
  assert.deepEqual(result.added, ['DST-PORT,443,REJECT']);
  assert.equal(result.skipped.length, 1);
  assert.match(result.skipped[0], /不支持的规则类型 USER-AGENT/);
  assert.match(result.text, /'DST-PORT,443,REJECT' # module:m2/);
});

test('sync is idempotent and reports no change on the second run', () => {
  const sources = [{ moduleId: 'm1', enabled: true, raw: MODULE_A }];
  const first = sync.syncModuleRules(BASE_CONFIG, sources);
  assert.equal(first.changed, true);
  const second = sync.syncModuleRules(first.text, sources);
  assert.equal(second.ok, true, second.error);
  assert.equal(second.changed, false);
  assert.equal(second.text, first.text);
  assert.deepEqual(second.added, first.added);
});

test('sync drops the rules of a disabled or deleted module', () => {
  const first = sync.syncModuleRules(BASE_CONFIG, [
    { moduleId: 'm1', enabled: true, raw: MODULE_A },
    { moduleId: 'm2', enabled: true, raw: MODULE_B }
  ]);
  assert.equal(first.changed, true);

  const disabled = sync.syncModuleRules(first.text, [
    { moduleId: 'm1', enabled: true, raw: MODULE_A },
    { moduleId: 'm2', enabled: false, raw: MODULE_B }
  ]);
  assert.equal(disabled.changed, true);
  assert.deepEqual(disabled.removed, ['DST-PORT,443,REJECT']);
  assert.equal(disabled.text.indexOf('# module:m2'), -1);
  assert.notEqual(disabled.text.indexOf('# module:m1'), -1);

  const deleted = sync.syncModuleRules(disabled.text, []);
  assert.equal(deleted.changed, true);
  assert.deepEqual(deleted.removed, [
    'DOMAIN-SUFFIX,a.example,REJECT',
    'DOMAIN-SUFFIX,b.example,DIRECT'
  ]);
  assert.equal(deleted.text, BASE_CONFIG);
});

test('sync refuses an inline rules value and returns the input', () => {
  const inline = 'mode: rule\nrules: [MATCH,DIRECT]\n';
  const result = sync.syncModuleRules(inline, [{ moduleId: 'm1', enabled: true, raw: MODULE_A }]);
  assert.equal(result.ok, false);
  assert.match(result.error, /内联/);
  assert.equal(result.text, inline);
  assert.equal(result.changed, false);
});

test('apply reports a missing kernel configuration without calling the kernel', () => {
  const modules = moduleFiles([{ raw: MODULE_A, enabled: true }]);
  const config = {};
  let calls = 0;
  return apply.applyModuleRules(modules.io, MODULES, memoryReloadIo(config), HOME, MAIN, async () => {
    calls++;
    return { ok: true, status: 204, error: '' };
  }).then((result) => {
    assert.equal(result.ok, false);
    assert.match(result.error, /未找到内核配置文件/);
    assert.equal(result.changed, false);
    assert.equal(calls, 0);
  });
});

test('apply does not reload when the configuration already matches', () => {
  const modules = moduleFiles([{ raw: MODULE_A, enabled: true }]);
  const config = { [`${HOME}/${MAIN}`]: BASE_CONFIG };
  let calls = 0;
  const reload = async () => { calls++; return { ok: true, status: 204, error: '' }; };
  return apply.applyModuleRules(modules.io, MODULES, memoryReloadIo(config), HOME, MAIN, reload)
    .then((first) => {
      assert.equal(first.ok, true, first.error);
      assert.equal(first.changed, true);
      assert.equal(first.promoted, true);
      assert.equal(calls, 1);
      assert.equal(Object.hasOwn(config, `${HOME}/config.candidate.yaml`), false);
      assert.equal(config[`${HOME}/config.previous.yaml`], BASE_CONFIG);
      assert.match(config[`${HOME}/${MAIN}`], /'DOMAIN-SUFFIX,a\.example,REJECT' # module:/);
      return apply.applyModuleRules(modules.io, MODULES, memoryReloadIo(config), HOME, MAIN, reload);
    })
    .then((second) => {
      assert.equal(second.ok, true, second.error);
      assert.equal(second.changed, false);
      assert.equal(calls, 1);
    });
});

test('apply writes the candidate, reloads it and promotes only on success', () => {
  const modules = moduleFiles([{ raw: MODULE_A, enabled: true }]);
  const config = { [`${HOME}/${MAIN}`]: BASE_CONFIG };
  const seen = [];
  const reload = async (candidate) => {
    seen.push(candidate);
    assert.equal(Object.hasOwn(config, candidate), true);
    assert.match(config[candidate], /# module:/);
    return { ok: true, status: 204, error: '' };
  };
  return apply.applyModuleRules(modules.io, MODULES, memoryReloadIo(config), HOME, MAIN, reload)
    .then((result) => {
      assert.equal(result.ok, true, result.error);
      assert.deepEqual(seen, [`${HOME}/config.candidate.yaml`]);
      assert.equal(result.added.length, 2);
      assert.equal(result.promoted, true);
    });
});

test('apply keeps the main configuration when the kernel rejects the candidate', () => {
  const modules = moduleFiles([{ raw: MODULE_A, enabled: true }]);
  const config = { [`${HOME}/${MAIN}`]: BASE_CONFIG };
  const reload = async () => ({ ok: false, status: 400, error: 'unsupported rule type' });
  return apply.applyModuleRules(modules.io, MODULES, memoryReloadIo(config), HOME, MAIN, reload)
    .then((result) => {
      assert.equal(result.ok, false);
      assert.equal(result.status, 400);
      assert.equal(result.promoted, false);
      assert.equal(result.changed, true);
      assert.equal(config[`${HOME}/${MAIN}`], BASE_CONFIG);
      assert.equal(Object.hasOwn(config, `${HOME}/config.candidate.yaml`), false);
      assert.equal(Object.hasOwn(config, `${HOME}/config.previous.yaml`), false);
      assert.match(apply.describeModuleRuleApply(result), /未生效.*HTTP 400/);
    });
});

test('apply survives a reload that throws', () => {
  const modules = moduleFiles([{ raw: MODULE_A, enabled: true }]);
  const config = { [`${HOME}/${MAIN}`]: BASE_CONFIG };
  const reload = async () => { throw new Error('controller unreachable'); };
  return apply.applyModuleRules(modules.io, MODULES, memoryReloadIo(config), HOME, MAIN, reload)
    .then((result) => {
      assert.equal(result.ok, false);
      assert.match(result.error, /controller unreachable/);
      assert.equal(config[`${HOME}/${MAIN}`], BASE_CONFIG);
      assert.equal(Object.hasOwn(config, `${HOME}/config.candidate.yaml`), false);
    });
});

test('apply follows the enabled flag of a stored module', () => {
  const modules = moduleFiles([{ raw: MODULE_A, enabled: false }]);
  const config = { [`${HOME}/${MAIN}`]: BASE_CONFIG };
  let calls = 0;
  const reload = async () => { calls++; return { ok: true, status: 204, error: '' }; };
  return apply.applyModuleRules(modules.io, MODULES, memoryReloadIo(config), HOME, MAIN, reload)
    .then((disabled) => {
      assert.equal(disabled.ok, true, disabled.error);
      assert.equal(disabled.changed, false);
      assert.equal(calls, 0);
      const id = moduleIdsOf(modules.io)[0];
      assert.equal(store.setModuleEnabled(modules.io, MODULES, id, true), true);
      return apply.applyModuleRules(modules.io, MODULES, memoryReloadIo(config), HOME, MAIN, reload);
    })
    .then((enabled) => {
      assert.equal(enabled.ok, true, enabled.error);
      assert.equal(enabled.changed, true);
      assert.equal(enabled.added.length, 2);
      assert.equal(calls, 1);
      assert.match(apply.describeModuleRuleApply(enabled), /新增 2 条/);
      assert.equal(apply.describeModuleRuleApply({ ok: true, status: 0, error: '', changed: false,
        added: [], skipped: [], removed: [], promoted: false }), '模块配置无变化');
    });
});

const RUNTIME_CONFIG = [
  'mixed-port: 7890',
  'mode: rule',
  'secret: "__SECRET__"',
  'tun:',
  '  enable: true',
  '  file-descriptor: __TUN_FD__',
  'rules:',
  '  - MATCH,DIRECT',
  ''
].join('\n');

test('apply needs a renderer for a config that still holds runtime placeholders', () => {
  const modules = moduleFiles([{ raw: MODULE_A, enabled: true }]);
  const config = { [`${HOME}/${MAIN}`]: RUNTIME_CONFIG };
  const seen = [];
  const reload = async (candidate) => {
    seen.push(config[candidate]);
    return { ok: true, status: 204, error: '' };
  };
  return apply.applyModuleRules(modules.io, MODULES, memoryReloadIo(config), HOME, MAIN, reload)
    .then((refused) => {
      // Without a renderer the candidate would reach the kernel with __TUN_FD__,
      // which the kernel answers with 400; nothing may be written or reloaded.
      assert.equal(refused.ok, false);
      assert.equal(refused.status, 0);
      assert.match(refused.error, /占位符/);
      assert.equal(seen.length, 0);
      assert.equal(Object.hasOwn(config, `${HOME}/config.candidate.yaml`), false);
      assert.equal(config[`${HOME}/${MAIN}`], RUNTIME_CONFIG);
      return apply.applyModuleRules(modules.io, MODULES, memoryReloadIo(config), HOME, MAIN, reload,
        { render: text => text.replaceAll('__SECRET__', 's3cret').replaceAll('__TUN_FD__', '42') });
    })
    .then((rendered) => {
      assert.equal(rendered.ok, true, rendered.error);
      assert.equal(rendered.promoted, true);
      assert.equal(seen.length, 1);
      // The kernel saw a rendered candidate...
      assert.doesNotMatch(seen[0], /__SECRET__|__TUN_FD__/);
      assert.match(seen[0], /file-descriptor: 42/);
      assert.match(seen[0], /# module:/);
      // ...while the persisted files keep the placeholders for the next start.
      assert.match(config[`${HOME}/${MAIN}`], /__TUN_FD__/);
      assert.match(config[`${HOME}/${MAIN}`], /# module:/);
      assert.equal(config[`${HOME}/config.previous.yaml`], RUNTIME_CONFIG);
      assert.equal(Object.hasOwn(config, `${HOME}/config.candidate.yaml`), false);
    });
});
