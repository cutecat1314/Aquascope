// Behaviour and wiring checks for the ArkTS screens merged in R9 (three
// "feat: update workspace" commits). These cases read the shipped sources, so
// they run on the host without the HarmonyOS SDK, and they are written to fail
// on the obvious regressions: a snapshot that returns its input, a mode switch
// that keeps a stale result, a draft cleared before native confirms the send,
// and a history error that hides a classified native cause.
const assert = require('node:assert/strict');
const test = require('node:test');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const ets = path.join(root, 'ohos/entry/src/main/ets/nativeui');

function read(file) {
  return fs.readFileSync(path.join(ets, file), 'utf8');
}

/** Source text of the brace block that follows `marker`. */
function block(source, marker) {
  const start = source.indexOf(marker);
  assert.notEqual(start, -1, `missing: ${marker}`);
  const open = source.indexOf('{', start + marker.length);
  let depth = 0;
  for (let index = open; index < source.length; index += 1) {
    if (source[index] === '{') depth += 1;
    else if (source[index] === '}') {
      depth -= 1;
      if (depth === 0) return source.slice(open, index + 1);
    }
  }
  throw new Error(`unbalanced block after: ${marker}`);
}

const models = read('NativeAdvancedModels.ets');
const snapshotBody = block(models, 'static snapshot(');
const invokeSnapshot = new Function('NativeEditorResult', 'source', snapshotBody);
const declared = [...block(models, 'export class NativeEditorResult ')
  .matchAll(/^ {2}(\w+): [^=\n]+= /gm)].map(match => match[1]);

function snapshot(source) {
  // The real class only supplies field defaults; snapshot() assigns every field.
  return invokeSnapshot(class NativeEditorResult {}, source);
}

function state() {
  return {
    version: 7, feature: 'websocket', fields: [{ id: 'messages', value: '[]' }],
    actions: ['run'], items: [{ id: 'f1', title: 't', detail: 'd', enabled: true }],
    output: 'OUT', token: 'TOK', target: 'target', route: 'detail',
    routeTarget: 'rt', selected: 3, offset: 4, total: 9, connected: true,
  };
}

test('snapshot returns a new identity that carries every declared field', () => {
  assert.deepEqual(declared.sort(), ['actions', 'connected', 'feature', 'fields',
    'items', 'offset', 'output', 'route', 'routeTarget', 'selected', 'target',
    'token', 'total', 'version'].sort());
  const source = state();
  const copy = snapshot(source);
  assert.notEqual(copy, source);
  for (const field of declared) assert.deepEqual(copy[field], source[field], field);
});

test('snapshot isolates scalars but shares the decoded arrays by contract', () => {
  const source = state();
  const copy = snapshot(source);
  copy.output = '';
  copy.selected = 0;
  copy.connected = false;
  assert.equal(source.output, 'OUT');
  assert.equal(source.selected, 3);
  assert.equal(source.connected, true);
  // Sharing is the documented performance contract: screens edit fields in
  // place and only need a new top-level identity for @State.
  assert.equal(copy.fields, source.fields);
  assert.equal(copy.actions, source.actions);
  assert.equal(copy.items, source.items);
});

test('every editor screen copies through snapshot instead of a JSON round-trip', () => {
  const screens = ['NativeToolPages.ets', 'NativeScriptPages.ets',
    'NativeRulePage.ets', 'NativeMcpPage.ets',
    'NativeDocumentPage.ets'];
  let seen = 0;
  for (const file of screens) {
    const source = read(file);
    assert.doesNotMatch(source, /JSON\.parse\(JSON\.stringify/, file);
    let index = source.indexOf('private copy(): NativeEditorResult {');
    assert.notEqual(index, -1, `${file} lost its copy()`);
    while (index !== -1) {
      const body = block(source.slice(index), 'private copy(): NativeEditorResult ');
      assert.match(body, /return NativeEditorResult\.snapshot\(this\.data\);/,
        `${file} must return snapshot(this.data)`);
      assert.doesNotMatch(body, /return this\.data;/, file);
      seen += 1;
      index = source.indexOf('private copy(): NativeEditorResult {', index + body.length);
    }
  }
  // 12 after A3 removed the two legacy capture screens (NativePausedPage /
  // NativeReplayPage); every remaining editor screen still copies by snapshot.
  assert.equal(seen, 12);
});

test('Unicode direction switch clears a finished result and keeps the fields', () => {
  const body = block(read('NativeToolPages.ets'), 'private switchMode(')
    .replace(/: NativeEditorResult/g, '');
  const switchMode = new Function('mode', body);
  const fields = [{ id: 'text', value: 'hello' }];
  let copies = 0;
  const page = {
    mode: 'encode',
    data: { output: '68656c6c6f', fields },
    copy() { copies += 1; return snapshot(this.data); },
  };
  const before = page.data;

  switchMode.call(page, 'decode');
  assert.equal(page.mode, 'decode');
  assert.equal(page.data.output, '');
  assert.equal(page.data.fields, fields);
  assert.notEqual(page.data, before);
  assert.equal(copies, 1);

  const steady = page.data;
  switchMode.call(page, 'decode');
  assert.equal(copies, 1, 'the same direction must not churn state');
  assert.equal(page.data, steady);

  const empty = { output: '', fields };
  page.data = empty;
  switchMode.call(page, 'encode');
  assert.equal(page.mode, 'encode');
  assert.equal(page.data, empty, 'an empty result needs no new state identity');
  assert.equal(copies, 1);
});

test('WebSocket draft is cleared only after native confirms the send', () => {
  const source = read('NativeScriptPages.ets');
  assert.match(source, /private async run\(action: string\): Promise<boolean> \{/);
  const run = block(source, 'private async run(action: string): Promise<boolean> ');
  assert.match(run, /if \(this\.busy\) return false;/);
  assert.match(run, /if \(raw === null\) return false;/);
  assert.match(run, /if \(!this\.active\) return false;/);
  assert.match(run, /return true;/);
  const send = block(source, 'private async send(): Promise<void> ');
  const awaited = send.indexOf("await this.run('run')");
  const cleared = send.indexOf("this.draft = ''");
  assert.notEqual(awaited, -1, 'send must await the native run');
  assert.notEqual(cleared, -1, 'send must clear the draft');
  assert.ok(cleared > awaited, 'the draft must not be cleared before the await');
  assert.match(send, /if \(await this\.run\('run'\) && this\.active && lines\.length > 0\) this\.draft = '';/);
  assert.match(send, /if \(lines\.length > 0\) this\.setValue\('messages', JSON\.stringify\(lines\)\);/);
});

test('JavaScript console output only comes from a finished run', () => {
  const source = read('NativeScriptPages.ets');
  assert.equal(source.match(/this\.console = data\.output/g).length, 1);
  assert.match(source, /if \(action === 'run'\) this\.console = data\.output;/);
  assert.match(source, /if \(action === 'reset'\) this\.console = '';/);
});

test('history failures keep a classified native cause and only fall back for raw text', () => {
  const source = read('NativeHistoryPage.ets');
  assert.match(source, /import \{ NativeUiErrors \} from '\.\/NativeUiErrors';/);
  assert.match(source, /const mapped: ResourceStr = NativeUiErrors\.message\(\(error as Error\)\.message\);/);
  assert.match(source, /this\.error = typeof mapped === 'string' \? \$r\('app\.string\.native_history_failed'\) : mapped;/);
  assert.match(source, /Text\(NativeUiErrors\.resolve\(this\.error\)\)/);
  assert.match(source, /if \(action !== 'history_export'\) this\.data = data;/);
  assert.doesNotMatch(source, /catch \(_\)/);
});
