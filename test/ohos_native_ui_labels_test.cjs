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
/** Entries whose last constructor argument is `true` (hidden from every list). */
function hiddenCatalogFeatures() {
  const source = read(path.join(ets, 'NativeUiCatalog.ets'));
  const ids = new Set();
  for (const match of source.match(/NativeFeatureLink\('([^']+)'[^\n]*,\s*true\)/g) || []) {
    ids.add(match.replace(/NativeFeatureLink\('/, '').replace(/'[^\n]*$/, ''));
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

test('every schema field has a localized title and no raw JSON form kind', () => {
  const schema = read(path.join(ets, 'NativeFormSchemas.ets'));
  const labels = read(path.join(ets, 'NativeFormLabels.ets'));
  const helperIds = new Set();
  for (const match of schema.matchAll(/\b(?:f|n|l)\(\s*'([A-Za-z0-9_$]+)'/g)) {
    helperIds.add(match[1]);
  }
  for (const match of schema.matchAll(/NativeFormSchemas\.(?:field|number|list)\(\s*'([A-Za-z0-9_$]+)'/g)) {
    helperIds.add(match[1]);
  }
  const labelled = new Set([...labels.matchAll(/case '([A-Za-z0-9_$]+)':/g)].map((match) => match[1]));
  const missing = [...helperIds].filter((id) => !labelled.has(id)).sort();
  assert.deepEqual(missing, [], 'schema fields without a localized title: ' + missing.join(', '));
  assert.doesNotMatch(schema, /'json'/, 'structured forms must not regress to a raw JSON editor');
  const codeFields = [...schema.matchAll(/\bf\(\s*'([^']+)'\s*,\s*'code'/g)].map((match) => match[1]).sort();
  assert.deepEqual(codeFields, ['script'],
    'only user-authored script fields may use the code editor');
});

test('empty states and selection semantics offer a recovery action across list screens', () => {
  const expected = {
    'NativeHistoryPage.ets': ['native_history_empty_title', "this.run('history_import')"],
    'NativeFavoritesPage.ets': ['native_favorites_empty_hint', "openFeature('records')"],
    'NativePausedPage.ets': ['native_paused_empty_hint', "showAllFeatures()"],
    'NativeReplayPage.ets': ['native_replay_empty_hint', "this.run('new')"],
    'NativeRulePage.ets': ['native_form_rules_empty', "this.run('new')"],
    'NativeFeatureHub.ets': ['native_search_empty_hint', "this.query = ''"]
  };
  for (const [file, markers] of Object.entries(expected)) {
    const source = read(path.join(ets, file));
    assert.match(source, /NativeEmptyState|this\.emptyState/, `${file}: shared empty state required`);
    for (const marker of markers) assert.ok(source.includes(marker), `${file}: missing ${marker}`);
  }
  const navigation = read(path.join(ets, 'NativeNavigation.ets'));
  assert.match(navigation, /accessibilitySelected\(this\.selected === id\)/);
  const index = read(path.join(root, 'ohos/entry/src/main/ets/pages/Index.ets'));
  assert.match(index, /setKeyboardAvoidMode\(KeyboardAvoidMode\.RESIZE_WITH_CARET\)/);
  assert.doesNotMatch(index, /WithEnv|WritableEnvKey/);
  const ability = read(path.join(root, 'ohos/entry/src/main/ets/entryability/EntryAbility.ets'));
  assert.match(ability, /onConfigurationUpdate\(newConfig: Configuration\)/);
  assert.match(ability, /getApplicationContext\(\)\.setFontSizeScale\(scale\)/);
});

test('text, status and syntax colors stay at WCAG AA contrast on every surface', () => {
  function colors(mode) {
    const folder = mode === 'dark' ? 'dark' : 'base';
    const data = JSON.parse(read(path.join(resources, folder, 'element/color.json')));
    return Object.fromEntries(data.color.map(entry => [entry.name, entry.value]));
  }
  function luminance(value) {
    const channels = [1, 3, 5].map(offset => parseInt(value.slice(offset, offset + 2), 16) / 255)
      .map(channel => channel <= 0.04045 ? channel / 12.92 : ((channel + 0.055) / 1.055) ** 2.4);
    return channels[0] * 0.2126 + channels[1] * 0.7152 + channels[2] * 0.0722;
  }
  const ratio = (foreground, background) => {
    const first = luminance(foreground), second = luminance(background);
    return (Math.max(first, second) + 0.05) / (Math.min(first, second) + 0.05);
  };
  const foregrounds = ['native_text', 'native_muted', 'native_success', 'native_error',
    'native_code_comment', 'native_code_string', 'native_code_number', 'native_code_keyword'];
  for (const mode of ['light', 'dark']) {
    const palette = colors(mode);
    for (const foreground of foregrounds) {
      for (const background of ['native_surface', 'native_track', 'native_tint']) {
        assert.ok(ratio(palette[foreground], palette[background]) >= 4.5,
          `${mode}: ${foreground} on ${background} is below 4.5:1`);
      }
    }
  }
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
  const hidden = hiddenCatalogFeatures();
  assert.deepEqual([...hidden].sort(), ['breakpoint', 'crypto', 'mcp', 'media', 'paused', 'replay']);
  const missing = [...catalogFeatures()].filter((feature) => !hidden.has(feature) && !routed.has(feature)).sort();
  assert.deepEqual(missing, [], 'features without a dedicated screen: ' + missing.join(', '));
});

test('every contract error code resolves to a localized message', () => {
  const contract = JSON.parse(read(path.join(root, 'contracts/errors.json')));
  const mapped = casesOf('NativeUiErrors.ets', '');
  const missing = contract.errors.map((entry) => entry.code).filter((code) => !mapped.has(code)).sort();
  assert.deepEqual(missing, [], 'contract error codes without a message: ' + missing.join(', '));
});

test('newly classified runtime service errors have recoverable localized guidance', () => {
  const expected = ['services_unavailable', 'context_unavailable', 'route_unavailable',
    'index_unavailable', 'body_store_unavailable', 'history_unavailable',
    'replay_unavailable', 'rule_service_unavailable', 'favorite_unavailable',
    'clear_unavailable', 'spool_directory_unavailable', 'action_unavailable'];
  const errors = JSON.parse(read(path.join(root, 'contracts/errors.json')));
  const codes = new Set(errors.errors.map((entry) => entry.code));
  const source = read(path.join(ets, 'NativeUiErrors.ets'));
  for (const code of expected) {
    assert.ok(codes.has(code), `missing stable error contract: ${code}`);
    assert.match(source, new RegExp(`case '${code}':`), `missing UI mapping: ${code}`);
  }
  const { fixture } = require('./support/native_runtime.cjs');
  const f = fixture();
  const { NativeUiErrors } = f.load('nativeui/NativeUiErrors', path.dirname(ets));
  assert.equal(NativeUiErrors.message('services_unavailable').id,
    'app.string.native_error_services_unavailable');
  assert.equal(NativeUiErrors.message('action_unavailable:send_request').id,
    'app.string.native_error_action_unavailable');
});

test('platform command errors preserve retry semantics and localized guidance', () => {
  const expected = new Map([
    ['platform_state_unconfirmed', true],
    ['platform_operation_busy', true],
    ['runtime_closed', false]
  ]);
  const errors = JSON.parse(read(path.join(root, 'contracts/errors.json')));
  const byCode = new Map(errors.errors.map((entry) => [entry.code, entry]));
  const { fixture } = require('./support/native_runtime.cjs');
  const { NativeUiErrors } = fixture().load('nativeui/NativeUiErrors', path.dirname(ets));
  for (const [code, retriable] of expected) {
    assert.equal(byCode.get(code)?.retriable, retriable, code);
    const message = NativeUiErrors.message(code);
    assert.equal(message.id, 'app.string.native_error_' + code, code);
    assert.equal(NativeUiErrors.message(code + ':detail').id, message.id, code + ' with detail');
  }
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

test('TLS failures keep six distinct messages and the retriable flag', () => {
  const expected = ['tls_certificate_expired', 'tls_certificate_invalid', 'tls_handshake_failed',
    'tls_hostname_mismatch', 'tls_init_failed', 'tls_untrusted_chain'];
  const contract = JSON.parse(read(path.join(root, 'contracts/errors.json')));
  const byCode = new Map(contract.errors.map((entry) => [entry.code, entry]));
  for (const code of expected) {
    assert.ok(byCode.has(code), `missing TLS error contract: ${code}`);
    // A handshake failure can be transient; the five certificate faults cannot.
    assert.equal(byCode.get(code).retriable, code === 'tls_handshake_failed', code);
  }
  const { fixture } = require('./support/native_runtime.cjs');
  const f = fixture();
  const { NativeUiErrors } = f.load('nativeui/NativeUiErrors', path.dirname(ets));
  const ids = new Set();
  for (const code of expected) {
    const exact = NativeUiErrors.message(code);
    assert.equal(exact.id, 'app.string.native_error_' + code, code);
    const withDetail = NativeUiErrors.message(code + ':upstream.example');
    assert.equal(withDetail.id, exact.id, code + ' keeps its message when a detail suffix is present');
    ids.add(exact.id);
  }
  assert.equal(ids.size, expected.length, 'each TLS failure needs its own message');
  // An unmapped code must still fall back to the raw text, not to a TLS message.
  assert.equal(NativeUiErrors.message('tls_not_a_code'), 'tls_not_a_code');
});

test('N-API boundary error codes never render as raw identifiers', () => {
  const { fixture } = require('./support/native_runtime.cjs');
  const { NativeUiErrors } = fixture().load('nativeui/NativeUiErrors', path.dirname(ets));
  for (const code of ['native_dispatch_failed', 'native_not_initialized',
                      'native_initialization_failed']) {
    const message = NativeUiErrors.message(code);
    assert.notEqual(message, code, code + ' must be localized');
    assert.equal(message.id, 'app.string.native_error_' + code, code);
  }
  assert.equal(NativeUiErrors.message('not_a_real_code'), 'not_a_real_code');
});
