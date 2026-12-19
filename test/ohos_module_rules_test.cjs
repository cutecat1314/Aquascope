const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();
const mod = f.load('ModuleRules', path.join(ROOT, 'mihomo/app/ets/data'));

const BASE_CONFIG = [
  'mixed-port: 7890',
  'mode: rule',
  'rules:',
  '  - DOMAIN-SUFFIX,user.example,DIRECT',
  '  - MATCH,DIRECT',
  ''
].join('\n');

const MODULE_TEXT = [
  '#!name=AdBlock',
  '#!version=1.0.0',
  '[Rule]',
  'DOMAIN-SUFFIX,ads.example,REJECT',
  'USER-AGENT,SomeBot,REJECT',
  '[MITM]',
  'hostname = %APPEND% ads.example',
  ''
].join('\n');

test('accepts a plain rule and keeps params', () => {
  const plain = mod.normalizeModuleRule('  DOMAIN-SUFFIX,ads.example,REJECT  ');
  assert.equal(plain.ok, true, plain.reason);
  assert.equal(plain.line, 'DOMAIN-SUFFIX,ads.example,REJECT');
  assert.equal(plain.translated, false);

  const withParams = mod.normalizeModuleRule('IP-CIDR,1.1.1.1/32,DIRECT,no-resolve');
  assert.equal(withParams.ok, true, withParams.reason);
  assert.equal(withParams.line, 'IP-CIDR,1.1.1.1/32,DIRECT,no-resolve');
});

test('translates Surge-only spellings and reports it', () => {
  const src = mod.normalizeModuleRule('SRC-IP,192.168.1.0/24,DIRECT');
  assert.equal(src.ok, true, src.reason);
  assert.equal(src.line, 'SRC-IP-CIDR,192.168.1.0/24,DIRECT');
  assert.equal(src.translated, true);

  const port = mod.normalizeModuleRule('DEST-PORT,443,REJECT');
  assert.equal(port.line, 'DST-PORT,443,REJECT');
  assert.equal(port.translated, true);

  const tiny = mod.normalizeModuleRule('DOMAIN,ads.example,REJECT-TINYGIF');
  assert.equal(tiny.line, 'DOMAIN,ads.example,REJECT');
  assert.equal(tiny.translated, true);

  const lower = mod.normalizeModuleRule('DOMAIN,ads.example,direct');
  assert.equal(lower.line, 'DOMAIN,ads.example,DIRECT');
  assert.equal(lower.translated, true);

  const group = mod.normalizeModuleRule('DOMAIN,ads.example,Hong Kong 01');
  assert.equal(group.ok, true, group.reason);
  assert.equal(group.line, 'DOMAIN,ads.example,Hong Kong 01');
  assert.equal(group.translated, false);
});

test('keeps a comma payload of a logical rule intact', () => {
  const logical = mod.normalizeModuleRule('AND,((DOMAIN,a.com),(DST-PORT,80)),REJECT');
  assert.equal(logical.ok, true, logical.reason);
  assert.equal(logical.line, 'AND,((DOMAIN,a.com),(DST-PORT,80)),REJECT');
});

test('rejects what the kernel or the merge cannot take', () => {
  assert.equal(mod.normalizeModuleRule('').ok, false);
  assert.match(mod.normalizeModuleRule('   ').reason, /空规则/);
  assert.match(mod.normalizeModuleRule('DOMAIN,ads.example').reason, /字段不足/);
  assert.match(mod.normalizeModuleRule('MATCH,DIRECT').reason, /兜底/);
  assert.match(mod.normalizeModuleRule('FINAL,DIRECT').reason, /兜底/);
  assert.match(mod.normalizeModuleRule('USER-AGENT,SomeBot,REJECT').reason, /不支持的规则类型 USER-AGENT/);
  assert.match(mod.normalizeModuleRule('DOMAIN-SET,ads,REJECT').reason, /不支持的规则类型 DOMAIN-SET/);
  assert.match(mod.normalizeModuleRule('DOMAIN,,REJECT').reason, /缺少载荷/);
  assert.match(mod.normalizeModuleRule('DOMAIN,ads.example,').reason, /缺少策略/);
  assert.match(mod.normalizeModuleRule('DOMAIN,a,REJECT\nDOMAIN,b,REJECT').reason, /跨行/);
});

test('reads the [Rule] section of a module body', () => {
  assert.deepEqual(mod.moduleRuleLines(MODULE_TEXT), [
    'DOMAIN-SUFFIX,ads.example,REJECT',
    'USER-AGENT,SomeBot,REJECT'
  ]);
  assert.deepEqual(mod.moduleRuleLines('not a module'), []);
});

test('inserts module rules before the catch-all and marks them', () => {
  const merged = mod.mergeModuleRules(BASE_CONFIG, [
    { moduleId: 'ab12cd34', line: 'DOMAIN-SUFFIX,ads.example,REJECT' },
    { moduleId: 'ab12cd34', line: 'USER-AGENT,SomeBot,REJECT' }
  ]);
  assert.equal(merged.ok, true, merged.error);
  assert.equal(merged.changed, true);
  assert.deepEqual(merged.added, ['DOMAIN-SUFFIX,ads.example,REJECT']);
  assert.equal(merged.skipped.length, 1);
  assert.match(merged.skipped[0], /不支持的规则类型 USER-AGENT/);

  const lines = merged.text.split('\n');
  const ruleLines = lines.filter((line) => line.trim().startsWith('- '));
  assert.equal(ruleLines.length, 3);
  assert.equal(ruleLines[0].trim(), '- DOMAIN-SUFFIX,user.example,DIRECT');
  assert.equal(ruleLines[1].trim(), "- 'DOMAIN-SUFFIX,ads.example,REJECT' # module:ab12cd34");
  assert.equal(ruleLines[2].trim(), '- MATCH,DIRECT');
  assert.ok(merged.text.endsWith('\n'));
  assert.equal(mod.countModuleRules(merged.text, 'ab12cd34'), 1);
  assert.equal(mod.countModuleRules(merged.text, 'other'), 0);
});

test('is idempotent and does not duplicate a user rule', () => {
  const first = mod.mergeModuleRules(BASE_CONFIG, [
    { moduleId: 'ab12cd34', line: 'DOMAIN-SUFFIX,ads.example,REJECT' }
  ]);
  const second = mod.mergeModuleRules(first.text, [
    { moduleId: 'ab12cd34', line: 'DOMAIN-SUFFIX,ads.example,REJECT' }
  ]);
  assert.equal(second.changed, false);
  assert.equal(second.text, first.text);
  assert.match(second.skipped[0], /已存在/);

  const duplicate = mod.mergeModuleRules(BASE_CONFIG, [
    { moduleId: 'ab12cd34', line: 'DOMAIN-SUFFIX,user.example,DIRECT' }
  ]);
  assert.equal(duplicate.changed, false);
  assert.equal(duplicate.text, BASE_CONFIG);
  assert.equal(mod.countModuleRules(duplicate.text, 'ab12cd34'), 0);
});

test('appends a rules block when the configuration has none', () => {
  const config = 'mixed-port: 7890\nmode: rule\n';
  const merged = mod.mergeModuleRules(config, [
    { moduleId: 'm1', line: 'DOMAIN-SUFFIX,ads.example,REJECT' }
  ]);
  assert.equal(merged.ok, true, merged.error);
  assert.equal(merged.changed, true);
  assert.match(merged.text, /rules:\n {2}- 'DOMAIN-SUFFIX,ads\.example,REJECT' # module:m1\n$/);
  assert.equal(mod.countModuleRules(merged.text, 'm1'), 1);

  const again = mod.mergeModuleRules(merged.text, [
    { moduleId: 'm1', line: 'DOMAIN-SUFFIX,ads.example,REJECT' }
  ]);
  assert.equal(again.changed, false);
});

test('refuses to rewrite an inline rules value', () => {
  const inline = 'mode: rule\nrules: [MATCH,DIRECT]\n';
  const merged = mod.mergeModuleRules(inline, [
    { moduleId: 'm1', line: 'DOMAIN-SUFFIX,ads.example,REJECT' }
  ]);
  assert.equal(merged.ok, false);
  assert.match(merged.error, /内联/);
  assert.equal(merged.text, inline);
  assert.equal(merged.changed, false);
});

test('quotes payloads that YAML would otherwise misread', () => {
  const merged = mod.mergeModuleRules(BASE_CONFIG, [
    { moduleId: 'm1', line: 'DOMAIN-REGEX,^ad: x#y,REJECT' },
    { moduleId: 'm1', line: "DOMAIN-KEYWORD,it's,REJECT" }
  ]);
  assert.equal(merged.ok, true, merged.error);
  assert.deepEqual(merged.added, ['DOMAIN-REGEX,^ad: x#y,REJECT', "DOMAIN-KEYWORD,it's,REJECT"]);
  assert.match(merged.text, /- 'DOMAIN-REGEX,\^ad: x#y,REJECT' # module:m1/);
  assert.match(merged.text, /- 'DOMAIN-KEYWORD,it''s,REJECT' # module:m1/);

  const removed = mod.removeModuleRules(merged.text, 'm1');
  assert.equal(removed.changed, true);
  assert.deepEqual(removed.removed, ['DOMAIN-REGEX,^ad: x#y,REJECT', "DOMAIN-KEYWORD,it's,REJECT"]);
});

test('removes only the lines of the given module', () => {
  const first = mod.mergeModuleRules(BASE_CONFIG, [
    { moduleId: 'm1', line: 'DOMAIN-SUFFIX,a.example,REJECT' },
    { moduleId: 'm2', line: 'DOMAIN-SUFFIX,b.example,REJECT' }
  ]);
  assert.equal(mod.countModuleRules(first.text, 'm1'), 1);
  assert.equal(mod.countModuleRules(first.text, 'm2'), 1);

  const removed = mod.removeModuleRules(first.text, 'm1');
  assert.equal(removed.changed, true);
  assert.deepEqual(removed.removed, ['DOMAIN-SUFFIX,a.example,REJECT']);
  assert.equal(mod.countModuleRules(removed.text, 'm1'), 0);
  assert.equal(mod.countModuleRules(removed.text, 'm2'), 1);
  assert.match(removed.text, /- DOMAIN-SUFFIX,user\.example,DIRECT/);
  assert.match(removed.text, /- MATCH,DIRECT/);

  const unknown = mod.removeModuleRules(removed.text, 'nope');
  assert.equal(unknown.changed, false);
  assert.equal(unknown.text, removed.text);
  assert.equal(mod.removeModuleRules(removed.text, '').changed, false);
});

test('rejects a rule whose module id is unusable', () => {
  const merged = mod.mergeModuleRules(BASE_CONFIG, [
    { moduleId: '///', line: 'DOMAIN-SUFFIX,ads.example,REJECT' }
  ]);
  assert.equal(merged.changed, false);
  assert.equal(merged.text, BASE_CONFIG);
  assert.match(merged.skipped[0], /模块 id 无效/);
});

test('module rule inputs can be built from stored modules', () => {
  const lines = mod.moduleRuleLines(MODULE_TEXT);
  const inputs = lines.map((line) => ({ moduleId: 'ab12cd34', line }));
  const merged = mod.mergeModuleRules(BASE_CONFIG, inputs);
  assert.equal(merged.ok, true, merged.error);
  assert.equal(merged.added.length, 1);
  assert.equal(mod.countModuleRules(merged.text, 'ab12cd34'), 1);
});
