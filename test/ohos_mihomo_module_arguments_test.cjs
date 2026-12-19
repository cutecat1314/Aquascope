const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const DATA = path.join(ROOT, 'mihomo/app/ets/data');
const f = fixture();
const pkg = f.load('ModulePackage', DATA);
const args = f.load('ModuleArguments', DATA);
const store = f.load('ModuleStore', DATA);
const hooks = f.load('MitmHooks', DATA);

const MODULES = '/data/mihomo/modules';
const FILES_DIR = '/data/files';

const WITH_ARGS = [
  '#!name=ArgsDemo',
  '#!version=1.0.0',
  '[Argument]',
  'city = input, "Shanghai", desc=城市',
  'delay = input, 300, type=number',
  'verbose = switch, true',
  'mode = select, fast, fast|slow, desc=模式',
  '[Rule]',
  'DOMAIN-SUFFIX,ads.example,REJECT',
  ''
].join('\n');

const WITH_SCRIPT = [
  '#!name=ScriptArgs',
  '#!version=1.0.0',
  '[Argument]',
  'city = input, "Shanghai"',
  'mode = select, fast, fast|slow',
  '[Script]',
  'http-request https://api.example.com/* script-path=scripts/req.js requires-body=1',
  ''
].join('\n');

function memoryIo(files) {
  return {
    readText: (p) => (Object.hasOwn(files, p) ? files[p] : null),
    writeText: (p, text) => { files[p] = text; },
    remove: (p) => { delete files[p]; }
  };
}

function fakeScriptIo(files) {
  return {
    readText(p) {
      if (Object.prototype.hasOwnProperty.call(files, p)) {
        return { ok: true, text: files[p], reason: '' };
      }
      return { ok: false, text: '', reason: 'missing' };
    }
  };
}

function declared() {
  const parsed = pkg.parseModuleText(WITH_ARGS);
  assert.equal(parsed.ok, true, parsed.error);
  return parsed.arguments;
}

test('parses [Argument] into typed declarations and counts them', () => {
  const parsed = pkg.parseModuleText(WITH_ARGS);
  assert.equal(parsed.ok, true, parsed.error);
  assert.equal(parsed.counts.arguments, 4);
  assert.deepEqual(parsed.arguments.map((a) => a.key), ['city', 'delay', 'verbose', 'mode']);
  assert.deepEqual(parsed.arguments[0], {
    key: 'city', kind: 'input', type: 'string', defaultValue: 'Shanghai', options: [], desc: '城市'
  });
  assert.equal(parsed.arguments[1].type, 'number');
  assert.equal(parsed.arguments[1].defaultValue, '300');
  assert.equal(parsed.arguments[2].kind, 'switch');
  assert.equal(parsed.arguments[2].type, 'boolean');
  assert.equal(parsed.arguments[2].defaultValue, 'true');
  assert.equal(parsed.arguments[3].kind, 'select');
  assert.deepEqual(parsed.arguments[3].options, ['fast', 'slow']);
  assert.equal(parsed.arguments[3].desc, '模式');
  assert.equal(parsed.warnings.length, 0);
  assert.match(pkg.moduleCountsLine(parsed.counts), /参数 4/);
  assert.deepEqual(pkg.parseModuleText('#!name=X\n[Rule]\nDOMAIN,a,REJECT\n').arguments, []);
  assert.doesNotMatch(pkg.moduleCountsLine(pkg.parseModuleText('#!name=X\n').counts), /参数/);
});

test('reports malformed [Argument] lines without failing the import', () => {
  const bad = pkg.parseModuleText([
    '#!name=Bad',
    '[Argument]',
    'no-equals-line',
    'city = input, "x"',
    'city = input, "y"',
    'pick = select, missing, a|b',
    'num = input, abc, type=number',
    'flag = switch, maybe',
    '9bad = input, 1',
    ''
  ].join('\n'));
  assert.equal(bad.ok, true, bad.error);
  assert.deepEqual(bad.arguments.map((a) => a.key), ['city']);
  assert.equal(bad.counts.arguments, 1);
  // 5 unreadable lines + 1 duplicate key; only unreadable lines count as unsupported.
  assert.equal(bad.warnings.length, 6);
  assert.equal(bad.counts.otherLines, 5);
  assert.equal(pkg.parseModuleArgumentLine('no-equals-line'), null);
  assert.match(pkg.describeModuleArgumentLineError('pick = select, missing, a|b'), /不在选项内/);
  assert.match(pkg.describeModuleArgumentLineError('flag = switch, maybe'), /true 或 false/);
  assert.match(pkg.describeModuleArgumentLineError('num = input, abc, type=number'), /数字/);
  assert.match(pkg.describeModuleArgumentLineError('9bad = input, 1'), /键名/);
  assert.equal(pkg.parseModuleArgumentLine('mode = select, , a|b')?.defaultValue, 'a');
});

test('keeps quoted commas inside one [Argument] field', () => {
  assert.deepEqual(pkg.splitArgumentFields('input, "a, b", desc="x, y"'), ['input', '"a, b"', 'desc="x, y"']);
  const arg = pkg.parseModuleArgumentLine('greeting = input, "hello, world"');
  assert.equal(arg?.defaultValue, 'hello, world');
  assert.equal(pkg.isModuleArgumentNumber(' -12.5 '), true);
  assert.equal(pkg.isModuleArgumentNumber('12px'), false);
});

test('an omitted or empty default resolves to the kind own fallback', () => {
  assert.equal(pkg.parseModuleArgumentLine('mode = select, , a|b')?.defaultValue, 'a');
  assert.equal(pkg.parseModuleArgumentLine('mode = select, a, a|b,')?.defaultValue, 'a');
  assert.equal(pkg.parseModuleArgumentLine('flag = switch, , desc="x"')?.defaultValue, 'false');
  assert.equal(pkg.parseModuleArgumentLine('flag = switch')?.defaultValue, 'false');
  assert.equal(pkg.parseModuleArgumentLine('count = input, type=number')?.defaultValue, '0');
  assert.equal(pkg.parseModuleArgumentLine('count = input, , type=number')?.defaultValue, '0');
  assert.equal(pkg.parseModuleArgumentLine('name = input, , desc="x"')?.defaultValue, '');
  assert.equal(pkg.parseModuleArgumentLine('ok = input, , type=boolean')?.defaultValue, 'false');
  // A default that is written but invalid is still refused.
  assert.equal(pkg.parseModuleArgumentLine('count = input, , 5, type=number'), null);
  assert.match(pkg.describeModuleArgumentLineError('count = input, 5x, type=number'), /数字/);
 });

test('normalizes and validates a value against its declaration', () => {
  const [city, delay, verbose, mode] = declared();
  assert.equal(args.normalizeArgumentValue(city, 'Beijing'), 'Beijing');
  assert.equal(args.normalizeArgumentValue(delay, ' 42 '), '42');
  assert.equal(args.normalizeArgumentValue(delay, '4x'), null);
  assert.equal(args.normalizeArgumentValue(verbose, 'TRUE'), 'true');
  assert.equal(args.normalizeArgumentValue(verbose, 'yes'), null);
  assert.equal(args.normalizeArgumentValue(mode, 'slow'), 'slow');
  assert.equal(args.normalizeArgumentValue(mode, 'turbo'), null);
  assert.equal(args.normalizeArgumentValue(city, 'x'.repeat(args.ARGUMENT_MAX_VALUE_LENGTH + 1)), null);
  assert.equal(args.validateArgumentValue(city, 'anything'), '');
  assert.equal(args.validateArgumentValue(delay, 'abc'), '必须是数字');
  assert.match(args.validateArgumentValue(mode, 'turbo'), /不在选项内/);
  assert.match(args.validateArgumentValue(verbose, 'yes'), /true 或 false/);
  assert.match(args.validateArgumentValue(city, 'x'.repeat(args.ARGUMENT_MAX_VALUE_LENGTH + 1)), /上限/);
});

test('declared + stored values keep only declared keys and fall back on bad values', () => {
  const list = declared();
  assert.deepEqual(args.defaultArgumentValues(list), {
    city: 'Shanghai', delay: '300', verbose: 'true', mode: 'fast'
  });
  const normalized = args.normalizeArgumentValues(list, {
    city: 'Shenzhen', delay: 'oops', verbose: 'true', mode: 'fast', ghost: 'x'
  });
  assert.deepEqual(normalized.values, {
    city: 'Shenzhen', delay: '300', verbose: 'true', mode: 'fast'
  });
  assert.deepEqual(normalized.rejected, ['delay']);
  const missing = args.normalizeArgumentValues(list, {});
  assert.deepEqual(missing.values, args.defaultArgumentValues(list));
  assert.deepEqual(missing.rejected, []);
});

test('argument document reading is tolerant', () => {
  assert.deepEqual(args.parseArgumentDocument('{"a":"x","b":2,"c":true,"d":{"e":1},"f":[1]}'), {
    a: 'x', b: '2', c: 'true'
  });
  assert.deepEqual(args.parseArgumentDocument('not json'), {});
  assert.deepEqual(args.parseArgumentDocument('[1,2]'), {});
  assert.deepEqual(args.parseArgumentDocument('null'), {});
  const files = {};
  const io = memoryIo(files);
  const target = args.argumentStorePath(FILES_DIR, 'demo');
  assert.equal(target, `${FILES_DIR}/mihomo/modules/demo/arguments.json`);
  assert.deepEqual(args.loadArgumentValues(io, target), {});
  args.saveArgumentValues(io, target, { city: 'Chengdu' });
  assert.deepEqual(args.loadArgumentValues(io, target), { city: 'Chengdu' });
});

test('form model exposes effective values, hints and save-time errors', () => {
  const list = declared();
  const fields = args.buildArgumentFields(list, { delay: 'oops', mode: 'slow' });
  assert.deepEqual(fields.map((x) => x.value), ['Shanghai', '300', 'true', 'slow']);
  assert.match(fields[1].hint, /恢复默认值/);
  assert.equal(fields[3].hint, '');
  assert.deepEqual(args.validateArgumentFields(fields), []);
  const broken = fields.slice();
  broken[1] = { arg: list[1], value: 'abc', hint: '' };
  assert.deepEqual(args.validateArgumentFields(broken), ['delay：必须是数字']);
  assert.deepEqual(args.collectArgumentValues(fields), {
    city: 'Shanghai', delay: '300', verbose: 'true', mode: 'slow'
  });
});

test('argument map limits match the engine caps', () => {
  assert.equal(args.validateArgumentMap({}), '');
  assert.equal(args.validateArgumentMap({ city: 'x' }), '');
  assert.match(args.validateArgumentMap({ '': 'x' }), /不能为空/);
  const longKey = {};
  longKey['k'.repeat(args.ARGUMENT_MAX_KEY_LENGTH + 1)] = 'x';
  assert.match(args.validateArgumentMap(longKey), /超过/);
  const longValue = { city: 'x'.repeat(args.ARGUMENT_MAX_VALUE_LENGTH + 1) };
  assert.match(args.validateArgumentMap(longValue), /超过/);
  const many = {};
  for (let i = 0; i < args.ARGUMENT_MAX_KEYS + 1; i++) {
    many[`k${i}`] = '1';
  }
  assert.match(args.validateArgumentMap(many), /上限/);
});

test('stored module header persists the [Argument] count and old headers still load', () => {
  const files = {};
  const io = memoryIo(files);
  const saved = store.saveModule(io, MODULES, WITH_ARGS, 'pasted', true, 1);
  assert.equal(saved.ok, true, saved.error);
  const text = files[`${MODULES}/${saved.module.id}.mod`];
  assert.equal(store.parseStoredModule(text).counts.arguments, 4);
  const rows = store.buildModuleRows(store.loadModules(io, MODULES));
  assert.equal(rows[0].arguments, 4);
  assert.match(rows[0].detail, /参数 4/);

  const newline = text.indexOf('\n');
  const legacyHeader = text.substring(0, newline).split('\t').slice(0, 15).join('\t');
  const legacy = store.parseStoredModule(`${legacyHeader}\n${text.substring(newline + 1)}`);
  assert.equal(legacy.counts.arguments, 0);
  assert.equal(legacy.counts.hosts, 0);
});

test('module script declarations carry effective $argument into the hook manifest', () => {
  const files = {};
  const io = memoryIo(files);
  const saved = store.saveModule(io, MODULES, WITH_SCRIPT, 'pasted', true, 1);
  assert.equal(saved.ok, true, saved.error);
  const modules = store.loadModules(io, MODULES);
  const additions = hooks.collectModuleAdditions(modules, () => true, (id) => {
    assert.equal(id, saved.module.id);
    return { city: 'Shenzhen', mode: 'turbo', ghost: 'x' };
  });
  const relative = `modules/${saved.module.id}/scripts/script-0.js`;
  assert.deepEqual(additions.scriptArguments, {
    [relative]: { city: 'Shenzhen', mode: 'fast' }
  });
  assert.match(additions.declarations, /script-path=modules\//);

  const snapshot = hooks.buildHookManifest(additions.declarations, FILES_DIR, fakeScriptIo({
    [`${FILES_DIR}/mihomo/${relative}`]: '$done($request);'
  }), [], additions.scriptArguments);
  assert.equal(snapshot.ok, true, snapshot.error);
  const manifest = JSON.parse(snapshot.json);
  assert.deepEqual(manifest.scripts[0].argument, { city: 'Shenzhen', mode: 'fast' });

  // A module without [Argument] keeps the manifest entry unchanged.
  const plain = hooks.buildHookManifest(additions.declarations, FILES_DIR, fakeScriptIo({
    [`${FILES_DIR}/mihomo/${relative}`]: '$done($request);'
  }), [], {});
  assert.equal(plain.ok, true, plain.error);
  assert.equal(Object.hasOwn(JSON.parse(plain.json).scripts[0], 'argument'), false);

  // An oversized map is refused instead of being written to the proxy.
  const oversized = {};
  oversized[relative] = { city: 'x'.repeat(args.ARGUMENT_MAX_VALUE_LENGTH + 1) };
  const refused = hooks.buildHookManifest(additions.declarations, FILES_DIR, fakeScriptIo({
    [`${FILES_DIR}/mihomo/${relative}`]: '$done($request);'
  }), [], oversized);
  assert.equal(refused.ok, false);
  assert.match(refused.error, /超过/);
  assert.equal(refused.scripts, 0);
});

test('disabled modules contribute no declarations and no arguments', () => {
  const files = {};
  const io = memoryIo(files);
  const saved = store.saveModule(io, MODULES, WITH_SCRIPT, 'pasted', false, 1);
  assert.equal(saved.ok, true, saved.error);
  const additions = hooks.collectModuleAdditions(store.loadModules(io, MODULES), () => true, () => ({ city: 'x' }));
  assert.equal(additions.declarations, '');
  assert.deepEqual(additions.scriptArguments, {});
});
