const assert = require('node:assert/strict');
const test = require('node:test');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const ets = path.join(root, 'ohos/entry/src/main/ets/nativeui');
const resources = path.join(root, 'ohos/entry/src/main/resources');

function read(file) {
  return fs.readFileSync(file, 'utf8');
}
function casesOf(file, marker) {
  const source = read(path.join(ets, file));
  const body = marker.length > 0 ? source.slice(source.indexOf(marker)) : source;
  const ids = new Set();
  for (const match of body.match(/case '([^']+)':/g) || []) ids.add(match.replace(/case '/, '').replace(/':/g, ''));
  return ids;
}
function backendActions() {
  const source = read(path.join(root, 'native-backend/src/runtime/editor.cpp'));
  const actions = new Set();
  let match;
  const blocks = /Actions\(\s*&?\w+\s*,\s*\{([^}]*)\}/g;
  while ((match = blocks.exec(source)) !== null) {
    for (const action of match[1].match(/"([^"]+)"/g) || []) actions.add(action.replace(/"/g, ''));
  }
  const pushes = /actions\.Push\(Value::String\("([^"]+)"\)\)/g;
  while ((match = pushes.exec(source)) !== null) actions.add(match[1]);
  return actions;
}
function backendFields() {
  const source = read(path.join(root, 'native-backend/src/runtime/editor.cpp'));
  const fields = new Set();
  let match;
  const calls = /Field\(\s*&?\w+\s*,\s*"([^"]+)"/g;
  while ((match = calls.exec(source)) !== null) fields.add(match[1]);
  return fields;
}
function localeKeys(locale) {
  const data = JSON.parse(read(path.join(resources, locale, 'element/string.json')));
  return new Set(data.string.map((entry) => entry.name));
}
function catalogFeatures() {
  const source = read(path.join(ets, 'NativeUiCatalog.ets'));
  const ids = new Set();
  for (const match of source.match(/NativeFeatureLink\('([^']+)'/g) || []) {
    ids.add(match.replace(/NativeFeatureLink\('/, '').replace(/'$/, ''));
  }
  return ids;
}

test('every native backend action has a localized ArkUI label', () => {
  const labelled = casesOf('NativeActionLabels.ets', '');
  const missing = [...backendActions()].filter((action) => !labelled.has(action)).sort();
  assert.deepEqual(missing, [], 'backend actions without a localized label: ' + missing.join(', '));
});

test('every native backend editor field has a localized ArkUI title', () => {
  const titles = casesOf('NativeFormCodec.ets', 'static title(id: string');
  const missing = [...backendFields()].filter((field) => !titles.has(field)).sort();
  assert.deepEqual(missing, [], 'backend fields without a localized title: ' + missing.join(', '));
});

test('the ArkUI label tables never fall back to a raw backend identifier', () => {
  const action = read(path.join(ets, 'NativeActionLabels.ets'));
  const form = read(path.join(ets, 'NativeFormCodec.ets'));
  const labels = read(path.join(ets, 'NativeFormLabels.ets'));
  assert.doesNotMatch(action, /return action\b/, 'the action map must not render raw action identifiers');
  assert.doesNotMatch(form, /default: return fallback;/, 'the editor field titles must not render raw field identifiers');
  assert.doesNotMatch(labels, /default: return id;/, 'the form field titles must not render raw field identifiers');
});

test('base, zh_CN and en_US resources expose the same keys', () => {
  const base = localeKeys('base');
  const zh = localeKeys('zh_CN');
  const en = localeKeys('en_US');
  assert.deepEqual([...base].filter((key) => !zh.has(key)).sort(), []);
  assert.deepEqual([...base].filter((key) => !en.has(key)).sort(), []);
  assert.deepEqual([...zh].filter((key) => !en.has(key)).sort(), []);
});

test('every catalog feature reaches a dedicated native screen', () => {
  const workspace = read(path.join(ets, 'NativeWorkspace.ets'));
  const codec = read(path.join(ets, 'NativeFormCodec.ets'));
  const rules = (codec.match(/static readonly rules: string\[\] = \[([^\]]*)\]/)[1].match(/'([^']+)'/g) || [])
    .map((value) => value.replace(/'/g, ''));
  const documents = (workspace.match(/const DOCUMENT_FEATURES: string\[\] = \[([^\]]*)\]/)[1].match(/'([^']+)'/g) || [])
    .map((value) => value.replace(/'/g, ''));
  const routed = new Set((workspace.match(/this\.feature === '([^']+)'/g) || [])
    .map((value) => value.replace(/.*'([^']+)'/, '$1')));
  for (const feature of rules) routed.add(feature);
  for (const feature of documents) routed.add(feature);
  const missing = [...catalogFeatures()].filter((feature) => !routed.has(feature)).sort();
  assert.deepEqual(missing, [], 'features without a dedicated screen: ' + missing.join(', '));
});

test('every contract error code resolves to a localized message', () => {
  const contract = JSON.parse(read(path.join(root, 'contracts/errors.json')));
  const mapped = casesOf('NativeUiErrors.ets', '');
  const missing = contract.errors.map((entry) => entry.code).filter((code) => !mapped.has(code)).sort();
  assert.deepEqual(missing, [], 'contract error codes without a message: ' + missing.join(', '));
});

test('every mapped error code exists in base, zh_CN and en_US resources', () => {
  const source = read(path.join(ets, 'NativeUiErrors.ets'));
  const keys = new Set((source.match(/app\.string\.(native_error_[A-Za-z0-9_]+)/g) || [])
    .map((value) => value.replace('app.string.', '')));
  assert.ok(keys.size > 0, 'the error map must reference localized resources');
  for (const locale of ['base', 'zh_CN', 'en_US']) {
    const available = localeKeys(locale);
    const missing = [...keys].filter((key) => !available.has(key)).sort();
    assert.deepEqual(missing, [], locale + ' is missing error strings: ' + missing.join(', '));
  }
});
